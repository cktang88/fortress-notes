import AppKit
import SwiftUI
import Testing

@testable import FortressKit

/// Shell screens with fixture data, in light and dark (artifact "snapshots").
@MainActor
@Suite(.serialized) struct ShellGallerySnapshotTests {
    private func both<V: View>(_ name: String, size: CGSize = CGSize(width: 1000, height: 660), _ view: () -> V) throws {
        try snapshot(view(), named: "shell-\(name)-light", size: size)
        try snapshot(view(), named: "shell-\(name)-dark", size: size, appearance: .darkAqua)
    }

    @Test func library() throws {
        let model = ShellFixtures.model()
        try both("library") { MainWindow().environment(model) }
    }

    @Test func folderWithoutSelection() throws {
        let model = ShellFixtures.model(scope: .folder(id: "work"), openNote: nil)
        try snapshot(MainWindow().environment(model), named: "shell-folder-light")
    }

    @Test func emptyFolder() throws {
        let model = ShellFixtures.model(scope: .folder(id: "meetings"), openNote: nil)
        try snapshot(MainWindow().environment(model), named: "shell-empty-folder-light")
    }

    @Test func trash() throws {
        let model = ShellFixtures.model(scope: .trash, openNote: nil)
        model.selectedTrashId = "t2"
        try both("trash") { MainWindow().environment(model) }
    }

    @Test func undoToast() throws {
        let model = ShellFixtures.model(openNote: "n2")
        model.toast = Toast(message: "“Packing list” moved to Trash", action: .restore(documentId: "n5"))
        try both("toast") { MainWindow().environment(model) }
    }

    @Test func disconnected() throws {
        let model = AppModel(api: APIClient(baseURL: URL(string: "http://127.0.0.1:9")!))
        model.connectsOnAppear = false
        model.isConnected = false
        try both("disconnected") { MainWindow().environment(model) }
    }

    @Test func offlineWithNotes() throws {
        let model = ShellFixtures.model(scope: .recent)
        model.isConnected = false
        try snapshot(MainWindow().environment(model), named: "shell-offline-light")
    }

    /// "“Battlefield 6” is linked from 3 notes" (Remove Links & Move to Trash).
    @Test func trashConfirmationSheet() throws {
        let model = ShellFixtures.model()
        let links = [
            ("n1", "Games I play", "Playing Battlefield 6 with the squad on Fridays"),
            ("n4", "Videos to watch", "Battlefield 6 trailer breakdown"),
            ("n5", "Gift ideas", "Battlefield 6 season pass for Sam"),
        ].map { Backlink(sourceBlockId: "b-\($0.0)", sourceDocumentId: $0.0, sourceDocumentTitle: $0.1,
                         sourceText: $0.2, label: "Battlefield 6", targetBlockId: nil) }
        let confirmation = try #require(TrashConfirmation(noteId: "bf6", title: "Battlefield 6", backlinks: links))
        try both("trash-links", size: CGSize(width: 520, height: 400)) {
            TrashConfirmationSheet(confirmation: confirmation).environment(model)
        }
    }

    @Test func backupsSheet() throws {
        let model = ShellFixtures.model()
        try both("backups", size: CGSize(width: 560, height: 420)) {
            BackupsView(isSheet: true).environment(model).frame(width: 560, height: 420)
        }
    }

    @Test func importSheet() throws {
        let model = ShellFixtures.model()
        let files = ["Kyoto itinerary.md", "Reading list.md", "Recipes/Sourdough.md"].map { URL(fileURLWithPath: "/tmp/\($0)") }
        let request = MarkdownImportRequest(files: files, folderId: "travel")
        try both("import", size: CGSize(width: 480, height: 330)) {
            ImportSheet(request: request).environment(model)
        }
        let result = MarkdownImportResult(
            imported: [.init(name: "a.md", id: "x", title: "A"), .init(name: "b.md", id: "y", title: "B")],
            errors: [.init(name: "Recipes/Sourdough.md", detail: "file is not UTF-8 text")])
        try snapshot(
            ImportSheet(request: request, result: result).environment(model),
            named: "shell-import-done-light", size: CGSize(width: 480, height: 170))
    }

    @Test func settings() throws {
        let model = ShellFixtures.model()
        try both("settings", size: CGSize(width: 560, height: 440)) {
            BackendSettingsView().environment(model).padding(.top, 8)
        }
    }

    /// The Quick Capture shortcut recorder in Settings.
    /// (Reduce Transparency is read-only in the environment, so that look is checked by hand.)
    @Test func quickCaptureShortcutRecorder() throws {
        try both("shortcut-recorder", size: CGSize(width: 560, height: 160)) {
            Form {
                Section("Keyboard Shortcut") { QuickCaptureShortcutRecorder(state: QuickCaptureState()) }
            }
            .formStyle(.grouped)
        }
    }
}
