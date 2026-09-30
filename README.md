# DockStay

An experimental native macOS helper for keeping the bottom Dock on the main display while using separate Spaces.

## Use

1. In System Settings → Displays, set the laptop to Main display.
2. Set Dock position to Bottom and enable Displays have separate Spaces. Log out and back in if macOS asks.
3. Move the Dock to the laptop by pushing the pointer against its bottom edge.
4. Open DockStay from Applications or with the command below. It needs Accessibility permission to filter pointer movement. In System Settings → Privacy & Security → Accessibility, click +, add `/Applications/DockStay.app`, and enable it after reviewing the source. This permission allows control of other apps. Then choose Start blocking from its pin menu.
5. The pin menu also has Pause blocking and Quit. Quitting removes the filter immediately.

The helper keeps pointer movement and drags at least three logical points above the bottom edge of other displays. It leaves the main display and crossings into a display directly below untouched. Hold Option to bypass the guard temporarily. Clicks, scrolling and keyboard events are not filtered. It has no network code, input log or persistent Dock preference changes.

Launch the installed copy:

```sh
open /Applications/DockStay.app
```

DockStay is registered in System Settings → General → Login Items & Extensions → Open at Login. It opens automatically when you log in and starts blocking if Accessibility access is already granted. Remove it from that list to disable autostart.

The source remains in `/Users/rstiskalek/Tools/DockStay`. The only installed app copy is `/Applications/DockStay.app`.

This is an edge-gesture workaround, not a supported Dock pinning API. It does not relocate a Dock that is already on the wrong display or restore it after sleep. A live test is still needed to confirm that this approach prevents Dock movement on this Mac's macOS version. The coordinate guard is covered by a runnable self-test.

Built on macOS 26.5.2. Compilation, the coordinate self-test and signature verification passed. Live Dock behaviour has not yet been tested.

## Rebuild and check

Quit DockStay, then run these commands from the source directory to update the installed app directly:

```sh
cd /Users/rstiskalek/Tools/DockStay
mkdir -p work/swift-module-cache
xcrun swiftc -module-cache-path work/swift-module-cache DockStay.swift -o /Applications/DockStay.app/Contents/MacOS/DockStay
codesign --force --sign "DockStay Local Signing" --identifier local.richard.DockStay /Applications/DockStay.app
/Applications/DockStay.app/Contents/MacOS/DockStay --self-test
```

The app is signed with the self-signed "DockStay Local Signing" certificate in the login keychain (valid until 2036), so the Accessibility grant survives rebuilds. If that certificate is lost, recreate one with the same name and re-grant Accessibility once.

If signing reports forbidden Finder metadata, remove only that attribute from this generated app and retry signing:

```sh
xattr -d com.apple.FinderInfo /Applications/DockStay.app
```

References: [Apple Core Graphics event taps](https://developer.apple.com/documentation/coregraphics/cgevent/tapcreate(tap:place:options:eventsofinterest:callback:userinfo:)) and [DockLock developer FAQ](https://docklockpro.com/faq/). DockStay is independently written and is not DockLock's implementation.
