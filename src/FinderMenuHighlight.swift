#if canImport(Sparkle)
import AppKit
import FinderSync

// Finder draws the image supplied by Finder Sync as a fixed bitmap. The host can
// paint a white copy in the icon column while Finder owns all menu interaction.
@MainActor
final class FinderMenuHighlight: NSObject {
    static let shared = FinderMenuHighlight()
    private var observer: AXObserver?
    private var pid: pid_t?
    private var panel: NSPanel?
    private var openMenus: [AXUIElement] = []

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                      NSWorkspace.didActivateApplicationNotification] {
            center.addObserver(self, selector: #selector(applicationChanged), name: event, object: nil)
        }
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first {
            attach(to: finder.processIdentifier)
        }
    }

    @objc private func applicationChanged(_ notification: Notification) {
        guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        if notification.name == NSWorkspace.didActivateApplicationNotification { panel?.orderOut(nil) }
        guard app.bundleIdentifier == "com.apple.finder" else { return }
        if notification.name == NSWorkspace.didTerminateApplicationNotification {
            if pid == app.processIdentifier { detach() }
        } else {
            attach(to: app.processIdentifier)
        }
    }

    private func detach() {
        panel?.orderOut(nil)
        openMenus.removeAll()
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        pid = nil
    }

    private func attach(to process: pid_t) {
        guard process != pid, AXIsProcessTrusted() else { return }
        detach()
        var candidate: AXObserver?
        let result = AXObserverCreate(process, { observer, element, name, _ in
            MainActor.assumeIsolated { FinderMenuHighlight.shared.receive(observer, element, name as String) }
        }, &candidate)
        guard result == .success, let candidate else { return }
        let app = AXUIElementCreateApplication(process)
        for name in [kAXMenuOpenedNotification, kAXMenuClosedNotification] {
            guard AXObserverAddNotification(candidate, app, name as CFString, nil) == .success else { return }
        }
        observer = candidate
        pid = process
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(candidate), .commonModes)
    }

    private func receive(_ observer: AXObserver, _ menu: AXUIElement, _ name: String) {
        let selection = kAXSelectedChildrenChangedNotification as CFString
        switch name {
        case kAXMenuOpenedNotification:
            // Finder also announces menus without a visible frame. Subscribe
            // only to the displayed menus, never to Finder's file lists.
            guard Self.shouldObserveMenu(for: SettingsController.shared.finder, appearance: NSApp.effectiveAppearance),
                  attribute(menu, kAXSizeAttribute) != nil,
                  AXObserverAddNotification(observer, menu, selection, nil) == .success else { return }
            if parentTitle(of: menu) == nil { openMenus.removeAll() }
            openMenus.append(menu)
        case kAXMenuClosedNotification:
            guard let index = openMenus.firstIndex(where: { CFEqual($0, menu) }) else { return }
            for closing in openMenus[index...] {
                AXObserverRemoveNotification(observer, closing, selection)
            }
            openMenus.removeSubrange(index...)
            panel?.orderOut(nil)
            // Returning with Left doesn't change the parent menu's selection.
            // After a full dismissal there will be no parent left to redraw.
            if let parent = openMenus.last {
                DispatchQueue.main.async {
                    if let current = self.openMenus.last, CFEqual(current, parent) { self.update(current) }
                }
            }
        default:
            update(menu)
        }
    }

    // System Settings can enable the extension without activating Dog. Check once
    // when a menu opens so moving between rows never has to query Finder Sync.
    static func shouldObserveMenu(for finder: FinderService, appearance: NSAppearance,
                                  extensionEnabled: () -> Bool = { FIFinderSyncController.isExtensionEnabled }) -> Bool {
        finder.configurationLoaded && finder.config.icons &&
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua && extensionEnabled()
    }

    private func update(_ menu: AXUIElement) {
        let finder = SettingsController.shared.finder
        guard finder.configurationLoaded, finder.config.icons,
              NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua,
              let selected = attribute(menu, kAXSelectedChildrenAttribute) as? [AXUIElement],
              let item = selected.first,
              attribute(item, kAXIdentifierAttribute) as? String == "executePlugInCommand:",
              let title = attribute(item, kAXTitleAttribute) as? String,
              let icon = finder.config.highlightIcon(for: title, parent: parentTitle(of: menu)),
              let image = icon.highlightedImage, let frame = iconFrame(item) else {
            panel?.orderOut(nil)
            return
        }
        show(image, at: frame)
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private func element(_ item: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(item, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private func parentTitle(of menu: AXUIElement) -> String? {
        guard let parent = element(menu, kAXParentAttribute),
              attribute(parent, kAXRoleAttribute) as? String == kAXMenuItemRole else { return nil }
        return attribute(parent, kAXTitleAttribute) as? String
    }

    private func iconFrame(_ item: AXUIElement) -> CGRect? {
        guard let value = attribute(item, "AXFrame"), CFGetTypeID(value) == AXValueGetTypeID(),
              let screen = NSScreen.screens.first else { return nil }
        var row = CGRect.zero
        guard AXValueGetValue(value as! AXValue, .cgRect, &row) else { return nil }
        return Self.iconFrame(in: row, screenHeight: screen.frame.height,
                              rightToLeft: NSApp.userInterfaceLayoutDirection == .rightToLeft)
    }

    // AX reports the entire row in global top-left coordinates. Only use the
    // measured 24-point menu layout, leaving unfamiliar layouts untouched.
    static func iconFrame(in row: CGRect, screenHeight: CGFloat, rightToLeft: Bool) -> CGRect? {
        guard row.height == 24, row.width >= 44 else { return nil }
        let x = rightToLeft ? row.maxX - 31 : row.minX + 15
        return CGRect(x: x, y: screenHeight - row.midY - 8, width: 16, height: 16)
    }

    private func show(_ image: NSImage, at frame: CGRect) {
        if panel == nil {
            let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.level = .init(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.ignoresMouseEvents = true
            window.hidesOnDeactivate = false
            window.animationBehavior = .none
            window.setAccessibilityElement(false)
            panel = window
        }
        panel?.contentView = NSImageView(image: image)
        panel?.setFrame(frame, display: true)
        panel?.orderFrontRegardless()
    }
}
#endif
