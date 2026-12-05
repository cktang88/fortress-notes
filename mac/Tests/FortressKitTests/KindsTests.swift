import Foundation
import Synchronization
import Testing

@testable import FortressKit

/// Kinds: what a note is (Book, Restaurant…), across folders (backend/app/kinds.py).
@MainActor
@Suite struct KindsTests {
    /// The fixture library with some kinds: two books in different folders (one spelled
    /// "book"), a restaurant.
    static var navigation: NavigationResponse {
        var nav = ShellFixtures.navigation
        func give(_ id: String, _ kinds: [String]) {
            nav.items = nav.items.map { node in Self.setting(id, kinds, in: node) }
        }
        give("n2", ["Book"])  // Reading notes (folder: reading)
        give("n8", ["book", "Gift Idea"])  // Gift ideas (no folder)
        give("n1", ["Restaurant", "Place to Visit"])  // Kyoto trip (folder: travel)
        return nav
    }

    static func setting(_ id: String, _ kinds: [String], in node: NavigationNode) -> NavigationNode {
        switch node {
        case .document(var document):
            if document.id == id { document.kinds = kinds }
            return .document(document)
        case .folder(var folder):
            folder.children = folder.children.map { setting(id, kinds, in: $0) }
            return .folder(folder)
        }
    }

    @Test func decodesKindsAndPayloadsFromBeforeKinds() throws {
        let withKinds = Data("""
            {"items": [{"kind": "document", "id": "a", "title": "A", "updated_at": "", "created_at": "",
                        "snippet": "", "folder_id": null, "position": 0, "kinds": ["Book"]}], "recent": []}
            """.utf8)
        let without = Data("""
            {"items": [{"kind": "document", "id": "a", "title": "A", "updated_at": "", "created_at": "",
                        "snippet": "", "folder_id": null, "position": 0}], "recent": []}
            """.utf8)
        let a = try JSONDecoder().decode(NavigationResponse.self, from: withKinds)
        let b = try JSONDecoder().decode(NavigationResponse.self, from: without)
        #expect(NoteListing.allDocuments(in: a.items).first?.kinds == ["Book"])
        #expect(NoteListing.allDocuments(in: b.items).first?.kinds == nil)
        #expect(NoteListing.kinds(b).isEmpty)  // no Kinds section for a library without them
    }

    @Test func countsKindsAcrossFoldersCaseInsensitively() {
        let kinds = NoteListing.kinds(Self.navigation)
        #expect(kinds.first == KindCount(name: "Book", count: 2) || kinds.first == KindCount(name: "book", count: 2))
        #expect(Set(kinds.map(\.name.localizedLowercase)) == ["book", "gift idea", "restaurant", "place to visit"])
        #expect(kinds.dropFirst().allSatisfy { $0.count == 1 })
    }

    @Test func aKindScopeListsItsNotesWhateverTheirFolder() {
        let books = NoteListing.notes(in: .kind(name: "BOOK"), navigation: Self.navigation)
        #expect(Set(books.map(\.id)) == ["n2", "n8"])
        #expect(Set(books.map(\.folderId)) == ["reading", nil])
        #expect(NoteListing.notes(in: .kind(name: "Recipe"), navigation: Self.navigation).isEmpty)
    }

    @Test func aKindScopeIsRememberedLikeAFolder() {
        for scope in [LibraryScope.kind(name: "Place to Visit"), .folder(id: "travel"), .all, .recent, .trash] {
            #expect(LibraryScope(storageKey: scope.storageKey) == scope)
        }
    }

    /// The tree encodes as the server sends it (stubs answer with an encoded tree).
    @Test func navigationRoundTripsThroughJSON() throws {
        let data = try JSONEncoder().encode(Self.navigation)
        let decoded = try JSONDecoder().decode(NavigationResponse.self, from: data)
        #expect(NoteListing.allDocuments(in: decoded.items).map(\.id) == NoteListing.allDocuments(in: Self.navigation.items).map(\.id))
        #expect(NoteListing.folders(in: decoded.items).map(\.folder.id) == NoteListing.folders(in: Self.navigation.items).map(\.folder.id))
        #expect(NoteListing.kinds(decoded) == NoteListing.kinds(Self.navigation))
    }

    @Test func togglingAddsAtTheEndAndRemovesAnySpelling() {
        #expect(NoteListing.toggling("Book", in: ["Restaurant"]) == ["Restaurant", "Book"])
        #expect(NoteListing.toggling("book", in: ["Restaurant", "Book"]) == ["Restaurant"])
        #expect(NoteListing.toggling("  Gift   Idea ", in: []) == ["Gift Idea"])
        #expect(NoteListing.toggling("   ", in: ["Book"]) == ["Book"])
        #expect(NoteListing.kindSymbol("Restaurant") == "fork.knife")
        #expect(NoteListing.kindSymbol("Wine") == "tag")
    }

    @Test func togglingAKindSendsTheNotesKindsAndShowsTheServersAnswer() async throws {
        let sent = Mutex<[(method: String, body: String)]>([])
        let stub = FindingStub { request in
            var body = request.httpBody ?? Data()
            if body.isEmpty, let stream = request.httpBodyStream {
                stream.open()
                defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while stream.hasBytesAvailable {
                    let count = stream.read(&buffer, maxLength: buffer.count)
                    if count <= 0 { break }
                    body.append(buffer, count: count)
                }
            }
            let path = request.url?.path ?? ""
            sent.withLock { $0.append((request.httpMethod ?? "", path + " " + String(decoding: body, as: UTF8.self))) }
            if request.httpMethod == "PATCH" {
                return FindingStub.Reply(body: Data("""
                    {"id": "n5", "title": "Packing list", "created_at": "", "updated_at": "", "revision": 1,
                     "title_auto": false, "kinds": ["Product"], "resolved_links": {}, "children": []}
                    """.utf8))
            }
            return FindingStub.Reply(body: Data(#"{"items": [], "recent": []}"#.utf8))
        }
        let model = AppModel(api: stub.api)
        model.connectsOnAppear = false
        model.navigation = ShellFixtures.navigation
        await model.toggleKind("Product", for: "n5")
        let requests = sent.withLock { $0 }
        let patch = try #require(requests.first { $0.method == "PATCH" })
        #expect(patch.body.contains("/api/block-documents/n5"))
        #expect(patch.body.contains("\"kinds\":[\"Product\"]"))
        // The library is reloaded from the server afterwards (its kinds come from there).
        #expect(requests.contains { $0.method == "GET" && $0.body.contains("/api/navigation") })

        // Setting the kinds a note already has sends nothing.
        let count = requests.count
        model.navigation = Self.navigation
        await model.setKinds(["Book"], for: "n2")
        #expect(sent.withLock { $0.count } == count)
    }

    @Test func theScopeTitleIsTheKindsName() {
        let stub = FindingStub { _ in FindingStub.Reply(body: Data("{}".utf8)) }
        let model = AppModel(api: stub.api)
        model.connectsOnAppear = false
        model.navigation = Self.navigation
        model.scope = .kind(name: "restaurant")
        #expect(model.scopeTitle == "Restaurant")
    }
}
