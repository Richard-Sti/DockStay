import AppKit
import ApplicationServices

struct Display {
    let id: CGDirectDisplayID
    let bounds: CGRect
}

// Quartz coordinates start at the top left; increasing y moves down.
func guardedPoint(_ point: CGPoint, downward: Double, displays: [Display],
                  main: CGDirectDisplayID, margin: CGFloat = 3) -> CGPoint {
    guard point.x.isFinite, point.y.isFinite, downward.isFinite, downward > 0,
          margin.isFinite, margin > 0,
          let primary = displays.first(where: { $0.id == main }),
          !primary.bounds.contains(point) else { return point }
    guard let display = displays.first(where: { $0.bounds.contains(point) }),
          point.y > display.bounds.maxY - margin else { return point }
    // Preserve movement into a display immediately below this one.
    let below = CGPoint(x: point.x, y: display.bounds.maxY + 1)
    guard !displays.contains(where: { $0.id != display.id && $0.bounds.contains(below) })
        else { return point }
    return CGPoint(x: point.x, y: display.bounds.maxY - margin)
}

func selfTest() {
    let main = Display(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 800))
    let external = Display(id: 2, bounds: CGRect(x: -1200, y: -100, width: 1200, height: 900))
    let screens = [main, external]
    let edge = CGPoint(x: -500, y: 799)
    assert(guardedPoint(edge, downward: 4, displays: screens, main: 1).y == 797)
    assert(guardedPoint(edge, downward: -4, displays: screens, main: 1) == edge)
    assert(guardedPoint(edge, downward: 0, displays: screens, main: 1) == edge)
    assert(guardedPoint(edge, downward: 4, displays: screens, main: 2) == edge)
    let primaryEdge = CGPoint(x: 500, y: 799)
    assert(guardedPoint(primaryEdge, downward: 4, displays: screens, main: 1) == primaryEdge)
    let middle = CGPoint(x: -500, y: 500)
    assert(guardedPoint(middle, downward: 4, displays: screens, main: 1) == middle)
    let lower = Display(id: 3, bounds: CGRect(x: -1200, y: 800, width: 1200, height: 800))
    assert(guardedPoint(edge, downward: 4, displays: screens + [lower], main: 1) == edge)
    assert(guardedPoint(edge, downward: 4, displays: [], main: 1) == edge)
    assert(guardedPoint(edge, downward: 4, displays: screens, main: 99) == edge)
    assert(guardedPoint(edge, downward: .nan, displays: screens, main: 1) == edge)
    assert(guardedPoint(edge, downward: 4, displays: screens, main: 1, margin: 0) == edge)
    print("DockStay self-test passed: secondary edge, primary display, direction, display crossing, missing display and invalid input.")
}

if CommandLine.arguments.contains("--self-test") {
    selfTest()
    exit(0)
}

var displays: [Display] = []
var eventTap: CFMachPort?
var blocking = false
// Dragging with any button held reaches the edge too, and can move the Dock.
let moveTypes: [CGEventType] = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
// Keep App Nap from throttling the tap callback; a slow tap gets disabled and leaks events.
let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                     reason: "Filtering pointer movement")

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
    if type == .tapDisabledByTimeout, blocking, let tap = eventTap {
        CGEvent.tapEnable(tap: tap, enable: true)
    }
    guard moveTypes.contains(type), blocking, !event.flags.contains(.maskAlternate) else {
        return Unmanaged.passUnretained(event)
    }
    let original = event.location
    let guarded = guardedPoint(original, downward: event.getDoubleValueField(.mouseEventDeltaY),
                               displays: displays, main: CGMainDisplayID())
    if guarded != original {
        event.location = guarded
        event.setDoubleValueField(.mouseEventDeltaY, value: 0)
    }
    return Unmanaged.passUnretained(event)
}

final class DockStay: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var toggleItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "DockStay")
        statusItem.button?.toolTip = "DockStay: guard other displays' bottom edges"
        let menu = NSMenu()
        let heading = NSMenuItem(title: "DockStay — main display", action: nil, keyEquivalent: "")
        heading.isEnabled = false
        menu.addItem(heading)
        toggleItem = NSMenuItem(title: "Start blocking", action: #selector(toggle), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)
        let quit = NSMenuItem(title: "Quit DockStay", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
        refreshDisplays()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        start()
    }

    func start() {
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
            // ponytail: blocks the edge gesture only; no automatic Dock relocation after wake.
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
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        blocking = true
        CGEvent.tapEnable(tap: eventTap!, enable: true)
        toggleItem.title = "Pause blocking"
    }

    @objc func toggle() {
        if blocking {
            blocking = false
            if let tap = eventTap { CGEvent.tapEnable(tap: tap, enable: false) }
            toggleItem.title = "Start blocking"
        } else { start() }
    }

    @objc func screensChanged() { refreshDisplays() }

    @objc func quit() {
        blocking = false
        if let tap = eventTap { CFMachPortInvalidate(tap) }
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = DockStay()
app.setActivationPolicy(.accessory)
app.delegate = delegate
app.run()
