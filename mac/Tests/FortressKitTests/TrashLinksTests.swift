import AppKit
import Foundation
import Synchronization
import Testing

@testable import FortressKit

/// Moving a note to the Trash: it leaves every list at once (kinds included), its search
/// results, the inspector and Ask's sources; when other notes link to it, a sheet asks
/// first (backend/app/links.py removes the links if asked); a link to a trashed note shows
/// crossed out and offers to restore it.
@MainActor
@Suite(.serialized) struct TrashLinksTests {
    /// A fake backend over `KindsTests.navigation`: trash and restore move notes in and
    /// out, and the tree it answers leaves trashed notes out, as the real one does.
    final class Backend: Sendable {
        let trashed = Mutex<Set<String>>([])
        let requests = Mutex<[String]>([])
        let backlinks: [String: [Backlink]]
        let library: NavigationResponse

        @MainActor init(backlinks: [String: [Backlink]] = [:]) {
            self.backlinks = backlinks
            library = KindsTests.navigation
        }

        func start() -> FindingStub {
            FindingStub { [self] request in reply(to: request) }
        }

        func reply(to request: URLRequest) -> FindingStub.Reply {
            let url = request.url!
            let path = url.path
            let method = request.httpMethod ?? "GET"
            requests.withLock { $0.append("\(method) \(path)\(url.query.map { "?\($0)" } ?? "")") }
            if method == "GET", path == "/api/navigation" {
                return .json(Self.removing(trashed.withLock { $0 }, from: library))
            }
            if method == "GET", path.hasSuffix("/backlinks") {
                let id = path.split(separator: "/").dropLast().last.map(String.init) ?? ""
                return .json(backlinks[id] ?? [])
            }
            if method == "DELETE", path.hasPrefix("/api/block-documents/") {
                let id = String(path.dropFirst("/api/block-documents/".count))
                trashed.withLock { _ = $0.insert(id) }
                if url.query?.contains("remove_links=true") == true {
                    let changed = Set((backlinks[id] ?? []).map(\.sourceDocumentId)).sorted()
                    return .json(["changed": changed])
                }
                return FindingStub.Reply(status: 204, body: Data())
            }
            if method == "POST", path.hasPrefix("/api/trash/"), path.hasSuffix("/restore") {
                let id = path.split(separator: "/").dropLast().last.map(String.init) ?? ""
                trashed.withLock { _ = $0.remove(id) }
                return .json(["id": id])
            }
            return FindingStub.Reply(body: Data("{}".utf8))
        }

        static func removing(_ ids: Set<String>, from navigation: NavigationResponse) -> NavigationResponse {
            func keep(_ nodes: [NavigationNode]) -> [NavigationNode] {
                nodes.compactMap { node in
                    switch node {
                    case .document(let note): return ids.contains(note.id) ? nil : node
                    case .folder(var folder):
                        folder.children = keep(folder.children)
                        return .folder(folder)
                    }
                }
            }
            return NavigationResponse(items: keep(navigation.items), recent: navigation.recent.filter { !ids.contains($0.id) })
        }

        func sent(_ prefix: String) -> [String] { requests.withLock { $0.filter { $0.hasPrefix(prefix) } } }
    }

    private func makeModel(_ backend: Backend) -> (AppModel, FindingStub) {
        let stub = backend.start()
        let model = AppModel(api: stub.api)
        model.connectsOnAppear = false
        model.navigation = KindsTests.navigation
        model.listDefaults = UserDefaults(suiteName: "trash-links-\(UUID().uuidString)")!
        return (model, stub)
    }

    nonisolated static func backlink(from document: String, title: String, block: String, text: String, label: String) -> Backlink {
        Backlink(sourceBlockId: block, sourceDocumentId: document, sourceDocumentTitle: title, sourceText: text,
                 label: label, targetBlockId: nil)
    }

    // MARK: 1. The kind list

    /// The owner's report: a trashed note stayed on its kind's page. Every list (the kind
    /// list, its count, All Notes, Recent, the folder) loses it at once; the kind's sidebar
    /// entry goes with its last note; restoring brings it all back.
    @Test func aTrashedNoteLeavesItsKindListAndCountAndComesBackWhenRestored() async throws {
        let backend = Backend()
        let (model, stub) = makeModel(backend)
        defer { withExtendedLifetime(stub) {} }
        model.scope = .kind(name: "Book")
        let cache = NoteListCache()
        func listed() -> Set<String> {
            Set(cache.list(scope: model.scope, navigation: model.navigation, sort: .edited, grouped: true).orderedIds)
        }
        func bookCount() -> Int? { NoteListing.kinds(model.navigation).first { $0.id == "book" }?.count }
        #expect(listed() == ["n2", "n8"])
        #expect(bookCount() == 2)

        model.open(noteId: "n2")
        await model.trashNote(id: "n2")
        #expect(listed() == ["n8"])
        #expect(bookCount() == 1)
        for scope in [LibraryScope.all, .recent, .folder(id: "reading")] {
            #expect(!NoteListing.notes(in: scope, navigation: model.navigation).contains { $0.id == "n2" })
        }
        #expect(model.openNoteId == "n8")  // its neighbour in the kind list

        await model.trashNote(id: "n8")
        #expect(listed().isEmpty)
        #expect(bookCount() == nil)  // no Book entry in the Kinds section any more

        await model.restore(trashedId: "n8", announce: false)
        #expect(listed() == ["n8"])
        #expect(bookCount() == 1)
        #expect(model.library.trashedNoteIds == ["n2"])
    }

    // MARK: 2. Active search results, the inspector, Ask

    @Test func aTrashedNotesSearchResultsGoAtOnceWithoutSearchingAgain() async {
        let stub = FindingStub { _ in .json(PerfData.passages(4)) }  // documents d0…d3
        let api = stub.api
        let controller = SearchController(debounce: .zero)
        controller.update(query: "ryokan") { try await api.search($0) }
        await eventually { controller.resultsQuery == "ryokan" }
        #expect(controller.selection == .result("b0"))

        controller.drop(documentIds: ["d0", "d2"])
        #expect(controller.results.map(\.documentId) == ["d1", "d3"])
        #expect(controller.selection == .result("b1"))  // the highlight moved off the trashed one
        #expect(stub.count("/api/unified-search") == 1)

        // Typing the same words again later doesn't bring them back from the recent answers.
        controller.update(query: "ryokanx") { try await api.search($0) }
        await eventually { controller.resultsQuery == "ryokanx" }
        #expect(!controller.results.contains { $0.documentId == "d0" })
        controller.update(query: "ryokan") { try await api.search($0) }
        await eventually { controller.resultsQuery == "ryokan" }
        #expect(controller.results.map(\.documentId) == ["d1", "d3"])
    }

    @Test func theInspectorDropsATrashedNoteFromRelatedBacklinksAndSeenBefore() async {
        let stub = FindingStub { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/backlinks") {
                return .json([TrashLinksTests.backlink(from: "x-n0", title: "A", block: "b", text: "t", label: "")])
            }
            if path.hasSuffix("/related") {
                if request.url?.query?.contains("block_id") == true { return .json(PerfData.related("x", count: 2)) }
                return .json(PerfData.related("x", count: 3))
            }
            return FindingStub.Reply(body: Data("{}".utf8))
        }
        let inspector = InspectorModel(seenDebounce: .zero, infoDebounce: .zero)
        inspector.show(noteId: "open", revision: "1", fallback: NoteInfo(), api: stub.api)
        await eventually { inspector.related.count == 3 && inspector.backlinks.count == 1 }
        inspector.focus(blockId: "blk", version: 1, api: stub.api)
        await eventually { inspector.seenBefore.count == 2 }

        inspector.drop(documentIds: ["x-n0"])
        #expect(inspector.related.map(\.note.id) == ["x-n1", "x-n2"])
        #expect(inspector.backlinks.isEmpty)
        #expect(inspector.seenBefore.map(\.note.id) == ["x-n1"])
    }

    // MARK: 3. Confirm when other notes link to it

    @Test func aNoteNothingLinksToGoesToTheTrashAtOnce() async {
        let backend = Backend()
        let (model, stub) = makeModel(backend)
        defer { withExtendedLifetime(stub) {} }
        await model.trashNote(id: "n5")
        #expect(model.pendingTrash == nil)
        #expect(backend.sent("DELETE") == ["DELETE /api/block-documents/n5"])
        #expect(model.toast?.actionLabel == "Undo")
    }

    @Test func aLinkedNoteAsksFirstAndCancelLeavesIt() async throws {
        let backend = Backend(backlinks: ["n2": [
            Self.backlink(from: "n1", title: "Kyoto trip", block: "b1", text: "Day one\nWatch Reading notes again", label: "Reading notes"),
            Self.backlink(from: "n1", title: "Kyoto trip", block: "b2", text: "Also Reading notes", label: "Reading notes"),
            Self.backlink(from: "n4", title: "Sourdough", block: "b3", text: "From Reading notes", label: "Reading notes"),
            // A link inside the note itself isn't another note.
            Self.backlink(from: "n2", title: "Reading notes", block: "b4", text: "see Reading notes", label: "Reading notes"),
        ]])
        let (model, stub) = makeModel(backend)
        defer { withExtendedLifetime(stub) {} }
        await model.trashNote(id: "n2")
        let sheet = try #require(model.pendingTrash)
        #expect(backend.sent("DELETE").isEmpty)  // nothing trashed yet
        let title = NoteListing.displayTitle(try #require(model.openNoteTitle("n2")))
        #expect(sheet.heading == "“\(title)” is linked from 2 notes")
        #expect(sheet.linkingNotes.map(\.documentId) == ["n1", "n4"])
        #expect(sheet.linkingNotes[0].line == "Watch Reading notes again")  // the line with the link
        #expect(sheet.linkingNotes[0].blockId == "b1")
        let highlighted = TrashConfirmation.highlighted(sheet.linkingNotes[0].line, label: "Reading notes")
        // The link's words are a run of their own (styled), between the plain text around them.
        #expect(highlighted.runs.map { String(highlighted[$0.range].characters) } == ["Watch ", "Reading notes", " again"])

        // Cancel: the sheet goes, the note stays.
        model.pendingTrash = nil
        #expect(NoteListing.allDocuments(in: model.navigation.items).contains { $0.id == "n2" })
    }

    @Test func removeLinksAndMoveToTrashIsOneUndo() async throws {
        let backend = Backend(backlinks: ["n2": [
            Self.backlink(from: "n1", title: "Kyoto trip", block: "b1", text: "Watch Reading notes", label: "Reading notes"),
        ]])
        let (model, stub) = makeModel(backend)
        defer { withExtendedLifetime(stub) {} }
        let undo = UndoManager()
        model.undoManager = undo
        await model.trashNote(id: "n2")
        #expect(model.pendingTrash != nil)
        model.pendingTrash = nil
        await model.moveToTrash(id: "n2", removeLinks: true)
        #expect(backend.sent("DELETE") == ["DELETE /api/block-documents/n2?remove_links=true"])
        #expect(!NoteListing.allDocuments(in: model.navigation.items).contains { $0.id == "n2" })
        #expect(undo.undoActionName == "Move to Trash")

        // One Undo: the note back (the server puts the links back with it).
        undo.undo()
        try await waitUntil { backend.sent("POST /api/trash/n2/restore").count == 1 }
        try await waitUntil { NoteListing.allDocuments(in: model.navigation.items).contains { $0.id == "n2" } }
        // Redo trashes it the same way again, without asking.
        try await waitUntil { undo.canRedo }
        undo.redo()
        try await waitUntil { backend.sent("DELETE").count == 2 }
        #expect(backend.sent("DELETE").last == "DELETE /api/block-documents/n2?remove_links=true")
        #expect(model.pendingTrash == nil)
    }

    @Test func moveToTrashFromTheSheetKeepsTheLinks() async {
        let backend = Backend(backlinks: ["n2": [
            Self.backlink(from: "n1", title: "Kyoto trip", block: "b1", text: "Watch Reading notes", label: "Reading notes"),
        ]])
        let (model, stub) = makeModel(backend)
        defer { withExtendedLifetime(stub) {} }
        await model.moveToTrash(id: "n2", removeLinks: false)
        #expect(backend.sent("DELETE") == ["DELETE /api/block-documents/n2"])
    }

    // MARK: 4. A link to a trashed note

    @Test func aLinkToATrashedNoteIsCrossedOutAndOffersToRestore() throws {
        let controller = BlockEditorController(baseURL: URL(string: "http://127.0.0.1:9")!)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = controller.scrollView
        defer { window.close() }
        controller.context.adoptResolvedLinks(ResolvedLinks(documents: [
            "N1": .init(title: "Battlefield 6", trashed: true), "N2": .init(title: "Packing list"),
        ]))
        controller.load([EditorBlock(id: "a", runs: [
            InlineRun("See "), .atomic(NoteLinks.documentNode(id: "N1")), InlineRun(" and "),
            .atomic(NoteLinks.documentNode(id: "N2")),
        ])])
        window.makeFirstResponder(controller.textView)
        let storage = controller.storage
        // Its title, not "Untitled" (the server used to leave trashed targets out).
        #expect(storage.string == "See Battlefield 6 and Packing list\n")
        #expect(storage.attribute(.strikethroughStyle, at: 5, effectiveRange: nil) != nil)
        #expect(storage.attribute(.toolTip, at: 5, effectiveRange: nil) as? String == "In Trash")
        #expect(storage.attribute(.strikethroughStyle, at: 23, effectiveRange: nil) == nil)
        // Restyled after an edit, it stays crossed out.
        controller.textView.insertText("!", replacementRange: NSRange(location: 0, length: 0))
        #expect(storage.attribute(.strikethroughStyle, at: 6, effectiveRange: nil) != nil)

        // Clicking it offers to restore it; a live link opens its note.
        let model = AppModel(api: APIClient(baseURL: URL(string: "http://127.0.0.1:9")!))
        model.connectsOnAppear = false
        model.followNoteLink(to: "N1", inTrash: controller.context.trashedTargets.contains("N1"), title: "Battlefield 6")
        #expect(model.trashedLink == TrashedLink(id: "N1", title: "Battlefield 6"))
        #expect(model.openNoteId == nil)
        model.trashedLink = nil
        model.followNoteLink(to: "N2", inTrash: controller.context.trashedTargets.contains("N2"), title: "Packing list")
        #expect(model.openNoteId == "N2")
        // Once restored, the server answers it without `trashed`: a plain link again.
        controller.context.adoptResolvedLinks(ResolvedLinks(documents: ["N1": .init(title: "Battlefield 6")]))
        #expect(!controller.context.trashedTargets.contains("N1"))
    }

    @Test func resolvedLinksDecodeTheTrashedMark() throws {
        let json = Data(#"{"documents": {"a": {"title": "A", "trashed": true}, "b": {"title": "B"}}, "blocks": {"c": {"text": "C", "trashed": true}}}"#.utf8)
        let links = try JSONDecoder().decode(ResolvedLinks.self, from: json)
        #expect(links.documents["a"]?.trashed == true)
        #expect(links.documents["b"]?.trashed == nil)
        #expect(links.blocks["c"]?.trashed == true)
    }
}
