import AppKit
import ApplicationServices
import Carbon.HIToolbox

struct Frame: Codable, Equatable {
    var x: Double, y: Double, w: Double, h: Double
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
    init(_ r: CGRect) { x = r.minX; y = r.minY; w = r.width; h = r.height }
    var valid: Bool { [x, y, w, h].allSatisfy { $0.isFinite } && w > 0 && h > 0 }
    func fitted(to screens: [CGRect]) -> Frame {
        guard valid, let first = screens.first else { return self }
        // Leave windows that fit alone; otherwise keep them wholly reachable.
        if screens.contains(where: { $0.contains(rect) }) { return self }
        func overlap(_ screen: CGRect) -> CGFloat {
            let i = rect.intersection(screen)
            return i.isNull ? 0 : i.width * i.height
        }
        let best = screens.max { overlap($0) < overlap($1) } ?? first
        let screen = overlap(best) > 0 ? best : first
        let width = min(w, screen.width), height = min(h, screen.height)
        return Frame(CGRect(x: max(screen.minX, min(x, screen.maxX - width)),
                            y: max(screen.minY, min(y, screen.maxY - height)),
                            width: width, height: height))
    }
}
struct Layout: Codable {
    let bundle: String
    let frames: [Frame]
}
struct Workspace: Codable {
    var name: String
    var layouts: [Layout]
    var focusBundle: String? = nil
}
struct Store {
    let url: URL
    func read() throws -> [Workspace] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([Workspace].self, from: Data(contentsOf: url))
    }
    func write(_ list: [Workspace]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(list).write(to: url, options: .atomic)
    }
}
func attribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
    var result: CFTypeRef?
    guard AXUIElementCopyAttributeValue(item, key as CFString, &result) == .success else { return nil }
    return result
}
func flag(_ item: AXUIElement, _ key: String) -> Bool {
    attribute(item, key) as? Bool ?? false
}
func windows(for app: NSRunningApplication) -> [AXUIElement] {
    let item = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(item, 0.35)
    let list = attribute(item, kAXWindowsAttribute) as? [AXUIElement] ?? []
    return list.filter {
        (attribute($0, kAXSubroleAttribute) as? String) == kAXStandardWindowSubrole
            && !flag($0, kAXMinimizedAttribute) && !flag($0, "AXFullScreen")
    }
}
func savedFrame(_ w: AXUIElement) -> Frame? {
    guard let rawPosition = attribute(w, kAXPositionAttribute), CFGetTypeID(rawPosition) == AXValueGetTypeID(),
          let rawSize = attribute(w, kAXSizeAttribute), CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }
    let position = unsafeBitCast(rawPosition, to: AXValue.self)
    let size = unsafeBitCast(rawSize, to: AXValue.self)
    var pt = CGPoint.zero, sz = CGSize.zero
    guard AXValueGetValue(position, .cgPoint, &pt),
          AXValueGetValue(size, .cgSize, &sz) else { return nil }
    let frame = Frame(CGRect(origin: pt, size: sz))
    return frame.valid ? frame : nil
}
func apply(_ frame: Frame, to w: AXUIElement) -> Bool {
    var pt = frame.rect.origin, size = frame.rect.size
    guard let pos = AXValueCreate(.cgPoint, &pt), let sz = AXValueCreate(.cgSize, &size) else { return false }
    let first = AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pos)
    let resize = AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, sz)
    let final = AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pos)
    guard (first == .success || final == .success), resize == .success, let actual = savedFrame(w) else { return false }
    return abs(actual.x - frame.x) < 4 && abs(actual.y - frame.y) < 4 &&
           abs(actual.w - frame.w) < 4 && abs(actual.h - frame.h) < 4
}
func screenRects() -> [CGRect] {
    guard let top = NSScreen.screens.first?.frame.maxY else { return [] }
    return NSScreen.screens.map {
        let f = $0.visibleFrame
        return CGRect(x: f.minX, y: top - f.maxY, width: f.width, height: f.height)
    }
}

private let hotkeySignature: OSType = 0x57484252 // WHBR
private let digits: [UInt32] = [18,19,20,21,23,22,26,28,25]
private func hotkeyCallback(_ next: EventHandlerCallRef?, _ event: EventRef?, _ context: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let context else { return OSStatus(eventNotHandledErr) }
    var identifier = EventHotKeyID()
    let result = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &identifier)
    guard result == noErr, identifier.signature == hotkeySignature, identifier.id > 0 else {
        return OSStatus(eventNotHandledErr)
    }
    let owner = Unmanaged<HarborApp>.fromOpaque(context).takeUnretainedValue()
    owner.restore(index: Int(identifier.id - 1))
    return noErr
}

final class HarborApp: NSObject, NSApplicationDelegate {
    private let store = Store(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("WindowHarbor", isDirectory: true).appendingPathComponent("workspaces.json"))
    private var workspaces: [Workspace] = []
    private var loadFailed = false
    private var busy = false
    private var status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private var hotkeys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?
    private var shortcutFailures: Set<Int> = []
    private var message = "Ready"

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let button = status.button {
            button.image = NSImage(systemSymbolName: "macwindow.on.rectangle", accessibilityDescription: "WindowHarbor")
            if button.image == nil { button.title = "WH" }
            button.toolTip = "WindowHarbor"
        }
        do { workspaces = try store.read() }
        catch { loadFailed = true; message = "Could not read layouts. Original file kept." }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotkeyCallback, 1, &spec,
                            Unmanaged.passUnretained(self).toOpaque(), &handler)
        registerHotkeys()
        refresh()
    }
    func applicationWillTerminate(_ n: Notification) {
        for key in hotkeys { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
    }
    private func registerHotkeys() {
        hotkeys.forEach { UnregisterEventHotKey($0) }
        hotkeys = []; shortcutFailures = []
        for index in workspaces.indices.prefix(digits.count) {
            var ref: EventHotKeyRef?
            let keyID = EventHotKeyID(signature: hotkeySignature, id: UInt32(index + 1))
            let result = RegisterEventHotKey(digits[index], UInt32(cmdKey | optionKey | controlKey),
                                             keyID, GetApplicationEventTarget(), 0, &ref)
            if result == noErr, let ref, handler != nil { hotkeys.append(ref) }
            else { if let ref { UnregisterEventHotKey(ref) }; shortcutFailures.insert(index) }
        }
    }
    private func refresh() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func item(_ title: String, _ selector: Selector?, enabled: Bool = true, tag: Int = 0) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: selector, keyEquivalent: "")
            i.target = self; i.isEnabled = enabled; i.tag = tag
            return i
        }
        menu.addItem(item("WindowHarbor", nil, enabled: false))
        menu.addItem(item(message, nil, enabled: false))
        menu.addItem(.separator())
        menu.addItem(item("Save workspace…", #selector(capture), enabled: !busy && !loadFailed))
        if workspaces.isEmpty { menu.addItem(item("No saved workspaces", nil, enabled: false)) }
        let deleteMenu = NSMenu()
        for (i, workspace) in workspaces.enumerated() {
            let hint = i < digits.count && !shortcutFailures.contains(i) ? "   ⌃⌥⌘\(i + 1)" : ""
            menu.addItem(item(workspace.name + hint, #selector(restoreMenu(_:)), enabled: !busy, tag: i))
            deleteMenu.addItem(item(workspace.name, #selector(deleteMenuItem(_:)), enabled: !busy, tag: i))
        }
        if !workspaces.isEmpty {
            let deletion = NSMenuItem(title: "Delete workspace", action: nil, keyEquivalent: "")
            deletion.submenu = deleteMenu
            menu.addItem(deletion)
        }
        menu.addItem(.separator())
        menu.addItem(item("Accessibility Settings…", #selector(accessibility)))
        menu.addItem(item("Quit WindowHarbor", #selector(quit)))
        status.menu = menu
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func accessibility() {
        if !AXIsProcessTrusted() {
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
    private func trusted() -> Bool {
        guard AXIsProcessTrusted() else {
            message = "Enable Accessibility to save or restore layouts."
            refresh()
            accessibility()
            return false
        }
        return true
    }
    private func persist(_ replacement: [Workspace]) {
        do {
            try store.write(replacement)
            workspaces = replacement
            registerHotkeys()
        } catch { message = "Could not save layouts. No changes made." }
        refresh()
    }
    @objc private func capture() {
        guard !busy, !loadFailed, trusted() else { return }
        busy = true
        defer { busy = false; refresh() }
        let focused = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let snapshot = NSWorkspace.shared.runningApplications.compactMap { app -> (String, Layout)? in
            guard app.activationPolicy == .regular, !app.isHidden,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  let bundle = app.bundleIdentifier else { return nil }
            let frames = windows(for: app).compactMap(savedFrame)
            return frames.isEmpty ? nil : (app.localizedName ?? bundle, Layout(bundle: bundle, frames: frames))
        }.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
        guard !snapshot.isEmpty else { message = "No supported open windows found."; refresh(); return }
        let alert = NSAlert()
        alert.messageText = "Save workspace"
        alert.informativeText = "Choose the apps to include. Only app identifiers and window geometry are saved."
        let listHeight = min(7, snapshot.count) * 24
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: listHeight + 34))
        let field = NSTextField(string: "")
        field.placeholderString = "e.g. Writing"
        field.frame = NSRect(x: 0, y: listHeight + 8, width: 300, height: 24)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: listHeight))
        scroll.hasVerticalScroller = snapshot.count > 7
        let doc = NSView(frame: NSRect(x: 0, y: 0, width: 281, height: snapshot.count * 24))
        let checks = snapshot.enumerated().map { index, entry in
            let checkbox = NSButton(checkboxWithTitle: "\(entry.0) (\(entry.1.frames.count))", target: nil, action: nil)
            checkbox.state = .on
            checkbox.frame = NSRect(x: 0, y: (snapshot.count - index - 1) * 24, width: 275, height: 24)
            doc.addSubview(checkbox)
            return checkbox
        }
        scroll.documentView = doc
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.bounds.height - scroll.contentView.bounds.height)))
        container.addSubview(field); container.addSubview(scroll)
        alert.accessoryView = container
        alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = String(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !name.isEmpty else { message = "Use a non-empty name."; refresh(); return }
        var updated = workspaces
        let selected = zip(snapshot, checks).compactMap { entry, box in box.state == .on ? entry.1 : nil }
        guard !selected.isEmpty else { message = "Select at least one app."; return }
        let focus = selected.contains(where: { $0.bundle == focused }) ? focused : selected.first?.bundle
        let scene = Workspace(name: name, layouts: selected, focusBundle: focus)
        if let i = updated.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            let confirm = NSAlert()
            confirm.messageText = "Replace “\(updated[i].name)”?"
            confirm.addButton(withTitle: "Replace"); confirm.addButton(withTitle: "Cancel")
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
            updated[i] = scene
        } else { updated.append(scene) }
        message = "Saved \(name)"
        persist(updated)
    }
    @objc private func deleteMenuItem(_ item: NSMenuItem) {
        guard !busy, workspaces.indices.contains(item.tag) else { return }
        let alert = NSAlert()
        alert.messageText = "Delete “\(workspaces[item.tag].name)”?"
        alert.informativeText = "This removes only the saved layout. Your windows and files stay open."
        alert.addButton(withTitle: "Delete"); alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var updated = workspaces; updated.remove(at: item.tag)
        message = "Layout deleted"
        persist(updated)
    }
    @objc private func restoreMenu(_ item: NSMenuItem) { restore(index: item.tag) }
    func restore(index: Int) {
        guard !busy, workspaces.indices.contains(index), trusted() else { return }
        busy = true
        let scene = workspaces[index]
        message = "Restoring \(scene.name)…"
        refresh()
        let ws = NSWorkspace.shared
        for layout in scene.layouts {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: layout.bundle).first {
                app.unhide()
            } else if let url = ws.urlForApplication(withBundleIdentifier: layout.bundle) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                config.addsToRecentItems = false
                ws.openApplication(at: url, configuration: config, completionHandler: nil)
            }
        }
        var finished: Set<String> = []
        var placed = 0
        let desired = scene.layouts.reduce(0) { $0 + $1.frames.count }
        let screens = screenRects()
        // Let apps launch without blocking the menu bar; retry slow app windows for five seconds.
        func attempt(_ remaining: Int) {
            for layout in scene.layouts where !finished.contains(layout.bundle) {
                guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: layout.bundle).first else { continue }
                let found = windows(for: app)
                guard remaining == 0 || found.count >= layout.frames.count else { continue }
                for (window, frame) in zip(found, layout.frames) where frame.valid {
                    if apply(frame.fitted(to: screens), to: window) { placed += 1 }
                }
                finished.insert(layout.bundle)
            }
            if finished.count == Set(scene.layouts.map(\.bundle)).count || remaining == 0 {
                busy = false
                message = "Restored \(placed) of \(desired) windows"
                if let bundle = scene.focusBundle {
                    _ = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?.activate(options: [])
                }
                refresh()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { attempt(remaining - 1) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { attempt(10) }
    }
}

func selfTest() throws {
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: parent) }
    let store = Store(url: parent.appendingPathComponent("test.json"))
    let before = try store.read()
    precondition(before.isEmpty)
    let display = CGRect(x: 0, y: 25, width: 1200, height: 700)
    let other = CGRect(x: -900, y: 25, width: 900, height: 650)
    let ordinary = Frame(CGRect(x: 15, y: 40, width: 400, height: 300))
    precondition(ordinary.fitted(to: [display]) == ordinary)
    let left = Frame(CGRect(x: -800, y: 50, width: 500, height: 500))
    precondition(left.fitted(to: [display, other]) == left)
    precondition(display.contains(left.fitted(to: [display]).rect))
    let oversized = Frame(CGRect(x: 750, y: 500, width: 2500, height: 1500))
    precondition(oversized.fitted(to: [display]).rect == display)
    try store.write([Workspace(name: "Example", layouts: [Layout(bundle: "com.example.App", frames: [ordinary])])])
    let saved = try store.read()
    precondition(saved.count == 1 && saved.first?.layouts.first?.frames.first == ordinary)
    try Data("corrupt".utf8).write(to: store.url)
    do { _ = try store.read(); fatalError("Corruption wasn't detected") } catch is DecodingError {}
    print("PASS: geometry, display fallback, local storage, corrupt data")
}

if CommandLine.arguments.contains("--self-test") {
    do { try selfTest() } catch { fputs("Self-test failed: \(error)\n", stderr); exit(1) }
} else {
    let app = NSApplication.shared
    let delegate = HarborApp()
    app.delegate = delegate
    app.run()
}
