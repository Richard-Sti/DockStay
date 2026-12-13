import Carbon
import os
import AppKit
import ApplicationServices

struct Display {
    let id: CGDirectDisplayID
    let bounds: CGRect
}

// Quartz coordinates start at the top left; increasing y moves down.
// No delta check: mouseEventDeltaY is an integer, so slow sub-point drags (e.g. window
// resizing) read 0 while the pointer still creeps into the edge band.
func guardedPoint(_ point: CGPoint, displays: [Display],
                  main: CGDirectDisplayID, margin: CGFloat = 3) -> CGPoint {
    guard point.x.isFinite, point.y.isFinite, margin.isFinite, margin > 0,
          let primary = displays.first(where: { $0.id == main }),
          !primary.bounds.contains(point) else { return point }
    guard let display = displays.first(where: { $0.bounds.contains(point) }),
          point.y > display.bounds.maxY - margin else { return point }
    // Preserve movement into a display immediately below this one.
    let below = CGPoint(x: point.x, y: display.bounds.maxY)
    guard !displays.contains(where: { $0.id != display.id && $0.bounds.contains(below) })
        else { return point }
    return CGPoint(x: point.x, y: display.bounds.maxY - margin)
}

// Both Accessibility and the window list use top-left screen coordinates.
func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value
}

func windowFrame(_ window: AXUIElement) -> CGRect? {
    guard let position = attribute(window, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
          let size = attribute(window, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
    var origin = CGPoint.zero
    var dimensions = CGSize.zero
    guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
          AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
    return CGRect(origin: origin, size: dimensions)
}

func neighbourIndices(from source: CGRect, frames: [CGRect], right: Bool) -> [Int] {
    func subtract(_ cover: CGRect, from rect: CGRect) -> [CGRect] {
        let cut = rect.intersection(cover)
        guard !cut.isNull, !cut.isEmpty else { return [rect] }
        return [
            CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: cut.minY - rect.minY),
            CGRect(x: rect.minX, y: cut.maxY, width: rect.width, height: rect.maxY - cut.maxY),
            CGRect(x: rect.minX, y: cut.minY, width: cut.minX - rect.minX, height: cut.height),
            CGRect(x: cut.maxX, y: cut.minY, width: rect.maxX - cut.maxX, height: cut.height)
        ].filter { !$0.isEmpty }
    }

    var ranked: [(CGFloat, CGFloat, Int)] = []
    for (i, frame) in frames.enumerated() {
        guard right ? frame.midX > source.midX + 1 : frame.midX < source.midX - 1 else { continue }
        let near = right ? max(source.maxX, frame.minX) : frame.minX
        let far = right ? frame.maxX : min(source.minX, frame.maxX)
        let top = max(source.minY, frame.minY)
        let bottom = min(source.maxY, frame.maxY)
        guard near < far, top < bottom else { continue }
        var visible = [CGRect(x: near, y: top, width: far - near, height: bottom - top)]
        for cover in frames[..<i] where !visible.isEmpty {
            visible = visible.flatMap { subtract(cover, from: $0) }
        }
        if let distance = visible.map({ right ? $0.minX - source.maxX : source.minX - $0.maxX }).min() {
            ranked.append((distance, abs(frame.midY - source.midY), i))
        }
    }
    return ranked.sorted(by: <).map { $0.2 }
}

private let focusQueue = DispatchQueue(label: "DockStay.focus", qos: .userInitiated)
private var focusPending = false // Accessed only on the main thread.

func focusNeighbour(right: Bool) {
    guard !focusPending, AXIsProcessTrusted(), let front = NSWorkspace.shared.frontmostApplication else { return }
    focusPending = true
    focusQueue.async {
        defer { DispatchQueue.main.async { focusPending = false } }
        performFocus(from: front, right: right)
    }
}

private func performFocus(from front: NSRunningApplication, right: Bool) {
    let origin = AXUIElementCreateApplication(front.processIdentifier)
    // The system-wide element sets the default timeout for AX requests from this process.
    AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.3)
    guard let focused = attribute(origin, kAXFocusedWindowAttribute),
          CFGetTypeID(focused) == AXUIElementGetTypeID(),
          let source = windowFrame(focused as! AXUIElement),
          let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                 kCGNullWindowID) as? [[String: Any]] else { return }
    let windows: [(pid_t, CGRect)] = info.compactMap { row in
        guard row[kCGWindowLayer as String] as? Int == 0,
              let pid = row[kCGWindowOwnerPID as String] as? pid_t,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds), !frame.isEmpty,
              (row[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
        return (pid, frame)
    }
    let deadline = ProcessInfo.processInfo.systemUptime + 1
    for i in neighbourIndices(from: source, frames: windows.map { $0.1 }, right: right) {
        guard ProcessInfo.processInfo.systemUptime < deadline else { return }
        let (pid, target) = windows[i]
        let app = AXUIElementCreateApplication(pid)
        guard let running = NSRunningApplication(processIdentifier: pid),
              running.activationPolicy == .regular,
              let candidates = attribute(app, kAXWindowsAttribute) as? [AXUIElement],
              let window = candidates.first(where: {
                  guard ProcessInfo.processInfo.systemUptime < deadline, attribute($0, kAXMinimizedAttribute) as? Bool != true, let f = windowFrame($0) else { return false }
                  return abs(f.minX - target.minX) < 1 && abs(f.minY - target.minY) < 1
                      && abs(f.width - target.width) < 1 && abs(f.height - target.height) < 1
              }) else { continue }
        guard front.isActive,
              let current = attribute(origin, kAXFocusedWindowAttribute), CFEqual(current, focused) else { return }
        let raised = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        guard raised == .success, running.activate(options: []) else {
            DispatchQueue.main.async { NSSound.beep() }
            return
        }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        if let active = attribute(app, kAXFocusedWindowAttribute), CFEqual(active, window) { return }
        let result = AXUIElementSetAttributeValue(app, kAXFocusedWindowAttribute as CFString, window)
        if result != .success { DispatchQueue.main.async { NSSound.beep() } }
        return
    }
}

// The display holding most of the window, and the next one in left-to-right, top-to-bottom order.
func displayStep(for frame: CGRect, displays: [Display]) -> (from: Display, to: Display)? {
    guard displays.count > 1 else { return nil }
    let ordered = displays.sorted { ($0.bounds.minX, $0.bounds.minY) < ($1.bounds.minX, $1.bounds.minY) }
    func area(_ display: Display) -> CGFloat {
        let overlap = display.bounds.intersection(frame)
        return overlap.isNull ? 0 : overlap.width * overlap.height
    }
    guard let i = ordered.indices.max(by: { area(ordered[$0]) < area(ordered[$1]) }),
          area(ordered[i]) > 0 else { return nil }
    return (ordered[i], ordered[(i + 1) % ordered.count])
}

// A windowed frame that fits inside the display, centred horizontally and clear of the menu bar.
func windowedFrame(_ size: CGSize, in bounds: CGRect) -> CGRect {
    let width = max(200, min(size.width, bounds.width - 80))
    let height = max(150, min(size.height, bounds.height - 120))
    let y = bounds.minY + max(40, (bounds.height - height) / 2)
    return CGRect(x: bounds.midX - width / 2, y: y, width: width, height: height)
}

private let fullScreenAttribute = "AXFullScreen"
// Outcomes only; view with: log show --last 10m --predicate 'subsystem == "local.richard.DockStay"'
let moveLog = Logger(subsystem: "local.richard.DockStay", category: "move")
private var movePending = false // Accessed only on the main thread.

func moveFullScreenToNextDisplay() {
    guard !movePending, AXIsProcessTrusted(), displays.count > 1,
          let front = NSWorkspace.shared.frontmostApplication else {
        moveLog.notice("Move skipped: pending=\(movePending) trusted=\(AXIsProcessTrusted()) displays=\(displays.count)")
        NSSound.beep()
        return
    }
    let screens = displays
    movePending = true
    focusQueue.async {
        let failure = performFullScreenMove(pid: front.processIdentifier, displays: screens)
        moveLog.notice("Move \(front.localizedName ?? "?", privacy: .public): \(failure ?? "landed on next display", privacy: .public)")
        DispatchQueue.main.async {
            movePending = false
            if failure != nil { NSSound.beep() }
        }
    }
}

private func isFullScreen(_ window: AXUIElement) -> Bool? {
    attribute(window, fullScreenAttribute) as? Bool
}

private func setFrame(_ window: AXUIElement, _ frame: CGRect) {
    var origin = frame.origin
    var size = frame.size
    if let value = AXValueCreate(.cgPoint, &origin) {
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }
    if let value = AXValueCreate(.cgSize, &size) {
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value)
    }
}

// Waits for the Space transition: the full-screen state must match and the frame stop changing.
private func settledFrame(_ window: AXUIElement, fullScreen: Bool, timeout: TimeInterval) -> CGRect? {
    let start = ProcessInfo.processInfo.systemUptime
    var last: CGRect?
    var stable = 0
    Thread.sleep(forTimeInterval: 0.6) // The animation runs at least this long.
    while ProcessInfo.processInfo.systemUptime - start < timeout {
        let frame = windowFrame(window)
        if isFullScreen(window) == fullScreen, let frame = frame, frame == last {
            stable += 1
            if stable >= 3 { return frame }
        } else {
            stable = 0
        }
        last = frame
        Thread.sleep(forTimeInterval: 0.1)
    }
    return nil
}

// Returns nil on success, otherwise why the window was left (or put back) where it was.
private func performFullScreenMove(pid: pid_t, displays: [Display]) -> String? {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 1)
    guard let focused = attribute(app, kAXFocusedWindowAttribute),
          CFGetTypeID(focused) == AXUIElementGetTypeID() else { return "no focused window" }
    let window = focused as! AXUIElement
    AXUIElementSetMessagingTimeout(window, 1)
    var settable: DarwinBoolean = false
    guard isFullScreen(window) == true else { return "window not in native full screen" }
    guard let start = windowFrame(window), let step = displayStep(for: start, displays: displays) else {
        return "window frame not on a known display"
    }
    guard AXUIElementIsAttributeSettable(window, fullScreenAttribute as CFString, &settable) == .success,
          settable.boolValue else { return "full screen not settable" }

    // Act only on this captured window; stop if the user moves focus elsewhere.
    func stillFocused() -> Bool {
        let system = AXUIElementCreateSystemWide()
        var focusedPid: pid_t = 0
        guard let front = attribute(system, kAXFocusedApplicationAttribute),
              CFGetTypeID(front) == AXUIElementGetTypeID(),
              AXUIElementGetPid(front as! AXUIElement, &focusedPid) == .success, focusedPid == pid,
              let current = attribute(app, kAXFocusedWindowAttribute) else { return false }
        return CFEqual(current, window)
    }

    AXUIElementSetAttributeValue(window, fullScreenAttribute as CFString, kCFBooleanFalse)
    guard let windowed = settledFrame(window, fullScreen: false, timeout: 5) else {
        if isFullScreen(window) == false {
            AXUIElementSetAttributeValue(window, fullScreenAttribute as CFString, kCFBooleanTrue)
        }
        return "exit from full screen did not settle"
    }
    var moved = false
    let focusKept = stillFocused()
    if focusKept {
        let target = windowedFrame(windowed.size, in: step.to.bounds)
        for _ in 0..<3 where !moved {
            setFrame(window, target)
            Thread.sleep(forTimeInterval: 0.2)
            moved = windowFrame(window).flatMap { displayStep(for: $0, displays: displays)?.from.id } == step.to.id
        }
    }
    // Restore full screen either way: on the destination after a move, otherwise where it was.
    AXUIElementSetAttributeValue(window, fullScreenAttribute as CFString, kCFBooleanTrue)
    guard focusKept else { return "focus changed; restored on original display" }
    guard moved else { return "window did not move; restored on original display" }
    guard let final = settledFrame(window, fullScreen: true, timeout: 5) else { return "re-entering full screen did not settle" }
    return displayStep(for: final, displays: displays)?.from.id == step.to.id ? nil : "landed on the wrong display"
}

private let focusSignature: OSType = 0x44534643 // DSFC
private let focusHandler: EventHandlerUPP = { _, event, _ in
    var key = EventHotKeyID()
    guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                            nil, MemoryLayout<EventHotKeyID>.size, nil, &key) == noErr,
          key.signature == focusSignature else { return OSStatus(eventNotHandledErr) }
    moveLog.notice("Hotkey \(key.id)")
    if key.id == 3 { moveFullScreenToNextDisplay() } else { focusNeighbour(right: key.id == 2) }
    return noErr
}

// A reminder of the keyboard shortcuts in use on this Mac; edit freely.
let cheatSheet: [(String, [(String, String)])] = [
    ("DockStay", [("⌃⌘← / →", "Focus window left / right"),
                  ("⌃⌥⌘M", "Full-screen app to next display")]),
    ("Rectangle", [("⌃⌥← / →", "Left / right half"),
                   ("⌃⌥↩", "Maximise"),
                   ("⌃⌥⌘← / →", "Window to prev / next display")]),
    ("macOS", [("⌘⇥ / ⌘`", "Switch app / window of app"),
               ("⌃← / →", "Space left / right"),
               ("⌃↑", "Mission Control"),
               ("fn← / fn→", "Home / End"),
               ("fn↑ / fn↓", "Page up / down")]),
    ("iTerm", [("⌘⌥←↑↓→", "Select pane in direction"),
               ("⌘[ / ⌘]", "Previous / next pane"),
               ("⌘⇧[ / ⌘⇧]", "Previous / next tab"),
               ("⌘1…9", "Go to tab"),
               ("⌘D / ⌘⇧D", "Split vertically / horizontally"),
               ("⌘⇧↩", "Maximise pane"),
               ("⇧↩", "Newline (custom)")])
]

func selfTest() {
    let main = Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 800))
    let external = Display(id: 2, bounds: CGRect(x: -1200, y: -100, width: 1200, height: 900))
    let left = CGRect(x: 0, y: 0, width: 500, height: 600)
    let right = left.offsetBy(dx: 500, dy: 0)
    let row = [right, right, left, right.offsetBy(dx: 600, dy: 0), left.offsetBy(dx: 200, dy: 600)]
    assert(neighbourIndices(from: left, frames: row, right: true) == [0, 3])
    assert(neighbourIndices(from: right, frames: row, right: false) == [2])
    assert(neighbourIndices(from: left, frames: row, right: false).isEmpty)
    let upperHalf = CGRect(x: 500, y: 0, width: 500, height: 300)
    let lowerHalf = upperHalf.offsetBy(dx: 0, dy: 300)
    assert(neighbourIndices(from: left, frames: [upperHalf, lowerHalf, right], right: true) == [0, 1])
    assert(neighbourIndices(from: left, frames: [upperHalf, right], right: true).contains(1))
    // Full-screen move: next display left to right, wrapping; pressing again returns.
    let laptop = Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982))
    let dell = Display(id: 2, bounds: CGRect(x: -3440, y: -458, width: 3440, height: 1440))
    assert(displayStep(for: laptop.bounds, displays: [laptop, dell]).map { [$0.from.id, $0.to.id] } == [1, 2])
    assert(displayStep(for: dell.bounds, displays: [laptop, dell]).map { [$0.from.id, $0.to.id] } == [2, 1])
    let third = Display(id: 3, bounds: CGRect(x: 1512, y: 0, width: 1920, height: 1080))
    assert(displayStep(for: laptop.bounds, displays: [third, dell, laptop]).map { $0.to.id } == 3)
    assert(displayStep(for: third.bounds, displays: [third, dell, laptop]).map { $0.to.id } == 2)
    let straddling = CGRect(x: -300, y: 0, width: 1000, height: 800) // mostly on the laptop
    assert(displayStep(for: straddling, displays: [laptop, dell]).map { $0.from.id } == 1)
    assert(displayStep(for: laptop.bounds, displays: [laptop]) == nil)
    assert(displayStep(for: CGRect(x: 9000, y: 0, width: 10, height: 10), displays: [laptop, dell]) == nil)
    let placed = windowedFrame(CGSize(width: 5000, height: 3000), in: laptop.bounds)
    assert(laptop.bounds.contains(placed))
    assert(displayStep(for: windowedFrame(CGSize(width: 800, height: 600), in: dell.bounds),
                       displays: [laptop, dell])?.from.id == 2)
    let screens = [main, external]
    let edge = CGPoint(x: -500, y: 799)
    assert(guardedPoint(edge, displays: screens, main: 1).y == 797)
    assert(guardedPoint(edge, displays: screens, main: 2) == edge)
    let primaryEdge = CGPoint(x: 500, y: 799)
    assert(guardedPoint(primaryEdge, displays: screens, main: 1) == primaryEdge)
    let middle = CGPoint(x: -500, y: 500)
    assert(guardedPoint(middle, displays: screens, main: 1) == middle)
    let lower = Display(id: 3, bounds: CGRect(x: -1200, y: 800, width: 1200, height: 800))
    assert(guardedPoint(edge, displays: screens + [lower], main: 1) == edge)
    let thinLower = Display(id: 3, bounds: CGRect(x: -1200, y: 800, width: 1200, height: 1))
    assert(guardedPoint(edge, displays: screens + [thinLower], main: 1) == edge)
    let gap = Display(id: 3, bounds: CGRect(x: -1200, y: 801, width: 1200, height: 800))
    assert(guardedPoint(edge, displays: screens + [gap], main: 1).y == 797)
    let partial = Display(id: 3, bounds: CGRect(x: -600, y: 800, width: 600, height: 800))
    assert(guardedPoint(edge, displays: screens + [partial], main: 1) == edge)
    assert(guardedPoint(CGPoint(x: -900, y: 799), displays: screens + [partial], main: 1).y == 797)
    assert(guardedPoint(edge, displays: [], main: 1) == edge)
    assert(guardedPoint(edge, displays: screens, main: 99) == edge)
    assert(guardedPoint(CGPoint(x: CGFloat.nan, y: 799), displays: screens, main: 1).x.isNaN)
    assert(guardedPoint(edge, displays: screens, main: 1, margin: 0) == edge)
    assert(!blockingActivityOptions.contains(.idleSystemSleepDisabled))
    displays = [Display(id: mainDisplay, bounds: main.bounds)]
    assert(!needsFilter)
    displays.append(Display(id: mainDisplay ^ 1, bounds: external.bounds))
    assert(needsFilter)
    blocking = true
    defer { displays = []; blocking = false }
    // The callback never reads its proxy; these events are never posted to macOS.
    let unusedProxy = OpaquePointer(bitPattern: 1)!
    for type in moveTypes {
        let event = CGEvent(mouseEventSource: nil, mouseType: type,
                            mouseCursorPosition: edge, mouseButton: .left)!
        event.flags = []
        _ = callback(unusedProxy, type, event, nil)
        assert(event.location.y == 797)
        event.location = edge
        event.flags = .maskAlternate
        _ = callback(unusedProxy, type, event, nil)
        assert(event.location == edge)
        event.flags = []
        blocking = false
        _ = callback(unusedProxy, type, event, nil)
        assert(event.location == edge)
        blocking = true
    }
    print("DockStay self-test passed: edges, screen crossings, gaps, invalid input, drags, Option bypass, pause, sleep policy, neighbour focus and display selection.")
}

var mainDisplay = CGMainDisplayID()
var displays: [Display] = []
var needsFilter: Bool {
    displays.contains { $0.id == mainDisplay } && displays.contains { $0.id != mainDisplay }
}
var eventTap: CFMachPort?
var blocking = false
// Dragging with any button held reaches the edge too, and can move the Dock.
let moveTypes: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
// Avoid App Nap while filtering, without preventing idle system sleep.
let blockingActivityOptions: ProcessInfo.ActivityOptions = [.userInitiatedAllowingIdleSystemSleep, .latencyCritical]

func refreshDisplays() {
    mainDisplay = CGMainDisplayID()
    var count: UInt32 = 0
    guard CGGetActiveDisplayList(0, nil, &count) == .success else {
        displays = []
        return
    }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetActiveDisplayList(count, &ids, &count) == .success else {
        displays = []
        return
    }
    displays = ids.prefix(Int(count)).map { Display(id: $0, bounds: CGDisplayBounds($0)) }
}

let callback: CGEventTapCallBack = { _, type, event, _ in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput, blocking, let tap = eventTap {
        CGEvent.tapEnable(tap: tap, enable: true)
    }
    guard moveTypes.contains(type), blocking, !event.flags.contains(.maskAlternate) else {
        return Unmanaged.passUnretained(event)
    }
    let original = event.location
    let guarded = guardedPoint(original, displays: displays, main: mainDisplay)
    if guarded != original {
        event.location = guarded
        event.setDoubleValueField(.mouseEventDeltaY, value: 0)
    }
    return Unmanaged.passUnretained(event)
}

final class DockStay: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var toggleItem: NSMenuItem!
    var eventSource: CFRunLoopSource?
    var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        let font = NSFont.menuFont(ofSize: 12)
        let keyFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        for (group, rows) in cheatSheet {
            let header = NSMenuItem(title: group, action: nil, keyEquivalent: "")
            header.attributedTitle = NSAttributedString(string: group,
                attributes: [.font: NSFont.boldSystemFont(ofSize: 12)])
            header.isEnabled = false
            menu.addItem(header)
            for (keys, action) in rows {
                let title = NSMutableAttributedString(string: keys.padding(toLength: 12, withPad: " ", startingAt: 0),
                    attributes: [.font: keyFont])
                title.append(NSAttributedString(string: action, attributes: [.font: font]))
                let item = NSMenuItem(title: keys + " " + action, action: nil, keyEquivalent: "")
                item.attributedTitle = title
                item.isEnabled = false
                item.indentationLevel = 1
                menu.addItem(item)
            }
        }
        menu.addItem(.separator())
        let heading = NSMenuItem(title: "DockStay — main display", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        toggleItem = NSMenuItem(title: "Start blocking", action: #selector(toggle), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        let hint = NSMenuItem(title: "Hold Option to reach a guarded edge", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        menu.addItem(.separator())
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), focusHandler, 1, &event, nil, nil) == noErr
        for (id, code, label) in [(1, kVK_LeftArrow, "left  ⌃⌘←"), (2, kVK_RightArrow, "right  ⌃⌘→")] {
            var hotKey: EventHotKeyRef?
            let registered = installed && RegisterEventHotKey(UInt32(code), UInt32(controlKey | cmdKey),
                EventHotKeyID(signature: focusSignature, id: UInt32(id)), GetApplicationEventTarget(),
                OptionBits(kEventHotKeyExclusive), &hotKey) == noErr
            let title = "Focus window " + label + (registered ? "" : " (shortcut unavailable)")
            let item = menu.addItem(withTitle: title, action: #selector(focusFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.tag = id
        }
        var moveKey: EventHotKeyRef?
        let moveRegistered = installed && RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(controlKey | optionKey | cmdKey),
            EventHotKeyID(signature: focusSignature, id: 3), GetApplicationEventTarget(),
            OptionBits(kEventHotKeyExclusive), &moveKey) == noErr
        moveLog.notice("Hotkeys: handler=\(installed) move=\(moveRegistered)")
        let moveTitle = "Move full-screen app to next display  ⌃⌥⌘M" + (moveRegistered ? "" : " (shortcut unavailable)")
        let moveItem = menu.addItem(withTitle: moveTitle, action: #selector(moveFromMenu), keyEquivalent: "")
        moveItem.target = self
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit DockStay", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
        refreshDisplays()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke),
            name: NSWorkspace.didWakeNotification, object: nil)
        updateStatus()
        start()
    }

    func start() {
        guard !blocking else { return }
        guard AXIsProcessTrusted() else {
            let alert = NSAlert()
            alert.messageText = "DockStay needs Accessibility access"
            alert.informativeText = "To filter mouse movement, add DockStay in System Settings → Privacy & Security → Accessibility. This permission allows control of other apps. DockStay also uses this permission to focus neighbouring windows. Then choose Start blocking from its pin menu."
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        // Stay armed for a display connection without intercepting single-screen movement.
        guard needsFilter else {
            blocking = true
            updateStatus()
            return
        }
        if eventTap == nil {
            // shortcut: filters the edge gesture only; revisit if macOS adds a Dock pinning API.
            let mask = moveTypes.reduce(CGEventMask(0)) { $0 | CGEventMask(1) << $1.rawValue }
            guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: .defaultTap, eventsOfInterest: mask, callback: callback, userInfo: nil),
                let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0) else {
                let alert = NSAlert()
                alert.messageText = "Could not start the mouse filter"
                alert.informativeText = "Check DockStay's Accessibility permission, then quit and reopen it."
                alert.runModal()
                return
            }
            eventTap = tap
            eventSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        blocking = true
        activity = ProcessInfo.processInfo.beginActivity(options: blockingActivityOptions,
                                                         reason: "Filtering pointer movement")
        CGEvent.tapEnable(tap: eventTap!, enable: true)
        updateStatus()
    }

    func updateStatus() {
        toggleItem.title = blocking ? "Pause blocking" : "Start blocking"
        statusItem.button?.image = NSImage(systemSymbolName: blocking ? "pin.fill" : "pause.circle",
            accessibilityDescription: blocking ? "DockStay blocking" : "DockStay paused")
        statusItem.button?.toolTip = blocking
            ? "DockStay: blocking secondary bottom edges — hold Option to bypass"
            : "DockStay: paused"
    }

    func pause() {
        blocking = false
        if let tap = eventTap { CFMachPortInvalidate(tap) }
        eventTap = nil
        if let source = eventSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        eventSource = nil
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        updateStatus()
    }

    @objc func focusFromMenu(_ sender: NSMenuItem) { focusNeighbour(right: sender.tag == 2) }

    // From the menu, DockStay's menu holds focus, so this acts on the app active before the menu opened.
    @objc func moveFromMenu() { moveFullScreenToNextDisplay() }

    @objc func toggle() {
        if blocking { pause() } else { start() }
    }

    @objc func screensChanged() {
        refreshDisplays()
        if blocking && needsFilter != (eventTap != nil) { pause(); start() }
    }

    @objc func woke() {
        refreshDisplays()
        if blocking { pause(); start() }
    }

    func applicationWillTerminate(_ notification: Notification) { pause() }

    @objc func quit() {
        NSApp.terminate(nil)
    }
}

if CommandLine.arguments.contains("--self-test") {
    selfTest()
    exit(0)
}

let app = NSApplication.shared
let delegate = DockStay()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
