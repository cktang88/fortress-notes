import AppKit
import SwiftUI

/// Unified search results (words, meaning and titles fused by the backend), shown in
/// place of the note list while the toolbar search field has text.
///
/// Keys while typing in the search field: ↑/↓ move, ↩ opens the highlighted row, ⌘↩ asks.
/// A query that reads as a question (`QuestionHeuristic`) puts the Ask row first and
/// highlights it, so ↩ asks; otherwise the top passage is highlighted and the Ask row
/// follows the passages.
struct SearchResultsView: View {
    @Environment(AppModel.self) private var model
    @State private var controller: SearchController

    init(controller: SearchController = SearchController()) {
        _controller = State(initialValue: controller)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    // One ForEach over the rows in display order, so each row has one
                    // identity: the Ask row moving between first and last (a question
                    // typed) is a move, never a stale copy (two `if` branches with the same
                    // id left a LazyVStack showing the row as first drawn, without the query).
                    let matches = Dictionary(controller.results.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    let rows = controller.rows
                    ForEach(rows, id: \.self) { row in
                        switch row {
                        case .ask:
                            AskRow(query: controller.query, isSelected: controller.selection == .ask) {
                                perform(.ask(question: controller.query))
                            }
                            .padding(row == rows.first ? .bottom : .top, rows.count > 1 ? 6 : 0)
                        case .result(let id):
                            if let match = matches[id] {
                                PassageRow(match: match, isSelected: controller.selection == row) {
                                    controller.selection = row
                                    perform(.open(documentId: match.documentId, blockId: match.blockId))
                                }
                                .contextMenu {
                                    Button("Open") { perform(.open(documentId: match.documentId, blockId: match.blockId)) }
                                    Button("Open in New Window") { model.library.openWindow?(match.documentId) }
                                    Divider()
                                    Button("Move to Trash", role: .destructive) {
                                        Task { await model.trashNote(id: match.documentId) }
                                    }
                                }
                            }
                        }
                    }

                    footer
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .opacity(controller.isStale && controller.resultsQuery != nil ? 0.55 : 1)
                .animation(.smooth(duration: 0.2), value: controller.isStale)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .onChange(of: controller.selection) { _, selection in
                withAnimation(.snappy(duration: 0.15)) { proxy.scrollTo(selection) }
            }
        }
        .themedContent(.sunken)
        .onChange(of: model.query, initial: true) { _, query in
            let api = model.api
            controller.update(query: query) { try await api.search($0) }
        }
        .onChange(of: model.library.trashedNoteIds, initial: true) { _, ids in
            // A note moved to the Trash (from anywhere) leaves the results at once.
            controller.drop(documentIds: ids)
        }
        .onDisappear { controller.cancel() }
        .onLocalKeyDown(handleKey)
    }

    @ViewBuilder private var footer: some View {
        if let message = controller.errorMessage {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(.themeSecondary)
                .padding(12)
        } else if controller.results.isEmpty, controller.resultsQuery == controller.query, !controller.query.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("No matches for “\(controller.query)”")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.themeSecondary)
                Text("Try other words, or ask your notes a question with ⌘↩.")
                    .font(.subheadline)
                    .foregroundStyle(.themeTertiary)
            }
            .padding(12)
        }
    }

    private func perform(_ action: SearchAction) {
        switch action {
        case .open(let documentId, let blockId):
            model.open(noteId: documentId, blockId: blockId)
        case .ask(let question):
            model.route = .ask(question: question)
        }
    }

    /// Arrow and return keys typed into the toolbar search field drive the results.
    private func handleKey(_ event: NSEvent) -> Bool {
        guard Self.isSearchFieldFocused(in: event.window) else { return false }
        let modifiers = KeyCode.modifiers(event)
        switch event.keyCode {
        case KeyCode.down where modifiers.isEmpty:
            controller.move(by: 1)
            return true
        case KeyCode.up where modifiers.isEmpty:
            controller.move(by: -1)
            return true
        case KeyCode.returnKey, KeyCode.keypadEnter:
            if modifiers == .command {
                if !controller.query.isEmpty { perform(.ask(question: controller.query)) }
                return true
            }
            guard modifiers.isEmpty else { return false }
            controller.activate(perform: perform)
            return true
        default:
            return false
        }
    }

    /// Whether the caret is in a search field (the toolbar's `.searchable` field).
    static func isSearchFieldFocused(in window: NSWindow?) -> Bool {
        guard let editor = window?.firstResponder as? NSTextView else { return false }
        return editor.delegate is NSSearchField
    }
}

/// "Ask your notes: <query>", with the key that asks: ↩ while it is highlighted, else ⌘↩.
private struct AskRow: View {
    let query: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 20)
                HStack(spacing: 4) {
                    Text("Ask your notes:")
                        .foregroundStyle(.themeSecondary)
                        .fixedSize()
                    Text(verbatim: query)
                        .foregroundStyle(.themeText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(.body)
                Spacer(minLength: 8)
                Text(verbatim: isSelected ? "↩" : "⌘↩")
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(.themeTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .contentShape(.rect)
            .background(RowBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Ask your notes: \(query)")
        .accessibilityHint(isSelected ? "Return asks" : "Command-Return asks")
    }
}

/// One matching passage: note title, the passage with matched words highlighted, and why it matched.
private struct PassageRow: View {
    let match: SearchMatch
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(match.documentTitle.isEmpty ? "Untitled" : match.documentTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.themeSecondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    MatchReasons(reasons: match.matched)
                }
                Text.highlighted(match.text, ranges: match.highlights)
                    .font(.body)
                    .lineSpacing(2)
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .textRenderer(MarkRenderer())
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .background(RowBackground(isSelected: isSelected))
        }
        .buttonStyle(.plain)
    }
}

/// Small quiet glyphs saying how a passage matched: its words, its meaning, its note's title.
struct MatchReasons: View {
    let reasons: [String]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(reasons, id: \.self) { reason in
                if let info = Self.info[reason] {
                    Image(systemName: info.symbol)
                        .font(.system(size: 10, weight: .semibold))  // HIG minimum
                        .foregroundStyle(.themeTertiary)
                        .frame(width: 16, height: 14)
                        .background(ThemeStyle(.surface), in: .capsule)
                        .help(info.help)
                        .accessibilityLabel(info.help)
                }
            }
        }
    }

    static let info: [String: (symbol: String, help: String)] = [
        "words": ("textformat", "Matches your words"),
        "meaning": ("sparkles", "Similar in meaning"),
        "title": ("doc.text", "Matches the note’s title"),
        "kind": ("tag", "A note of this kind (kind:…)"),
    ]
}

/// The highlight behind the selected row: a quiet accent tint with concentric corners.
/// In a window that isn't key it dims to neutral, like system selections (HIG: only the
/// key window's controls have color).
struct RowBackground: View {
    let isSelected: Bool
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(!isSelected ? AnyShapeStyle(Color.clear)
                  : appearsActive ? AnyShapeStyle(.tint.opacity(0.13)) : AnyShapeStyle(.quaternary))
    }
}
