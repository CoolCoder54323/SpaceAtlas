import AVFAudio
import SwiftUI

/// One serial owner for the audio graph. No decoding or device setup on the UI thread.
actor AtlasAudio {
    private var buffers: [AtlasCue: [AVAudioPCMBuffer]] = [:]
    private lazy var engine = AVAudioEngine()
    private var voices: [AVAudioPlayerNode] = []
    private var ends: [TimeInterval] = []
    private var lastStart: TimeInterval = -.infinity
    private var touch = 0
    private var idle: Task<Void, Never>?

    func preload() async {
        for cue in AtlasCue.allCases {
            prepare(cue)
            await Task.yield()
        }
    }

    private func prepare(_ cue: AtlasCue) {
        guard buffers[cue] == nil else { return }
        buffers[cue] = cue.samples.compactMap(cue.load)
    }

    func play(_ cue: AtlasCue, volume: Float) {
        prepare(cue)
        guard let choices = buffers[cue], !choices.isEmpty else { return }
        if voices.isEmpty {
            // Per-cue gains reserve headroom for four concurrent voices.
            for _ in 0..<4 {
                let voice = AVAudioPlayerNode()
                engine.attach(voice)
                engine.connect(voice, to: engine.mainMixerNode, format: AtlasCue.playbackFormat)
                voices.append(voice)
                ends.append(0)
            }
        }
        if !engine.isRunning {
            guard engine.outputNode.outputFormat(forBus: 0).channelCount > 0 else { return }
            do { try engine.start() } catch { return }
        }
        engine.mainMixerNode.outputVolume = volume
        // Leave ringing notes alone. Cutting an active voice can cause a click.
        let now = CACurrentMediaTime()
        guard let index = ends.indices.min(by: { ends[$0] < ends[$1] }), ends[index] <= now else { return }
        let sound = choices[touch % choices.count]
        if choices.count > 1 { touch = (touch + 1) % choices.count }
        let voice = voices[index]
        ends[index] = now + Double(sound.frameLength) / sound.format.sampleRate
        voice.stop()
        voice.volume = cue.playbackGain(sinceLastSound: now - lastStart)
        lastStart = now
        voice.scheduleBuffer(sound)
        voice.play()
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            await self?.stop()
        }
    }

    func setVolume(_ volume: Float) {
        guard !voices.isEmpty else { return }
        if volume == 0 { stop() } else { engine.mainMixerNode.outputVolume = volume }
    }

    func stop() {
        idle?.cancel()
        lastStart = -.infinity
        guard !voices.isEmpty else { return }
        for i in voices.indices {
            voices[i].stop()
            ends[i] = 0
        }
        engine.stop()
    }
}

extension AtlasCue {
    func haptic(scanElapsed: TimeInterval, sinceClick: TimeInterval) -> NSHapticFeedbackManager.FeedbackPattern? {
        // The click returning from System Settings can be just before the latch releases.
        if self == .unlock { return .generic }
        // Avoid echoing a physical click for other outcomes.
        guard sinceClick >= 0.55 else { return nil }
        switch self {
        case .land: return .alignment
        case .complete, .refresh: return scanElapsed >= 1 ? .alignment : nil
        default: return nil
        }
    }
}

@MainActor
@Observable
final class AtlasFeedback {
    static let shared = AtlasFeedback()
    private let audio = AtlasAudio()
    private let defaults: UserDefaults
    private var lastCue: [AtlasCue: TimeInterval] = [:]
    private var lastPulse = -Double.infinity

    var sounds: Bool {
        didSet {
            defaults.set(sounds, forKey: "atlasSounds")
            updateVolume()
        }
    }
    var haptics: Bool {
        didSet { defaults.set(haptics, forKey: "atlasHaptics") }
    }
    var volume: Double {
        didSet {
            defaults.set(volume, forKey: "atlasEffectsVolume")
            updateVolume()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: ["atlasSounds": true, "atlasHaptics": true, "atlasEffectsVolume": 0.65])
        sounds = defaults.bool(forKey: "atlasSounds")
        haptics = defaults.bool(forKey: "atlasHaptics")
        volume = min(1, max(0, defaults.double(forKey: "atlasEffectsVolume")))
    }

    func preload() {
        if sounds && volume > 0 { Task { await audio.preload() } }
    }

    private func updateVolume() {
        let gain = sounds ? Float(volume) : 0
        Task { await audio.setVolume(gain) }
    }

    func silence() {
        Task { await audio.stop() }
    }

    private var timeSinceClick: TimeInterval {
        let events: [CGEventType] = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]
        return events.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
            .min() ?? .infinity
    }

    func play(_ cue: AtlasCue) {
        guard NSApp?.isActive == true else { return }
        let now = CACurrentMediaTime()
        // Instant scans already have the start sound playing.
        if cue == .complete || cue == .refresh, let started = lastCue[.scan], now - started < 0.4 { return }
        guard now - (lastCue[cue] ?? -.infinity) > 0.085 else { return }
        lastCue[cue] = now
        if haptics, now - lastPulse > 0.55,
           let pattern = cue.haptic(scanElapsed: now - (lastCue[.scan] ?? now), sinceClick: timeSinceClick) {
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
            lastPulse = now
        }
        if sounds && volume > 0 && !cue.samples.isEmpty {
            let gain = Float(volume)
            Task { await audio.play(cue, volume: gain) }
        }
    }
}

struct FeedbackSettings: View {
    @Bindable var feedback: AtlasFeedback
    @State private var testing = false

    var body: some View {
        Form {
            Section("Sound & Haptics") {
                Toggle("Sound effects", isOn: $feedback.sounds)
                HStack {
                    Slider(value: $feedback.volume, in: 0...1, onEditingChanged: { editing in
                        if !editing { feedback.play(.pin) }
                    }) { Text("Effects volume") }
                    Text(feedback.volume, format: .percent.precision(.fractionLength(0)))
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                }
                .disabled(!feedback.sounds)
                Toggle("Trackpad haptics", isOn: $feedback.haptics)
                HStack {
                    Text("Feel a tap when Full Disk Access unlocks, an orb lands or a longer scan finishes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Test Feedback") { testing = true }
                        .disabled(testing || (!feedback.haptics && (!feedback.sounds || feedback.volume == 0)))
                        .task(id: testing) {
                            guard testing else { return }
                            defer { testing = false }
                            do { try await Task.sleep(for: .milliseconds(700)) } catch { return }
                            feedback.play(.land)
                        }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420, height: 240)
        .tint(AtlasColor.gold)
        .preferredColorScheme(.dark)
    }
}
