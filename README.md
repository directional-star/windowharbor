# WindowHarbor

An open-source, native macOS menu-bar app that saves a group of open windows and brings it back with a keyboard shortcut. No account, network calls, or third-party dependencies.

## Install with Homebrew

Requires macOS 14 or later and Apple's Xcode Command Line Tools (`xcode-select --install` if needed).

```sh
brew install directional-star/windowharbor/windowharbor
windowharbor
```

The [third-party tap](https://github.com/directional-star/homebrew-windowharbor)
builds the pinned release from source on your Mac. It is a formula, not an
official Homebrew cask or a notarised prebuilt download. If Homebrew asks for
trust, review the formula and trust only that package. The `windowharbor`
command opens the menu-bar app. Run `windowharbor --self-test` to check the
installed build. To remove it, run
`brew uninstall directional-star/windowharbor/windowharbor`; this leaves your
saved workspaces alone.

## Build without Homebrew

MacPorts and Nix are not currently published install channels. Use these same
source steps if you prefer not to use Homebrew. Clone the repository and run:

```sh
./scripts/build.sh
open dist/WindowHarbor.app
```

## Save and restore a workspace

1. Open the WindowHarbor menu and select **Accessibility Settings**. Enable **WindowHarbor** in **System Settings → Privacy & Security → Accessibility**. That permission lets the app read and move windows. WindowHarbor never changes the permission for you.
2. Arrange your windows. Choose **Save workspace…**, enter a name, and select the apps to include.
3. Pick that workspace from the menu or press **Control + Option + Command + 1–9**. The menu shows each assigned shortcut. If a shortcut is already in use, the workspace can still be restored from the menu.

A saved layout does not close, hide, or quit apps. WindowHarbor opens missing apps and sets the frames of whichever standard windows those apps make available. Window matching is by app and Accessibility window order, not document or window title. Results can be partial: fullscreen and minimised windows are skipped, apps can enforce minimum sizes, and the app does not reopen specific tabs, documents, or extra windows. It does not manage Spaces, Focus, wallpaper, or session suspension. When a display is disconnected, frames are fitted to the remaining display instead of leaving windows off-screen.

## What stays on your Mac

A workspace stores its name, selected app bundle identifiers, and window coordinates in `~/Library/Application Support/WindowHarbor/workspaces.json`. It does not save window titles, browser URLs, document paths, screenshots, or window contents. The app only captures a layout when you ask. No Accessibility permission is needed to run the self-test. No telemetry or cloud sync is implemented.

## Verify the build

```sh
dist/WindowHarbor.app/Contents/MacOS/WindowHarbor --self-test
```

This checks layout storage, corrupt data handling, and screen geometry. For a manual test, use two disposable Finder or TextEdit windows, save a workspace, move them, then restore it. The build script ad-hoc signs the bundle locally; it is not notarised. No weakening of Gatekeeper or privacy settings is required to build the app.

WindowHarbor is an independently written MVP, inspired by the general concept of named workspaces. It is not affiliated with any commercial workspace manager.

MIT licensed.
