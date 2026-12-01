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
            listening = true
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
        partial = ""; listening = false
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

/// UITextView reports the actual caret for prose, task words and full Markdown.
/// SwiftUI owns the same note body; this view does not maintain a second document.
struct StashTextInput: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    var monospaced = false
    let selection: (Int) -> Void
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear; view.isScrollEnabled = false
        view.textContainerInset = .zero; view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.updating = true
        defer { context.coordinator.updating = false }
        if view.text != text {
            let caret = StashInsertionAnchor(text: view.text, utf16Offset: view.selectedRange.location).inserting("", into: text).utf16Offset
            view.text = text; view.selectedRange = NSRange(location: caret, length: 0)
        }
        view.font = monospaced ? UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .regular)) : .preferredFont(forTextStyle: .body)
        view.textColor = UIColor(PColor.ink)
        view.tintColor = UIColor(PColor.accent)
        view.accessibilityLabel = placeholder
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        let measured = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(28, measured.height))
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: StashTextInput
        var updating = false
        init(_ parent: StashTextInput) { self.parent = parent }
        func textViewDidChange(_ textView: UITextView) {
            guard !updating else { return }
            parent.text = textView.text
            parent.selection(textView.selectedRange.location)
        }
        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !updating, textView.isFirstResponder else { return }
            parent.selection(textView.selectedRange.location)
        }
        func textViewDidBeginEditing(_ textView: UITextView) { parent.selection(textView.selectedRange.location) }
    }
}
