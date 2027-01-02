import AppKit
import IOKit.pwr_mgt

// Exercise the installed view in AppKit's tracking loop. Events stay inside
// the test application and go through the same menu dispatch as user input.
@MainActor
func checkKeepAwakeMenu(_ settings: SettingsController, keypad: Bool = false) {
    // The suite pumps RunLoop without NSApp.run(). Dispatch pending window
    // events before starting tracking so they can't interrupt the menu.
    while let event = NSApp.nextEvent(matching: .appKitDefined, until: .distantPast, inMode: .default, dequeue: true) {
        NSApp.sendEvent(event)
    }

    let menu = settings.statusItem!.menu!
    let item = menu.item(withTitle: "保持唤醒")!
    let row = item.view as! KeepAwakeMenuView
    let model = settings.keepAwake
    let initial = model.isEnabled
    precondition(menu.delegate === row && !row.rootView.highlighted)

    enum Step { case click, select, moveDown, moveUp, space, repeatSpace, done }
    var step = Step.click
    let deadline = Date().addingTimeInterval(2)

    @MainActor func drive() {
        guard Date() < deadline else {
            menu.cancelTrackingWithoutAnimation()
            fatalError("Timed out in keep-awake menu at \(step)")
        }
        guard step != .done, let window = row.window else { return }
        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                        context: nil, characters: characters, charactersIgnoringModifiers: characters,
                                        isARepeat: repeatKey, keyCode: code)!
            NSApp.postEvent(event, atStart: true)
        }
        if step == .click {
            let point = row.convert(NSPoint(x: row.bounds.maxX - 25, y: row.bounds.midY), to: nil)
            // Push in reverse order so mouseDown is dispatched first.
            for type in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                NSApp.postEvent(event, atStart: true)
            }
            step = .select
            return
        }
        if step == .select && model.isEnabled == initial { return }
        precondition(row.rootView.highlighted == (menu.highlightedItem === item), "Menu highlight is out of sync")
        if menu.highlightedItem == nil {
            key(125, "\u{f701}", [.function, .numericPad])
            return
        }
        if menu.highlightedItem !== item {
            if step == .moveDown { step = .moveUp }
            key(126, "\u{f700}", [.function, .numericPad])
            return
        }
        switch step {
        case .select, .moveDown:
            precondition(model.isEnabled != initial, "Clicking the menu switch did not toggle it")
            step = .moveDown
            key(125, "\u{f701}", [.function, .numericPad])
        case .moveUp:
            step = .space
            key(49, " ")
        case .space:
            guard model.isEnabled == initial else { return }
            step = .repeatSpace
            key(49, " ", repeatKey: true)
        case .repeatSpace:
            precondition(model.isEnabled == initial, "Holding Space toggled the switch again")
            step = .done
            if keypad { key(76, "\u{3}", .numericPad) }
            else { key(36, "\r") }
        case .click, .done: break
        }
    }

    let timer = Timer(timeInterval: 0.05, repeats: true) { _ in MainActor.assumeIsolated { drive() } }
    timer.fireDate = Date().addingTimeInterval(0.05)
    RunLoop.main.add(timer, forMode: .eventTracking)
    defer { timer.invalidate() }
    _ = menu.popUp(positioning: nil, at: NSPoint(x: 50, y: 450), in: nil)
    precondition(step == .done && !row.rootView.highlighted)
    precondition(model.isEnabled != initial && model.error == nil, "Enter did not toggle the highlighted item")
}

@MainActor
func checkKeepAwakeFailures() {
    var created = 0, released = 0
    do {
        let model = KeepAwake(create: { id in
            created += 1
            if created == 1 { return kIOReturnError }
            id = 42
            return kIOReturnSuccess
        }, release: { id in
            precondition(id == 42)
            released += 1
            return released == 1 ? kIOReturnError : kIOReturnSuccess
        })
        model.setEnabled(true)
        precondition(!model.isEnabled && model.error != nil)
        model.setEnabled(true)
        model.setEnabled(true)
        precondition(model.isEnabled && model.error == nil && created == 2)
        model.setEnabled(false)
        precondition(model.isEnabled && model.error != nil)
        model.setEnabled(false)
        model.setEnabled(false)
        precondition(!model.isEnabled && model.error == nil && released == 2)
        model.setEnabled(true)
    }
    precondition(created == 3 && released == 3)
}
