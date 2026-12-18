import Foundation

enum SessionNaming {
    static func date(_ value: String) -> Date? {
        let parser = ISO8601DateFormatter()
        if let date = parser.date(from: value) { return date }
        parser.formatOptions.insert(.withFractionalSeconds)
        return parser.date(from: value)
    }

    static func localDate(_ date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let formatter = DateFormatter()
        formatter.locale = Localization.locale
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium; formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func newTitle(entered: String, selectedTitle: String?, automatic: Bool,
                         createdAt: Date, timeZone: TimeZone = .autoupdatingCurrent) -> (text: String, kind: String) {
        let name = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        let inherited = selectedTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
        if !automatic && !name.isEmpty && name != inherited { return (name, "custom") }
        let prefix = automatic ? "Google Meet" : L("Reunião")
        return (prefix + " · " + localDate(createdAt, timeZone: timeZone), "generated")
    }

    // Old versions stored only a rendered title. Recognize their exact generated
    // date format; arbitrary user titles must not be rewritten or persisted.
    static func legacyGeneratedPrefix(_ title: String) -> String? {
        let parts = title.components(separatedBy: " · ")
        guard parts.count == 2, ["Google Meet", "Reunião", "Meeting", "Réunion", "Reunión"].contains(parts[0]) else { return nil }
        for locale in ["en_US", "en_CA", "en_GB", "pt_BR", "pt_PT", "fr_FR", "fr_CA", "es_ES"] {
            let style = Date.FormatStyle(date: .abbreviated, time: .shortened).locale(Locale(identifier: locale))
            func spaces(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ") }
            if let parsed = try? Date(parts[1], strategy: style.parseStrategy), spaces(parsed.formatted(style)) == spaces(parts[1]) {
                return parts[0]
            }
        }
        return nil
    }

    static func displayTitle(_ state: [String: Any], timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let title = state["title"] as? String ?? L("Sessão")
        guard state["titleKind"] as? String != "custom",
              let created = date(state["createdAt"] as? String ?? "") else { return title }
        let legacy = legacyGeneratedPrefix(title)
        guard state["titleKind"] as? String == "generated" || legacy != nil else { return title }
        let prefix: String
        if let origin = state["origin"] as? String { prefix = origin == "google-meet" ? "Google Meet" : L("Reunião") }
        else { prefix = legacy ?? L("Reunião") }
        return prefix + " · " + localDate(created, timeZone: timeZone)
    }

    static func exportName(id: String, state: [String: Any], fallbackTimeZone: TimeZone = .autoupdatingCurrent) -> String {
        let suffix = "Transcriball-" + id
        guard let created = date(state["createdAt"] as? String ?? "") else { return suffix }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = (state["recordingTimeZone"] as? String).flatMap(TimeZone.init(identifier:)) ?? fallbackTimeZone
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: created) + "_" + suffix
    }
}
