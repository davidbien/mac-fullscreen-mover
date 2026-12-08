# Mac Fullscreen Mover

A menu-bar app that moves the focused window to another display with a hotkey. It also works on windows in native macOS full screen: it exits full screen, moves the window, and enters full screen again on the new display.

| Hotkey | Action |
|---|---|
| ⌃⌥⌘→ | Move window to next display (left-to-right order) |
| ⌃⌥⌘← | Move window to previous display |

## Build and install

    ./build.sh
    cp -R FullscreenMover.app ~/Applications/ && open ~/Applications/FullscreenMover.app

The app needs **Accessibility** permission (System Settings → Privacy & Security → Accessibility). The build is signed ad hoc, so each rebuild invalidates that permission, even though the switch still shows as on. Quit the app, delete the stale entry, and start the app again:

    tccutil reset Accessibility local.fullscreenmover
    open ~/Applications/FullscreenMover.app

The app runs in the background with no Dock icon. Its only UI is an icon in the menu bar (two overlapping rectangles), which has the hotkey list, **Launch at Login**, and **Quit**.

`build.sh` signs with your Apple Development or Developer ID certificate when it finds one, so the Accessibility permission survives rebuilds. With no certificate it signs ad hoc. Set `SIGN_IDENTITY` to choose one.

## License

MIT. See [LICENSE](LICENSE).
