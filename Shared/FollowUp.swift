import Foundation

/// An editable snapshot. Only the accepted notes are available to this formatter.
struct FollowUp: Equatable, Sendable {
    var subject = "Meeting follow-up"
    var body: String

    init?(notes: MeetingNotes) {
        var sections: [String] = []
        let summary = notes.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty { sections.append(summary) }

        func add(_ heading: String, _ items: [String]) {
            guard !items.isEmpty else { return }
            sections.append(([heading] + items.map { "• " + $0 }).joined(separator: "\n"))
        }
        add("Decisions", notes.decisions.compactMap { Self.line($0.text) })
        add("Open action items", notes.tasks.compactMap { task in
            guard !task.done, let action = Self.line(task.text) else { return nil }
            var details: [String] = []
            if let owner = Self.line(task.owner) { details.append(owner) }
            if let due = Self.line(task.due) { details.append("due " + due) }
            return details.isEmpty ? action : "\(action) (\(details.joined(separator: ", ")))"
        })
        add("Open questions", notes.questions.compactMap(Self.line))

        guard !sections.isEmpty else { return nil }
        body = (["Hello,"] + sections + ["Please let me know if I missed anything.", "Thanks!"])
            .joined(separator: "\n\n")
    }

    var canShare: Bool { body.contains { !$0.isWhitespace } }
    var mailSubject: String? { Self.line(subject) }
    var plainText: String {
        guard let mailSubject else { return body }
        return "Subject: \(mailSubject)\n\n\(body)"
    }

    private static func line(_ text: String?) -> String? {
        guard let text else { return nil }
        let result = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return result.isEmpty ? nil : result
    }
}
