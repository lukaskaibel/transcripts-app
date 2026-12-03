import AudioToolbox
import AVFoundation
import Foundation
import os

/// Captures the microphone with AVAudioEngine and hands out 16 kHz mono samples.
public final class MicrophoneCapture: AudioSource, @unchecked Sendable {
    /// Called on an audio thread with 16 kHz mono samples.
    public var onSamples: (([Float]) -> Void)?

    /// The microphone to use, by Core Audio UID; nil follows the system's default input. Mac only: on iPhone and
    /// iPad the system picks the microphone, the built-in one unless a headset is in use.
    public var deviceUID: String?

    private var engine = AVAudioEngine()
    private var resampler: StreamingResampler?
    private var configurationObserver: NSObjectProtocol?
    #if os(iOS)
    private var interruptionObserver: NSObjectProtocol?
    #endif
    private var running = false
    private let lastDelivery = OSAllocatedUnfairLock(initialState: Date.distantPast)
    /// When a sample last wasn't exactly zero.
    private let lastSound = OSAllocatedUnfairLock(initialState: Date.distantPast)
    private var watchdog: Timer?
    private var lastRestart = Date.distantPast
    /// Restarts in a row because only exact zeros came, for waiting longer each time.
    private var silentRestarts = 0

    /// How much louder the built-in microphone's single microphones are made. While another app uses Apple's voice
    /// processing (a call in the browser), macOS hands every other app the built-in microphone's three microphones
    /// as they are, without the processing that usually makes them louder: about 20 dB quieter, measured on a
    /// MacBook Pro with a voice from its speakers.
    static let builtInArrayGain: Float = 10

    public init() {}

    public static var permission: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    @discardableResult
    public static func requestPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func start() throws {
        switch Self.permission {
        case .denied, .restricted: throw AudioError.permissionDenied(String(localized: "Kein Zugriff auf das Mikrofon. Erlaube ihn in den Systemeinstellungen unter Datenschutz & Sicherheit."))
        default: break
        }
        #if os(iOS)
        try Self.activateSession()
        observeInterruptions()
        #endif
        try configureAndStart()
        running = true
        observeConfigurationChanges()
        // An engine can stop delivering without a word (a reconfiguration that didn't finish, a device that
        // went away), or deliver nothing but exact zeros, which no microphone in a room hears: start it again rather
        // than record nothing.
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.checkDelivery()
        }
    }

    private func checkDelivery() {
        guard running else { return }
        let now = Date()
        let sinceRestart = now.timeIntervalSince(lastRestart)
        let quietFor = now.timeIntervalSince(lastDelivery.withLock { $0 })
        let silentFor = now.timeIntervalSince(lastSound.withLock { $0 })
        if silentFor < 1 { silentRestarts = 0 }
        if quietFor > 2, sinceRestart > 3 {
            Log.audio.error("The microphone delivered nothing for \(quietFor, format: .fixed(precision: 1)) s; restarting it")
            restart()
        } else if silentFor > Self.silentRestartDelay(after: silentRestarts), sinceRestart > 3 {
            silentRestarts += 1
            Log.audio.error("The microphone delivered only zeros for \(silentFor, format: .fixed(precision: 1)) s; restarting it (\(self.silentRestarts))")
            restart()
        }
    }

    /// How long only zeros may come before starting the microphone again: 3 s, then longer each time, at most a
    /// minute, for a microphone that is really muted.
    static func silentRestartDelay(after restarts: Int) -> TimeInterval {
        min(60, 3 * pow(2, Double(min(restarts, 5))))
    }

    /// Makes samples louder, bending what would go past full scale smoothly under it instead of clipping it.
    static func amplify(_ samples: inout [Float], by gain: Float) {
        let knee: Float = 0.7
        for index in samples.indices {
            let value = samples[index] * gain
            let magnitude = abs(value)
            guard magnitude > knee else {
                samples[index] = value
                continue
            }
            let bent = knee + (1 - knee) * tanh((magnitude - knee) / (1 - knee))
            samples[index] = value < 0 ? -bent : bent
        }
    }

    public func stop() {
        running = false
        watchdog?.invalidate()
        watchdog = nil
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        #if os(iOS)
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    #if os(iOS)
    /// Recording and playback in one session, so the app keeps recording with the screen locked (the audio
    /// background mode) and can still play a meeting back. The default mode, not voice chat: like on the Mac, no
    /// voice processing, which would treat the voices across the table as noise. Without Bluetooth input, so the
    /// phone on the table keeps using its own microphones even while AirPods are connected.
    static func activateSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try session.setActive(true)
    }

    /// A phone call or an alarm takes the microphone away; when it gives it back, carry on recording.
    private func observeInterruptions() {
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] notification in
            guard let self, self.running,
                  let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
            Log.audio.info("The audio session interruption ended; starting the microphone again")
            try? Self.activateSession()
            self.restart()
        }
    }
    #endif

    private func observeConfigurationChanges() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            self?.restart()
        }
    }

    private func configureAndStart() throws {
        let input = engine.inputNode
        #if os(macOS)
        if let deviceUID, let device = CoreAudioHelpers.device(withUID: deviceUID), let unit = input.audioUnit {
            var id = device
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        #endif
        // No voice processing (Apple's echo cancellation): it ducks the call, adds an echo reference stream to the
        // speakers that the system audio tap then picks up, and with only the input in use it records silence.
        // Echoes of the call in the microphone are dropped from the transcript instead.
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AudioError.noInputDevice }
        let resampler = try StreamingResampler(from: format)
        self.resampler = resampler
        #if os(macOS)
        // The built-in microphone has one channel, unless macOS hands out its single microphones (see above).
        let device = deviceUID.flatMap(CoreAudioHelpers.device(withUID:)) ?? CoreAudioHelpers.defaultInputDevice
        let gain: Float = format.channelCount > 1 && CoreAudioHelpers.isBuiltIn(device) ? Self.builtInArrayGain : 1
        #else
        let gain: Float = 1
        #endif
        Log.audio.info("Microphone: \(format.channelCount) channels at \(format.sampleRate, format: .fixed(precision: 0)) Hz, gain \(gain, format: .fixed(precision: 0))")
        lastDelivery.withLock { $0 = Date() }
        lastSound.withLock { $0 = Date() }
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            guard let self else { return }
            let now = Date()
            self.lastDelivery.withLock { $0 = now }
            var samples = resampler.convert(buffer)
            if gain != 1 { Self.amplify(&samples, by: gain) }
            if samples.contains(where: { $0 != 0 }) { self.lastSound.withLock { $0 = now } }
            if !samples.isEmpty { self.onSamples?(samples) }
        }
        engine.prepare()
        try engine.start()
    }

    /// The input device or its format changed (a headset was plugged in), or the engine went quiet: start over.
    private func restart() {
        guard running else { return }
        lastRestart = Date()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine = AVAudioEngine()
        do {
            try configureAndStart()
            observeConfigurationChanges()
        } catch {
            Log.audio.error("Restarting the microphone failed: \(error.localizedDescription)")
        }
    }
}
