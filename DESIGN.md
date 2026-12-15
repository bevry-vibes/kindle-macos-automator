# DESIGN — kindle-macos-automator

**Status:** Evergreen design reference for the product, architecture, and hard-won Kindle for Mac rules · **Repo:** <https://github.com/bevry-vibes/kindle-macos-automator> · **Platform:** macOS 27 · **Bundle:** `com.bevry.kindle-macos-automator`

Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>

## 1. Problem and goals

Kindle for Mac has no bulk library workspace. The user cannot sort every library item by download state, type, series, or collection. The user cannot queue several library actions and watch them finish.

The app gives the user one table of every Kindle for Mac library item, a toolbar of actions with live counts, and a queue drawer that shows live progress. The same app answers a local command-line client and a local control socket so agents and programs can automate it.

Goals:

- Show all library items with the columns ID, Title, Author, Series, Downloaded, Type, and Collections.
- Queue actions from the toolbar: Download, Remove Download, Mark as Unread, and Select in Kindle. Add to Collection, Remove from Collection, and Mark as Read are visible but disabled until their follow-up work starts.
- Queue actions from the CLI. Return JSON with `--json` and stream queue events with `queue watch`.
- Use one engine. Only the app process drives the Kindle UI.
- Do nothing by default. Launch, refresh, and quit never touch the Kindle UI. Only a queue action does.
- Keep the queue in memory. Quitting the app clears it.

Non-goals for this version:

- Reading books, removing DRM, or managing a Kindle device.
- Collection edits and Mark as Read.
- An MCP server.
- Windows or Linux support.

## 2. Architecture

| Component | Target | Role |
| --- | --- | --- |
| App | `KindleMacOSAutomator` executable in `Kindle macOS Automator.app` | AppKit owns the app lifecycle, menus, and windows. SwiftUI with Observation draws the window content. `ControlServer` listens on the local socket. |
| Core | `KindleAutomatorCore` library | `Book`, `LibraryStore`, queue models, `SelectionRules`, `ActionCounts`, `BookFilter`, the control protocol, `LineSocket`, `LineSocketServer`, and `AppLog`. |
| Engine | `KindleAutomatorEngine` library | `KindleDriver` (Accessibility), `EscapeMonitor` (event tap), `KindleScreenshot` (ScreenCaptureKit), `Speaker` and `Announcer` (say-voice), and `AutomatorEngine` (action execution). |

### State flow

`AppModel` is the single `@MainActor @Observable` source of truth. It holds `books`, `selection`, `sortOrder`, `queue`, `selectedQueueActions`, `isPaused`, `voiceEnabled`, and status values.

- Views read `AppModel` through `@Environment(AppModel.self)`. A count, table cell, or queue line updates because its source value changed. Views hold no copies of model data.
- The toolbar counts are computed from the table selection: `ActionCounts(selected: selectedBooks)`.
- `kick()` takes the first pending action when the engine is free and the queue is not paused. The action runs on one serial engine queue.
- The engine reports each change as a full snapshot of the action. The snapshot returns to the main actor and replaces the matching queue item. A snapshot for a removed action is ignored.
- A one-second task refreshes the Kindle database while an action runs and refreshes permissions and the Kindle app state every second.
- Every queue change is sent to `queue watch` clients as a `QueueEvent` line.

### Why SwiftUI with Observation

| Option | Result |
| --- | --- |
| SwiftUI with Observation (chosen) | One observable model updates the toolbar, the table, and the queue together. `Table` gives sortable columns and multi-row selection. The automation code stays in Swift and runs in the same process. |
| AppKit only | Correct, but every state change needs manual row reloads, button title updates, and queue row updates. |
| GPUI through Rune | Pre-release framework pinned to a source revision. It uses its own renderer, so the table and accessibility need custom work. The engine would need a Rust rewrite or a Swift sidecar. Reopen this choice only if a cross-platform or web UI becomes a goal. |

The table is a SwiftUI `Table`. If it stops meeting performance or selection needs, replace only the table with an `NSTableView` wrapper. Keep the model and engine.

The app does not target Liquid Glass effects. It uses plain custom button and bar styles. It does not try to opt out of system appearance with deprecated keys.

## 3. Protocol and data decisions

### Kindle library source

The library comes from `~/Library/Containers/com.amazon.Lassen/Data/Library/Protected/BookData.sqlite`, opened read-only. The store caches rows by `Z_PK` and `Z_OPT`. A row whose `Z_OPT` did not change is not decoded again.

| Column | Source |
| --- | --- |
| ID | The path segment after `/eBooks/` in `ZPATH`, without a trailing `-sample`. Long document IDs stay intact. The fallback is `ZBOOKID` without the `A:` prefix and `-0`/`-1` suffix. |
| Title | `ZDISPLAYTITLE` with line breaks collapsed. |
| Author | `ZSYNCMETADATAATTRIBUTES` is an NSKeyedArchiver plist. `attributes.authors.author` holds a string or an array of strings. `ZDISPLAYAUTHOR` is encrypted and does not decode. The archive is walked as raw plist objects because the archived class name `SyncMetadataAttributes` is not available to the app. |
| Series | `ZGROUPITEM` joins `ZBOOK` to `ZGROUP`. A group with more than one member is a series container. The member with the lowest `ZPOSITION` is the series cell in the library grid. |
| Downloaded | `ZRAWBOOKSTATE`: 0 cloud only, 1 downloading, 3 downloaded. The column shows Yes, No, Downloading, or Unknown. |
| Type | `ZRAWISDICTIONARY=1` or `ZRAWBOOKTYPE=16` gives Dictionary. Otherwise 10 and 19 give Book, 11 gives Sample, 13 gives Document, and 17 gives Audiobook. |
| Collections | `ZCOLLECTIONITEM` joins `ZCOLLECTIONV2.ZNAME`. Values are de-duplicated and sorted with `localizedStandardCompare`, so numbers sort by value. |
| Unread | `ZRAWISUNREAD=1`. It drives the Mark as Unread count and skip rule. |

### Action rules

| Action | Applies to | Kind of work |
| --- | --- | --- |
| Download | Selected items with state cloud only. Samples, documents, dictionaries, and audio companions count. | Select cells, press Download Selected or Download, then wait for the database state to become downloaded. |
| Remove Download | Selected items with state downloaded. | Select cells, press Remove Download, then wait for the database state to become cloud only. |
| Mark as Unread | Selected items that are not already unread. | Select cells, press Mark as Unread, then confirm the unread flag. |
| Select in Kindle | Every selected item. | Select cells and leave the selection in place. |

- Books in a series container cannot be selected in the library grid. The series cell opens the series view instead. The engine opens each series view, selects its member targets there, presses the menu item, then returns to the library.
- Inside a series view, never send Escape and never press the Library button. Both exit the series.
- Kindle shows one selection at a time. `select-in-kindle` keeps library selections visible. Series targets win only when every target belongs to that one series, and then the series view stays open.
- A target that is not found in the grid gets the result `Failed: Not found in Kindle library`. An item that already matches the action gets `Skipped` with a reason.
- A missing Accessibility or Input Monitoring grant, or a closed Kindle app, fails the action with a clear message. The request opens the system prompt for the missing grant.

### Queue behaviour

- Actions run in order, one at a time. An action starts when it is queued unless the queue is paused.
- Pause stops new actions. The active action continues to a safe end.
- Clear Queue removes every action and cancels the active action. Clear Actions removes only the checked actions and cancels the active action when it is checked.
- Escape from the real keyboard cancels the active action, pauses the queue, and ends the run cycle. Pending actions stay queued.
- The queue lives in memory only.

### Progress text

- Pending: `Queued: Download 5 books: id1, id2, id3, id4, id5`
- Running: `Downloading 3/5 remaining books: id3, id4, id5`. The first number is the count of books without a result. The second number is the original total. The listed IDs are the remaining books.
- Finished: `Downloaded 5/5 books.`, `Downloaded 4/5 books. Skipped: id1 (Already downloaded).`, `Downloaded 4/5 books. Failed: id2 (Not found in Kindle library).`, or `Cancelled: ...`.

### Announcements

- The first action of a run cycle speaks `Starting the Kindle queue. Do not use the machine. Press Escape to stop.` with the Glass sound before any Kindle work.
- The end of the cycle speaks the summary with the Ping sound, such as `Queue complete. 2 finished.` Escape speaks `Stopped.`
- `--quiet` on an action, a disabled Voice checkbox, or no first action of the cycle disables the speech for that cycle.
- `Speaker` runs the bundled `say-voice.swift` through `/usr/bin/swift`. macOS lets only Apple-signed processes use the Siri natural voices, so the compiled app cannot call those voices in process. The script comes from the say-voice Swift Package dependency at build time.

### Control protocol

- Socket: `~/Library/Application Support/Kindle macOS Automator/control.sock`, mode 0600. No network port.
- Transport: one JSON request line, one JSON response line. `queue.watch` keeps the connection open and writes a `QueueEvent` line on every queue change.
- Commands: `status`, `books`, `refresh`, `enqueue`, `queue.list`, `queue.watch`, `queue.pause`, `queue.resume`, `queue.clear`, `wait`, `open`, `quit`.
- When the socket is absent, the CLI starts the installed app with `open -g -n <app> --args --background`. The app then uses the accessory activation policy and shows no window until someone calls `open`.
- `wait` returns when the named action finishes or the queue is idle. A timeout of 0 waits without a limit.
- CLI exit codes: 0 success, 1 an action failed or was cancelled, 2 usage error, 3 connection or app error, 4 timeout.

### Log, windows, and menus

- Log file: `~/Library/Application Support/Kindle macOS Automator/log.txt`. Diagnostics such as Accessibility trees and failure screenshots go in the `diagnostics` folder beside it.
- The View menu has Refresh Library (Command-R) and Show Log (Command-L). Show Log opens a separate window that streams the log file.
- The Window menu has Show Main Window (Command-0). Closing the main window keeps the app and its queue alive. The Dock icon and the menu reopen the window.

## 4. Hard-won lessons and revisions

These rules come from live work with Kindle for Mac 7.71 (bundle id `com.amazon.Lassen`). Each rule prevents a specific failure.

### Permissions and signing

- Never grant Accessibility, Input Monitoring, or Screen Recording to Terminal, Ghostty, iTerm2, OpenCode, or another harness. Build a task-specific app with its own icon, bundle id, and stable signature. Grant the permissions to that app only.
- Sign with a stable identity. A grant keys to the code requirement: `identifier "com.bevry.kindle-macos-automator" and certificate root = H"…"`. An ad-hoc signature changes on every build, so macOS asks again.
- Launch the installed app from `~/Applications` when it must request a permission. Running the raw binary from a terminal can attribute the prompt to the terminal.
- Accessibility is required to read and control Kindle. Input Monitoring is required for the global Escape event tap.
- The Escape event tap must run on its own thread. A global `NSEvent` monitor did not receive Escape while the automation loop blocked the main run loop.
- Tag synthetic events with `eventSourceUserData = 0x4B44484C` ("KDHL"). The Escape tap ignores tagged events, so synthetic Escape can close menus without aborting. Only a real keyboard Escape aborts.
- Command-Escape is reserved by macOS Accessibility Reader. Option-Escape and Fn-Escape were rejected too. Use plain Escape plus event tagging.

### Accessibility tree

- Dump each element with role, subrole, title, description, identifier, value, position, size, and actions. The selection count lives in the selection bar's `kAXIdentifierAttribute` (for example `1 item selected`), not its description.
- The selection bar element is recreated on updates. Never keep a cached AX element. Find it again after each click.
- Count updates can lag. Wait up to 0.9 seconds for the first click and 0.45 seconds for later clicks. Do not retry a click that may have registered; a second Command-click toggles it off.
- `kAXSelectedAttribute` on a book cell is not a reliable selection signal. The selection bar count is the reliable signal.
- Offscreen cells can stay in the tree. A cell position can lie outside the grid frame. Clicks must fall inside the visible grid.
- A book cell is about 131 by 197 points, a 2:3 cover. The center is the right click point. Arbitrary fractions such as 0.35 or offsets such as +35 are wrong.
- AX and CGEvent mouse coordinates both use the global top-left origin. Do not convert to AppKit bottom-left coordinates.

### Layout and scrolling

- The grid frame is not the visible content top. `visibleTop` must include the bottom of every top overlay inside the window: the search field, the refinement bar, and the selection bar. Use the largest bottom. A click at the search band opens the search view and later clicks stop registering.
- Before any upward scroll, check that the grid is at the top. Scrolling up at the top triggers pull-to-refresh, moves every cell, and causes missed clicks. Use only `scrollGridToTop` with the scrollbar guard.
- After the first selection, the filter bar and selection bar appear or disappear and every cell shifts. Find each cell's position again immediately before clicking it.
- The row-to-top scroll uses the exact delta `cell.top - visibleTop`. Do not add 10, 24, or another offset. The tolerance is one point for rounding.
- At the true bottom, the last row cannot reach the top. Scroll once toward the top, never reverse, and accept the row as soon as its click point is safe. A reversal was the visible bounce at the scroll limit.
- A full-page scroll after deferring an overlapping row skips that row. Move the overlapping row up and click it before advancing.
- Safety is decided by the click point, not the whole cell frame. A last row can graze the bottom band by one point while its center is safe. The click point must be at least 8 points below `visibleTop` and at least 8 points above the bottom exclusion band.

### The Currently Reading floating bar

- The bar is a bottom overlay, not a library row. Its identifier contains `Floating`: `FloatingBiB.*` for a book and `FloatingAudioMiniPlayer.expanded` for audio. It is intermittent in the AX tree.
- Clicking under or on the bar opens the bar's current book. That is not a selection.
- The driver defers any cell whose click point enters the bottom band, moves that row up once, and clicks it there. It matches every identifier containing `floating`, remembers the highest bar top seen in the run, and keeps a 56-point floor from the window bottom. A missing AX element then cannot become a click on the bar.

### Series

- A series cell in the library has a count badge. AX exposes it as `kAXValueAttribute = "N issues"`. This is the reliable series signal. `ZBOOK.ZGROUPID`, `ZPARENTASIN`, and `ZCONTENTTAGS` are empty. The database keeps memberships in `ZGROUP` and `ZGROUPITEM`.
- Command-clicking a series cell darkens the cover and shows a check mark. It produces no selection bar and no AX selected state. A plain click opens the series view.
- A series view shows `OutOfBookNavigationBar.BackButton` and the text `You have N of N items in this series.` Child cells are ordinary `Cell(asin:…)` buttons with normal download values and selection behaviour.
- Do not send Escape or press the Library button inside a series view. Both exit the series.
- A series container with more than one member appears in the library as one cell. The cell identifier is the first member's content ID, at the lowest position. A container with one member appears as a normal book cell.
- A series that the database does not list can still appear in the library. The engine keeps the series cells it saw in the library view and opens unknown ones for targets that are still unresolved.

### The Actions menu

- Open the menu with the three-dots button at the right edge of the selection bar: `x = bar.maxX - 26`, `y = bar.midY`. The hidden `OOBMultiSelect.ActionsViewMenu` element is a container, not the button. Pressing it can clear the selection.
- Menu labels differ by selection size. One selected item shows **Download**. Several show **Download Selected**. An audio companion shows **Download with Audible** with the same `BookDownloadAction` identifier. Match exact labels only. "Remove Download" contains "Download", so a substring match can remove a download when a download is requested.
- Observed menu order: Add to Collection, Mark as Read, Mark as Unread, Remove Download, Download Selected.
- `Download Selected` is conditional. It appears only when the selection holds cloud or not-downloaded items. A selection of only downloaded books omits it.
- Pressing **Download with Audible** downloads the KFX text too. Audio companions count as downloadable by default.
- The menu has a collapsed state: size 261 by 10, no items. Restarting Kindle repairs it and clears the selection. Detect this state (`actionsMenuState`) and report it instead of "item not found".
- The earlier "21 selections break the menu" finding was a false lead. Series cells entered the selection. With series excluded, a 99-item selection and Download Selected both worked. Do not add chunking.
- Run selection and the menu press in one engine. Do not start a second helper to press the item. It may send Escape or press Close menu, which clears the selection.
- If a selection is interrupted, start again from the cleared state. There is no reliable per-cell selected state to resume from.

### Speech and diagnostics

- Speech is the opening and closing announcement only. Do not add interim announcements; they queued up, arrived late, and made finished runs look active. The opening announcement blocks before any click.
- A real keyboard Escape aborts at any check. Check the abort flag before and after every click, during every sleep, and before the menu press.
- Take a screenshot on any click that does not register. Use it when AX readings and visible state disagree. Screen Recording is optional for the app; capture skips and logs when the grant is absent.
- Write the Accessibility tree on failures into the diagnostics folder: `actions-open.txt`, `click-failure-tree.txt`, `series-open-failure.txt`, and `series-back-failure.txt`.

### Kindle download behaviour

- The Kindle app downloads about three items at a time and only while it is open.
- The local database tracks the UI state almost at once: 0 cloud only, 1 downloading, 3 downloaded. The app reads it read-only to confirm results.
- The app download queue can stall. The engine stops waiting when no target changes state for 120 seconds, or after 1800 seconds in total, and reports the remaining targets as failed.

## 5. Build, permissions, and distribution

- `Package.swift` uses `swift-tools-version: 6.4`, `.macOS(.v27)`, and Swift language mode 5. Xcode 27.3 supplies Swift 6.4.4.
- Dependencies: `bevry-vibes/macos-tcc` 0.1.2 (`MacosTCC`) and `bevry-vibes/say-voice` pinned to a revision (`SayVoiceCore`, and the source of the bundled script).
- `scripts/build.sh` builds the release binary, creates the app bundle with `assets/Info.plist`, `assets/AppIcon.icns`, and the generated `say-voice.swift`, signs with `Bevry Self-Signing`, installs to `~/Applications/Kindle macOS Automator.app`, registers it with LaunchServices, and links `/usr/local/bin/kindle-macos-automator` to the app binary.
- The CLI and the GUI are the same binary. Arguments that name a CLI command start the CLI. No arguments, `--background`, or a LaunchServices `-psn` argument start the app.
- Permissions for the app: Accessibility (required), Input Monitoring (required for Escape), Screen Recording (optional, diagnostics only). A new bundle id needs a one-time grant for the first two.
- Release artifacts: zip the app with `ditto -c -k --keepParent` and attach a `.sha256` sidecar. Follow the release flow in bevry-vibes skills.

## 6. Decision register

| Decision | Reason | Reopen when |
| --- | --- | --- |
| SwiftUI views with Observation, AppKit windows and menus | One observable model feeds all views. AppKit keeps window reopen and background launch simple. | The table needs features that SwiftUI cannot give, or a cross-platform UI becomes a goal. |
| Custom-drawn toolbar row inside the window | Counts change with the table selection, and nine items with counts fit better in their own row. | A native toolbar can show the same labels without crowding. |
| One app process owns the engine; the CLI uses a local socket | Two engines would fight over the Kindle window and selection. CLI actions appear in the GUI queue. | Never, unless Kindle gains a supported local API. |
| Unix domain socket in Application Support, mode 0600 | Local-only, no network listener, no port conflicts. | An MCP server or sandbox requires another transport. |
| Queue in memory only | No action starts after launch without a new request. | The user asks to resume a queue across restarts. |
| Requirement: macOS 27 and Swift 6.4 | The app is for the latest rolling release whose stable release is at least three months old. | A newer stable release passes the three-month age. |
| say-voice as a Swift Package dependency, script run by `/usr/bin/swift` | No external install. The script keeps Siri natural voices. | Apple lets third-party apps list Siri voices directly. |
| Table data from BookData.sqlite, actions through Accessibility | The database is fast, complete for metadata, and read-only. Only actions need the UI. | Amazon changes the database schema. |
| Series from `ZGROUP` and `ZGROUPITEM`, with a discovered-series fallback | The database has the membership list without touching Kindle. The grid still gets the final word. | Kindle stores series only in the UI again. |

## 7. Open items and follow-ups

- Collection edits: Add to Collection and Remove from Collection. The toolbar buttons and counts exist but are disabled. The engine labels need live verification before release.
- Mark as Read: the toolbar button and count exist but are disabled.
- Verify Remove Download and Mark as Unread labels, confirmation dialogs, and database updates against a live Kindle window. The menu labels are matched exactly from a candidate list.
- MCP server: `kindle-macos-automator mcp` over stdio, forwarding `books_list`, `enqueue_action`, `queue_status`, and `queue_wait` to the same socket.
- CI workflow: `swift build` and `swift test` on the pinned Xcode image, plus a bundle build check.
- Release workflow: version bump, annotated tag with the changelog, and zipped app artifact with a checksum.
- Confirm that a changed series list in the database is enough for every library, using the discovered-series fallback as the guard.
