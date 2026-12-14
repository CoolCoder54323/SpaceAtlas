import AVFAudio
import Foundation

enum AtlasCue: String, CaseIterable, Sendable {
    case opening, liftoff, practice, tourComplete
    case reveal, pin, enter, back, preview, scan, complete, refresh, cancel, caution
    case gather, collect, land, restore, trash, unlock

    static let sampleRate = 44_100.0
    static let playbackFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!

    private struct Effect {
        let files: [String]
        let gain: Float
    }

    private var effect: Effect {
        switch self {
        case .opening: Effect(files: ["distant-star-sparkle"], gain: 0.21)
        case .liftoff: Effect(files: ["airy-sweep"], gain: 0.20)
        case .reveal: Effect(files: ["glassy-shimmer"], gain: 0.23)
        case .practice: Effect(files: ["warm-piano-bell"], gain: 0.16)
        case .tourComplete: Effect(files: ["celebration"], gain: 0.23)
        case .pin: Effect(files: ["tap_01", "tap_02", "tap_03", "tap_04", "tap_05"], gain: 1)
        case .enter: Effect(files: ["transition_up"], gain: 0.22)
        case .back: Effect(files: ["transition_down"], gain: 0.20)
        case .preview: Effect(files: ["swipe_01"], gain: 0.32)
        case .scan: Effect(files: ["button"], gain: 0.15)
        case .complete: Effect(files: ["glockenspiel-success-chime"], gain: 0.24)
        case .refresh: Effect(files: ["two-tone-hint-chime"], gain: 0.10)
        case .cancel: Effect(files: ["disabled"], gain: 0.19)
        case .caution: Effect(files: ["caution"], gain: 0.22)
        case .gather: Effect(files: ["space-swoosh"], gain: 0.16)
        case .collect: Effect(files: ["toggle_on"], gain: 0.23)
        case .land: Effect(files: ["soft-ui-tap"], gain: 0.13)
        case .restore: Effect(files: ["toggle_off"], gain: 0.23)
        case .trash: Effect(files: ["fast-cloth-swish"], gain: 0.16)
        case .unlock: Effect(files: [], gain: 0)
        }
    }

    var samples: [String] { effect.files }

    // Soften closely spaced actions without turning down an already playing sound.
    func playbackGain(sinceLastSound interval: TimeInterval = .infinity) -> Float {
        effect.gain * Float(min(1, max(0.3, interval / 0.25)))
    }

    /// Decode once off the UI thread. The synthesized cues already have their playback envelopes.
    func load(_ name: String) -> AVAudioPCMBuffer? {
        let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module
        guard let url = bundle.url(forResource: name, withExtension: "wav", subdirectory: "Sounds"),
              let file = try? AVAudioFile(forReading: url),
              file.processingFormat.sampleRate == Self.sampleRate,
              (1...2).contains(file.processingFormat.channelCount),
              let frames = AVAudioFrameCount(exactly: file.length), frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
              (try? file.read(into: buffer)) != nil, buffer.frameLength == frames
        else { return nil }

        if buffer.format.channelCount == Self.playbackFormat.channelCount { return buffer }

        guard let stereo = AVAudioPCMBuffer(pcmFormat: Self.playbackFormat, frameCapacity: frames),
              let source = buffer.floatChannelData, let output = stereo.floatChannelData
        else { return nil }
        stereo.frameLength = frames
        for channel in 0..<Int(stereo.format.channelCount) {
            output[channel].update(from: source[0], count: Int(frames))
        }
        return stereo
    }
}
