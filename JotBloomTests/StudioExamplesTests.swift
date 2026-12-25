#if DEBUG
import Foundation
import XCTest
@testable import JotBloomCore

final class StudioExamplesTests: XCTestCase {
    func testLabNeverSeedsIntoThePolishOrReleaseWorkspace() async throws {
        let root = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(root) }
        let installed = try await PreviewWorkspace.lab.installExamplesIfNew(in: root)
        XCTAssertTrue(installed)
        let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(contents, [PreviewWorkspace.lab.rawValue])
        let installedAgain = try await PreviewWorkspace.lab.installExamplesIfNew(in: root)
        XCTAssertFalse(installedAgain)
    }

    func testPolishIsAFirstLaunchOnlyLocalLibrary() async throws {
        let support = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(support) }
        let workspace = PreviewWorkspace.polish
        let installed = try await workspace.installExamplesIfNew(in: support)
        XCTAssertTrue(installed)
        let url = try workspace.prepare(in: support)
        let store = try JotBloomStore(dataDirectoryURL: url, requireExisting: true)
        defer { store.close() }
        let clips = try store.listClipboardItemsSynchronously()
        XCTAssertEqual(clips.count, 20)
        XCTAssertEqual(clips.filter { $0.contentType == .link }.count, 4)
        let images = clips.filter { $0.contentType == .image }
        XCTAssertEqual(images.count, 2)
        let assets = try ClipboardAssetStore(dataDirectoryURL: url)
        for item in images {
            let png = try assets.readData(fileName: XCTUnwrap(item.imageFileName))
            let thumbnail = try assets.readData(fileName: XCTUnwrap(item.thumbnailFileName))
            XCTAssertLessThan(thumbnail.count, png.count)
            XCTAssertEqual(try SystemClipboardImageNormalizer().normalize(png).sha256, item.imageSHA256)
        }
        let notes = try store.listRecentInspirationsSynchronously()
        XCTAssertEqual(notes.count, 16)
        XCTAssertEqual(Set(notes.map(\.category)), Set(InspirationCategory.allCases))
        let prompts = try await store.listPrompts()
        XCTAssertEqual(prompts.count, 12)
        XCTAssertEqual(prompts.filter(\.isFavorite).count, 4)
        let found = try await store.searchAll(query: "拍摄")
        XCTAssertFalse(found.inspirations.isEmpty)
        XCTAssertFalse(found.prompts.isEmpty)
        XCTAssertFalse(found.clipboard.isEmpty)
        let shelf = try await store.loadFileShelf()
        XCTAssertEqual(shelf.count, 5)
        for file in shelf {
            let resolved = try file.resolved()
            XCTAssertEqual(resolved.url.deletingLastPathComponent().lastPathComponent, "示例素材")
            XCTAssertEqual(resolved.url.deletingLastPathComponent().deletingLastPathComponent().path,
                           url.resolvingSymlinksInPath().path)
        }
        let current = try await store.chatPage()
        XCTAssertTrue(current.turns.isEmpty)
        let history = try await store.chatSessions()
        XCTAssertEqual(history.count, 6)
        XCTAssertGreaterThan(try XCTUnwrap(history.first).timestamp, try XCTUnwrap(history.last).timestamp)
        for thread in history {
            try await store.selectChat(thread.id)
            let page = try await store.chatPage()
            XCTAssertEqual(page.turns.count, 2)
            XCTAssertTrue(page.turns.allSatisfy { $0.status == .complete && !$0.answer.isEmpty })
        }
        let tasks = try await store.assistantTasks()
        XCTAssertEqual(tasks.count, 2)
        XCTAssertTrue(tasks.allSatisfy { $0.status == .completed })
        _ = try await store.deleteInspiration(id: XCTUnwrap(notes.first).id)
        for prompt in prompts { _ = try await store.deletePrompt(id: prompt.id) }
        _ = try await store.saveExternalInspiration("我自己的笔记", timestampUTCms: Int64.max / 2)
        store.close()

        let reinstalled = try await workspace.installExamplesIfNew(in: support)
        XCTAssertFalse(reinstalled)
        let reopened = try JotBloomStore(dataDirectoryURL: url, requireExisting: true)
        defer { reopened.close() }
        let remaining = try await reopened.listPrompts()
        let library = try reopened.listRecentInspirationsSynchronously()
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertTrue(library.contains { $0.body == "我自己的笔记" })
        XCTAssertFalse(library.contains { $0.id == notes.first?.id })
    }

    func testExamplesRefuseOtherEditionsAndNeverPopulateExistingDatabases() async throws {
        let support = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(support) }
        for workspace in PreviewWorkspace.allCases where ![.polish, .lab].contains(workspace) {
            do {
                _ = try await workspace.installExamplesIfNew(in: support)
                XCTFail("Unexpected example installation in \(workspace.rawValue)")
            } catch SettingsError.unavailableDirectory {}
        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: support.path).isEmpty)
        let root = try PreviewWorkspace.polish.prepare(in: support)
        let existing = try JotBloomStore(dataDirectoryURL: root)
        existing.close()
        let bytes = try Data(contentsOf: existing.databaseURL)
        let installed = try await PreviewWorkspace.polish.installExamplesIfNew(in: support)
        XCTAssertFalse(installed)
        XCTAssertEqual(try Data(contentsOf: existing.databaseURL), bytes)
    }

    func testAnUnmarkedFileCannotBeOverwritten() async throws {
        let support = try TestTemporaryDirectory.make()
        defer { TestTemporaryDirectory.remove(support) }
        let destination = support.appendingPathComponent(PreviewWorkspace.polish.rawValue)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let db = destination.appendingPathComponent(DataDirectoryResolver.databaseFileName)
        let bytes = Data("unrelated".utf8)
        try bytes.write(to: db)
        do {
            _ = try await PreviewWorkspace.polish.installExamplesIfNew(in: support)
            XCTFail("Unmarked store was accepted")
        } catch SettingsError.unavailableDirectory {}
        XCTAssertEqual(try Data(contentsOf: db), bytes)
    }
}
#endif
