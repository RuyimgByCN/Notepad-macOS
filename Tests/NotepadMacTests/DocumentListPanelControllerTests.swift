import AppKit
import NotepadMacCore
import Testing
@testable import NotepadMac

@Test func documentListItemUsesFilePathWhenAvailable() {
    let item = DocumentListItem(
        title: "notes.md",
        detail: DocumentListItem.detailText(forPath: "/tmp/project/notes.md", unsavedFallback: "Unsaved document"),
        isActive: false
    )

    #expect(item.detail == "/tmp/project/notes.md")
}

@Test func documentListItemUsesUnsavedFallbackWhenPathMissing() {
    let item = DocumentListItem(
        title: "Untitled",
        detail: DocumentListItem.detailText(forPath: nil, unsavedFallback: "Unsaved document"),
        isActive: true
    )

    #expect(item.detail == "Unsaved document")
    #expect(item.isActive == true)
}

@MainActor
@Test func documentListTitleCellsReserveSpaceForDocumentIcon() {
    let cleanItem = DocumentListItem(
        title: "notes.md",
        detail: "/tmp/project/notes.md",
        isActive: true
    )
    let dirtyItem = DocumentListItem(
        title: "notes.md",
        detail: "/tmp/project/notes.md",
        isActive: true,
        isDirty: true
    )

    #expect(DocumentListPanelController.titleColumnInitialWidth == 200)
    #expect(DocumentListPanelController.titleText(for: cleanItem) == "notes.md")
    #expect(DocumentListPanelController.titleText(for: dirtyItem) == "● notes.md")
    #expect(cleanItem.status.symbolName == "doc.text")
    #expect(dirtyItem.status.symbolName == "doc.badge.ellipsis")
}

@MainActor
@Test func documentListFollowsActiveDocumentAndPreservesSelectionAcrossReorders() throws {
    _ = NSApplication.shared
    let panel = DocumentListPanelController()
    let window = try #require(panel.window)
    let scroll = try #require(window.contentView?.subviews.compactMap { $0 as? NSScrollView }.first)
    let table = try #require(scroll.documentView as? NSTableView)
    let first = NSObject(), second = NSObject(), third = NSObject()
    func item(_ object: NSObject, active: Bool = false, status: DocumentStatus = .saved) -> DocumentListItem {
        DocumentListItem(title: "Untitled", detail: "Unsaved", isActive: active, status: status, representedObject: object)
    }
    let frame = window.frame
    panel.update(items: [item(first, active: true), item(second), item(third)])
    #expect(table.selectedRowIndexes == IndexSet(integer: 0))
    table.selectRowIndexes(IndexSet([0, 1]), byExtendingSelection: false)
    panel.update(items: [item(third), item(first, active: true), item(second)])
    #expect(table.selectedRowIndexes == IndexSet([1, 2]))
    panel.update(items: [item(third), item(first, active: true), item(second, status: .monitoring)])
    #expect(table.selectedRowIndexes == IndexSet([1, 2]))
    panel.update(items: [item(third, active: true), item(first), item(second)])
    #expect(table.selectedRowIndexes == IndexSet(integer: 0))
    #expect(window.frame == frame)
    #expect(!window.isVisible)
}

@MainActor
@Test func documentStatusIconsDistinguishFileLocksEditorLocksAndMonitoring() throws {
    _ = NSApplication.shared
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).txt")
    defer { try? FileManager.default.removeItem(at: url) }
    try "notes".write(to: url, atomically: true, encoding: .utf8)
    let editor = try EditorWindowController(fileURL: url, languageCatalog: .fallback, styleCatalog: .empty)
    defer { editor.closeDocumentTab(); editor.window?.close() }
    #expect(editor.documentStatus == .saved)
    NotificationCenter.default.post(
        name: NSText.didChangeNotification,
        object: editor.editorSurface.notificationObject,
        userInfo: [EditorSurfaceNotificationKey.programmaticTextChange: false]
    )
    #expect(editor.documentStatus == .modified)
    editor.setReadOnly(true)
    #expect(editor.documentStatus == .editorReadOnly)

    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
    defer { try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: url.path) }
    #expect(editor.refreshFileReadOnlyStatus())
    #expect(editor.documentStatus == .fileReadOnly)
    var refreshes = 0
    editor.onDocumentStatusChange = { refreshes += 1 }
    editor.enableMonitoringMode()
    #expect(refreshes == 1)
    #expect(editor.documentStatus == .monitoring)

    let panel = DocumentListPanelController()
    let table = NSTableView()
    for (status, description) in [
        (DocumentStatus.monitoring, "Monitoring file"),
        (.fileReadOnly, "Read-only file"),
        (.editorReadOnly, "Read-only editor")
    ] {
        panel.update(items: [.init(title: "notes", detail: url.path, isActive: true, status: status)])
        let cell = try #require(panel.tableView(table, viewFor: nil, row: 0) as? NSTableCellView)
        #expect(cell.imageView?.image?.accessibilityDescription == description)
    }
    editor.toggleMonitoringMode(nil)
    #expect(refreshes == 2)
    #expect(editor.documentStatus == .fileReadOnly)
}
