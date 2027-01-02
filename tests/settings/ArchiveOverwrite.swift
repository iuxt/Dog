import AppKit

@MainActor
func checkArchiveOverwrite(_ outline: ArchiveOutline, in window: NSWindow) {
    let model = outline.model
    waitForUI { model.canEdit && model.selectedEntry?.name == "table.csv" }
    let original = try! Data(contentsOf: model.url)
    let source = model.url.deletingLastPathComponent().appendingPathComponent("table.csv")
    try! Data("updated".utf8).write(to: source)
    model.addDroppedFiles([source], to: "")
    waitForUI { window.attachedSheet != nil && model.pendingOverwrite != nil }
    let sheet = window.attachedSheet!
    waitForUI { settingsButton("覆盖", in: sheet)?.isAccessibilityEnabled?() == true }
    precondition(settingsButton("保留原始压缩包的备份", in: sheet, role: .checkBox) != nil)
    let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: sheet.windowNumber,
                                context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                isARepeat: false, keyCode: 36)!
    sheet.sendEvent(enter)
    waitForUI { window.attachedSheet == nil && model.dialog == nil && model.canEdit }
    precondition(try! Data(contentsOf: model.url) == original)

    // The rename field must turn into the confirmation in the same sheet.
    let entry = model.selectedEntry!
    model.dialog = .rename(entry)
    waitForUI { window.attachedSheet != nil }
    let rename = window.attachedSheet!
    waitForUI { settingsButton("重命名", in: rename) != nil }
    model.edit(.rename(entry, "video.mp4"))
    waitForUI { settingsButton("覆盖", in: rename)?.isAccessibilityEnabled?() == true }
    precondition(window.attachedSheet === rename)
    pressSettingsButton("取消", in: rename)
    waitForUI { window.attachedSheet == nil && model.dialog == nil }
    precondition(try! Data(contentsOf: model.url) == original)
}
