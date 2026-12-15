# Kindle macOS Automator

A native macOS app and command-line client to manage the Kindle for Mac library. The app shows every library item in a sortable table, queues library actions with live counts, and runs them one at a time in the Kindle for Mac window. A local CLI drives the same app, so agents and programs share the same queue.

## what it does

- **Toolbar:** Download [n], Remove [n] Downloads, Add [n] to Collection (future), Remove [n] from Collection (future), Mark [n] as Read (future), Mark [n] as Unread, **Select** and **Unselect** menus, and Select [n] in Kindle. Each count applies to the current table selection. The Select and Unselect menus list All, None (Select only), Read, Unread, Downloaded, Cloud, and the Type and Collection submenus.
- **Table:** ID, Title, Author, Series, Downloaded, Type, and Collections. Click a header to sort. Command-click or Shift-click to select rows.
- **Queue drawer:** Pause Queue, Clear Queue, Clear [n] Actions, Select All, and Select None. Each queued action shows live progress, for example `Downloading 3/5 remaining books: id3, id4, id5`.
- **Log window:** View > Show Log (Command-L) opens a window that streams the app log.
- **CLI:** `kindle-macos-automator` talks to the running app over a local socket. It offers JSON output and a queue event stream.
- **No default behaviour:** opening the app, refreshing the library, and quitting never touch the Kindle app. Only a queued action does. The queue lives in memory and clears on quit.
- **Stay awake while running:** the app holds a display and system sleep assertion (`caffeinate -d -i` style) while it runs. Quitting the app releases it.

Read [DESIGN.md](./DESIGN.md) for the architecture, the Kindle for Mac automation rules, and the decision record.

## requirements

- macOS 27 or later.
- Xcode 27.3 with Swift 6.4.
- The Kindle for Mac app, signed in to a library.

## build and install

```sh
./scripts/build.sh
```

The script builds the release binary, creates `Kindle macOS Automator.app`, generates the bundled `say-voice.swift` from the say-voice Swift Package, signs the app with the `Bevry Self-Signing` identity, installs it to `~/Applications`, and links `/usr/local/bin/kindle-macos-automator` to the app binary. Set `BEVRY_SIGN_IDENTITY` to use another signing identity, or `INSTALL_DIR` and `CLI_LINK_DIR` to install elsewhere.

Run the tests with:

```sh
swift test
```

## permissions

Kindle macOS Automator needs three permissions for itself:

- **Files & Folders** access to the Kindle for Mac app data container. The library database lives at `~/Library/Containers/com.amazon.Lassen/Data/Library/Protected/BookData.sqlite`. On macOS 27, access to another app's container is denied by default and macOS does not ask the user. Open System Settings > Privacy & Security > Files & Folders, select Kindle macOS Automator, and turn on the Kindle container. If the folder is not listed, add `~/Library/Containers/com.amazon.Lassen/Data/Library/Protected` (or its parent `~/Library/Containers/com.amazon.Lassen/Data/Library`) with the Add Folder button. Full Disk Access also works, but it gives more access than the app needs.
- **Accessibility for Kindle for Mac only** lets the app read the Kindle window and use its book menus. macOS 27.3 grants accessibility per target app. In the Choose Apps sheet, click +, select Kindle (Amazon Kindle.app), and set access to **At Any Time**. Do not pick **Override System Protections**. With Ask First, macOS asks again with a temporary Allow Until Tomorrow prompt. macOS does not prefill the app list for this app. The Permission Steps window shows these steps and opens the right pane.

With Kindle-only access, macOS blocks synthetic clicks. **Select in Kindle** therefore cannot click cells and reports that it needs input-event access (System & App Protection Override). **Download**, **Remove Download**, and **Mark as Unread** use each book's own menu through Accessibility and work with Kindle-only access.
- **Input Monitoring** lets the Escape key stop an active action.

**Screen Recording** is optional and is used only for failure screenshots in the diagnostics folder.

Never grant these permissions to Terminal, Ghostty, OpenCode, or another harness. Open the app from `~/Applications`, then use **Request Permissions** in the banner, or add the app in System Settings > Privacy & Security. The banner button opens the Permission Steps help window beside System Settings and the pane for the first missing permission. The help window lists the steps for each permission, updates as you grant them, and closes itself when all three are on. Grants are detected by polling, so you do not need to relaunch the app. A rebuild keeps the grants because the app uses the same signing identity and bundle identifier. A temporary Ask First grant can lapse when the target app restarts or the screen locks; use At Any Time to keep it.

## GUI

1. Open `Kindle macOS Automator` from `~/Applications` and open Kindle for Mac.
2. Select books in the table.
3. Press a toolbar button. The action goes into the queue and starts unless the queue is paused.
4. Watch the table and the queue drawer. The Downloaded column updates as the Kindle app records each change.
5. Press Escape to stop the active action. The queue pauses and pending actions stay queued.

The Add to Collection, Remove from Collection, and Mark as Read buttons are visible placeholders for follow-up work. They stay disabled.

## CLI

```sh
kindle-macos-automator status
kindle-macos-automator books --not-downloaded
kindle-macos-automator books --json --type sample
kindle-macos-automator enqueue download --id B000000001 --id B000000002 --wait
kindle-macos-automator enqueue download --not-downloaded --quiet
kindle-macos-automator enqueue remove-download --id B000000001 --wait
kindle-macos-automator enqueue mark-unread --id B000000001 --wait
kindle-macos-automator enqueue select-in-kindle --id B000000001
kindle-macos-automator queue list
kindle-macos-automator queue watch
kindle-macos-automator queue pause
kindle-macos-automator queue resume
kindle-macos-automator queue clear
kindle-macos-automator wait --timeout 600
kindle-macos-automator open
kindle-macos-automator quit
```

- `enqueue` accepts `--id` (repeatable, commas allowed), `--not-downloaded` (download only), or `--stdin` (one ID per line). Add `--wait` to block until the action ends, `--timeout` to limit the wait, and `--quiet` to skip the spoken announcements.
- Every command accepts `--json`.
- `queue watch` prints a line for each action whose text changes. Add `--json` for newline-delimited `QueueEvent` objects.
- When the app is not running, the CLI starts it in the background without a window or Dock icon. Use `kindle-macos-automator open` to show the window.
- Exit codes: 0 success, 1 an action failed or was cancelled, 2 usage error, 3 connection or app error, 4 timeout.

## files

- `~/Library/Application Support/Kindle macOS Automator/log.txt` — app log.
- `~/Library/Application Support/Kindle macOS Automator/control.sock` — local control socket, mode 0600.
- `~/Library/Application Support/Kindle macOS Automator/diagnostics/` — Accessibility trees and failure screenshots.

The app makes no network connections. The library stays on this Mac.

## layout

- `Sources/KindleAutomatorCore/` — book model, Kindle database reader, queue model, selection rules, control protocol, sockets, log.
- `Sources/KindleAutomatorEngine/` — Accessibility driver, Escape monitor, speech, screenshots, action engine.
- `Sources/KindleMacOSAutomator/` — app model, SwiftUI views, AppKit windows and menus, control server, CLI client.
- `Tests/KindleAutomatorCoreTests/` — unit tests with synthetic library data.
- `scripts/build.sh` — build, sign, install.
- `assets/` — Info.plist, app icon, icon source.

<!-- LICENSE/ -->

## License

Unless stated otherwise all works are:

- Copyright &copy; [Benjamin Lupton](https://balupton.com)

and licensed under:

- [Reciprocal Public License 1.5](http://spdx.org/licenses/RPL-1.5.html)

<!-- /LICENSE -->
