import SwiftUI
import UniformTypeIdentifiers

/// The system Files picker owns the destination. Keep only text in the
/// in-memory document and release it on both completion and cancellation.
private struct TextDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw TextBackup.Failure.invalid }
        _ = try TextBackup.read(data)
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct BackupSettings: View {
    @EnvironmentObject private var store: RecorderStore
    @Environment(\.waxAccent) private var accent
    @Environment(\.calendar) private var calendar
    @State private var exporting = false
    @State private var importing = false
    @State private var document: TextDocument?
    @State private var review: TextBackup?
    @State private var message: String?
    @State private var pending: Task<Void, Never>?
    @State private var confirmExport = false
    @State private var limitDates = false
    @State private var firstDay = Calendar.current.date(byAdding: .day, value: -29, to: .now) ?? .now
    @State private var lastDay = Date.now
    @State private var reviewedRevision: UInt64?
    @State private var reviewedDays: TextBackup.Days?
    @State private var exportName = "WaxJot"

    private var busy: Bool { store.currentID != nil || store.busy || store.blocked || pending != nil }

    var body: some View {
        let days = limitDates ? TextBackup.Days(from: firstDay, through: lastDay, calendar: calendar) : nil
        let count = TextBackup.count(in: store.meetings, days: days)
        let number = count == 1 ? "1 meeting" : "\(count) meetings"
        Form {
            Section {
                Toggle("Limit by date", isOn: $limitDates)
                if limitDates {
                    DatePicker("From", selection: $firstDay, in: ...lastDay, displayedComponents: .date)
                    DatePicker("Through", selection: $lastDay, in: firstDay..., displayedComponents: .date)
                }
                Text("\(number) with text")
                    .font(.body.weight(.medium))
                Button {
                    reviewedRevision = store.libraryRevision
                    reviewedDays = days
                    confirmExport = true
                } label: {
                    Label("Save text backup", systemImage: "square.and.arrow.up")
                }
                .disabled(count == 0 || busy)
                .confirmationDialog("Back up text from \(number)?", isPresented: $confirmExport, titleVisibility: .visible) {
                    Button("Choose where to save") { export(days: days) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Anyone with the file can read the original and edited transcript, speaker names, summaries, My notes, tasks and drafts. No audio is included.")
                }
            } header: {
                Text("Back up to Files")
            } footer: {
                let scope = limitDates ? "Both dates are included. Each meeting uses the day it began. " : ""
                Text("\(scope)Save a private copy in Files. For backups over 64 MB, use smaller date ranges. Deleting a meeting won’t erase exported copies.")
            }
            Section {
                Button {
                    importing = true
                } label: {
                    Label("Choose a text backup", systemImage: "square.and.arrow.down")
                }
                .disabled(busy)
                if let review {
                    let fresh = review.newCount(in: store.index)
                    LabeledContent("New meetings", value: "\(fresh)")
                    LabeledContent("Already in library", value: "\(review.count - fresh)")
                    if fresh > 0 {
                        Button("Add new meetings") { restore(review) }
                            .disabled(busy)
                    }
                    Button("Cancel", role: .cancel) { self.review = nil }
                }
            } header: {
                Text("Restore")
            } footer: {
                Text("Choose a backup you trust and review the count. WaxJot skips written meetings you still have. If you only have audio, it adds the text separately. It never imports audio, schedules or settings.")
            }
            if pending != nil {
                ProgressView("Preparing text…")
            }
            if let message {
                Text(message).foregroundStyle(.primary).accessibilityLabel(message)
            }
        }
        .tint(accent)
        .navigationTitle("Back up & restore")
        .navigationBarTitleDisplayMode(.inline)
        .fileExporter(isPresented: $exporting, document: document, contentTypes: [.json],
                      defaultFilename: exportName) { result in
            document = nil
            switch result {
            case .success: message = "Text backup saved. No audio included."
            case .failure(let error): report(error)
            }
        } onCancellation: {
            document = nil
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): prepareRestore(url)
            case .failure(let error): report(error)
            }
        }
        .onDisappear {
            pending?.cancel()
            pending = nil
        }
    }

    private func report(_ error: Error) {
        if !(error is CancellationError) { message = error.localizedDescription }
    }

    private func export(days: TextBackup.Days?) {
        guard !busy else { return }
        guard reviewedRevision == store.libraryRevision, days == reviewedDays else {
            message = "Your library changed. Check the meeting count and try again."
            return
        }
        message = nil
        review = nil
        let meetings = store.meetings
        let formatter = Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day()
        exportName = days == nil ? "WaxJot \(Date.now.formatted(formatter))" :
            "WaxJot \(firstDay.formatted(formatter)) to \(lastDay.formatted(formatter))"
        pending = Task { @MainActor in
            defer { pending = nil }
            let worker = Task.detached(priority: .userInitiated) { try TextBackup.encode(meetings, days: days) }
            do {
                let data = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                document = TextDocument(data: data)
                exporting = true
            } catch { report(error) }
        }
    }

    private func prepareRestore(_ url: URL) {
        guard !busy else { return }
        message = nil
        review = nil
        pending = Task { @MainActor in
            defer { pending = nil }
            let worker = Task.detached(priority: .userInitiated) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                guard url.isFileURL else { throw TextBackup.Failure.invalid }
                let reader = try FileHandle(forReadingFrom: url)
                defer { try? reader.close() }
                let size = try reader.seekToEnd()
                guard size <= UInt64(TextBackup.limit) else { throw TextBackup.Failure.tooLarge }
                try reader.seek(toOffset: 0)
                try Task.checkCancellation()
                guard let bytes = try reader.read(upToCount: Int(size) + 1), bytes.count == size else {
                    throw TextBackup.Failure.invalid
                }
                return try TextBackup.read(bytes)
            }
            do {
                let snapshot = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                review = snapshot
            } catch { report(error) }
        }
    }

    private func restore(_ backup: TextBackup) {
        guard !busy else { return }
        var count = 0
        guard store.commit({ count = backup.merge(into: &$0) }) else {
            message = "Couldn’t save the new meetings. Your original library is unchanged."
            return
        }
        review = nil
        message = count == 1 ? "One meeting added." : "\(count) meetings added."
    }
}
