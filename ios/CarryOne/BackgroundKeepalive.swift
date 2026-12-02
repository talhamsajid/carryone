import AVFoundation
import Combine
import Foundation
import os

@MainActor
final class BackgroundKeepalive: ObservableObject {
    private static let enabledKey = "background_keepalive_enabled"
    private static let logger = Logger(subsystem: "app.carryone", category: "Keepalive")

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled {
                start()
            } else {
                stop()
            }
        }
    }

    @Published private(set) var isActive: Bool = false
    @Published private(set) var lastError: String = ""

    var shouldAutoResume: (() -> Bool)?

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var interruptionObserver: NSObjectProtocol?

    init() {
        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
            self.isEnabled = true
        } else {
            self.isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        setupObservers()
    }

    deinit {
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func applyCurrentSetting() {
        if isEnabled {
            start()
        } else {
            stop()
        }
    }

    func start() {
        guard isEnabled else {
            stop()
            return
        }
        if isActive, engine?.isRunning == true {
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)

            let sampleRate: Double = 8000
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleRate)) else {
                lastError = "Unable to allocate silent audio buffer"
                isActive = false
                return
            }
            buffer.frameLength = AVAudioFrameCount(sampleRate)
            if let ch = buffer.floatChannelData?[0] {
                ch.initialize(repeating: 0, count: Int(buffer.frameLength))
            }

            let newEngine = AVAudioEngine()
            let newPlayer = AVAudioPlayerNode()
            newEngine.attach(newPlayer)
            newEngine.connect(newPlayer, to: newEngine.mainMixerNode, format: format)
            newEngine.mainMixerNode.outputVolume = 0.0
            try newEngine.start()

            newPlayer.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            newPlayer.play()

            self.engine = newEngine
            self.player = newPlayer
            self.isActive = true
            self.lastError = ""
        } catch {
            Self.logger.warning("Keepalive start failed: \(error.localizedDescription, privacy: .public)")
            self.lastError = error.localizedDescription
            self.isActive = false
        }
    }

    func stop() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        isActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func pauseForCallKit() {
        player?.stop()
        engine?.stop()
        player = nil
        engine = nil
        isActive = false
    }

    func resumeAfterCallKit() {
        guard isEnabled, (shouldAutoResume?() ?? true) else { return }
        start()
    }

    private func setupObservers() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let info = note.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else {
                return
            }
            Task { @MainActor in
                if type == .ended && self.isEnabled && (self.shouldAutoResume?() ?? true) {
                    self.start()
                }
            }
        }
    }
}
