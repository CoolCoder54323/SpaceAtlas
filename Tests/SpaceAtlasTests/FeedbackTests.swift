import AppKit
import AVFAudio
import Testing
@testable import SpaceAtlas

@Test(arguments: AtlasCue.allCases.filter { $0 != .unlock })
func synthesizedEffectsFitPlayerBusAndLeaveFourVoiceHeadroom(cue: AtlasCue) throws {
    try #require(!cue.samples.isEmpty)
    for name in cue.samples {
        let buffer = try #require(cue.load(name))
        try #require(buffer.format.channelCount == 2 && buffer.format.sampleRate == AtlasCue.sampleRate)
        let channels = try #require(buffer.floatChannelData)
        for channel in 0..<2 {
            let samples = UnsafeBufferPointer(start: channels[channel], count: Int(buffer.frameLength))
            #expect(samples.allSatisfy { $0.isFinite })
            let gain = cue.playbackGain()
            let peak = samples.reduce(Float(0)) { max($0, abs($1)) } * gain
            #expect(peak > 0.05 && peak * 4 < 1)
            let attack = samples.prefix(Int(0.005 * AtlasCue.sampleRate))
            #expect(attack.allSatisfy { abs($0) * gain < peak * 0.55 })
            #expect(abs(samples[0]) * gain < 0.002)
            #expect(abs(samples[samples.count - 1]) * gain < 0.002)
        }
    }
}

@Test func scanAndLandingPlayInALowerRegister() throws {
    // Both cues have a steady tone here. Count cycles in the actual player buffer.
    for (cue, range) in [(AtlasCue.scan, 650...750), (.land, 230...270)] {
        let name = try #require(cue.samples.first)
        let buffer = try #require(cue.load(name))
        let channel = try #require(buffer.floatChannelData?[0])
        let start = Int(0.08 * buffer.format.sampleRate)
        let length = Int(0.1 * buffer.format.sampleRate)
        try #require(start + length < buffer.frameLength)
        let cycles = (start..<(start + length)).count { channel[$0] <= 0 && channel[$0 + 1] > 0 }
        #expect(range.contains(cycles * 10))
    }
}

@Test func rapidActionsStayAudibleAtReducedGain() {
    let cue = AtlasCue.enter
    let nearby = cue.playbackGain(sinceLastSound: 0.1)
    #expect(nearby > 0 && nearby < cue.playbackGain() / 2)
    #expect(cue.playbackGain(sinceLastSound: 0.3) == cue.playbackGain())
}

@MainActor
@Test func launchEffectsFollowCaptionAndRocketMotion() throws {
    for (cue, start, accent) in [(AtlasCue.opening, LaunchSequence.openingTime, 0.54...0.86),
                                 (.liftoff, LaunchSequence.liftoffTime, 4.24...4.69)] {
        let name = try #require(cue.samples.first)
        let buffer = try #require(cue.load(name))
        let frames = try #require(buffer.floatChannelData)
        let count = Int(buffer.frameLength)
        let rate = buffer.format.sampleRate
        for channel in 0..<2 {
            let samples = UnsafeBufferPointer(start: frames[channel], count: count)
            let peak = try #require(samples.indices.max { abs(samples[$0]) < abs(samples[$1]) })
            #expect(accent.contains(start + Double(peak) / rate))
            let end = Int((LaunchSequence.duration - start) * rate)
            #expect(samples.dropFirst(end).allSatisfy { abs($0) < 0.001 })
        }
    }
}

@MainActor
@Test func soundAndHapticPreferencesPersistIndependently() throws {
    let suite = UUID().uuidString
    let store = try #require(UserDefaults(suiteName: suite))
    defer { store.removePersistentDomain(forName: suite) }
    let settings = AtlasFeedback(defaults: store)
    #expect(settings.sounds && settings.haptics)
    settings.volume = 0.23
    settings.sounds = false
    let restored = AtlasFeedback(defaults: store)
    #expect(!restored.sounds && restored.haptics && restored.volume == 0.23)
    restored.sounds = true
    restored.haptics = false
    let final = AtlasFeedback(defaults: store)
    #expect(final.sounds && !final.haptics && final.volume == 0.23)
}

@Test func unlockHasOneSilentHapticEvenWhenClickingBackFromSettings() {
    #expect(AtlasCue.unlock.samples.isEmpty)
    #expect(AtlasCue.unlock.haptic(scanElapsed: 0, sinceClick: 0.13) == .generic)
}

@Test func scanAndCollectionHapticsOnlyMarkDelayedOutcomesAwayFromClicks() {
    for cue in AtlasCue.allCases where cue != .unlock {
        #expect(cue.haptic(scanElapsed: 5, sinceClick: 0.2) == nil)
        let delayed = cue.haptic(scanElapsed: 5, sinceClick: 2)
        #expect((delayed != nil) == [.land, .complete, .refresh].contains(cue))
    }
    #expect(AtlasCue.complete.haptic(scanElapsed: 0.8, sinceClick: 2) == nil)
    #expect(AtlasCue.refresh.haptic(scanElapsed: 0.1, sinceClick: 2) == nil)
}

@MainActor
@Test func feedbackFollowsCommittedNavigationAndCollection() async throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let folder = root.appending(path: "Folder", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1]).write(to: folder.appending(path: "sample"))
    let model = AtlasModel()
    var cues: [AtlasCue] = []
    model.feedback = { cues.append($0) }
    model.scan(url: root)
    try await waitUntil { !model.scanning && model.lastScannedAt != nil }
    let index = try #require(model.orderedItems.first)
    model.select(index)
    model.select(index)
    model.open(index)
    try await waitUntil { model.presentedURL == folder }
    model.goUp()
    try await waitUntil { model.presentedURL == root }
    model.goUp()
    model.stage(index)
    model.stage(index)
    #expect(cues == [.scan, .complete, .enter, .back, .collect])
    model.fullRescan()
    try await waitUntil { !model.scanning }
    #expect(cues.suffix(2) == [.scan, .refresh])
    model.rescan()
    model.cancel()
    #expect(cues.suffix(2) == [.scan, .cancel])
}
