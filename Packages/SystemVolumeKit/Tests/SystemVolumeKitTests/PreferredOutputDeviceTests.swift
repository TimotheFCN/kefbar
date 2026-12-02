import Foundation
import Testing
@testable import SystemVolumeKit

@Suite("PreferredOutputDevice matching")
struct PreferredOutputDeviceTests {
    let builtIn = AudioOutputDevice(uid: "BuiltInSpeakerDevice", name: "MacBook Pro Speakers", transportType: .builtIn, hasVolumeControl: true)
    let adapterPortA = AudioOutputDevice(uid: "AppleUSBAudioEngine:Generic:USB Audio:14100000:1", name: "USB Audio", transportType: .usb, hasVolumeControl: false)
    let adapterPortB = AudioOutputDevice(uid: "AppleUSBAudioEngine:Generic:USB Audio:14200000:1", name: "USB Audio", transportType: .usb, hasVolumeControl: false)
    let bluetoothNamedLikeAdapter = AudioOutputDevice(uid: "AA-BB-CC:output", name: "USB Audio", transportType: .bluetooth, hasVolumeControl: true)

    @Test func matchesByUID() {
        let preferred = PreferredOutputDevice(adapterPortA)
        #expect(preferred.match(in: [builtIn, adapterPortA]) == adapterPortA)
    }

    @Test func uidWinsOverNameMatch() {
        let preferred = PreferredOutputDevice(adapterPortB)
        // Both adapters share name and transport; the UID decides.
        #expect(preferred.match(in: [adapterPortA, adapterPortB]) == adapterPortB)
    }

    @Test func fallsBackToNameAndTransportWhenUIDChanged() {
        let preferred = PreferredOutputDevice(adapterPortA)
        #expect(preferred.match(in: [builtIn, adapterPortB, bluetoothNamedLikeAdapter]) == adapterPortB)
    }

    @Test func fallbackRequiresSameTransport() {
        let preferred = PreferredOutputDevice(adapterPortA)
        #expect(preferred.match(in: [builtIn, bluetoothNamedLikeAdapter]) == nil)
    }

    @Test func fallbackRequiresExactName() {
        let preferred = PreferredOutputDevice(uid: "gone", name: "usb audio", transportType: .usb)
        #expect(preferred.match(in: [adapterPortA]) == nil)
    }

    @Test func ambiguousFallbackMatchesNothing() {
        let preferred = PreferredOutputDevice(uid: "old-port-uid", name: "USB Audio", transportType: .usb)
        #expect(preferred.match(in: [adapterPortA, adapterPortB]) == nil)
    }

    @Test func disconnectedDeviceMatchesNothing() {
        #expect(PreferredOutputDevice(adapterPortA).match(in: [builtIn]) == nil)
        #expect(PreferredOutputDevice(adapterPortA).match(in: []) == nil)
    }

    @Test func fallbackRefusesALookalikeWithItsOwnVolumeControl() {
        // A USB headset sharing the adapter's generic name: never the speaker's output.
        let headset = AudioOutputDevice(
            uid: "AppleUSBAudioEngine:Generic:USB Audio:14300000:1", name: "USB Audio", transportType: .usb,
            hasVolumeControl: true)
        #expect(PreferredOutputDevice(adapterPortA).match(in: [builtIn, headset]) == nil)
    }

    @Test func fallbackRefusesAnotherMakerOrInterfaceWithTheSameName() {
        let otherMaker = AudioOutputDevice(
            uid: "AppleUSBAudioEngine:Acme:USB Audio:14300000:1", name: "USB Audio", transportType: .usb,
            hasVolumeControl: false)
        let otherInterface = AudioOutputDevice(
            uid: "AppleUSBAudioEngine:Generic:USB Audio:14300000:2", name: "USB Audio", transportType: .usb,
            hasVolumeControl: false)
        let otherDriver = AudioOutputDevice(uid: "SomeVendorDriver_0001", name: "USB Audio", transportType: .usb, hasVolumeControl: false)
        let preferred = PreferredOutputDevice(adapterPortA)
        #expect(preferred.match(in: [otherMaker]) == nil)
        #expect(preferred.match(in: [otherInterface]) == nil)
        #expect(preferred.match(in: [otherDriver]) == nil)
    }

    @Test func portIndependentUID() {
        #expect(PreferredOutputDevice.portIndependentUID(adapterPortA.uid) == "AppleUSBAudioEngine:Generic:USB Audio:1")
        #expect(PreferredOutputDevice.portIndependentUID("BuiltInSpeakerDevice") == nil)
    }

    @Test func settingsSavedBeforeVolumeControlWasRecordedStillDecodeAndMatch() throws {
        let saved = #"{"uid":"AppleUSBAudioEngine:Generic:USB Audio:14100000:1","name":"USB Audio","transportType":1970496032}"#
        let preferred = try JSONDecoder().decode(PreferredOutputDevice.self, from: Data(saved.utf8))
        #expect(preferred.hasVolumeControl == nil)
        #expect(preferred.match(in: [adapterPortA]) == adapterPortA)
        #expect(preferred.match(in: [builtIn, adapterPortB]) == adapterPortB)
    }

    @Test func roundTripsThroughCodable() throws {
        let preferred = PreferredOutputDevice(adapterPortA)
        let data = try JSONEncoder().encode(preferred)
        #expect(try JSONDecoder().decode(PreferredOutputDevice.self, from: data) == preferred)
    }

    @Test func transportTypeDescriptions() {
        #expect(AudioTransportType.usb.description == "USB")
        #expect(AudioTransportType.builtIn.description == "Built-in")
        #expect(AudioTransportType(rawValue: 0x7465_7374).description == "test")  // unknown four-char code
    }
}

@Suite("OutputDeviceMonitor (read-only smoke test)")
@MainActor
struct OutputDeviceMonitorTests {
    @Test func defaultOutputIsConsistentWithDeviceList() {
        let monitor = OutputDeviceMonitor()
        guard let defaultOutput = monitor.defaultOutput else { return }  // e.g. a headless CI machine
        #expect(monitor.devices.contains(defaultOutput))
        #expect(monitor.isDefaultOutput(PreferredOutputDevice(defaultOutput)))
        let elsewhere = PreferredOutputDevice(uid: "not-a-device", name: "Not a device", transportType: .usb)
        #expect(!monitor.isDefaultOutput(elsewhere))
    }
}
