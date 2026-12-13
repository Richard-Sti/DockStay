# DockStay

An experimental native macOS helper for keeping the bottom Dock on the main display while using separate Spaces.

## Use

1. In System Settings → Displays, set the laptop to Main display.
2. Set Dock position to Bottom and enable Displays have separate Spaces. Log out and back in if macOS asks.
3. Move the Dock to the laptop by pushing the pointer against its bottom edge.
4. Open DockStay from Applications or with the command below. It needs Accessibility permission to filter pointer movement. In System Settings → Privacy & Security → Accessibility, click +, add `/Applications/DockStay.app`, and enable it after reviewing the source. This permission allows control of other apps. Then choose Start blocking from its pin menu.
5. The pin menu also has Pause blocking and Quit, with a reminder of the Option bypass. A pause icon means blocking is off. Pausing or quitting removes the filter and releases its activity request.

With only one display, DockStay releases the mouse filter and its activity request. Blocking resumes when a second display connects unless you paused it. The shortcuts remain registered.

The helper keeps pointer movement and drags at least three logical points above the bottom edge of other displays. It leaves the main display and crossings into a display directly below untouched. Hold Option to bypass the guard temporarily. Clicks, scrolling and keyboard events are not filtered. It has no network code, input log or persistent Dock preference changes.

Press **Control–Command–Left/Right** to focus the nearest visible window in that direction with overlapping vertical bounds.
For example, with Mail on the left and Slack on the right, Control–Command–Right focuses Slack.
Press **Control–Option–Command–M** to move the focused native full-screen app to the next display and keep it full screen there.
Displays are ordered left to right (then top to bottom) and the order wraps, so with two displays a second press moves the app back.
DockStay uses public Accessibility attributes: it exits full screen, waits for the Space transition, moves that same window, re-enters full screen and checks which display it landed on.
If focus moves to another window during the transition, or the move does not land, the window returns to full screen on its original display.
With one display, or a window that is not in native full screen, nothing happens and macOS beeps.
The shortcuts also work while Dock blocking is paused and appear in the pin menu.
DockStay registers just these three global shortcuts.

The top of the pin menu is a cheat sheet of keyboard shortcuts for working without the mouse: DockStay, Rectangle (recommended defaults), macOS and iTerm.
It is a static list (`cheatSheet` in `DockStay.swift`); edit it and rebuild when your shortcuts change.

Launch the installed copy:

```sh
open /Applications/DockStay.app
```

DockStay is registered in System Settings → General → Login Items & Extensions → Open at Login. It opens automatically when you log in and starts blocking if Accessibility access is already granted. Remove it from that list to disable autostart.

The source remains in `/Users/rstiskalek/Tools/DockStay`. The only installed app copy is `/Applications/DockStay.app`.

This is an edge-gesture workaround, not a supported Dock pinning API.
It does not relocate a Dock that is already on the wrong display.
After wake, it refreshes display geometry and recreates the filter if blocking was active.
It allows idle system sleep while running, and makes no activity request while paused.
A live test is still needed to confirm that this approach prevents Dock movement on this Mac's macOS version and survives sleep/wake.
The coordinate guard and synthetic movement events are covered by a runnable self-test; it never posts those events to macOS.

## Known limits

- Controls and window-resize handles in the bottom three points of a secondary display need the Option bypass.
- The guard assumes a bottom Dock; it still guards the bottom if you move your Dock to the left or right.
- Displays directly below another display remain reachable across their shared edge, so that edge is deliberately unguarded.
- Moving the Dock by holding Option, or through software that moves the pointer, can bypass the workaround.
- The full-screen move relies on the app honouring the `AXFullScreen` attribute; apps that do not expose it are left alone. Each move takes a couple of seconds because macOS animates the Space transitions out and back.
- If Accessibility access is revoked, restore it and choose Pause blocking then Start blocking, or reopen DockStay.

## Rebuild and check

Build, self-test, generate the icon and verify the signature:

```sh
cd /Users/rstiskalek/Tools/DockStay
./build.sh
```

The build stages signed bundle contents in `work/bundle`, without an `.app` suffix, so it does not create a second app-search result.
`Assets/DockStay.png` is the source of the cheerful anchor icon; its generation prompt is in `Assets/README.md`.

Quit DockStay from its menu, then update and reopen the one installed copy:

```sh
ditto work/bundle /Applications/DockStay.app
codesign --verify --deep --strict /Applications/DockStay.app
/Applications/DockStay.app/Contents/MacOS/DockStay --self-test
touch /Applications/DockStay.app
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/DockStay.app
open /Applications/DockStay.app
```

If app search shows a removed build copy, unregister its exact former path with `lsregister -u /path/to/old/DockStay.app`.
Keep only `/Applications/DockStay.app` as an app bundle; other builds should use `work/bundle`.

The app is signed with the self-signed "DockStay Local Signing" certificate in the login keychain (valid until 2036), so the Accessibility grant survives rebuilds. If that certificate is lost, recreate one with the same name and re-grant Accessibility once.

If signing reports forbidden Finder metadata, remove only that attribute from this generated app and retry signing:

```sh
xattr -d com.apple.FinderInfo /Applications/DockStay.app
```

References: [Apple Core Graphics event taps](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:)) and [DockLock developer FAQ](https://docklockpro.com/faq/). DockStay is independently written and is not DockLock's implementation.
