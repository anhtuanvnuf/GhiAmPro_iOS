import Foundation
import AVFoundation
import Speech
import UIKit

enum MicPermissionState {
    case unknown
    case granted
    case denied
}

// Non-isolated Obj-C callback bridges to prevent Xcode 16 / Swift 6 @MainActor runtime crashes
private enum AudioPermissionBridge {
    static func requestMicPermission(completion: @escaping @Sendable (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { allowed in
            DispatchQueue.main.async {
                completion(allowed)
            }
        }
    }

    static func requestSpeechPermission(completion: @escaping @Sendable (SFSpeechRecognizerAuthorizationStatus) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                completion(status)
            }
        }
    }
}

@MainActor
final class AudioRecorderManager: NSObject, ObservableObject {
    @Published var recordings: [RecordingItem] = []
    @Published var micPermission: MicPermissionState = .unknown
    @Published var isRecording: Bool = false
    @Published var isPaused: Bool = false
    @Published var isAutoListening: Bool = false
    @Published var currentDb: Float = -60.0
    @Published var elapsedSeconds: TimeInterval = 0
    @Published var voxThresholdDb: Float = -32.0
    @Published var voxSilenceTimeout: TimeInterval = 5.0

    // Playback state
    @Published var playingId: UUID? = nil
    @Published var playbackTime: TimeInterval = 0
    @Published var playbackDuration: TimeInterval = 1
    @Published var playbackRate: Float = 1.0

    // Speech-to-Text state
    @Published var transcribingId: UUID? = nil
    @Published var statusBanner: String? = nil

    private var monitorRecorder: AVAudioRecorder?
    private var activeRecorder: AVAudioRecorder?
    private var activeFileName: String?
    private var autoTriggered: Bool = false
    private var aboveThresholdSince: Date?
    private var silenceSince: Date?
    private var meterTimer: Timer?

    private var audioPlayer: AVAudioPlayer?
    private var playbackTimer: Timer?
    private var speechTask: SFSpeechRecognitionTask?
    private var hasCheckedInitialPermission = false

    override init() {
        super.init()
        recordings = RecordingStore.load()
    }

    func initializeOnAppear() {
        guard !hasCheckedInitialPermission else { return }
        hasCheckedInitialPermission = true
        checkAndRequestPermissionOnce()
    }

    // MARK: - One-Time Permission & Direct iOS Settings Redirect

    func checkAndRequestPermissionOnce() {
        let session = AVAudioSession.sharedInstance()
        switch session.recordPermission {
        case .granted:
            micPermission = .granted
            startAlwaysOnVoiceMonitor()
        case .denied:
            micPermission = .denied
        case .undetermined:
            AudioPermissionBridge.requestMicPermission { [weak self] allowed in
                Task { @MainActor in
                    guard let self else { return }
                    self.micPermission = allowed ? .granted : .denied
                    if allowed {
                        self.startAlwaysOnVoiceMonitor()
                    }
                }
            }
        @unknown default:
            micPermission = .denied
        }
    }

    func refreshPermissionOnForeground() {
        let perm = AVAudioSession.sharedInstance().recordPermission
        if perm == .granted {
            micPermission = .granted
            if !isRecording && playingId == nil && !isAutoListening {
                startAlwaysOnVoiceMonitor()
            }
        } else if perm == .denied {
            micPermission = .denied
        }
    }

    /// Redirects straight to iOS Settings -> Ghi Âm Pro permission page
    func openAppPermissionSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString),
              UIApplication.shared.canOpenURL(url) else { return }
        UIApplication.shared.open(url)
    }

    // MARK: - Always-On Auto Voice Monitor (VOX)

    func startAlwaysOnVoiceMonitor() {
        guard micPermission == .granted, !isRecording, playingId == nil else { return }
        stopMonitor()

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)

            let nullURL = FileManager.default.temporaryDirectory.appendingPathComponent("vox_monitor.m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 16000.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.low.rawValue
            ]
            let rec = try AVAudioRecorder(url: nullURL, settings: settings)
            rec.isMeteringEnabled = true
            rec.record()
            monitorRecorder = rec
            isAutoListening = true

            meterTimer?.invalidate()
            meterTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.pollVoiceLevel()
                }
            }
        } catch {
            isAutoListening = false
            statusBanner = "Không thể mở Micro: \(error.localizedDescription)"
        }
    }

    private func stopMonitor() {
        meterTimer?.invalidate()
        meterTimer = nil
        monitorRecorder?.stop()
        monitorRecorder = nil
        isAutoListening = false
        aboveThresholdSince = nil
        silenceSince = nil
    }

    private func pollVoiceLevel() {
        if isRecording, let rec = activeRecorder {
            rec.updateMeters()
            let power = max(-60, rec.averagePower(forChannel: 0))
            currentDb = power
            if !isPaused {
                elapsedSeconds = rec.currentTime
            }
            if autoTriggered && !isPaused {
                if power >= voxThresholdDb {
                    silenceSince = nil
                } else {
                    if silenceSince == nil { silenceSince = Date() }
                    if let s = silenceSince, Date().timeIntervalSince(s) >= voxSilenceTimeout {
                        stopAndSaveRecording()
                    }
                }
            }
            return
        }

        guard let mon = monitorRecorder else { return }
        mon.updateMeters()
        let power = max(-60, mon.averagePower(forChannel: 0))
        currentDb = power

        if power >= voxThresholdDb {
            if aboveThresholdSince == nil { aboveThresholdSince = Date() }
            if let since = aboveThresholdSince, Date().timeIntervalSince(since) >= 0.3 {
                aboveThresholdSince = nil
                startRecording(autoTriggered: true)
            }
        } else {
            aboveThresholdSince = nil
        }
    }

    // MARK: - Recording (High-Quality M4A AAC, Background-Capable)

    func startRecording(autoTriggered: Bool = false) {
        guard micPermission == .granted else {
            openAppPermissionSettings()
            return
        }
        stopPlayback(resumeMonitor: false)
        stopMonitor()

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)

            let fileName = "rec_\(Int(Date().timeIntervalSince1970)).m4a"
            let url = RecordingStore.documentsDirectory.appendingPathComponent(fileName)
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44100.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]

            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            recorder.record()

            activeRecorder = recorder
            activeFileName = fileName
            self.autoTriggered = autoTriggered
            isRecording = true
            isPaused = false
            elapsedSeconds = 0
            silenceSince = nil

            meterTimer?.invalidate()
            meterTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.pollVoiceLevel()
                }
            }
        } catch {
            statusBanner = "Lỗi ghi âm: \(error.localizedDescription)"
            startAlwaysOnVoiceMonitor()
        }
    }

    func togglePause() {
        guard let rec = activeRecorder, isRecording else { return }
        if isPaused {
            rec.record()
            isPaused = false
        } else {
            rec.pause()
            isPaused = true
        }
    }

    func cancelRecording() {
        meterTimer?.invalidate()
        meterTimer = nil
        activeRecorder?.stop()
        if let name = activeFileName {
            let url = RecordingStore.documentsDirectory.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: url)
        }
        activeRecorder = nil
        activeFileName = nil
        isRecording = false
        isPaused = false
        autoTriggered = false
        elapsedSeconds = 0
        startAlwaysOnVoiceMonitor()
    }

    func stopAndSaveRecording() {
        guard let rec = activeRecorder, let name = activeFileName else { return }
        let finalDuration = max(0.5, rec.currentTime)
        let wasAuto = autoTriggered

        meterTimer?.invalidate()
        meterTimer = nil
        rec.stop()
        activeRecorder = nil
        activeFileName = nil
        isRecording = false
        isPaused = false
        autoTriggered = false
        elapsedSeconds = 0

        let count = recordings.count + 1
        let item = RecordingItem(
            id: UUID(),
            title: (wasAuto ? "Đàm thoại #" : "Bản ghi #") + "\(count)",
            fileName: name,
            createdAt: Date(),
            duration: finalDuration,
            isFavorite: false,
            transcript: "",
            note: ""
        )
        recordings.insert(item, at: 0)
        RecordingStore.save(recordings)
        startAlwaysOnVoiceMonitor()
    }

    // MARK: - Loud Native Speaker Playback

    func togglePlay(_ item: RecordingItem) {
        if playingId == item.id {
            stopPlayback()
            return
        }
        if isRecording { stopAndSaveRecording() }
        stopMonitor()
        stopPlayback(resumeMonitor: false)

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)

            let player = try AVAudioPlayer(contentsOf: item.fileURL)
            player.enableRate = true
            player.rate = playbackRate
            player.volume = 1.0
            player.delegate = self
            player.prepareToPlay()
            player.play()

            audioPlayer = player
            playingId = item.id
            playbackDuration = max(0.5, player.duration)
            playbackTime = 0

            playbackTimer?.invalidate()
            playbackTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, let p = self.audioPlayer else { return }
                    self.playbackTime = p.currentTime
                }
            }
        } catch {
            statusBanner = "Không phát được tệp âm thanh: \(error.localizedDescription)"
            startAlwaysOnVoiceMonitor()
        }
    }

    func seekPlayback(to seconds: TimeInterval) {
        audioPlayer?.currentTime = seconds
        playbackTime = seconds
    }

    func cyclePlaybackRate() {
        let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 2.0]
        let idx = rates.firstIndex(of: playbackRate) ?? 1
        playbackRate = rates[(idx + 1) % rates.count]
        audioPlayer?.rate = playbackRate
    }

    func stopPlayback(resumeMonitor: Bool = true) {
        playbackTimer?.invalidate()
        playbackTimer = nil
        audioPlayer?.stop()
        audioPlayer = nil
        playingId = nil
        playbackTime = 0
        if resumeMonitor && micPermission == .granted {
            startAlwaysOnVoiceMonitor()
        }
    }

    // MARK: - Native Apple Vietnamese Speech-to-Text (Free, No API Key)

    func transcribeRecording(_ item: RecordingItem) {
        AudioPermissionBridge.requestSpeechPermission { [weak self] status in
            Task { @MainActor in
                guard let self else { return }
                guard status == .authorized else {
                    self.statusBanner = "Chưa cấp quyền Nhận diện giọng nói. Đang mở Cài đặt..."
                    self.openAppPermissionSettings()
                    return
                }
                self.runSpeechRecognition(for: item)
            }
        }
    }

    nonisolated private func runSpeechRecognition(for item: RecordingItem) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "vi-VN")),
              recognizer.isAvailable else {
            DispatchQueue.main.async { [weak self] in
                self?.statusBanner = "Nhận diện giọng nói Tiếng Việt hiện chưa sẵn sàng."
            }
            return
        }

        DispatchQueue.main.async { [weak self] in
            self?.transcribingId = item.id
        }

        let request = SFSpeechURLRecognitionRequest(url: item.fileURL)
        request.shouldReportPartialResults = false

        recognizer.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let result, result.isFinal {
                    self.updateTranscript(for: item.id, text: result.bestTranscription.formattedString)
                    self.transcribingId = nil
                } else if let error {
                    self.statusBanner = "Không chuyển được văn bản: \(error.localizedDescription)"
                    self.transcribingId = nil
                }
            }
        }
    }

    // MARK: - Library Mutations

    func toggleFavorite(_ item: RecordingItem) {
        guard let idx = recordings.firstIndex(where: { $0.id == item.id }) else { return }
        recordings[idx].isFavorite.toggle()
        RecordingStore.save(recordings)
    }

    func updateItem(id: UUID, title: String, note: String) {
        guard let idx = recordings.firstIndex(where: { $0.id == id }) else { return }
        recordings[idx].title = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? recordings[idx].title : title
        recordings[idx].note = note
        RecordingStore.save(recordings)
    }

    func updateTranscript(for id: UUID, text: String) {
        guard let idx = recordings.firstIndex(where: { $0.id == id }) else { return }
        recordings[idx].transcript = text
        RecordingStore.save(recordings)
    }

    func deleteItem(_ item: RecordingItem) {
        if playingId == item.id { stopPlayback() }
        try? FileManager.default.removeItem(at: item.fileURL)
        recordings.removeAll { $0.id == item.id }
        RecordingStore.save(recordings)
    }
}

extension AudioRecorderManager: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async {
            self.stopPlayback(resumeMonitor: true)
        }
    }
}
