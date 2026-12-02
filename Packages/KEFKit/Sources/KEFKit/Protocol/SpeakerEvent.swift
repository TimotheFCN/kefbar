/// One change reported by the speaker's event queue.
struct SpeakerEvent: Equatable, Sendable {
    var path: String
    /// `nil` when the event carries no (understandable) value: the path must be read again.
    var value: TypedValue?

    /// Parses a `pollQueue` answer: an array of events, `[]` or an empty body when the hold expired.
    static func parse(_ body: JSONValue?) throws(KEFError) -> [SpeakerEvent] {
        guard let body, body != .null else { return [] }
        guard case .array(let items) = body else {
            throw .invalidResponse("pollQueue answer is not an array")
        }
        return items.compactMap { item in
            guard let path = item["path"]?.stringValue else { return nil }
            let value = item["itemValue"].flatMap { try? TypedValue(json: $0) }
            if case .unknown = value { return SpeakerEvent(path: path, value: nil) }
            return SpeakerEvent(path: path, value: value)
        }
    }

    /// Keeps the last event of each path (one poll can carry several), in order of last occurrence.
    static func latestPerPath(_ events: [SpeakerEvent]) -> [SpeakerEvent] {
        var latest: [SpeakerEvent] = []
        for event in events {
            latest.removeAll { $0.path == event.path }
            latest.append(event)
        }
        return latest
    }
}
