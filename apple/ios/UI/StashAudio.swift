import Foundation
import Combine
import AVFoundation
import UIKit
import PocketCore

struct StashRecording: Identifiable, Equatable {
    let url: URL
    var marker: String?
    var id: String { url.lastPathComponent }
    var checkpoint: URL { url.appendingPathExtension("json") }
}

@MainActor final class NoteAudio: NSObject, ObservableObject, AVAudioPlayerDelegate, AVAudioRecorderDelegate {
    @Published private(set) var recording = false
    @Published private(set) var starting = false
    @Published private(set) var playing = false
    @Published private(set) var pending: [StashRecording] = []
    @Published private(set) var message: String?
    private var recorder: AVAudioRecorder?
    private var player: AVAudioPlayer?
    private var directory: URL?
    private var generation = UUID()
    private var observers: [NSObjectProtocol] = []
    private static weak var owner: NoteAudio?
    var position: TimeInterval { player?.currentTime ?? 0 }
    var duration: TimeInterval { player?.duration ?? 0 }
    var elapsed: TimeInterval { recorder?.currentTime ?? 0 }
    var hasPlayback: Bool { player != nil }

    func meter() -> CGFloat {
        guard let recorder, recording else { return 0 }
        recorder.updateMeters()
        return CGFloat(pow(10, Double(recorder.averagePower(forChannel: 0)) / 20)).clamped(to: 0...1)
    }

    static func stopCurrentPlayback() { owner?.stopPlayback() }

    override init() {
        super.init()
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                     AVAudioSession.interruptionNotification, AVAudioSession.routeChangeNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if notification.name == AVAudioSession.interruptionNotification,
                       (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) != AVAudioSession.InterruptionType.began.rawValue { return }
                    if notification.name == AVAudioSession.routeChangeNotification,
                       (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) != AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue { return }
                    if recording { stopCapture(); message = "录音已停止，已录下的声音已保留。" }
                    stopPlayback()
                    if notification.name == UIApplication.didEnterBackgroundNotification { generation = UUID(); starting = false }
                }
            })
        }
    }
    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    func recover(noteID: Int, storeRoot: URL) throws {
        let root = storeRoot.appendingPathComponent("Recordings/\(noteID)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        directory = root
        var recovered: [StashRecording] = []
        for url in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where url.pathExtension == "m4a" {
            var item = StashRecording(url: url)
            if FileManager.default.fileExists(atPath: item.checkpoint.path) {
                item.marker = try JSONDecoder().decode(String.self, from: Data(contentsOf: item.checkpoint))
            }
            recovered.append(item)
        }
        pending = recovered
    }
    func start() async throws {
        guard !recording, !starting else { return }
        guard pending.isEmpty else { throw PocketError.unavailable("先把保留的录音存入灵感，再录下一段。") }
        guard let directory else { throw PocketError.storage("recording_directory") }
        starting = true; message = nil
        let ticket = UUID(); generation = ticket
        defer { if generation == ticket { starting = false } }
        let allowed = await AVAudioApplication.requestRecordPermission()
        guard generation == ticket else { return }
        guard allowed else { throw PocketError.unavailable("请在系统设置中允许麦克风。") }
        guard UIApplication.shared.applicationState == .active else { throw PocketError.unavailable("回到灵感后再开始录音。") }
        StashDictation.stopCurrent(); Self.owner?.stopCapture(); Self.owner?.stopPlayback()
        Self.owner = self
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: .defaultToSpeaker)
            try session.setActive(true)
            let url = directory.appendingPathComponent("录音-\(UUID().uuidString).m4a")
            let made = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue])
            made.delegate = self; made.isMeteringEnabled = true; recorder = made
            guard made.record() else { throw PocketError.unavailable("录音未能开始。") }
            recording = true
        } catch { stopCapture(); deactivate(); throw error }
    }
    func stopCapture() {
        guard let recorder else { return }
        self.recorder = nil
        recorder.delegate = nil; recorder.stop(); recording = false
        if FileManager.default.fileExists(atPath: recorder.url.path),
           !pending.contains(where: { $0.url == recorder.url }) {
            pending.append(StashRecording(url: recorder.url))
        }
        deactivate()
    }
    /// The voice bar's cancel action discards only this still-active recording.
    /// Interrupted and completed captures continue to use the durable pending journal.
    func discardCapture() {
        guard let recorder else { return }
        self.recorder = nil; recorder.delegate = nil; recorder.stop(); recording = false
        do { if FileManager.default.fileExists(atPath: recorder.url.path) { try FileManager.default.removeItem(at: recorder.url) } }
        catch { pending.append(StashRecording(url: recorder.url)); message = "这段录音仍保留在手机上。" }
        deactivate()
    }
    func keepMarker(_ marker: String, for id: String) throws {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { throw PocketError.storage("recording_missing") }
        pending[index].marker = marker
        try JSONEncoder().encode(marker).write(to: pending[index].checkpoint, options: .atomic)
    }
    func consumed(_ id: String) throws {
        guard let item = pending.first(where: { $0.id == id }) else { return }
        // The note already references its permanent attachment at this point.
        if FileManager.default.fileExists(atPath: item.url.path) { try FileManager.default.removeItem(at: item.url) }
        if FileManager.default.fileExists(atPath: item.checkpoint.path) { try FileManager.default.removeItem(at: item.checkpoint) }
        pending.removeAll { $0.id == id }
    }
    func play(_ url: URL) throws {
        if playing, player?.url == url { pausePlayback(); return }
        guard Self.owner?.recording != true else { throw PocketError.unavailable("请先完成录音。") }
        StashDictation.stopCurrent()
        Self.owner?.stopPlayback(); Self.owner = self
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            let made: AVAudioPlayer
            if let player, player.url == url { made = player }
            else { made = try AVAudioPlayer(contentsOf: url) }
            made.delegate = self; player = made
            guard made.play() else { throw PocketError.unavailable("这段录音暂时无法播放。") }
            playing = true
        } catch { stopPlayback(); throw error }
    }
    func pausePlayback() {
        player?.pause(); playing = false; deactivate()
    }
    func seek(_ fraction: Double) {
        guard let player else { return }
        player.currentTime = min(1, max(0, fraction)) * player.duration
    }
    func stopPlayback() {
        guard player != nil else { return }
        player?.stop(); player?.delegate = nil; player = nil; playing = false; deactivate()
    }
    func stopAll() { generation = UUID(); starting = false; stopCapture(); stopPlayback() }
    private func deactivate() {
        guard Self.owner === self else { return }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        Self.owner = nil
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            stopPlayback()
        }
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.player === player else { return }
            stopPlayback(); message = "这段录音暂时无法播放。"
        }
    }
    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            stopCapture()
            if !flag { message = "录音已中断，文件已保留，可以重试保存。" }
        }
    }
    nonisolated func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.recorder === recorder else { return }
            stopCapture(); message = "录音已中断，文件已保留，可以重试保存。"
        }
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat { Swift.min(range.upperBound, Swift.max(range.lowerBound, self)) }
}
