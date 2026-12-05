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
    }
}
