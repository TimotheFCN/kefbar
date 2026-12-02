import Foundation
import KEFKit
import SystemVolumeKit
import Testing

@testable import KEFbarCore

@Suite struct SettingsCodingTests {
    func decode(_ json: String) throws -> AppSettings {
        try JSONDecoder().decode(AppSettings.self, from: Data(json.utf8))
    }

    @Test func roundTripsEveryField() throws {
        let speaker = SpeakerSettings(
            identity: Fixtures.identity, lastHost: "192.168.1.105", lastActiveSource: .optical, maximumVolume: 60,
            hiddenControls: [.input(.coaxial), .power], keyControlEnabled: true,
            outputDevice: PreferredOutputDevice(Fixtures.adapter))
        let settings = AppSettings(speakers: [speaker])
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data) == settings)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["version"] as? Int == AppSettings.currentVersion)
    }

    @Test func missingFieldsTakeDefaults() throws {
        let settings = try decode(#"{"speakers":[{"identity":{"id":"84:17:15:AB:CD:EF","name":"Living Room"}}]}"#)
        let speaker = try #require(settings.speakers.first)
        #expect(speaker.maximumVolume == 100)
        #expect(!speaker.hasLimit)
        #expect(speaker.hiddenControls.isEmpty)
        #expect(!speaker.keyControlEnabled)
        #expect(speaker.outputDevice == nil)
    }

    @Test func unknownKeysAndNewerVersionsAreTolerated() throws {
        let settings = try decode("""
            {"version": 7, "theme": "dark", "speakers": [
              {"identity": {"id": "84:17:15:AB:CD:EF", "name": "Living Room"}, "maximumVolume": 40,
               "futureThing": {"a": [1, 2]}, "hiddenControls": ["input.tv", "somethingNew", 3]}
            ]}
            """)
        let speaker = try #require(settings.speakers.first)
        #expect(speaker.maximumVolume == 40)
        #expect(speaker.hiddenControls == [.input(.tv)])
    }

    @Test func unreadableSpeakersAreSkipped() throws {
        let settings = try decode("""
            {"speakers": ["garbage", {"no": "identity"}, 42, null, [1],
              {"identity": {"id": "84:17:15:AB:CD:EF", "name": "Living Room"}, "maximumVolume": "loud"}]}
            """)
        #expect(settings.speakers.map(\.id) == ["84:17:15:AB:CD:EF"])
        #expect(settings.speakers[0].maximumVolume == 100)
    }

    @Test func wrongTypesFallBackInsteadOfFailing() throws {
        let settings = try decode(#"{"version": "one", "speakers": {"not": "an array"}}"#)
        #expect(settings.speakers.isEmpty)
    }

    @Test func maximumIsClampedAndDuplicatesDropped() throws {
        let settings = try decode("""
            {"speakers": [
              {"identity": {"id": "84:17:15:AB:CD:EF", "name": "A"}, "maximumVolume": 0},
              {"identity": {"id": "84:17:15:ab:cd:ef", "name": "B"}, "maximumVolume": 500},
              {"identity": {"id": "84:17:15:00:00:01", "name": "C"}, "maximumVolume": 500}
            ]}
            """)
        #expect(settings.speakers.map(\.identity.name) == ["A", "C"])
        #expect(settings.speakers.map(\.maximumVolume) == [1, 100])
    }

    @Test func visibleControlsFollowTheModel() {
        var speaker = SpeakerSettings(identity: Fixtures.identity)
        #expect(speaker.visibleInputs == [.wifi, .bluetooth, .tv, .optical, .coaxial, .analog])
        #expect(speaker.showsPower)
        speaker.setVisible(false, .input(.coaxial))
        speaker.setVisible(false, .power)
        #expect(speaker.visibleInputs == [.wifi, .bluetooth, .tv, .optical, .analog])
        #expect(!speaker.showsPower)
        speaker.setVisible(true, .power)
        #expect(speaker.showsPower)
    }
}

@Suite @MainActor struct SettingsStoreTests {
    func makeDefaults() -> UserDefaults {
        let name = "KEFbarCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func savesAndLoads() {
        let defaults = makeDefaults()
        let settings = AppSettings(speakers: [SpeakerSettings(identity: Fixtures.identity, maximumVolume: 55)])
        UserDefaultsSettingsStore(defaults: defaults).save(settings)
        #expect(UserDefaultsSettingsStore(defaults: defaults).load() == settings)
    }

    @Test func emptyWhenNothingStored() {
        #expect(UserDefaultsSettingsStore(defaults: makeDefaults()).load() == AppSettings())
    }

    @Test func corruptDataIsKeptAsideNotFatal() {
        let defaults = makeDefaults()
        let junk = Data("not json".utf8)
        defaults.set(junk, forKey: UserDefaultsSettingsStore.key)
        #expect(UserDefaultsSettingsStore(defaults: defaults).load() == AppSettings())
        #expect(defaults.data(forKey: UserDefaultsSettingsStore.key + ".unreadable") == junk)
    }
}
