import Foundation
import Synchronization
import Testing

@testable import KEFKit

@Suite struct SpeakerClientTests {
    static let identity = SpeakerIdentity(id: "84:17:15:AB:CD:EF", name: "Desk", modelCode: "SP4025")

    static var fastTiming: SpeakerClient.Timing {
        var timing = SpeakerClient.Timing()
        timing.pollHold = .milliseconds(300)
        timing.minimumPollInterval = .milliseconds(5)
        timing.retryMinimum = .milliseconds(10)
        timing.retryMaximum = .milliseconds(40)
        timing.echoWindow = .milliseconds(150)
        timing.wakeTimeout = .milliseconds(150)
        timing.wakeCheckInterval = .milliseconds(10)
        timing.sourceSettleDelay = .milliseconds(20)
        return timing
    }

    func makeClient(
        _ speaker: FakeSpeaker, host: String? = "10.0.0.9", lastActiveSource: SpeakerSource? = nil
    ) -> SpeakerClient {
        SpeakerClient(
            identity: Self.identity, lastKnownHost: host, lastActiveSource: lastActiveSource,
            open: { _ in (speaker, Self.identity.id) }, locate: { _ in nil }, timing: Self.fastTiming)
    }

    @Test func refreshReadsTheFullState() async throws {
        let speaker = FakeSpeaker(volume: 25, source: "optic")
        speaker.externalChange(APIPath.volumeLimitEnabled, .bool(true), notify: false)
        speaker.externalChange(APIPath.maximumVolume, .i32(70), notify: false)
        let state = try await makeClient(speaker).refresh()
        #expect(state == SpeakerState(
            name: "Desk", isOn: true, source: .optical, lastActiveSource: .optical, volume: 25, isMuted: false,
            speakerVolumeLimit: 70))
    }

    @Test func liveFollowsEventsAndStopsCompletely() async throws {
        let speaker = FakeSpeaker()
        let client = makeClient(speaker)
        await client.setLive(true)
        #expect(await eventually { client.snapshot.status == .live })

        speaker.externalChange(APIPath.volume, .i32(33))
        speaker.externalChange(APIPath.physicalSource, .physicalSource(.standby))
        speaker.emit(SpeakerEvent(path: APIPath.deviceName, value: nil))  // no value: re-read
        speaker.externalChange(APIPath.deviceName, .string("Kitchen"), notify: false)
        #expect(await eventually {
            let state = client.snapshot.state
            return state?.volume == 33 && state?.isOn == false && state?.source == nil && state?.name == "Kitchen"
                && state?.lastActiveSource == .wifi
        })

        await client.setLive(false)
        #expect(client.snapshot.status == .idle)
        try await Task.sleep(for: .milliseconds(20))
        let activity = speaker.state.withLock { ($0.polls, $0.reads, $0.subscriptions) }
        try await Task.sleep(for: .milliseconds(400))
        #expect(speaker.state.withLock { ($0.polls, $0.reads, $0.subscriptions) } == activity)
    }

    @Test func queueLossResubscribesAndRereads() async throws {
        let speaker = FakeSpeaker(volume: 20)
        let client = makeClient(speaker)
        await client.setLive(true)
        #expect(await eventually { client.snapshot.status == .live })

        speaker.expireQueues()
        // Changed while no queue exists: no event will ever report it, only the re-read will.
        speaker.externalChange(APIPath.volume, .i32(44), notify: false)
        #expect(await eventually { speaker.state.withLock { $0.subscriptions } == 2 })
        #expect(await eventually { client.snapshot.state?.volume == 44 })
        #expect(client.snapshot.status == .live)
        await client.setLive(false)
    }

    @Test func volumeWritesAreCoalesced() async throws {
        let speaker = FakeSpeaker(volume: 10)
        let client = makeClient(speaker)
        _ = try await client.refresh()
        speaker.state.withLock { $0.writesBlocked = true }

        await client.setVolume(11)
        #expect(await eventually { speaker.state.withLock { $0.writesInFlight } == 1 })
        for level in 12...20 { await client.setVolume(level) }
        #expect(client.snapshot.state?.volume == 20)  // optimistic
        speaker.state.withLock { $0.writesBlocked = false }
        await client.waitForPendingVolume()

        #expect(speaker.volumeWrites == [11, 20])
        await client.setVolume(140)
        await client.waitForPendingVolume()
        #expect(speaker.volumeWrites == [11, 20, 100])
    }

    @Test func echoesDoNotMoveTheVolumeBackwards() async throws {
        let speaker = FakeSpeaker(volume: 10)
        let client = makeClient(speaker)
        await client.setLive(true)
        #expect(await eventually { client.snapshot.status == .live })

        let published = Mutex<[Int]>([])
        let recorder = Task {
            for await snapshot in client.updates {
                if let volume = snapshot.state?.volume { published.withLock { $0.append(volume) } }
            }
        }
        speaker.state.withLock { $0.writesBlocked = true }
        await client.setVolume(15)
        #expect(await eventually { speaker.state.withLock { $0.writesInFlight } == 1 })
        await client.setVolume(18)
        speaker.state.withLock { $0.writesBlocked = false }
        await client.waitForPendingVolume()
        // The speaker reports the intermediate value after our last write.
        speaker.emit(SpeakerEvent(path: APIPath.volume, value: .i32(15)))
        try await Task.sleep(for: .milliseconds(100))
        #expect(client.snapshot.state?.volume == 18)

        // After the echo window, a hidden mismatch is verified by reading the speaker (18).
        try await Task.sleep(for: .milliseconds(300))
        #expect(speaker.volumeWrites == [15, 18])
        #expect(client.snapshot.state?.volume == 18)
        let values = published.withLock { $0 }
        #expect(!zip(values, values.dropFirst()).contains { $0 > $1 })  // never backwards

        // Outside the window, a remote change applies at once.
        speaker.externalChange(APIPath.volume, .i32(12))
        #expect(await eventually { client.snapshot.state?.volume == 12 })
        recorder.cancel()
        await client.setLive(false)
    }

    @Test func failedMuteRevertsTheOptimisticState() async throws {
        let speaker = FakeSpeaker()
        let failing = SpeakerClient(
            identity: Self.identity, lastKnownHost: "10.0.0.9",
            open: { _ in (RefusingWrites(base: speaker), Self.identity.id) }, locate: { _ in nil },
            timing: Self.fastTiming)
        _ = try await failing.refresh()
        await #expect(throws: KEFError.self) { try await failing.setMuted(true) }
        #expect(failing.snapshot.state?.isMuted == false)

        let client = makeClient(speaker)
        _ = try await client.refresh()
        try await client.setMuted(true)
        #expect(speaker.writes.last?.value == .bool(true))
        #expect(client.snapshot.state?.isMuted == true)
    }

    @Test func wakesDirectlyWhenTheInputIsAccepted() async throws {
        let speaker = FakeSpeaker(source: "standby")
        let client = makeClient(speaker, lastActiveSource: .tv)
        try await client.setPower(on: true, defaultSource: .optical)
        #expect(speaker.sourceWrites == ["tv"])
        let state = try #require(client.snapshot.state)
        #expect(state.isOn && state.source == .tv && state.lastActiveSource == .tv)
    }

    @Test func wakeFallsBackToPowerOnFirst() async throws {
        let speaker = FakeSpeaker(source: "standby")
        speaker.state.withLock { $0.wake = .needsPowerOn }
        let client = makeClient(speaker)
        try await client.setPower(on: true, defaultSource: .optical)
        #expect(speaker.sourceWrites == ["optical", "powerOn", "optical"])
        #expect(client.snapshot.state?.source == .optical)
        #expect(try await speaker.get(APIPath.physicalSource).stringValue == "optical")
    }

    @Test func wakeFailureIsReported() async throws {
        let speaker = FakeSpeaker(source: "standby")
        let client = SpeakerClient(
            identity: Self.identity, lastKnownHost: "10.0.0.9",
            open: { _ in (StuckInStandby(base: speaker), Self.identity.id) }, locate: { _ in nil },
            timing: Self.fastTiming)
        await #expect(throws: KEFError.wakeFailed) { try await client.setSource(.bluetooth) }
    }

    @Test func standbyAndWakeOnLastInput() async throws {
        let speaker = FakeSpeaker(source: "coaxial")
        let client = makeClient(speaker)
        _ = try await client.refresh()
        try await client.setPower(on: false, defaultSource: .wifi)
        #expect(client.snapshot.state?.isOn == false)
        try await client.setPower(on: true, defaultSource: .wifi)
        #expect(speaker.sourceWrites == ["standby", "coaxial"])
        // Already on: nothing to do.
        try await client.setPower(on: true, defaultSource: .wifi)
        #expect(speaker.sourceWrites == ["standby", "coaxial"])
    }

    @Test func sourceChangeRereadsVolumeOnceSettled() async throws {
        let speaker = FakeSpeaker(volume: 30)
        let client = makeClient(speaker)
        _ = try await client.refresh()
        try await client.setSource(.bluetooth)
        // The speaker applies the input's own volume a moment later, without us being live.
        speaker.externalChange(APIPath.volume, .i32(18), notify: false)
        #expect(await eventually { client.snapshot.state?.volume == 18 })
        #expect(client.snapshot.state?.source == .bluetooth)
    }

    @Test func relocatesASpeakerWhoseAddressChanged() async throws {
        let speaker = FakeSpeaker(host: "10.0.0.20")
        let opened = Mutex<[String]>([])
        let client = SpeakerClient(
            identity: Self.identity, lastKnownHost: "10.0.0.9",
            open: { host in
                opened.withLock { $0.append(host) }
                guard host == "10.0.0.20" else { throw KEFError.timedOut }
                return (speaker, Self.identity.id)
            },
            locate: { mac in mac == Self.identity.id ? "10.0.0.20" : nil },
            timing: Self.fastTiming)
        _ = try await client.refresh()
        #expect(client.snapshot.host == "10.0.0.20")
        #expect(opened.withLock { $0 } == ["10.0.0.9", "10.0.0.20"])
    }

    @Test func anotherSpeakerAtTheOldAddressIsNotUsed() async throws {
        let other = FakeSpeaker(host: "10.0.0.9")
        let ours = FakeSpeaker(host: "10.0.0.30")
        let client = SpeakerClient(
            identity: Self.identity, lastKnownHost: "10.0.0.9",
            open: { host in host == "10.0.0.9" ? (other, "AA:BB:CC:DD:EE:FF") : (ours, Self.identity.id) },
            locate: { _ in "10.0.0.30" }, timing: Self.fastTiming)
        await client.setVolume(5)
        await client.waitForPendingVolume()
        #expect(other.writes.isEmpty)
        #expect(ours.volumeWrites == [5])
        #expect(client.snapshot.host == "10.0.0.30")
    }

    @Test func unreachableWhileLiveRetriesAndRecovers() async throws {
        let speaker = FakeSpeaker()
        let reachable = Mutex(false)
        let attempts = Counter()
        let client = SpeakerClient(
            identity: Self.identity, lastKnownHost: "10.0.0.9",
            open: { _ in
                attempts.increment()
                guard reachable.withLock({ $0 }) else { throw KEFError.unreachable(detail: "host down") }
                return (speaker, Self.identity.id)
            },
            locate: { _ in nil }, timing: Self.fastTiming)
        await client.setLive(true)
        #expect(await eventually { client.snapshot.status == .unreachable(.unreachable(detail: "host down")) })
        #expect(await eventually { attempts.count >= 3 })  // backoff retries
        reachable.withLock { $0 = true }
        await client.networkChanged()  // immediate, instead of waiting for the backoff
        #expect(await eventually(timeout: .milliseconds(200)) { client.snapshot.status == .live })
        await client.setLive(false)
    }

    @Test func updatesSupportSeveralConsumers() async throws {
        let client = makeClient(FakeSpeaker(volume: 7))
        var first = client.updates.makeAsyncIterator()
        var second = client.updates.makeAsyncIterator()
        #expect(await first.next()?.state == nil)
        #expect(await second.next()?.state == nil)
        _ = try await client.refresh()
        #expect(await first.next()?.state?.volume == 7)
        #expect(await second.next()?.state?.volume == 7)
    }
}

/// Wraps a fake speaker, refusing every write.
struct RefusingWrites: SpeakerTransport {
    let base: FakeSpeaker
    var host: String { base.host }
    func get(_ path: String) async throws -> TypedValue { try await base.get(path) }
    func set(_ path: String, to value: TypedValue, timeout: Duration?) async throws { throw KEFError.http(status: 500, message: "nope") }
    func pair() async throws {}
    func subscribe(to paths: [String]) async throws -> String { try await base.subscribe(to: paths) }
    func poll(queue: String, hold: Duration) async throws -> [SpeakerEvent] { try await base.poll(queue: queue, hold: hold) }
    func disconnect() {}
}

/// Wraps a fake speaker that never leaves standby.
struct StuckInStandby: SpeakerTransport {
    let base: FakeSpeaker
    var host: String { base.host }
    func get(_ path: String) async throws -> TypedValue { try await base.get(path) }
    func set(_ path: String, to value: TypedValue, timeout: Duration?) async throws {
        base.state.withLock { $0.writes.append((path, value)) }
    }
    func pair() async throws {}
    func subscribe(to paths: [String]) async throws -> String { try await base.subscribe(to: paths) }
    func poll(queue: String, hold: Duration) async throws -> [SpeakerEvent] { try await base.poll(queue: queue, hold: hold) }
    func disconnect() {}
}

@Suite struct RelocationTests {
    @Test func aWebPageAtTheOldAddressStillTriggersRelocation() async throws {
        let speaker = FakeSpeaker(host: "10.0.0.40")
        let client = SpeakerClient(
            identity: SpeakerClientTests.identity, lastKnownHost: "10.0.0.9",
            open: { host in
                guard host == "10.0.0.40" else { throw KEFError.webLoginRequired }
                return (speaker, SpeakerClientTests.identity.id)
            },
            locate: { _ in "10.0.0.40" }, timing: SpeakerClientTests.fastTiming)
        _ = try await client.refresh()
        #expect(client.snapshot.host == "10.0.0.40")
    }

    @Test func theOriginalErrorIsReportedWhenNothingElseIsFound() async throws {
        let client = SpeakerClient(
            identity: SpeakerClientTests.identity, lastKnownHost: "10.0.0.9",
            open: { _ in throw KEFError.timedOut }, locate: { _ in nil }, timing: SpeakerClientTests.fastTiming)
        await #expect(throws: KEFError.timedOut) { try await client.refresh() }
    }

    @Test func aHostNameIsNeverUsed() async throws {
        let opened = Mutex<[String]>([])
        let speaker = FakeSpeaker()
        let client = SpeakerClient(
            identity: SpeakerClientTests.identity, lastKnownHost: "kef_one-841715abcdef.local",
            open: { host in
                opened.withLock { $0.append(host) }
                return (speaker, SpeakerClientTests.identity.id)
            },
            locate: { _ in "10.0.0.9" }, timing: SpeakerClientTests.fastTiming)
        #expect(client.snapshot.host == nil)
        _ = try await client.refresh()
        #expect(opened.withLock { $0 } == ["10.0.0.9"])
    }
}
