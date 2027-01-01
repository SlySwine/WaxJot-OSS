import Foundation

/// Keep drafts independent from the persisted recording. Apply only the field
/// the editor owns so a late Watch transfer or a newer result is never clobbered.
struct MeetingDraft: Identifiable, Equatable {
    enum Subject: Equatable {
        case summary(String)
        case personal(String?)
        case task(NoteItem?)
        case quote(Quote)
    }

    let id = UUID()
    let subject: Subject
    var text = ""
    var owner = ""
    var due = ""
    var done = false
    var speaker = ""

    init(_ subject: Subject) {
        self.subject = subject
        switch subject {
        case .summary(let summary):
            text = summary
        case .personal(let personal):
            text = personal ?? ""
        case .task(let task):
            text = task?.text ?? ""
            owner = task?.owner ?? ""
            due = task?.due ?? ""
            done = task?.done ?? false
        case .quote(let quote):
            text = quote.text
            speaker = quote.speaker ?? ""
        }
    }

    var title: String {
        switch subject {
        case .summary: return "Summary"
        case .personal: return "My notes"
        case .task(nil): return "New action item"
        case .task: return "Edit action item"
        case .quote: return "Edit transcript"
        }
    }

    var canSave: Bool {
        switch subject {
        case .personal, .summary: return true
        case .task, .quote: return trimmed(text) != nil
        }
    }

    var canRemove: Bool {
        if case .task(.some) = subject { return true }
        return false
    }

    /// A field may have changed in the background while an editor was open.
    /// Report a conflict to the editor rather than replacing newer content.
    func apply(to meeting: inout Meeting, removing: Bool = false) -> Bool {
        guard removing ? canRemove : canSave else { return false }
        switch subject {
        case .summary(let original):
            guard meeting.notes.summary == original else { return false }
            meeting.notes.summary = trimmed(text) ?? ""
            if original != meeting.notes.summary { meeting.notes.summarySources = nil }

        case .personal(let original):
            guard meeting.myNotes == original else { return false }
            meeting.myNotes = trimmed(text) == nil ? nil : text

        case .task(let original):
            var task = original ?? NoteItem(text: "")
            task.text = trimmed(text) ?? ""
            task.owner = trimmed(owner)
            task.due = trimmed(due)
            task.done = done
            if let original {
                guard let index = meeting.notes.tasks.firstIndex(of: original) else { return false }
                if removing {
                    meeting.notes.tasks.remove(at: index)
                } else {
                    meeting.notes.tasks[index] = task
                }
            } else {
                meeting.notes.tasks.append(task)
            }

        case .quote(let original):
            guard !meeting.sample, let index = meeting.transcript.firstIndex(of: original),
                  let correction = trimmed(text) else { return false }
            var quote = original
            if text != original.text {
                // Repeated corrections must never replace the first transcription.
                quote.originalText = original.originalText ?? original.text
                quote.text = text == quote.originalText ? text : correction
            }
            quote.speaker = trimmed(speaker)
            if quote.text != original.text { meeting.notes.clearCitation(at: original.offset) }
            meeting.transcript[index] = quote
        }
        return true
    }

    private func trimmed(_ text: String) -> String? {
        let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }
}

enum WaxSample {
    /// Fictional excerpts live only in memory. There are no manufactured audio assets.
    static var supplier: Meeting {
        let time = Calendar.current.date(bySettingHour: 8, minute: 30, second: 0, of: .now) ?? .now
        return Meeting(
            title: "Supplier review",
            started: time,
            transcript: [
                Quote(offset: 18, text: "I’ll send the $1,500 quote Thursday.", speaker: "Maja"),
                Quote(offset: 400, text: "Todavía no está aprobado. No hagan el pedido.", speaker: "Luis"),
                Quote(offset: 678, text: "Who can approve the order?", speaker: "Ana"),
                Quote(offset: 2642, text: "Ispravka. Ponudu ću poslati u petak, ne u četvrtak.", speaker: "Maja")
            ],
            notes: MeetingNotes(
                summary: "Maja will send the $1,500 quote on Friday instead of Thursday.",
                decisions: [NoteItem(text: "Hold the order until approval.", offset: 400)],
                tasks: [NoteItem(text: "Send the quote", offset: 2642, owner: "Maja", due: "Friday")],
                questions: ["Who can approve the order?"],
                summarySources: [18, 2642], questionSources: [678],
                topics: [NoteItem(text: "Supplier quote", offset: 18),
                         NoteItem(text: "Order approval", offset: 400),
                         NoteItem(text: "Revised deadline", offset: 2642)]
            ), sample: true
        )
    }

    static func translation(at offset: TimeInterval) -> String? {
        switch offset {
        case 400: return "It hasn’t been approved yet. Don’t place the order."
        case 2642: return "Correction. I’ll send the quote on Friday, not Thursday."
        default: return nil
        }
    }

    enum Question: String, CaseIterable, Identifiable {
        case deadline = "Did the deadline change?"
        case order = "Can we place the order?"
        case price = "How much is the quote?"

        var id: Self { self }

        var answer: String {
            switch self {
            case .deadline: return "Yes. Maja first said Thursday, then corrected the deadline to Friday."
            case .order: return "No. Luis said approval was still pending and asked the team to hold the order."
            case .price: return "Maja quoted $1,500."
            }
        }

        var offsets: [TimeInterval] {
            switch self {
            case .deadline: return [18, 2642]
            case .order: return [400]
            case .price: return [18]
            }
        }
    }
}

struct AnswerExcerpt: Identifiable {
    let id = UUID()
    var text: String
    var offsets: [TimeInterval]

    init(text: String, offsets: [TimeInterval]) {
        self.text = text
        self.offsets = offsets
    }
}
