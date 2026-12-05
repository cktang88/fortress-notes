import SwiftUI

/// Asked before a note other notes link to goes to the Trash: “Battlefield 6” is linked
/// from 3 notes. The links can stay (they show as links to a trashed note, and come back
/// whole when it is restored) or be removed with it (each becomes the text it showed;
/// Undo puts them back). Each linking note can be opened at its link to edit by hand.
public struct TrashConfirmation: Identifiable, Hashable, Sendable {
    /// A note with a link into the one being trashed: its first link's line.
    public struct LinkingNote: Identifiable, Hashable, Sendable {
        public var documentId: String
        public var title: String
        public var blockId: String
        /// The line holding the link, as it reads.
        public var line: String
        /// What the link reads as in `line` (the note's title, the block's text).
        public var label: String
        public var id: String { documentId }
    }

    public var noteId: String
    public var title: String
    public var linkingNotes: [LinkingNote]
    public var id: String { noteId }

    /// Nil when no other live note links to it (then it is trashed without asking).
    public init?(noteId: String, title: String, backlinks: [Backlink]) {
        var seen = Set<String>()
        var notes: [LinkingNote] = []
        for link in backlinks where link.sourceDocumentId != noteId && seen.insert(link.sourceDocumentId).inserted {
            notes.append(LinkingNote(
                documentId: link.sourceDocumentId, title: NoteListing.displayTitle(link.sourceDocumentTitle),
                blockId: link.sourceBlockId, line: Self.line(containing: link.label, in: link.sourceText),
                label: link.label))
        }
        guard !notes.isEmpty else { return nil }
        self.noteId = noteId
        self.title = title
        linkingNotes = notes
    }

    public var heading: String {
        linkingNotes.count == 1
            ? String(localized: "“\(title)” is linked from 1 note")
            : String(localized: "“\(title)” is linked from \(linkingNotes.count) notes")
    }

    /// The line of a block's text that holds the link (the first line if none does).
    static func line(containing label: String, in text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.first { !label.isEmpty && $0.contains(label) } ?? lines.first ?? ""
    }

    /// `line` with the link's text highlighted.
    static func highlighted(_ line: String, label: String) -> AttributedString {
        var text = AttributedString(line)
        if !label.isEmpty, let range = text.range(of: label) {
            text[range].font = Font.body.weight(.semibold)
            text[range].foregroundColor = Color.accentColor
        }
        return text
    }
}

/// A clicked link to a note in the Trash.
public struct TrashedLink: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

struct TrashConfirmationSheet: View {
    @Environment(AppModel.self) private var model
    let confirmation: TrashConfirmation

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(confirmation.heading)
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text("Links that stay show as links to a note in the Trash, and work again if you restore it. Removing them keeps their text.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List(confirmation.linkingNotes) { note in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.title)
                            .font(.headline)
                            .lineLimit(1)
                        Text(TrashConfirmation.highlighted(note.line, label: note.label))
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Button("Open") {
                        model.pendingTrash = nil
                        model.open(noteId: note.documentId, blockId: note.blockId)
                    }
                    .help("Open “\(note.title)” at the link, to edit it yourself")
                }
                .padding(.vertical, 3)
            }
            .listStyle(.bordered)
            .alternatingRowBackgrounds(.disabled)
            .frame(height: min(CGFloat(confirmation.linkingNotes.count) * 52 + 12, 260))

            HStack {
                Button("Cancel") { model.pendingTrash = nil }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Remove Links & Move to Trash") { trash(removeLinks: true) }
                Button("Move to Trash") { trash(removeLinks: false) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }

    private func trash(removeLinks: Bool) {
        let id = confirmation.noteId
        model.pendingTrash = nil
        Task { await model.moveToTrash(id: id, removeLinks: removeLinks) }
    }
}
