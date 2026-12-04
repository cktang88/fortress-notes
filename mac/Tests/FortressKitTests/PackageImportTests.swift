import Foundation
import Testing

@testable import FortressKit

/// File ▸ Import ▸ Notes Package (.zip)…: a package another app wrote (twitter-bookmarks)
/// goes through the same import, worded and labelled as what it is, not as OneNote.
@MainActor
@Suite struct PackageImportTests {
    @Test func aPackageMustBeAZip() throws {
        let importer = OneNoteImporter()
        importer.isPackage = true
        let directory = FileManager.default.temporaryDirectory.appending(path: "package-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let zip = directory.appending(path: "x-bookmarks.fortress.zip")
        let one = directory.appending(path: "Notebook.one")
        try Data("PK".utf8).write(to: zip)
        try Data("x".utf8).write(to: one)
        #expect(!importer.choose(one))
        #expect(importer.fileProblem?.contains("notes package") == true)
        #expect(importer.choose(zip))
        #expect(importer.fileProblem == nil && importer.file == zip && importer.source == .file)
        #expect(importer.fileName == "x-bookmarks.fortress.zip")
    }

    @Test func showingEitherImportSetsItsMode() {
        let stub = FindingStub { _ in FindingStub.Reply(body: Data("{}".utf8)) }
        let model = AppModel(api: stub.api)
        model.connectsOnAppear = false
        model.showPackageImport()
        #expect(model.oneNoteImport.isPackage && model.oneNoteImport.source == .file)
        #expect(model.isOneNoteImportShown)
        model.isOneNoteImportShown = false
        model.showOneNoteImport()
        #expect(!model.oneNoteImport.isPackage)
    }

    @Test func notesAreLabelledWithTheAppThatMadeThePackage() throws {
        func info(_ json: String) throws -> NoteInfo {
            NoteInfo(try JSONDecoder().decode(DocumentInfo.self, from: Data(json.utf8)))
        }
        let named = try info(#"{"id": "a", "title": "T", "source": "package_import", "source_app": "twitter-bookmarks"}"#)
        #expect(named.sourceLabel == "Imported from twitter-bookmarks")
        let unnamed = try info(#"{"id": "a", "title": "T", "source": "package_import"}"#)
        #expect(unnamed.sourceLabel == "Imported from a package")
        let onenote = try info(#"{"id": "a", "title": "T", "source": "onenote_import", "source_app": null}"#)
        #expect(onenote.sourceLabel == "Imported from OneNote")
    }

    @Test func aPackageReportNamesWhatWasImported() {
        let created = OneNoteImportResult(notebooks: [.init(name: "X Bookmarks", pagesCreated: 47)])
        #expect(OneNoteImport.packageHeadline(created) == "Imported “X Bookmarks”")
        let same = OneNoteImportResult(notebooks: [.init(name: "X Bookmarks", pagesUnchanged: 47)])
        #expect(OneNoteImport.packageHeadline(same) == "“X Bookmarks” is already up to date")
        #expect(OneNoteImport.packageHeadline(OneNoteImportResult(notebooks: [])) == "Nothing was imported")
    }
}
