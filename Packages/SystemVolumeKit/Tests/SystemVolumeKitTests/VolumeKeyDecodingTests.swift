import Testing
@testable import SystemVolumeKit

/// `data1` as macOS builds it: key code in the high 16 bits, key state in bits 8–15, repeat in bit 0.
private func data1(key: Int, state: Int, isRepeat: Bool = false) -> Int {
    (key << 16) | (state << 8) | (isRepeat ? 1 : 0)
}

@Suite("Media key decoding")
struct MediaKeyDecodingTests {
    @Test(arguments: [(0, VolumeKey.up), (1, .down), (7, .mute)])
    func decodesVolumeKeys(keyCode: Int, key: VolumeKey) throws {
        let down = try #require(MediaKeyDecoding.press(subtype: 8, data1: data1(key: keyCode, state: 0x0A)))
        #expect(down == .init(keyCode: keyCode, isDown: true, isRepeat: false))
        #expect(MediaKeyDecoding.volumeKey(forKeyCode: down.keyCode) == key)

        let up = try #require(MediaKeyDecoding.press(subtype: 8, data1: data1(key: keyCode, state: 0x0B)))
        #expect(up == .init(keyCode: keyCode, isDown: false, isRepeat: false))
    }

    @Test func decodesRepeat() {
        #expect(MediaKeyDecoding.press(subtype: 8, data1: data1(key: 0, state: 0x0A, isRepeat: true))?.isRepeat == true)
    }

    @Test func ignoresOtherSubtypes() {
        // Subtype 7 carries other system events (e.g. mouse buttons) with unrelated data1.
        #expect(MediaKeyDecoding.press(subtype: 7, data1: data1(key: 0, state: 0x0A)) == nil)
        #expect(MediaKeyDecoding.press(subtype: 0, data1: data1(key: 0, state: 0x0A)) == nil)
    }

    @Test func ignoresUnknownKeyStates() {
        #expect(MediaKeyDecoding.press(subtype: 8, data1: data1(key: 0, state: 0x00)) == nil)
        #expect(MediaKeyDecoding.press(subtype: 8, data1: data1(key: 0, state: 0x0C)) == nil)
    }

    /// Brightness (2, 3), play (16), next (17), previous (18), keyboard backlight (21, 22) decode
    /// as presses but are not volume keys, so the tap passes them through.
    @Test(arguments: [2, 3, 16, 17, 18, 19, 20, 21, 22, 23])
    func otherMediaKeysAreNotVolumeKeys(keyCode: Int) {
        #expect(MediaKeyDecoding.press(subtype: 8, data1: data1(key: keyCode, state: 0x0A)) != nil)
        #expect(MediaKeyDecoding.volumeKey(forKeyCode: keyCode) == nil)
    }

    @Test func modifiersFromEventFlags() {
        // CGEventFlags: shift 0x20000, control 0x40000, option 0x80000, command 0x100000.
        #expect(VolumeKeyModifiers(eventFlags: 0) == [])
        #expect(VolumeKeyModifiers(eventFlags: 0x80000) == .option)
        #expect(VolumeKeyModifiers(eventFlags: 0xA0000) == [.option, .shift])
        #expect(VolumeKeyModifiers(eventFlags: 0x1C0000) == [.option, .control, .command])
        // Device-dependent low bits and caps lock (0x10000) are ignored.
        #expect(VolumeKeyModifiers(eventFlags: 0x10000 | 0x100 | 0x20) == [])
    }

    @Test func modifierMeaning() {
        #expect(VolumeKeyModifiers.option.isSystemShortcut)
        #expect(!VolumeKeyModifiers([.option, .shift]).isSystemShortcut)
        #expect(VolumeKeyModifiers([.option, .shift]).isFineStep)
        #expect(VolumeKeyModifiers([.option, .shift, .command]).isFineStep)
        #expect(!VolumeKeyModifiers.shift.isFineStep)
        #expect(!VolumeKeyModifiers.option.isFineStep)
    }
}

@Suite("Volume key filter")
struct VolumeKeyFilterTests {
    private let ms: UInt64 = 1_000_000

    private func capturing() -> VolumeKeyFilter {
        var filter = VolumeKeyFilter()
        filter.isCapturing = true
        return filter
    }

    @Test func passesEverythingThroughWhenNotCapturing() {
        var filter = VolumeKeyFilter()
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 0) == .passThrough)
        #expect(filter.decide(key: .up, isDown: false, isRepeat: false, modifiers: [], timestamp: 50 * ms) == .passThrough)
        #expect(!filter.hasPendingKeyUps)
    }

    @Test func swallowsAndReportsAPress() {
        var filter = capturing()
        #expect(filter.decide(key: .down, isDown: true, isRepeat: false, modifiers: [], timestamp: 0)
            == .swallow(VolumeKeyEvent(key: .down)))
        #expect(filter.hasPendingKeyUps)
        #expect(filter.decide(key: .down, isDown: false, isRepeat: false, modifiers: [], timestamp: 80 * ms) == .swallow(nil))
        #expect(!filter.hasPendingKeyUps)
    }

    @Test func keyUpWhoseDownWasNotSwallowedPassesThrough() {
        var filter = VolumeKeyFilter()
        // Down while not capturing (key pressed before start), up after start.
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 0) == .passThrough)
        filter.isCapturing = true
        #expect(filter.decide(key: .up, isDown: true, isRepeat: true, modifiers: [], timestamp: 500 * ms) == .passThrough)
        #expect(filter.decide(key: .up, isDown: false, isRepeat: false, modifiers: [], timestamp: 600 * ms) == .passThrough)
    }

    @Test func optionAlonePassesThroughForSoundSettings() {
        var filter = capturing()
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: .option, timestamp: 0) == .passThrough)
        #expect(filter.decide(key: .up, isDown: false, isRepeat: false, modifiers: .option, timestamp: 90 * ms) == .passThrough)
        #expect(filter.decide(key: .mute, isDown: true, isRepeat: false, modifiers: .option, timestamp: 200 * ms) == .passThrough)
    }

    @Test func optionShiftIsAFineStep() {
        var filter = capturing()
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [.option, .shift], timestamp: 0)
            == .swallow(VolumeKeyEvent(key: .up, isFineStep: true)))
    }

    @Test(arguments: [VolumeKeyModifiers.shift, .command, .control, [.option, .command]])
    func otherModifiersAreCapturedAsNormalSteps(modifiers: VolumeKeyModifiers) {
        var filter = capturing()
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: modifiers, timestamp: 0)
            == .swallow(VolumeKeyEvent(key: .up)))
    }

    @Test func repeatsOfASwallowedPressAreReported() {
        var filter = capturing()
        _ = filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 0)
        #expect(filter.decide(key: .up, isDown: true, isRepeat: true, modifiers: [], timestamp: 500 * ms)
            == .swallow(VolumeKeyEvent(key: .up, isRepeat: true)))
        #expect(filter.decide(key: .up, isDown: true, isRepeat: true, modifiers: [], timestamp: 583 * ms)
            == .swallow(VolumeKeyEvent(key: .up, isRepeat: true)))
        #expect(filter.decide(key: .up, isDown: false, isRepeat: false, modifiers: [], timestamp: 600 * ms) == .swallow(nil))
    }

    @Test func duplicatePressWithinWindowIsSwallowedSilently() {
        var filter = capturing()
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 0)
            == .swallow(VolumeKeyEvent(key: .up)))
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 3 * ms) == .swallow(nil))
        // Both ups are swallowed (down, down, up, up).
        #expect(filter.decide(key: .up, isDown: false, isRepeat: false, modifiers: [], timestamp: 80 * ms) == .swallow(nil))
        #expect(filter.decide(key: .up, isDown: false, isRepeat: false, modifiers: [], timestamp: 82 * ms) == .swallow(nil))
        #expect(!filter.hasPendingKeyUps)
    }

    @Test func duplicateFullPressWithinWindowIsSwallowedSilently() {
        var filter = capturing()
        _ = filter.decide(key: .down, isDown: true, isRepeat: false, modifiers: [], timestamp: 0)
        #expect(filter.decide(key: .down, isDown: false, isRepeat: false, modifiers: [], timestamp: 1 * ms) == .swallow(nil))
        // down, up, down, up within 4 ms.
        #expect(filter.decide(key: .down, isDown: true, isRepeat: false, modifiers: [], timestamp: 3 * ms) == .swallow(nil))
        #expect(filter.decide(key: .down, isDown: false, isRepeat: false, modifiers: [], timestamp: 4 * ms) == .swallow(nil))
        #expect(!filter.hasPendingKeyUps)
    }

    @Test func pressesOutsideTheWindowAreReportedSeparately() {
        var filter = capturing()
        _ = filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 0)
        _ = filter.decide(key: .up, isDown: false, isRepeat: false, modifiers: [], timestamp: 10 * ms)
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 25 * ms)
            == .swallow(VolumeKeyEvent(key: .up)))
    }

    @Test func differentKeysAreNotDuplicates() {
        var filter = capturing()
        _ = filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 0)
        #expect(filter.decide(key: .down, isDown: true, isRepeat: false, modifiers: [], timestamp: 2 * ms)
            == .swallow(VolumeKeyEvent(key: .down)))
    }

    @Test func duplicateOfAPassedThroughPressAlsoPassesThrough() {
        var filter = capturing()
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: .option, timestamp: 0) == .passThrough)
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: .option, timestamp: 2 * ms) == .passThrough)
    }

    @Test func stoppingMidPressCompletesThePressSilently() {
        var filter = capturing()
        _ = filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 0)
        filter.isCapturing = false
        #expect(filter.hasPendingKeyUps)
        #expect(filter.decide(key: .up, isDown: true, isRepeat: true, modifiers: [], timestamp: 500 * ms) == .swallow(nil))
        // A different key pressed meanwhile goes to macOS.
        #expect(filter.decide(key: .down, isDown: true, isRepeat: false, modifiers: [], timestamp: 510 * ms) == .passThrough)
        #expect(filter.decide(key: .up, isDown: false, isRepeat: false, modifiers: [], timestamp: 600 * ms) == .swallow(nil))
        #expect(filter.decide(key: .down, isDown: false, isRepeat: false, modifiers: [], timestamp: 610 * ms) == .passThrough)
        #expect(!filter.hasPendingKeyUps)
    }

    @Test func aFreshPressForgetsALostKeyUp() {
        var filter = capturing()
        _ = filter.decide(key: .mute, isDown: true, isRepeat: false, modifiers: [], timestamp: 0)
        // The up never arrived; the next press starts over and needs exactly one up.
        _ = filter.decide(key: .mute, isDown: true, isRepeat: false, modifiers: [], timestamp: 900 * ms)
        #expect(filter.decide(key: .mute, isDown: false, isRepeat: false, modifiers: [], timestamp: 950 * ms) == .swallow(nil))
        #expect(!filter.hasPendingKeyUps)
        #expect(filter.decide(key: .mute, isDown: false, isRepeat: false, modifiers: [], timestamp: 960 * ms) == .passThrough)
    }

    @Test func resetForgetsEverything() {
        var filter = capturing()
        _ = filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 0)
        filter.reset()
        #expect(!filter.hasPendingKeyUps)
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 1 * ms)
            == .swallow(VolumeKeyEvent(key: .up)))
    }
}

@Suite("Stuck main thread")
struct ReportWatchdogTests {
    private let ms: UInt64 = 1_000_000

    private func responsive(_ watchdog: inout ReportWatchdog, acknowledged: UInt64, now: UInt64) -> Bool {
        watchdog.isAppResponsive(acknowledged: acknowledged, now: now)
    }

    @Test func acknowledgedReportsKeepTheAppResponsive() {
        var watchdog = ReportWatchdog()
        watchdog.didReport(at: 0)
        watchdog.didReport(at: 100 * ms)
        #expect(responsive(&watchdog, acknowledged: 2, now: 5_000 * ms))
        #expect(responsive(&watchdog, acknowledged: 2, now: 9_000 * ms))
    }

    @Test func aReportUnacknowledgedForASecondMeansStuck() {
        var watchdog = ReportWatchdog()
        watchdog.didReport(at: 0)
        #expect(responsive(&watchdog, acknowledged: 0, now: 900 * ms))
        #expect(!responsive(&watchdog, acknowledged: 0, now: 1_100 * ms))
        // Acknowledgements resume: responsive again.
        #expect(responsive(&watchdog, acknowledged: 1, now: 1_200 * ms))
    }

    @Test func onlyTheOldestUnacknowledgedReportCounts() {
        var watchdog = ReportWatchdog()
        watchdog.didReport(at: 0)
        watchdog.didReport(at: 800 * ms)
        // The first was handled; the second has waited 700 ms only.
        #expect(responsive(&watchdog, acknowledged: 1, now: 1_500 * ms))
        #expect(!responsive(&watchdog, acknowledged: 1, now: 1_900 * ms))
    }

    @Test func whileStuckNewPressesPassThroughAndSwallowedOnesStillComplete() {
        var filter = VolumeKeyFilter()
        filter.isCapturing = true
        // Swallowed while responsive: its repeats and up stay swallowed, silently once stuck.
        #expect(filter.decide(key: .up, isDown: true, isRepeat: false, modifiers: [], timestamp: 0)
            == .swallow(VolumeKeyEvent(key: .up)))
        #expect(filter.decide(key: .up, isDown: true, isRepeat: true, modifiers: [], timestamp: 500 * ms, appIsResponsive: false)
            == .swallow(nil))
        #expect(filter.decide(key: .up, isDown: false, isRepeat: false, modifiers: [], timestamp: 600 * ms, appIsResponsive: false)
            == .swallow(nil))
        // A new press while stuck goes to macOS, down and up alike.
        #expect(filter.decide(key: .down, isDown: true, isRepeat: false, modifiers: [], timestamp: 700 * ms, appIsResponsive: false)
            == .passThrough)
        #expect(filter.decide(key: .down, isDown: false, isRepeat: false, modifiers: [], timestamp: 800 * ms) == .passThrough)
        #expect(!filter.hasPendingKeyUps)
    }
}
