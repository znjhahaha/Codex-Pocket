import SwiftUI
import UIKit
import Speech
import AVFoundation
import PocketCore

@MainActor final class StashDictation: NSObject, ObservableObject, SFSpeechRecognizerDelegate {
    @Published private(set) var listening = false
    @Published private(set) var starting = false
    @Published private(set) var partial = ""
    @Published private(set) var message: String?
    @Published private(set) var startedAt: Date?
    private var recognizer: SFSpeechRecognizer?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private var generation = UUID()
    private var onWords: ((String) -> Void)?
    private var observers: [NSObjectProtocol] = []
    private var ownsSession = false
    private static weak var current: StashDictation?

    static func stopCurrent() { current?.stop() }

    override init() {
        super.init()
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification, AVAudioSession.interruptionNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if notification.name == AVAudioSession.interruptionNotification,
                       (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) != AVAudioSession.InterruptionType.began.rawValue { return }
                    if listening || notification.name == UIApplication.didEnterBackgroundNotification { stop() }
                }
            })
        }
    }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    func start(onWords: @escaping (String) -> Void) async {
        guard !listening, !starting else { return }
        starting = true; message = nil
        let ticket = UUID(); generation = ticket
        defer { if generation == ticket { starting = false } }
        var status = SFSpeechRecognizer.authorizationStatus()
        if status == .notDetermined {
            status = await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
            }
        }
        guard generation == ticket else { return }
        guard status == .authorized else {
            message = status == .restricted ? "这台 iPhone 不允许使用语音识别。" : "请在系统设置中允许 Pocket 使用语音识别。"
            return
        }
        let microphone = await AVAudioApplication.requestRecordPermission()
        guard generation == ticket else { return }
        guard microphone else { message = "请在系统设置中允许 Pocket 使用麦克风。"; return }
        guard UIApplication.shared.applicationState == .active else { message = "回到灵感后，点“语音转文字”开始。"; return }
        guard let recognizer = SFSpeechRecognizer(locale: .current), recognizer.isAvailable else {
            message = "这台 iPhone 的语音识别暂时不可用，请稍后再试。"; return
        }
        NoteAudio.stopCurrentPlayback()
        self.recognizer = recognizer; recognizer.delegate = self; self.onWords = onWords
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.record, mode: .measurement, options: .duckOthers)
            try session.setActive(true)
            ownsSession = true; Self.current = self
            let engine = AVAudioEngine()
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            let input = engine.inputNode, format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else { throw PocketError.unavailable("麦克风暂时不可用。") }
            self.engine = engine; self.request = request
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
            listening = true; startedAt = Date()
            recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                Task { @MainActor [weak self] in
                    guard let self, generation == ticket, listening else { return }
                    if let result { partial = result.bestTranscription.formattedString }
                    if result?.isFinal == true { stop() }
                    else if error != nil { stop(); message = "语音识别已停止，听到的文字已保留。可以再试一次。" }
                }
            }
            engine.prepare(); try engine.start()
        } catch {
            stop(); message = "语音识别未能开始，请检查麦克风后重试。"
        }
    }
    /// Final and partial callbacks belong to one generation. Stopping commits the
    /// latest words once and cancels late results, including after backgrounding.
    func stop() {
        generation = UUID(); starting = false
        let words = partial.trimmingCharacters(in: .whitespacesAndNewlines)
        partial = ""; listening = false; startedAt = nil
        if let engine {
            engine.stop(); engine.inputNode.removeTap(onBus: 0)
            self.engine = nil
        }
        request?.endAudio(); recognition?.cancel(); recognition = nil; request = nil
        recognizer?.delegate = nil; recognizer = nil
        if let onWords, !words.isEmpty { onWords(words) }
        onWords = nil
        if ownsSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsSession = false
            if Self.current === self { Self.current = nil }
        }
    }
    nonisolated func speechRecognizer(_ speechRecognizer: SFSpeechRecognizer, availabilityDidChange available: Bool) {
        guard !available else { return }
        Task { @MainActor [weak self] in
            guard let self, listening else { return }
            stop(); message = "语音识别暂时不可用，听到的文字已保留。"
        }
    }
}

struct StashInputFocus: Equatable {
    let token = UUID()
    let fieldID: String
    let selection: NSRange
}

/// A mount callback lets a newly created task receive the caret after SwiftUI
/// inserts its native view. An old request cannot reclaim focus on a later render.
final class StashNativeTextView: UITextView {
    var mounted: (() -> Void)?
    override func didMoveToWindow() { super.didMoveToWindow(); if window != nil { mounted?() } }
}

/// Value and selection travel together: structural edits can move the caret to
/// another field without interpreting it against the preceding row's text.
struct StashTextInput: UIViewRepresentable {
    // Read the current document when UIKit is updated. A value captured during
    // an earlier SwiftUI pass can lag behind native typing and erase characters.
    let readText: () -> String
    private var text: String { readText() }
    let placeholder: String
    let fieldID: String
    var monospaced = false
    var completed = false
    var focus: StashInputFocus?
    let edit: (String, NSRange) -> Void
    let selection: (NSRange) -> Void
    func makeUIView(context: Context) -> StashNativeTextView {
        let view = StashNativeTextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear; view.isScrollEnabled = false
        view.textContainerInset = .zero; view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let coordinator = context.coordinator
        view.mounted = { [weak view, weak coordinator] in
            guard let view else { return }
            coordinator?.scheduleFocus(view)
        }
        return view
    }
    func updateUIView(_ view: StashNativeTextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        let currentText = readText()
        if view.text != currentText {
            let caret = StashInsertionAnchor(text: view.text, utf16Offset: view.selectedRange.location).inserting("", into: currentText).utf16Offset
            view.text = currentText; view.selectedRange = NSRange(location: caret, length: 0)
        }
        if view.markedTextRange == nil {
            let savedSelection = view.selectedRange
            var attributes = PFont.uiAttributes(compatibleWith: view.traitCollection)
            if monospaced {
                attributes[.font] = UIFont.monospacedSystemFont(ofSize: PFont.uiBody.pointSize, weight: .regular)
            }
            view.font = attributes[.font] as? UIFont
            view.textStorage.addAttributes(attributes, range: NSRange(location: 0, length: view.textStorage.length))
            if completed {
                view.textStorage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: view.textStorage.length))
            } else {
                view.textStorage.removeAttribute(.strikethroughStyle, range: NSRange(location: 0, length: view.textStorage.length))
            }
            view.typingAttributes.merge(attributes) { _, new in new }
            if view.selectedRange != savedSelection { view.selectedRange = savedSelection }
        }
        view.textColor = UIColor(completed ? PColor.faint : PColor.ink)
        view.tintColor = UIColor(PColor.accent)
        view.accessibilityLabel = placeholder
        view.accessibilityIdentifier = "stash-editor-" + fieldID
        context.coordinator.scheduleFocus(view)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: StashNativeTextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(26, measured.height))
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    @MainActor final class Coordinator: NSObject, UITextViewDelegate {
        var parent: StashTextInput
        var updating = false
        private var applied: UUID?
        init(_ parent: StashTextInput) { self.parent = parent }
        func scheduleFocus(_ textView: UITextView) {
            guard let target = parent.focus, target.fieldID == parent.fieldID, target.token != applied else { return }
            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self, let textView, textView.window != nil,
                      parent.focus == target, target.token != applied else { return }
                updating = true
                defer { updating = false }
                guard textView.becomeFirstResponder() else { return }
                let start = min(target.selection.location, textView.text.utf16.count)
                let end = min(NSMaxRange(target.selection), textView.text.utf16.count)
                textView.selectedRange = NSRange(location: start, length: max(0, end - start))
                applied = target.token
                parent.selection(textView.selectedRange)
            }
        }
        func textViewDidChange(_ textView: UITextView) {
            guard !updating else { return }
            parent.edit(textView.text, textView.selectedRange)
        }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !updating, textView.isFirstResponder, textView.text == parent.text else { return }
            guard parent.focus == nil || parent.focus?.fieldID == parent.fieldID else { return }
            parent.selection(textView.selectedRange)
        }
        func textViewDidBeginEditing(_ textView: UITextView) {
            guard !updating else { return }
            parent.selection(textView.selectedRange)
        }
    }
}
