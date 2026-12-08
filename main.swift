// FullscreenMover — global hotkeys to move the focused window to the next/previous display,
// including windows in native macOS full screen (exits full screen, moves, re-enters).
//
//   ⌃⌥⌘→  next display      ⌃⌥⌘←  previous display
//
// Needs Accessibility permission (System Settings → Privacy & Security → Accessibility).

import ApplicationServices
import Carbon.HIToolbox
import Cocoa
import ServiceManagement

// MARK: - Accessibility helpers

func axCopy(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? v : nil
}

func axFrame(_ w: AXUIElement) -> CGRect? {
    guard let p = axCopy(w, kAXPositionAttribute), let s = axCopy(w, kAXSizeAttribute) else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &pt)
    AXValueGetValue(s as! AXValue, .cgSize, &sz)
    return CGRect(origin: pt, size: sz)
}

func axSetFrame(_ w: AXUIElement, _ r: CGRect) {
    var pt = r.origin, sz = r.size
    guard let p = AXValueCreate(.cgPoint, &pt), let s = AXValueCreate(.cgSize, &sz) else { return }
    // size → position → size: avoids clamping when moving between displays of different sizes.
    AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, s)
    AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, p)
    AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, s)
}

func isFullScreen(_ w: AXUIElement) -> Bool {
    (axCopy(w, "AXFullScreen") as? Bool) ?? false
}

func setFullScreen(_ w: AXUIElement, _ on: Bool) {
    AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
}

/// Polls until `cond` is true or the timeout passes.
func waitUntil(timeout: TimeInterval, _ cond: () -> Bool) {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { usleep(50_000) }
}

/// Waits for the full-screen animation to finish: the frame stops changing.
func waitForStableFrame(_ w: AXUIElement, timeout: TimeInterval = 2.5) {
    let end = Date().addingTimeInterval(timeout)
    var last = axFrame(w), stable = 0
    while stable < 4 && Date() < end {
        usleep(60_000)
        let now = axFrame(w)
        stable = (now == last) ? stable + 1 : 0
        last = now
    }
}

// MARK: - Screens (in AX's global top-left coordinate space)

struct Screen { let full: CGRect; let visible: CGRect }

func screensTopLeft() -> [Screen] {
    let primaryH = NSScreen.screens.first?.frame.height ?? 0
    func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: primaryH - r.maxY, width: r.width, height: r.height)
    }
    return NSScreen.screens
        .map { Screen(full: flip($0.frame), visible: flip($0.visibleFrame)) }
        .sorted { $0.full.minX != $1.full.minX ? $0.full.minX < $1.full.minX : $0.full.minY < $1.full.minY }
}

func indexOfScreen(for frame: CGRect, in screens: [Screen]) -> Int {
    var best = 0, bestArea: CGFloat = -1
    for (i, s) in screens.enumerated() {
        let r = s.full.intersection(frame)
        let area = r.isNull ? 0 : r.width * r.height
        if area > bestArea { best = i; bestArea = area }
    }
    return best
}

/// Keeps the window's relative position and size when moving between displays.
func mapFrame(_ f: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
    let sx = b.width / a.width, sy = b.height / a.height
    let w = min(f.width * sx, b.width), h = min(f.height * sy, b.height)
    var x = b.minX + (f.minX - a.minX) * sx, y = b.minY + (f.minY - a.minY) * sy
    x = max(b.minX, min(x, b.maxX - w))
    y = max(b.minY, min(y, b.maxY - h))
    return CGRect(x: x, y: y, width: w, height: h)
}

// MARK: - The move

let workQueue = DispatchQueue(label: "fullscreenmover.work")
var busy = false  // ignore repeat presses while a full-screen move is animating

func moveFocusedWindow(step: Int) {
    guard AXIsProcessTrusted() else { promptForAccess(); return }
    guard !busy, let app = NSWorkspace.shared.frontmostApplication else { return }
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    guard let ref = axCopy(axApp, kAXFocusedWindowAttribute) else { NSSound.beep(); return }
    let w = ref as! AXUIElement
    let screens = screensTopLeft()
    guard screens.count > 1, let frame = axFrame(w) else { NSSound.beep(); return }

    let cur = indexOfScreen(for: frame, in: screens)
    let source = screens[cur]
    let target = screens[(cur + step % screens.count + screens.count) % screens.count]
    let wasFull = isFullScreen(w)

    if !wasFull {
        axSetFrame(w, mapFrame(frame, from: source.visible, to: target.visible))
        return
    }

    // Full screen: every step must wait for macOS's Space transition to really finish. AX reports the
    // final frame as soon as an animation *starts*, so acting on frame changes alone moves the window
    // mid-transition and leaves the half-built full-screen Space behind as a ghost window.
    busy = true
    workQueue.async {
        defer { DispatchQueue.main.async { busy = false } }   // only after full screen is back and settled
        let t0 = Date()
        func log(_ s: String) { NSLog("FullscreenMover +%.2fs %@", Date().timeIntervalSince(t0), s) }

        // 1. Exit full screen and wait for the window to land back on its desktop Space.
        setFullScreen(w, false)
        waitUntil(timeout: 5) { !isFullScreen(w) }
        usleep(900_000)                                          // the exit animation itself (~0.7s)
        waitUntil(timeout: 3) { axFrame(w).map { $0 != source.full } ?? true }
        waitForStableFrame(w)
        usleep(300_000)
        log("exited full screen: \(String(describing: axFrame(w)))")

        // 2. Move it onto the target display and confirm it arrived.
        axSetFrame(w, target.visible)
        waitUntil(timeout: 2) {
            guard let f = axFrame(w) else { return false }
            return screens[indexOfScreen(for: f, in: screens)].full == target.full
        }
        usleep(300_000)
        log("moved: \(String(describing: axFrame(w)))")

        // 3. Re-enter full screen on the new display and wait until that transition is done too.
        setFullScreen(w, true)
        waitUntil(timeout: 5) { isFullScreen(w) }
        usleep(1_000_000)
        log("re-entered full screen: \(String(describing: axFrame(w)))")
    }
}

// MARK: - Hotkeys (Carbon RegisterEventHotKey: no extra permission needed for the keys themselves)

var hotKeyRefs: [EventHotKeyRef?] = []

func registerHotKeys() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
        var id = EventHotKeyID()
        GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                          nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
        moveFocusedWindow(step: id.id == 1 ? 1 : -1)
        return noErr
    }, 1, &spec, nil, nil)

    let mods = UInt32(controlKey | optionKey | cmdKey)
    for (id, key) in [(UInt32(1), kVK_RightArrow), (UInt32(2), kVK_LeftArrow)] {
        var ref: EventHotKeyRef?
        let hk = EventHotKeyID(signature: OSType(0x4653_4D56), id: id)  // 'FSMV'
        let err = RegisterEventHotKey(UInt32(key), mods, hk, GetApplicationEventTarget(), 0, &ref)
        if err != noErr { NSLog("FullscreenMover: hotkey \(id) failed to register (\(err)) — taken by another app?") }
        hotKeyRefs.append(ref)
    }
}

func promptForAccess() {
    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(opts)
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var item: NSStatusItem!
    var loginItem: NSMenuItem!

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.2.swap", accessibilityDescription: "Fullscreen Mover")
        item.button?.toolTip = "Fullscreen Mover\n⌃⌥⌘→  next display\n⌃⌥⌘←  previous display"
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "⌃⌥⌘→  Move window to next display", action: nil, keyEquivalent: "")
        menu.addItem(withTitle: "⌃⌥⌘←  Move window to previous display", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        loginItem = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLaunchAtLogin(_:)), keyEquivalent: "")
        loginItem.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Fullscreen Mover", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu

        registerHotKeys()
        if !AXIsProcessTrusted() { promptForAccess() }
    }

    // MARK: Launch at Login (SMAppService: the app itself is the login item, no helper needed)

    func menuWillOpen(_ menu: NSMenu) {
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        let svc = SMAppService.mainApp
        do {
            if svc.status == .enabled { try svc.unregister() } else { try svc.register() }
        } catch {
            NSLog("FullscreenMover: launch-at-login change failed: \(error)")
        }
        if svc.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        sender.state = svc.status == .enabled ? .on : .off
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
