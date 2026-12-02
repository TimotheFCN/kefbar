import KEFKit
import Synchronization
import Testing

@testable import KEFbarCore

/// Scheduler whose time only moves when a test fires an action.
@MainActor
final class FakeScheduler: OneShotScheduling {
    final class Entry: ScheduledAction {
        let delay: Duration
        let tolerance: Duration
        let action: @MainActor () -> Void
        var isCancelled = false
        var hasFired = false
        init(delay: Duration, tolerance: Duration, action: @escaping @MainActor () -> Void) {
            self.delay = delay
            self.tolerance = tolerance
            self.action = action
        }
        func cancel() { isCancelled = true }
        var isPending: Bool { !isCancelled && !hasFired }
    }

    private(set) var entries: [Entry] = []

    func schedule(after delay: Duration, tolerance: Duration, _ action: @escaping @MainActor () -> Void) -> any ScheduledAction {
        let entry = Entry(delay: delay, tolerance: tolerance, action: action)
        entries.append(entry)
        return entry
    }

    var pending: [Entry] { entries.filter(\.isPending) }
    func pending(after delay: Duration) -> [Entry] { pending.filter { $0.delay == delay } }

    /// Fires the pending actions scheduled with `delay`.
    func fire(_ delay: Duration) {
        for entry in pending(after: delay) {
            entry.hasFired = true
            entry.action()
        }
    }
}

/// Answers checks from a table; can hold them until released.
@MainActor
final class FakeReachability {
    var answers: [String: Bool] = [:]
    var live: [String: MenuBarIconVisibility.LinkInfo] = [:]
    private(set) var checks: [String] = []
    var holdsChecks = false
    private(set) var running = 0
    private(set) var maxRunning = 0
    private var held: [CheckedContinuation<Void, Never>] = []

    func check(_ id: String) async -> Bool {
        checks.append(id)
        running += 1
        maxRunning = max(maxRunning, running)
        defer { running -= 1 }
        if holdsChecks { await withCheckedContinuation { held.append($0) } }
        return answers[id] ?? false
    }

    func release() {
        holdsChecks = false
        let waiting = held
        held = []
        for continuation in waiting { continuation.resume() }
    }
}

/// A Bonjour browse the test drives.
final class FakeBrowser: SpeakerFinding {
    private let state = Mutex<(continuations: [Int: AsyncStream<[DiscoveredSpeaker]>.Continuation], next: Int)>(([:], 0))

    var activeBrowses: Int { state.withLock { $0.continuations.count } }

    func speakers() -> AsyncStream<[DiscoveredSpeaker]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [DiscoveredSpeaker].self)
        let id = state.withLock { value in
            value.next += 1
            value.continuations[value.next] = continuation
            return value.next
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.continuations.removeValue(forKey: id) }
        }
        return stream
    }

    func found(_ speakers: [DiscoveredSpeaker]) {
        for continuation in state.withLock({ Array($0.continuations.values) }) { continuation.yield(speakers) }
    }

    func probe(host: String) async throws -> DiscoveredSpeaker { throw KEFError.notFound }
}

@MainActor
final class IconHarness {
    let scheduler = FakeScheduler()
    let reachability = FakeReachability()
    let browser = FakeBrowser()
    let timing = MenuBarIconVisibility.Timing()
    let icon: MenuBarIconVisibility
    static let id = Fixtures.identity.id
    static let id2 = Fixtures.identity2.id

    init() {
        var timing = MenuBarIconVisibility.Timing()
        timing.checkTimeout = .milliseconds(200)
        let reachability = reachability
        icon = MenuBarIconVisibility(
            timing: timing, scheduler: scheduler, browser: browser,
            check: { await reachability.check($0) },
            linkInfo: { reachability.live[$0] ?? .notLive })
    }

    var periodic: Duration { timing.periodicInterval }
    var confirmation: Duration { timing.confirmationDelay }
    var settleDelay: Duration { timing.networkSettleDelay }

    func launch(enabled: Bool = true, speakers: [String] = [IconHarness.id], device: Bool = false, reachable: Bool) async {
        for id in speakers { reachability.answers[id] = reachable }
        icon.launched(enabled: enabled, speakerIDs: speakers, isAudioDeviceConnected: device)
        await settle()
    }

    func setReachable(_ reachable: Bool, _ id: String = IconHarness.id) {
        reachability.answers[id] = reachable
    }

    /// Nothing running and nothing scheduled.
    var isQuiet: Bool { scheduler.pending.isEmpty && browser.activeBrowses == 0 && !icon.isBrowsing }
}

@Suite @MainActor struct MenuBarIconTests {
    // MARK: Off, nothing paired

    @Test func optionOffKeepsTheIconAndDoesNothing() async {
        let h = IconHarness()
        await h.launch(enabled: false, reachable: false)
        #expect(h.icon.isIconVisible)
        #expect(h.isQuiet)
        #expect(h.reachability.checks.isEmpty)
        h.icon.networkPathChanged(isSatisfied: true)
        h.icon.didWake()
        await settle()
        #expect(h.isQuiet)
        #expect(h.reachability.checks.isEmpty)
    }

    @Test func withNoSpeakerTheIconIsNeverHidden() async {
        let h = IconHarness()
        await h.launch(speakers: [], reachable: false)
        #expect(h.icon.isIconVisible)
        #expect(h.isQuiet)
    }

    @Test func turningTheOptionOffShowsTheIconAndStopsEverything() async {
        let h = IconHarness()
        await h.launch(reachable: false)
        #expect(!h.icon.isIconVisible)
        #expect(h.icon.isBrowsing)
        h.icon.setEnabled(false)
        await settle()
        #expect(h.icon.isIconVisible)
        #expect(h.isQuiet)
    }

    // MARK: Launch

    @Test func startsHiddenAndShowsOnceASpeakerAnswers() async {
        let h = IconHarness()
        h.reachability.holdsChecks = true
        h.reachability.answers[IconHarness.id] = true
        h.icon.launched(enabled: true, speakerIDs: [IconHarness.id], isAudioDeviceConnected: false)
        await settle()
        #expect(!h.icon.isIconVisible)  // no flash while the first check runs
        h.reachability.release()
        await settle()
        #expect(h.icon.isIconVisible)
        #expect(!h.icon.isBrowsing)
        #expect(h.scheduler.pending.map(\.delay) == [h.periodic])
    }

    @Test func awayFromHomeItStaysHiddenAndBrowses() async {
        let h = IconHarness()
        await h.launch(reachable: false)
        #expect(!h.icon.isIconVisible)
        #expect(h.icon.isBrowsing)
        #expect(h.browser.activeBrowses == 1)
        #expect(h.reachability.checks == [IconHarness.id])
        let periodic = h.scheduler.pending(after: h.periodic)
        #expect(periodic.count == 1)
        #expect(periodic.first?.tolerance == h.timing.periodicTolerance)
    }

    @Test func aStandbySpeakerOrAnyOfSeveralIsEnough() async {
        let h = IconHarness()
        h.setReachable(false, IconHarness.id)
        h.setReachable(true, IconHarness.id2)
        h.icon.launched(enabled: true, speakerIDs: [IconHarness.id, IconHarness.id2], isAudioDeviceConnected: false)
        await settle()
        #expect(h.icon.isIconVisible)
    }

    // MARK: Coming home

    @Test func aPairedSpeakerAppearingInTheBrowseShowsTheIcon() async {
        let h = IconHarness()
        await h.launch(reachable: false)
        h.browser.found([DiscoveredSpeaker(identity: Fixtures.identity2, host: "10.0.0.5")])  // not ours
        await settle()
        #expect(h.reachability.checks.count == 1)
        h.setReachable(true)
        h.browser.found([DiscoveredSpeaker(identity: Fixtures.identity, host: "10.0.0.2")])
        await settle()
        #expect(h.reachability.checks.count == 2)
        #expect(h.icon.isIconVisible)
        #expect(!h.icon.isBrowsing)
        #expect(h.browser.activeBrowses == 0)  // visible and idle: no browse
    }

    @Test func aSettledNetworkChangeChecksOnceAndMayHideAtOnce() async {
        let h = IconHarness()
        await h.launch(reachable: true)
        #expect(h.icon.isIconVisible)
        h.setReachable(false)
        // Wi‑Fi re-association: a burst of path changes.
        for satisfied in [false, true, false, true] { h.icon.networkPathChanged(isSatisfied: satisfied) }
        await settle()
        #expect(h.reachability.checks.count == 1)  // only the launch check so far
        #expect(h.scheduler.pending(after: h.settleDelay).count == 1)
        h.scheduler.fire(h.settleDelay)
        await settle()
        #expect(h.reachability.checks.count == 2)
        #expect(!h.icon.isIconVisible)  // left the network: no confirmation needed
    }

    @Test func noNetworkAtAllHidesWithoutARequest() async {
        let h = IconHarness()
        await h.launch(reachable: true)
        h.icon.networkPathChanged(isSatisfied: false)
        h.scheduler.fire(h.settleDelay)
        await settle()
        #expect(h.reachability.checks.count == 1)
        #expect(!h.icon.isIconVisible)
    }

    // MARK: Periodic check

    @Test func oneFailedPeriodicCheckNeedsConfirmation() async {
        let h = IconHarness()
        await h.launch(reachable: true)
        h.setReachable(false)
        h.scheduler.fire(h.periodic)
        await settle()
        #expect(h.icon.isIconVisible)
        #expect(h.scheduler.pending(after: h.confirmation).count == 1)
        h.scheduler.fire(h.confirmation)
        await settle()
        #expect(!h.icon.isIconVisible)
        #expect(h.icon.isBrowsing)
        #expect(h.reachability.checks.count == 3)
    }

    @Test func aSuccessfulConfirmationKeepsTheIcon() async {
        let h = IconHarness()
        await h.launch(reachable: true)
        h.setReachable(false)
        h.scheduler.fire(h.periodic)
        await settle()
        h.setReachable(true)
        h.scheduler.fire(h.confirmation)
        await settle()
        #expect(h.icon.isIconVisible)
        #expect(h.scheduler.pending.map(\.delay) == [h.periodic])
    }

    @Test func theNextPeriodicCheckIsScheduledFromTheLastEvaluation() async {
        let h = IconHarness()
        await h.launch(reachable: true)
        let first = h.scheduler.pending(after: h.periodic)
        h.icon.networkPathChanged(isSatisfied: true)
        h.scheduler.fire(h.settleDelay)
        await settle()
        // The event-driven check replaced the periodic one: no check right after it.
        #expect(first.allSatisfy { $0.isCancelled })
        #expect(h.scheduler.pending(after: h.periodic).count == 1)
    }

    @Test func aLiveClientSkipsThePeriodicCheck() async {
        let h = IconHarness()
        await h.launch(reachable: true)
        h.reachability.live[IconHarness.id] = .live(reachable: true)
        h.scheduler.fire(h.periodic)
        await settle()
        #expect(h.reachability.checks.count == 1)
        #expect(h.scheduler.pending(after: h.periodic).count == 1)
    }

    @Test func sleepCancelsEverythingAndWakeChecksOnceWithoutABurst() async {
        let h = IconHarness()
        await h.launch(reachable: false)
        h.icon.willSleep()
        await settle()
        #expect(h.isQuiet)
        h.icon.didWake()
        h.icon.networkPathChanged(isSatisfied: true)  // Wi‑Fi back
        await settle()
        #expect(h.reachability.checks.count == 1)
        #expect(h.scheduler.pending.map(\.delay) == [h.settleDelay])
        h.setReachable(true)
        h.scheduler.fire(h.settleDelay)
        await settle()
        #expect(h.reachability.checks.count == 2)
        #expect(h.icon.isIconVisible)
    }

    @Test func aFailureRightAfterWakeIsConfirmedFirst() async {
        let h = IconHarness()
        await h.launch(reachable: true)
        h.icon.willSleep()
        h.setReachable(false)
        h.icon.didWake()
        h.scheduler.fire(h.settleDelay)
        await settle()
        #expect(h.icon.isIconVisible)  // the Wi‑Fi may not be back yet
        h.scheduler.fire(h.confirmation)
        await settle()
        #expect(!h.icon.isIconVisible)
    }

    // MARK: Live clients and open UI

    @Test func aLiveLinkShowsTheIconAtOnce() async {
        let h = IconHarness()
        await h.launch(reachable: false)
        h.reachability.live[IconHarness.id] = .live(reachable: true)
        h.icon.linkStatusChanged(IconHarness.id)
        await settle()
        #expect(h.icon.isIconVisible)
        #expect(h.reachability.checks.count == 1)
    }

    @Test func neverHidesWhileThePanelOrSettingsIsOpen() async {
        let h = IconHarness()
        await h.launch(reachable: true)
        h.icon.setUIOpen(true)
        h.reachability.live[IconHarness.id] = .live(reachable: false)
        h.icon.linkStatusChanged(IconHarness.id)
        await settle()
        h.scheduler.fire(h.confirmation)
        await settle()
        #expect(h.icon.isIconVisible)
        h.icon.setUIOpen(false)
        #expect(!h.icon.isIconVisible)  // the pending decision applies on close
    }

    // MARK: Bounds

    @Test func atMostOneEvaluationRunsAndOneWaits() async {
        let h = IconHarness()
        await h.launch(reachable: true)
        h.reachability.holdsChecks = true
        h.icon.networkPathChanged(isSatisfied: true)
        h.scheduler.fire(h.settleDelay)
        await settle()
        for _ in 0..<5 {
            h.icon.networkPathChanged(isSatisfied: true)
            h.scheduler.fire(h.settleDelay)
            h.scheduler.fire(h.periodic)
        }
        await settle()
        #expect(h.reachability.running == 1)
        h.reachability.release()
        await settle()
        h.reachability.release()
        await settle()
        #expect(h.reachability.checks.count == 3)  // launch, the running one, one pending
        #expect(h.reachability.maxRunning == 1)
    }

    @Test func aCheckThatNeverAnswersEndsAtTheTimeout() async throws {
        let h = IconHarness()
        h.reachability.holdsChecks = true
        h.icon.launched(enabled: true, speakerIDs: [IconHarness.id], isAudioDeviceConnected: false)
        try await Task.sleep(for: .milliseconds(400))
        #expect(!h.icon.isIconVisible)
        #expect(h.scheduler.pending(after: h.periodic).count == 1)  // the evaluation finished
        h.reachability.release()
    }

    // MARK: The speaker's Mac output device

    @Test func theConnectedDeviceKeepsTheIconWhateverTheSpeaker() async {
        let h = IconHarness()
        await h.launch(device: true, reachable: false)
        #expect(h.icon.isIconVisible)
        #expect(h.isQuiet)
        #expect(h.reachability.checks.isEmpty)
    }

    @Test func theDeviceAppearingShowsTheIconAndStopsEverything() async {
        let h = IconHarness()
        await h.launch(reachable: false)
        #expect(!h.icon.isIconVisible)
        h.icon.setAudioDeviceConnected(true)
        await settle()
        #expect(h.icon.isIconVisible)
        #expect(h.isQuiet)
    }

    @Test func theDeviceRemovedWhileUnreachableIsCheckedThenHides() async {
        let h = IconHarness()
        await h.launch(device: true, reachable: false)
        h.icon.setAudioDeviceConnected(false)
        await settle()
        #expect(h.reachability.checks == [IconHarness.id])
        #expect(!h.icon.isIconVisible)  // a clear user action: no confirmation
        #expect(h.icon.isBrowsing)
    }

    @Test func theDeviceRemovedWhileReachableKeepsTheIcon() async {
        let h = IconHarness()
        await h.launch(device: true, reachable: true)
        h.icon.setAudioDeviceConnected(false)
        await settle()
        #expect(h.reachability.checks == [IconHarness.id])
        #expect(h.icon.isIconVisible)
        #expect(h.scheduler.pending.map(\.delay) == [h.periodic])
        #expect(h.browser.activeBrowses == 0)
    }
}

@Suite @MainActor struct AppModelMenuBarIconTests {
    @Test func theOptionIsSavedAndDrivesTheIcon() async {
        let h = Harness(speakers: [SpeakerSettings(identity: Fixtures.identity)])
        h.client().failCommands.store(true, ordering: .relaxed)
        #expect(h.model.menuBarIcon.isIconVisible)
        h.model.setHidesMenuBarIconWhenUnreachable(true)
        #expect(h.store.settings.hidesMenuBarIconWhenUnreachable)
        await h.settle()
        #expect(h.client().calls.contains(.checkReachable))
        #expect(!h.model.menuBarIcon.isIconVisible)
        h.model.setHidesMenuBarIconWhenUnreachable(false)
        #expect(h.model.menuBarIcon.isIconVisible)
        h.model.shutDown()
    }

    @Test func theSpeakersAdapterBeingConnectedKeepsTheIcon() async {
        let h = Harness(speakers: [AppModelLiveTests.mapped])  // the adapter is in the device list
        h.client().failCommands.store(true, ordering: .relaxed)
        h.model.setHidesMenuBarIconWhenUnreachable(true)
        await h.settle()
        #expect(h.model.menuBarIcon.isIconVisible)
        #expect(!h.client().calls.contains(.checkReachable))
        h.outputs.devices = [Fixtures.builtIn]  // unplugged
        h.model.outputsDidChange()
        await h.settle()
        #expect(h.client().calls.contains(.checkReachable))
        #expect(!h.model.menuBarIcon.isIconVisible)
        h.model.shutDown()
    }

    @Test func aSavedOptionStartsHidden() async {
        let store = InMemorySettingsStore(AppSettings(
            speakers: [SpeakerSettings(identity: Fixtures.identity)], hidesMenuBarIconWhenUnreachable: true))
        let outputs = FakeOutputs(devices: [Fixtures.builtIn], defaultOutput: Fixtures.builtIn)
        let model = AppModel(
            store: store, outputs: outputs, keySource: FakeKeySource(), indicator: nil,
            makeClient: { FakeSpeaker(identity: $0.identity, state: Fixtures.state()) })
        model.start()
        #expect(!model.menuBarIcon.isIconVisible)
        await settle(model.speakers)
        #expect(model.menuBarIcon.isIconVisible)  // the fake answers
        model.shutDown()
    }
}
