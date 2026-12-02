import Foundation
import Testing

@testable import KEFKit

@Suite struct TypedValueTests {
    func decode(_ text: String) throws -> TypedValue {
        try TypedValue(json: try JSONValue(parsing: Data(text.utf8)))
    }

    @Test func decodesEitherKeyOrder() throws {
        #expect(try decode(#"{"type":"i32_","i32_":30}"#) == .i32(30))
        #expect(try decode(#"{"i32_":30,"type":"i32_"}"#) == .i32(30))
        #expect(try decode(#"{"bool_":false,"type":"bool_"}"#) == .bool(false))
        #expect(try decode(#"{"type":"string_","string_":"Living Room"}"#) == .string("Living Room"))
    }

    @Test func readsAnyIntegerWidth() throws {
        #expect(try decode(#"{"type":"i16_","i16_":7}"#).intValue == 7)
        #expect(try decode(#"{"type":"i64_","i64_":1700000000000}"#).intValue == 1_700_000_000_000)
        #expect(try decode(#"{"type":"double_","double_":2}"#) == .double(2))
    }

    @Test func decodesEnumerationsAndUnknownTypes() throws {
        let source = try decode(#"{"kefPhysicalSource":"optic","type":"kefPhysicalSource"}"#)
        #expect(source == .enumeration(type: "kefPhysicalSource", value: "optic"))
        #expect(PhysicalSource(rawValue: source.stringValue!) == .input(.optical))
        #expect(PhysicalSource(rawValue: "spdif3") == .input(SpeakerSource(rawValue: "spdif3")))
        let object = try decode(#"{"type":"kefPlayerData","kefPlayerData":{"state":"playing"}}"#)
        #expect(object == .unknown(type: "kefPlayerData", payload: .object([("state", .string("playing"))])))
        #expect(throws: KEFError.self) { try decode(#"{"i32_":3}"#) }
    }

    @Test func encodesTypeFirst() {
        #expect(TypedValue.i32(30).json.text == #"{"type":"i32_","i32_":30}"#)
        #expect(TypedValue.physicalSource(.standby).json.text == #"{"type":"kefPhysicalSource","kefPhysicalSource":"standby"}"#)
        #expect(JSONValue.string("a\"b\\c/d\n").text == #""a\"b\\c/d\n""#)
    }
}

@Suite struct RequestBuildingTests {
    let base = APIRequests.baseURL(host: "192.168.1.20", secure: true)

    @Test func getDataURLEncodesPath() {
        let url = APIRequests.url(base, "api/getData", query: [("path", "settings:/kef/play/physicalSource"), ("roles", "value")])
        #expect(url.absoluteString == "https://192.168.1.20:4430/api/getData?path=settings%3A%2Fkef%2Fplay%2FphysicalSource&roles=value")
        #expect(APIRequests.baseURL(host: "10.0.0.2", secure: false).absoluteString == "http://10.0.0.2/")
    }

    @Test func setDataBodyIsCompactAndOrdered() {
        let body = APIRequests.setDataBody(path: APIPath.volume, role: "value", value: TypedValue.i32(30).json)
        #expect(String(decoding: body, as: UTF8.self) == #"{"path":"player:volume","role":"value","value":{"type":"i32_","i32_":30}}"#)
    }

    @Test func requestsOverTheTransport() async throws {
        let http = FakeHTTPClient { request in
            switch request.url.path() {
            case "/api/event/modifyQueue": .json(#""{5df02243-f0b0}""#)
            case "/api/event/pollQueue": .json("")
            default: .json(#"[{"type":"i32_","i32_":25}]"#)
            }
        }
        let transport = HTTPSpeakerTransport(
            host: "192.168.1.20", baseURL: APIRequests.baseURL(host: "192.168.1.20", secure: false),
            commands: http, longPoll: http, authorizer: UnsignedWrites())

        #expect(try await transport.get(APIPath.volume) == .i32(25))
        let queue = try await transport.subscribe(to: [APIPath.volume, APIPath.mute])
        #expect(queue == "{5df02243-f0b0}")
        #expect(try await transport.poll(queue: queue, hold: .seconds(120)).isEmpty)

        let requests = http.requests
        #expect(requests[1].method == .post)
        #expect(requests[1].headers["Content-Type"] == "application/json")
        #expect(String(decoding: requests[1].body!, as: UTF8.self)
            == #"{"subscribe":[{"path":"player:volume","type":"itemWithValue"},{"path":"settings:/mediaPlayer/mute","type":"itemWithValue"}],"unsubscribe":[]}"#)
        #expect(requests[2].url.absoluteString == "http://192.168.1.20/api/event/pollQueue?queueId=%7B5df02243-f0b0%7D&timeout=120")
        #expect(requests[2].timeout > .seconds(120))
    }

    @Test func mapsErrorAnswers() async throws {
        let http = FakeHTTPClient { request in
            if request.url.path() == "/api/event/pollQueue" { return HTTPResponse(status: 400, body: Data("Unknown queue id!".utf8)) }
            if request.method == .post {
                return HTTPResponse(status: 500, body: Data(#"{"error":{"name":"x","message":"Node does not exist"}}"#.utf8))
            }
            return HTTPResponse(status: 200, body: Data("<html><form>".utf8), contentType: "text/html")
        }
        let transport = HTTPSpeakerTransport(
            host: "h", baseURL: APIRequests.baseURL(host: "h", secure: false), commands: http, longPoll: http,
            authorizer: UnsignedWrites())
        await #expect(throws: KEFError.webLoginRequired) { try await transport.get(APIPath.volume) }
        await #expect(throws: KEFError.http(status: 500, message: "Node does not exist")) {
            try await transport.set(APIPath.volume, to: .i32(1))
        }
        await #expect(throws: KEFError.http(status: 400, message: "Unknown queue id!")) {
            try await transport.poll(queue: "{q}", hold: .seconds(1))
        }
    }
}

@Suite struct EventParsingTests {
    func parse(_ text: String) throws -> [SpeakerEvent] {
        try SpeakerEvent.parse(text.isEmpty ? nil : try JSONValue(parsing: Data(text.utf8)))
    }

    @Test func emptyAnswers() throws {
        #expect(try parse("").isEmpty)
        #expect(try parse("[]").isEmpty)
        #expect(throws: KEFError.self) { try parse(#"{"a":1}"#) }
    }

    @Test func severalEventsKeepTheLastPerPath() throws {
        let events = try parse("""
            [{"path":"player:volume","itemType":"update","itemValue":{"type":"i32_","i32_":31},"rowsEvents":[]},
             {"path":"settings:/mediaPlayer/mute","itemType":"update","itemValue":{"bool_":true,"type":"bool_"}},
             {"path":"player:volume","itemType":"update","itemValue":{"i32_":33,"type":"i32_"}},
             {"path":"settings:/deviceName","itemType":"update"}]
            """)
        #expect(events.count == 4)
        #expect(SpeakerEvent.latestPerPath(events) == [
            SpeakerEvent(path: APIPath.mute, value: .bool(true)),
            SpeakerEvent(path: APIPath.volume, value: .i32(33)),
            SpeakerEvent(path: APIPath.deviceName, value: nil),  // no itemValue: must be re-read
        ])
    }
}

@Suite struct ModelTests {
    @Test func macNormalization() {
        #expect(MACAddress.normalized("84:17:15:ab:cd:ef") == "84:17:15:AB:CD:EF")
        #expect(MACAddress.normalized("841715ABCDEF") == "84:17:15:AB:CD:EF")
        #expect(MACAddress.normalized("84-17-15-AB-CD-EF") == "84:17:15:AB:CD:EF")
        #expect(MACAddress.normalized("84:17:15:AB:CD") == nil)
        #expect(MACAddress.normalized("zz17151704B8") == nil)
        #expect(SpeakerIdentity(id: "841715abcdef", name: "x").id == "84:17:15:AB:CD:EF")
    }

    @Test func sourceCapabilities() {
        #expect(SpeakerSource.supported(forModelCode: "SP4025") == [.wifi, .bluetooth, .tv, .optical, .coaxial, .analog])
        #expect(SpeakerSource.supported(forModelCode: "SP4017") == SpeakerSource.supported(forModelCode: "SP4042"))
        #expect(SpeakerSource.supported(forModelCode: "SP4041") == [.wifi, .bluetooth, .tv, .optical, .usb, .analog])
        #expect(SpeakerSource.supported(forModelCode: "SP4077") == [.wifi, .bluetooth, .tv, .optical, .usb])
        #expect(SpeakerSource.supported(forModelCode: "SP4083") == [.wifi, .bluetooth, .tv, .optical])
        #expect(SpeakerSource.supported(forModelCode: "SP9999") == SpeakerSource.allKnown)
        #expect(SpeakerSource.supported(forModelCode: nil) == SpeakerSource.allKnown)
    }

    @Test func sourceIsOpenAndAcceptsOptic() throws {
        #expect(SpeakerSource(rawValue: "optic") == .optical)
        let decoded = try JSONDecoder().decode([SpeakerSource].self, from: Data(#"["usb","hdmi2"]"#.utf8))
        #expect(decoded == [.usb, SpeakerSource(rawValue: "hdmi2")])
        #expect(String(decoding: try JSONEncoder().encode(SpeakerSource.tv), as: UTF8.self) == #""tv""#)
    }

    @Test func txtRecordParsing() {
        let txt = [
            "name": "Living Room", "mac": "84:17:15:AB:CD:EF", "model": "SP4025", "modelName": "LS50 Wireless II",
            "manufacturer": "KEF", "serialNumber": "LSW0000000A00A0A", "version": "4.1.192.0x869cad1", "groupId": "N/A",
        ]
        let identity = SpeakerAdvertisement.identity(serviceName: "841715ABCDEF@LS50WII", txt: txt)
        #expect(identity == SpeakerIdentity(
            id: "84:17:15:AB:CD:EF", name: "Living Room", modelCode: "SP4025", modelName: "LS50 Wireless II",
            serialNumber: "LSW0000000A00A0A", firmwareVersion: "4.1.192.0x869cad1"))
        // Without TXT keys, the instance name still identifies the speaker.
        let fallback = SpeakerAdvertisement.identity(serviceName: "841715ABCDEF@LS50WII", txt: [:])
        #expect(fallback?.id == "84:17:15:AB:CD:EF")
        #expect(fallback?.name == "LS50WII")
        #expect(SpeakerAdvertisement.identity(serviceName: "printer", txt: [:]) == nil)
    }

    @Test func backoffDoublesUpToTheCap() {
        var backoff = Backoff(minimum: .seconds(1), maximum: .seconds(30))
        #expect((0..<7).map { _ in backoff.nextDelay() } == [1, 2, 4, 8, 16, 30, 30].map { .seconds($0) })
        backoff.reset()
        #expect(backoff.nextDelay() == .seconds(1))
    }
}
