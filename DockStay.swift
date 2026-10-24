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

func selfTest() {
    let main = Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 800))
    let external = Display(id: 2, bounds: CGRect(x: -1200, y: -100, width: 1200, height: 900))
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
    displays = [Display(id: CGMainDisplayID(), bounds: main.bounds),
                Display(id: CGMainDisplayID() ^ 1, bounds: external.bounds)]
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
    print("DockStay self-test passed: edges, screen crossings, gaps, invalid input, drags, Option bypass, pause and sleep policy.")
}

var displays: [Display] = []
var eventTap: CFMachPort?
var blocking = false
// Dragging with any button held reaches the edge too, and can move the Dock.
let moveTypes: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
// Avoid App Nap while filtering, without preventing idle system sleep.
let blockingActivityOptions: ProcessInfo.ActivityOptions = [.userInitiatedAllowingIdleSystemSleep, .latencyCritical]

func refreshDisplays() {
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
    let guarded = guardedPoint(original, displays: displays, main: CGMainDisplayID())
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
        let heading = NSMenuItem(title: "DockStay — main display", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        toggleItem = NSMenuItem(title: "Start blocking", action: #selector(toggle), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        let hint = NSMenuItem(title: "Hold Option to reach a guarded edge", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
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
            alert.informativeText = "To filter mouse movement, add DockStay in System Settings → Privacy & Security → Accessibility. This permission allows control of other apps. DockStay subscribes only to mouse movement and records nothing. Then choose Start blocking from its pin menu."
            alert.addButton(withTitle: "OK")
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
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

    @objc func toggle() {
        if blocking { pause() } else { start() }
    }

    @objc func screensChanged() { refreshDisplays() }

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
