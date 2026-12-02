import KEFKit
import Observation

/// "Hide menu bar icon when no speaker is reachable" (opt-in): decides whether the status item
/// is shown, and when to find out whether a paired speaker answers.
///
/// Rules, in order:
/// 1. Option off, or no speaker paired: always visible, and nothing runs (no timer, no browse).
/// 2. A paired speaker's chosen Mac output device (its USB adapter) is connected: always visible,
///    and nothing runs. When it disappears, one evaluation runs at once and may hide.
/// 3. Otherwise visible while at least one paired speaker answers. A speaker in standby answers.
///
/// Reachability is learnt from a live client's link status when there is one, and otherwise
/// from one bounded check per speaker (``SpeakerControlling/checkReachable()``), run on events:
/// launch, wake, a settled network change, the speaker's link status while live, the device
/// above disappearing, and, only while hidden, a paired speaker appearing in a Bonjour browse.
/// A periodic check (about every 5 minutes, only while the option is on and nothing fresher is
/// known) catches a speaker unplugged with no event. At most one evaluation runs, and at most
/// one waits.
///
/// Never hides while the panel or Settings is open; a pending hide applies when they close.
/// A failed check that may be transient (periodic, after wake, a live link that dropped) hides
/// only if a confirmation shortly after fails too; one success shows the icon at once.
@MainActor
@Observable
public final class MenuBarIconVisibility {
    /// What started an evaluation.
    public enum Trigger: Sendable, Equatable {
        case launch, enabled, speakersChanged, deviceRemoved, networkChange, wake, linkStatus, browse
        case periodic, confirmation

        /// Whether a failure may be transient and must be confirmed before hiding.
        var failureNeedsConfirmation: Bool {
            switch self {
            case .periodic, .wake, .linkStatus: true
            default: false
            }
        }

        /// Merges two triggers waiting for the same evaluation: the one that may hide at once wins.
        func merged(with other: Trigger) -> Trigger {
            failureNeedsConfirmation ? other : self
        }
    }

    /// What a speaker's client already knows.
    public enum LinkInfo: Sendable, Equatable {
        /// Not live: only a check can tell.
        case notLive
        /// Live: `true` connected, `false` unreachable, `nil` still connecting.
        case live(reachable: Bool?)
    }

    public struct Timing: Sendable {
        /// The periodic check: 5 minutes, with 25 % tolerance so macOS can coalesce the wakeup.
        public var periodicInterval: Duration = .seconds(300)
        public var periodicTolerance: Duration = .seconds(75)
        /// Second check after a failure that may be transient.
        public var confirmationDelay: Duration = .seconds(20)
        public var confirmationTolerance: Duration = .seconds(5)
        /// Network changes come in bursts (Wi‑Fi re-association, DHCP): one check once settled.
        public var networkSettleDelay: Duration = .seconds(3)
        /// Upper bound of one speaker's check, whatever the client does.
        public var checkTimeout: Duration = .seconds(10)

        public init() {}
    }

    /// Whether the status item should be shown.
    public private(set) var isIconVisible = true
    /// Whether the Bonjour browse runs (only while hidden).
    public private(set) var isBrowsing = false

    @ObservationIgnored private let timing: Timing
    @ObservationIgnored private let scheduler: any OneShotScheduling
    @ObservationIgnored private let browser: (any SpeakerFinding)?
    @ObservationIgnored private let check: @MainActor (String) async -> Bool
    @ObservationIgnored private let linkInfo: @MainActor (String) -> LinkInfo

    @ObservationIgnored private var isEnabled = false
    @ObservationIgnored private var speakerIDs: [String] = []
    @ObservationIgnored private var isAudioDeviceConnected = false
    @ObservationIgnored private var isUIOpen = false
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var isPathSatisfied = true
    /// Last conclusion: `nil` until known (or after the rules above made it irrelevant).
    @ObservationIgnored private(set) var reachable: Bool?

    @ObservationIgnored private var isEvaluating = false
    @ObservationIgnored private var pending: Trigger?
    @ObservationIgnored private var periodic: (any ScheduledAction)?
    @ObservationIgnored private var confirmation: (any ScheduledAction)?
    @ObservationIgnored private var settle: (any ScheduledAction)?
    @ObservationIgnored private var settleTrigger: Trigger?
    @ObservationIgnored private var browseTask: Task<Void, Never>?
    @ObservationIgnored private var browsePresent: Set<String> = []

    /// - Parameters:
    ///   - check: one bounded check of a speaker (by id); `true` if it answered.
    ///   - linkInfo: what the speaker's client knows without a request.
    public init(
        timing: Timing = Timing(),
        scheduler: any OneShotScheduling = TaskScheduler(),
        browser: (any SpeakerFinding)?,
        check: @escaping @MainActor (String) async -> Bool,
        linkInfo: @escaping @MainActor (String) -> LinkInfo
    ) {
        self.timing = timing
        self.scheduler = scheduler
        self.browser = browser
        self.check = check
        self.linkInfo = linkInfo
    }

    // MARK: - Events

    /// At launch: with the option on, start hidden and show once a speaker answers (no flash away from home).
    public func launched(enabled: Bool, speakerIDs: [String], isAudioDeviceConnected: Bool) {
        isEnabled = enabled
        self.speakerIDs = speakerIDs
        self.isAudioDeviceConnected = isAudioDeviceConnected
        reachable = nil
        if isActive {
            setVisible(false)
            requestEvaluation(.launch)
        } else {
            setVisible(true)
        }
        updateActivity()
    }

    public func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        reachable = nil
        if isActive { requestEvaluation(.enabled) }
        applyVisibility()
        updateActivity()
    }

    public func setSpeakers(_ ids: [String]) {
        guard ids != speakerIDs else { return }
        speakerIDs = ids
        if isActive { requestEvaluation(.speakersChanged) }
        applyVisibility()
        updateActivity()
    }

    /// Whether a paired speaker's chosen Mac output device is connected (rule 2).
    public func setAudioDeviceConnected(_ connected: Bool) {
        guard connected != isAudioDeviceConnected else { return }
        isAudioDeviceConnected = connected
        if connected {
            reachable = nil
        } else if isActive {
            requestEvaluation(.deviceRemoved)
        }
        applyVisibility()
        updateActivity()
    }

    /// The panel or Settings opened or closed.
    public func setUIOpen(_ open: Bool) {
        guard open != isUIOpen else { return }
        isUIOpen = open
        applyVisibility()
        updateActivity()
    }

    public func willSleep() {
        isAsleep = true
        updateActivity()
    }

    public func didWake() {
        isAsleep = false
        // The network comes back over the next seconds: check once it has settled.
        if isActive { settleThenEvaluate(.wake) }
        updateActivity()
    }

    /// The network path changed (after the observer dropped repeats of the same path).
    public func networkPathChanged(isSatisfied: Bool) {
        isPathSatisfied = isSatisfied
        if isActive { settleThenEvaluate(.networkChange) }
    }

    /// A speaker's client published a snapshot. Only a live client's status says anything.
    public func linkStatusChanged(_ id: String) {
        guard isActive, case .live(let answer?) = linkInfo(id) else { return }
        if answer {
            conclude(true, after: .linkStatus)
        } else if reachable != false, confirmation == nil {
            requestEvaluation(.linkStatus)
        }
    }

    /// Stops everything (quit).
    public func shutDown() {
        isEnabled = false
        speakerIDs = []
        updateActivity()
    }

    // MARK: - Rules

    /// Whether reachability matters at all right now (rules 1 and 2).
    private var isActive: Bool {
        isEnabled && !speakerIDs.isEmpty && !isAudioDeviceConnected
    }

    private func applyVisibility() {
        guard isActive else { return setVisible(true) }
        switch reachable {
        case true?: setVisible(true)
        case false?: if !isUIOpen { setVisible(false) }  // a pending hide waits for the UI to close
        case nil: break  // keep the current state until known (hidden at launch)
        }
    }

    private func setVisible(_ visible: Bool) {
        if isIconVisible != visible { isIconVisible = visible }
    }

    /// Starts or stops the browse and the periodic check to match the current state.
    private func updateActivity() {
        let shouldBrowse = isActive && !isIconVisible && !isAsleep && browser != nil
        if shouldBrowse, browseTask == nil {
            startBrowse()
        } else if !shouldBrowse, browseTask != nil {
            browseTask?.cancel()
            browseTask = nil
        }
        if isBrowsing != shouldBrowse { isBrowsing = shouldBrowse }

        if !isActive || isAsleep {
            periodic?.cancel()
            periodic = nil
            confirmation?.cancel()
            confirmation = nil
            settle?.cancel()
            settle = nil
            settleTrigger = nil
            pending = nil
        } else if periodic == nil, !isEvaluating, settle == nil, confirmation == nil {
            // Nothing fresher is coming: the next periodic check.
            schedulePeriodic()
        }
    }

    // MARK: - Evaluation

    private func settleThenEvaluate(_ trigger: Trigger) {
        settleTrigger = settleTrigger.map { $0.merged(with: trigger) } ?? trigger
        settle?.cancel()
        settle = scheduler.schedule(after: timing.networkSettleDelay, tolerance: .milliseconds(500)) { [weak self] in
            guard let self, let trigger = self.settleTrigger else { return }
            self.settle = nil
            self.settleTrigger = nil
            self.requestEvaluation(trigger)
        }
    }

    private func requestEvaluation(_ trigger: Trigger) {
        guard isActive, !isAsleep else { return }
        if trigger != .confirmation {
            confirmation?.cancel()
            confirmation = nil
        }
        if isEvaluating {
            pending = pending.map { $0.merged(with: trigger) } ?? trigger
            return
        }
        isEvaluating = true
        periodic?.cancel()
        periodic = nil
        Task { await self.evaluate(trigger) }
    }

    private func evaluate(_ trigger: Trigger) async {
        let answer = await anySpeakerAnswers(networkKnownDown: trigger == .networkChange && !isPathSatisfied)
        isEvaluating = false
        if isActive, !isAsleep { conclude(answer, after: trigger) }
        if let next = pending {
            pending = nil
            requestEvaluation(next)
        } else {
            updateActivity()
        }
    }

    private func anySpeakerAnswers(networkKnownDown: Bool) async -> Bool {
        for id in speakerIDs {
            switch linkInfo(id) {
            case .live(reachable: true?):
                return true
            case .live(reachable: false?):
                continue  // its own live loop keeps trying
            case .live(reachable: nil), .notLive:
                if networkKnownDown { continue }
                if await boundedCheck(id) { return true }
            }
        }
        return false
    }

    /// The check, or `false` after ``Timing/checkTimeout`` even if the check doesn't stop when cancelled.
    private func boundedCheck(_ id: String) async -> Bool {
        let check = check
        let timeout = timing.checkTimeout
        return await withCheckedContinuation { continuation in
            let first = FirstAnswer(continuation)
            first.racers = [
                Task { first.answer(await check(id)) },
                Task {
                    try? await Task.sleep(for: timeout)
                    first.answer(false)
                },
            ]
        }
    }

    private func conclude(_ answer: Bool, after trigger: Trigger) {
        if answer {
            confirmation?.cancel()
            confirmation = nil
            reachable = true
        } else if trigger.failureNeedsConfirmation, reachable != false {
            // Maybe transient: confirm shortly before hiding.
            if confirmation == nil {
                confirmation = scheduler.schedule(
                    after: timing.confirmationDelay, tolerance: timing.confirmationTolerance
                ) { [weak self] in
                    self?.confirmation = nil
                    self?.requestEvaluation(.confirmation)
                }
            }
        } else {
            reachable = false
        }
        applyVisibility()
        updateActivity()
    }

    // MARK: - Periodic check and browse

    private func schedulePeriodic() {
        periodic = scheduler.schedule(after: timing.periodicInterval, tolerance: timing.periodicTolerance) {
            [weak self] in
            guard let self else { return }
            self.periodic = nil
            // A live client's status is fresher than any check: just wait for the next period.
            if self.speakerIDs.contains(where: { if case .live = self.linkInfo($0) { true } else { false } }) {
                self.updateActivity()
            } else {
                self.requestEvaluation(.periodic)
            }
        }
    }

    private func startBrowse() {
        guard let browser else { return }
        browsePresent = []
        let stream = browser.speakers()
        browseTask = Task { [weak self] in
            for await found in stream {
                guard let self else { return }
                let present = Set(found.map(\.id)).intersection(self.speakerIDs)
                let appeared = !present.subtracting(self.browsePresent).isEmpty
                self.browsePresent = present
                if appeared { self.requestEvaluation(.browse) }
            }
        }
    }
}

/// Resumes a continuation with the first answer and cancels the other racers.
@MainActor
private final class FirstAnswer {
    private var continuation: CheckedContinuation<Bool, Never>?
    var racers: [Task<Void, Never>] = []

    init(_ continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
    }

    func answer(_ value: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        for racer in racers { racer.cancel() }
        continuation.resume(returning: value)
    }
}

// MARK: - Scheduling

/// A one-shot action that can be cancelled.
@MainActor
public protocol ScheduledAction: AnyObject {
    func cancel()
}

/// Runs an action once after a delay. Injectable so tests control time.
@MainActor
public protocol OneShotScheduling: AnyObject {
    /// - Parameter tolerance: how late the action may run, so the system can coalesce wakeups.
    func schedule(after delay: Duration, tolerance: Duration, _ action: @escaping @MainActor () -> Void) -> any ScheduledAction
}

/// ``OneShotScheduling`` with a task sleeping on the suspending clock: it doesn't advance
/// while the Mac sleeps, so nothing catches up in a burst on wake.
@MainActor
public final class TaskScheduler: OneShotScheduling {
    public init() {}

    public func schedule(
        after delay: Duration, tolerance: Duration, _ action: @escaping @MainActor () -> Void
    ) -> any ScheduledAction {
        let task = Task { @MainActor in
            do {
                try await Task.sleep(until: SuspendingClock.now + delay, tolerance: tolerance, clock: .suspending)
            } catch {
                return
            }
            action()
        }
        return TaskAction(task: task)
    }

    private final class TaskAction: ScheduledAction {
        let task: Task<Void, Never>
        init(task: Task<Void, Never>) { self.task = task }
        func cancel() { task.cancel() }
    }
}
