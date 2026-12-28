# DESIGN — kindle-macos-automator

**Status:** Evergreen design reference for the product, architecture, and hard-won Kindle for Mac rules · **Repo:** <https://github.com/bevry-vibes/kindle-macos-automator> · **Platform:** macOS 27 · **Bundle:** `com.bevry.kindle-macos-automator`

Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>

## 1. Problem and goals

Kindle for Mac has no bulk library workspace. The user cannot sort every library item by download state, type, series, or collection. The user cannot queue several library actions and watch them finish.

The app gives the user one table of every Kindle for Mac library item, a toolbar of actions with live counts, and a queue drawer that shows live progress. The same app answers a local command-line client and a local control socket so agents and programs can automate it.

Goals:

- Show all library items with the columns ID, Title, Author, Series, Downloaded, Type, and Collections.
- Queue actions from the toolbar: Download, Remove Download, Mark as Unread, Select in Kindle, Add to Collection, Remove from Collection, Create Collection, and Remove Collection. Mark as Read is visible but disabled until its follow-up work starts.
- Choose which rows to act on with Select, Only, and Unselect pull-down menus. Only selects the matches and clears every other selected row.
- Maintain the Unread, Reading, and Read collections automatically when the user ticks one checkbox in the View menu. Finished stays a manual collection and the app never touches it. The checkbox is off by default.
- Queue actions from the CLI. Return JSON with `--json` and stream queue events with `queue watch`.
- Use one engine. Only the app process drives the Kindle UI.
- Do nothing by default. Launch, refresh, and quit never touch the Kindle UI. Only a queue action does.
- Keep the queue in memory. Quitting the app clears it.

Non-goals for this version:

- Reading books, removing DRM, or managing a Kindle device.
- Mark as Read.
- Automatic genre collections and curated external reading lists. Section 7 records the design considerations.
- An MCP server.
- Windows or Linux support.

## 2. Architecture

| Component | Target | Role |
| --- | --- | --- |
| App | `KindleMacOSAutomator` executable in `Kindle macOS Automator.app` | AppKit owns the app lifecycle, menus, and windows. SwiftUI with Observation draws the window content. `ControlServer` listens on the local socket. |
| Core | `KindleAutomatorCore` library | `Book`, `LibraryStore`, queue models, `SelectionRules`, `ActionCounts`, `BookFilter`, `SelectionCriterion`, `SelectionMode`, `SmartCollection`, `SmartCollectionPlanner`, the control protocol, `LineSocket`, `LineSocketServer`, and `AppLog`. |
| Engine | `KindleAutomatorEngine` library | `KindleAccess` (per-target System & App Protection Override), `KindleDriver` (AX actions), `EscapeMonitor` (event tap), `KindleScreenshot` (ScreenCaptureKit), `Speaker` and `Announcer` (say-voice), and `AutomatorEngine` (action execution). |

### State flow

`AppModel` is the single `@MainActor @Observable` source of truth. It holds `books`, `selection`, `sortOrder`, `queue`, `selectedQueueActions`, `isPaused`, `voiceEnabled`, `maintainSmartCollections`, and status values.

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
| Unread | `ZRAWISUNREAD=1`. It drives the Mark as Unread count and skip rule, and the Unread and Read reading collections. |
| Reading progress | `ZRAWCURRENTPOSITION / ZRAWMAXPOSITION`, clamped to 0 through 1. It is nil when the maximum is zero. It drives the Reading reading collection. |

### Action rules

| Action | Applies to | Kind of work |
| --- | --- | --- |
| Download | Selected items with state cloud only. Samples, documents, dictionaries, and audio companions count. | Open each book's menu with AXShowMenu, press Download or Download with Audible, then wait for the database state to become downloaded. |
| Remove Download | Selected items with state downloaded. | Open each book's menu, press Remove Download, then wait for the database state to become cloud only. |
| Mark as Unread | Selected items that are not already unread. | Open each book's menu, press Mark as Unread, then confirm the unread flag. |
| Select in Kindle | Every selected item. | Cmd-click cells with synthetic input events and leave the selection in place. This needs input-event access, so it runs only when `CGPreflightPostEventAccess()` is true. With Kindle-only System & App Protection Override it fails with a clear message. |
| Add to Collection | Selected items not already in the target collection. The menu lists every collection with its applicable count and disables collections with a count of 0. | Open each book's menu with AXShowMenu, press Add to Collection, press the collection row in the sheet, press Done, then wait for the database to show the membership. |
| Remove from Collection | Selected items in the target collection. The menu lists every collection with its applicable count and disables collections with a count of 0. | Same Add to Collection sheet flow, which toggles membership. Pre-checks skip books that are not in the collection, then confirms the membership is gone. |
| Create Collection | The Create Collection menu has Create Empty Collection and Create from Selection. | Press Add new in the library sidebar, set the collection name field through AX actions, press Create, wait for the collection in the database, and dismiss the Add Items to Collection picker that Kindle opens for a new collection. Create from Selection then runs the Add to Collection flow for each selected book. |
| Remove Collection | The Remove Collection menu lists every collection. A confirmation alert runs first. | Open All collections from the library sidebar, find the collection tile, show its menu with AXShowMenu, press Remove Collection, press Delete in the confirmation sheet, then wait for the collection to leave the database. |
| Maintain Reading Collections | One View menu checkbox. Off by default. | Plan create, add, and remove steps for Unread, Reading, and Read from the database, then run the Create Collection and membership flows. Finished is never planned. See Automated reading collections below. |

- Series members sit in a series view, not in the main library grid. For per-book menu actions the engine presses the series cell with AXPress, handles its members inside the series view, then presses `OutOfBookNavigationBar.BackButton`.
- Inside a series view, never send Escape and never press the Library button. Both exit the series.
- The engine processes books one at a time with the per-book context menu. This works with Kindle-only System & App Protection Override and avoids selection limits. The selection flow (Cmd-click, Actions menu) remains only for `select-in-kindle` when input-event access exists.
- Kindle shows one selection at a time. `select-in-kindle` keeps library selections visible. Series targets win only when every target belongs to that one series, and then the series view stays open.
- A target that is not found in the grid gets the result `Failed: Not found in Kindle library`. An item that already matches the action gets `Skipped` with a reason.
- A missing System & App Protection Override or Input Monitoring grant, or a closed Kindle app, fails the action with a clear message. The request opens the system prompt for the missing grant.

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
- Collection actions name the collection in quotes:
  - Pending: `Queued: Add to Collection "test" 2 books: id1, id2`. Running: `Adding to collection "test" 1/2 remaining books: id2`. Finished: `Added to collection "test" 2/2 books.`
  - Create: `Queued: Create collection "New Shelf"`, or `Queued: Create collection "New Shelf" with 2 books: id1, id2` when books are chosen. Running: `Creating collection "New Shelf"`. Finished: `Created collection "New Shelf".` or `Created collection "New Shelf" 2/2 books.`
  - Remove collection: `Queued: Remove collection "Old Shelf"`, `Removing collection "Old Shelf"`, and `Removed collection "Old Shelf".`
  - Maintain: `Queued: Maintain reading collections (Unread, Reading, Read)`. While running, a progress note names the collection and count, such as `Adding to "Unread": 3/12 books`. Finished: `Maintained reading collections.` or a failure message that lists the failed steps.

### Announcements

- The first action of a run cycle speaks `Starting the Kindle queue. Do not use the machine. Press Escape to stop.` with the Glass sound before any Kindle work.
- The end of the cycle speaks the summary with the Ping sound, such as `Queue complete. 2 finished.` Escape speaks `Stopped.`
- `--quiet` on an action, a disabled Voice checkbox, or no first action of the cycle disables the speech for that cycle.
- `Speaker` runs the bundled `say-voice.swift` through `/usr/bin/swift`. macOS lets only Apple-signed processes use the Siri natural voices, so the compiled app cannot call those voices in process. The script comes from the say-voice Swift Package dependency at build time.

### Control protocol

- Socket: `~/Library/Application Support/Kindle macOS Automator/control.sock`, mode 0600. No network port.
- Transport: one JSON request line, one JSON response line. `queue.watch` keeps the connection open and writes a `QueueEvent` line on every queue change.
- Commands: `status`, `books`, `refresh`, `enqueue`, `queue.list`, `queue.watch`, `queue.pause`, `queue.resume`, `queue.clear`, `wait`, `open`, `quit`.
- `enqueue` accepts a `collection` field for the four collection actions. `create-collection` without book IDs creates an empty collection; with IDs it creates the collection and adds those books. `maintain-collections` is not accepted from the CLI; maintenance runs only from the app menu checkbox.
- Raw developer diagnostics: `debug.tree` writes the Kindle AX tree to the diagnostics folder. `debug.press`, `debug.type`, `debug.act`, and `debug.ax` press elements, set a text field, or perform an AX action by identifier, label, or cell ID. They use the same 0600 socket, never touch the queue, and exist for exploring Kindle UI changes without adding a second helper app.
- When the socket is absent, the CLI starts the installed app with `open -g -n <app> --args --background`. The app then uses the accessory activation policy and shows no window until someone calls `open`.
- `wait` returns when the named action finishes or the queue is idle. A timeout of 0 waits without a limit.
- CLI exit codes: 0 success, 1 an action failed or was cancelled, 2 usage error, 3 connection or app error, 4 timeout.

### Log, windows, and menus

- Log file: `~/Library/Application Support/Kindle macOS Automator/log.txt`. Diagnostics such as AX trees and failure screenshots go in the `diagnostics` folder beside it.
- The View menu has Refresh Library (Command-R), Show Log (Command-L), and a Maintain Reading Collections (Unread, Reading, Read) checkbox. Show Log opens a separate window that streams the log file. The checkbox state persists in `UserDefaults`.
- The Window menu has Show Main Window (Command-0). Closing the main window keeps the app and its queue alive. The Dock icon and the menu reopen the window.
- Toolbar Select, Only, and Unselect are pull-down menus. Select has All, None, Read, Unread, Downloaded, Cloud, Type, and Collection. Only has the same items except None. Unselect has the same items except None. Select adds matching rows to the selection. Only replaces the selection with the matching rows, so it first clears everything else. Unselect removes matching rows. The Type and Collection submenus list the values present in the library. The rules live in `SelectionCriterion` and `SelectionMode`, and unit tests cover all three modes.
- Toolbar Add to Collection and Remove from Collection are pull-down menus with one item per collection in the library, each showing the applicable count, such as `test (2)`. The count is the selected books not already in that collection for Add, and the selected books in that collection for Remove. Collections with a count of 0 are disabled.
- Toolbar Create Collection opens a name prompt after choosing Create Empty Collection or Create from Selection. The name must not exist yet. A confirmation alert precedes Remove Collection from the menu that lists every collection. Book actions are queued; the app never edits a collection directly.
- The toolbar is a horizontal scroll view, so the full set of buttons and menus stays reachable in a narrow window.
- While the app runs it holds `PreventUserIdleDisplaySleep` and `PreventUserIdleSystemSleep` assertions named "Kindle macOS Automator is running". Quitting releases both. This keeps macOS from locking while a queue runs, which also keeps a temporary System & App Protection Override approval alive. The assertions appear in `pmset -g assertions`.

### Automated reading collections

- The View menu checkbox Maintain Reading Collections (Unread, Reading, Read) is the only switch. It is off by default. Turning it off removes pending maintenance actions and cancels a running one. Nothing runs while it is off.
- Rules in `SmartCollection`, from Kindle database columns:
  - Only full books count (`type == .book`, from `ZRAWBOOKTYPE` 10 and 19). Samples, documents, dictionaries, audiobooks, and other items stay out.
  - **Unread**: `ZRAWISUNREAD = 1`.
  - **Read**: `ZRAWISUNREAD = 0`.
  - **Reading**: reading progress is above 0 and below 0.99.
- **Finished is not automated.** The user keeps Finished as a manual collection because it duplicates Read. `SmartCollection` has no Finished case, so the planner never creates it, adds to it, removes from it, or uses it as a reason to queue work.
- Unread and Read follow the Kindle read flag and partition full books. Reading follows reading progress and is independent, so a book can be in Unread or Read and also in Reading. Change the progress thresholds in one place, `SmartCollection`, if the user wants different rules.
- `SmartCollectionPlanner` compares the desired members with `ZCOLLECTIONITEM` and returns create, add, and remove lists per collection. The engine runs them in order Unread, Reading, Read through the same create and membership flows as manual actions.
- Name collision: if a collection named Unread, Reading, or Read already exists, enabling the checkbox takes it over. The planner adds missing books and removes books that do not match the rule, which rewrites any manual collection with that name. This is why the checkbox is off by default and must not be enabled during testing without the user's request. A manual collection with any other name, including Finished, is never selected or changed.
- Retry guard: `AppModel` stores the signature of the last maintenance plan it attempted. It queues maintenance when the checkbox is on and no maintenance action is pending or running, the plan is not empty, and the signature differs from the last attempt. A successful run that leaves no work does not repeat. A new import, progress change, or collection edit changes the signature and queues another run. A failed run does not loop. Toggling the checkbox on clears the guard.

## 4. Hard-won lessons and revisions

These rules come from live work with Kindle for Mac 7.71 (bundle id `com.amazon.Lassen`). Each rule prevents a specific failure.

### Permissions and signing

- Never grant System & App Protection Override, Input Monitoring, or Screen Recording to Terminal, Ghostty, iTerm2, OpenCode, or another harness. Build a task-specific app with its own icon, bundle id, and stable signature. Grant the permissions to that app only.
- Sign with a stable identity. A grant keys to the code requirement: `identifier "com.bevry.kindle-macos-automator" and certificate root = H"…"`. An ad-hoc signature changes on every build, so macOS asks again.
- Launch the installed app from `~/Applications` when it must request a permission. Running the raw binary from a terminal can attribute the prompt to the terminal.
- System & App Protection Override is required to read and control Kindle. Input Monitoring is required for the global Escape event tap.
- The Escape event tap must run on its own thread. A global `NSEvent` monitor did not receive Escape while the automation loop blocked the main run loop.
- Tag synthetic events with `eventSourceUserData = 0x4B44484C` ("KDHL"). The Escape tap ignores tagged events, so synthetic Escape can close menus without aborting. Only a real keyboard Escape aborts.
- Command-Escape is reserved by macOS Accessibility Reader. Option-Escape and Fn-Escape were rejected too. Use plain Escape plus event tagging.

### Permissions on macOS 27

- The database lives in the Kindle app container at `~/Library/Containers/com.amazon.Lassen/Data/Library/Protected/BookData.sqlite`, with its `-wal` and `-shm` files beside it. macOS 27 protects other apps' data containers with `kTCCServiceSystemPolicyAppDataDetailed`.
- macOS 27 release notes: access to another developer's app data containers is denied by default and no longer prompts the user. The user manages this access in System Settings > Privacy & Security > Files & Folders. The release notes also state that an app with a bundle identifier can be granted access to a specific app data container there. A process without a bundle identifier cannot, and needs Full Disk Access instead. This is why the app is a real bundle with its own identifier.
- On macOS 27.3, the attempt produces no dialog for our app. tccd logs `Denied (Service Policy)`, records the request, and the SQLite open returns `authorization denied`. The app shows the Files & Folders guidance and an Open Files & Folders button. Do not wait for an App Data prompt.
- On macOS 27.3 the user-facing permission for UI automation is System & App Protection Override. The user approves non-Apple apps under System Settings > Privacy & Security > System & App Protection Override, with Choose Apps (specific target apps) or Override System Protections (the entire Mac and all apps). The Accessibility pane lists only Apple-designated apps. The app asks only for Kindle through Choose Apps and does not request Override System Protections.
- System & App Protection Override is requested for the Kindle for Mac bundle identifier only. On macOS 27.3 or later, `AXIsProcessTrustedWithOptions` takes `kAXTrustedCheckOptionTargetBundleIdentifier` (`com.amazon.Lassen`) plus `kAXTrustedCheckOptionPrompt`. The check uses the same key without the prompt. The result is advisory, and a rejected request returns `kAXErrorAPIDisabled`. On macOS 27.0 to 27.2 the app falls back to the global check. See `KindleAccess.swift`.
- A grant for System & App Protection Override can change at any time. Poll the per-target check instead of caching the answer.
- macOS 27.3 suppresses the prompt for apps without an Apple prompting entitlement. universalAccessAuthWarn logs phase=notEntitled and phase=recentlyDenied, and tccd answers Denied (Service Policy). The target-specific request still names Kindle for Mac, but the system only lists the app under Recently Requested in the System & App Protection Override pane.
- There is no public API or Info.plist key to prefill the Choose Apps list. The app opens a persistent Permission Steps help window (floating, no action buttons, live checkmarks, closes when every permission is on) and the pane. This is the entitlement-free path; there is no public entitlement to request a prompt for an independent app. The user adds the app with +, clicks Choose Apps (not Override System Protections), then adds Kindle (Amazon Kindle.app) with + and picks Ask First or At Any Time.
- The app reports a functional `libraryAccess` state (granted, denied, or unknown) from the database open result. It does not depend on Full Disk Access. A Full Disk Access grant also works, because it is a superset.
- The grant keys to the stable code requirement (identifier plus certificate root), so rebuilds with the same identity keep it. Quit and reopen the app after a grant because TCC caches the answer per process.
- To clear stale or denied records for this app, run `tccutil reset SystemPolicyAppDataDetailed com.bevry.kindle-macos-automator`, `tccutil reset SystemPolicyAppData com.bevry.kindle-macos-automator`, or `tccutil reset SystemPolicyAllFiles com.bevry.kindle-macos-automator`. Never run `tccutil reset All`.
- A Kindle app that is not installed or sits on an unmounted volume makes tccd fail with `access requires indirect object have an associated app bundle`. Mount the volume that holds the Kindle app before you test.

### macOS 27.3 input events and Kindle-only access

- Per-target System & App Protection Override (Choose Apps, Kindle for Mac only) allows AX requests to Kindle. It does not allow synthetic input events. `CGPreflightPostEventAccess()` is false, and WindowServer logs `EventQuarantine: reject a post at the HID tap` for `CGEvent.post`. `CGEvent.postToPid` mouse clicks do not select cells either.
- Posting input events belongs to the broad System & App Protection Override grant (Override System Protections). The app does not ask for it.
- Pure AX actions are enough for per-book actions. `AXShowMenu` on a cell opens its context menu. The items are `AXButton` elements with identifiers ending in `Action`: Add to Collection, Mark as Read or Mark as Unread, Remove Download, Download or Download with Audible. `AXPress` on the item runs it. `CancelBookSelectionAction` closes the menu.
- `AXScrollDownByPage` and `AXScrollUpByPage` scroll the grid. `AXScrollToVisible` brings a found cell on screen. `AXPress` on a book cell opens the book details sheet or the reader, so never use it to select a book.
- `AXSelected` is not settable on a cell. The Edit > Select All menu item is disabled in the library grid. There is no pure-AX way to select specific cells, so `select-in-kindle` needs synthetic clicks.
- `AXPress` on `Close Book`, then `AXCancel` on `ReaderView`, then Escape closes the reader before the library work starts. A details sheet has a `Close` button.
- When the Choose Apps entry is Ask First, macOS shows `Allow "Kindle macOS Automator.app" to temporarily control "Kindle.app"?` with Allow Until Tomorrow. That is the temporary approval. Set the target to At Any Time in the Choose Apps sheet or its info panel to keep access. A temporary grant stops giving the full AX tree after the target restarts or the screen locks. The tree then returns nested `AXApplication` elements, which means no access.

### AX tree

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

### Collection UI (Kindle 7.71)

- **Add to Collection sheet.** Open a book's context menu with `AXShowMenu`, press the `Add to Collection` item (identifier ends in `AddToCollectionBookAction`), then wait for the sheet. The sheet has `OOBCollectionAddition.DoneButton` (Done) and `OOBCollectionAddition.AddButton` (Create New Collection). Its collection list is virtual: rows are `AXStaticText` elements about 384 by 31 points with the collection name as their description and both `AXPress` and `AXScrollDownByPage` actions. A row is not in the tree until it is scrolled into view. Scroll the list by performing `AXScrollDownByPage` on the first row, not on a scroll area. Pressing a row toggles membership immediately and the database updates before Done is pressed. Press Done when finished. Confirm the toggle in the database and fail the book if it did not change.
- **New collection in the sheet.** `OOBCollectionAddition.AddButton` opens an Add to New Collection dialog with a text field, Add, and Cancel. The app does not use this path: it creates the collection first and then adds books, so empty and from-selection creation share one flow and failures are easier to report.
- **Create empty collection.** In the library view, the sidebar has an `Add new` item (pressable `AXStaticText`). Pressing it opens a Create New Collection dialog with a text field and Create and Cancel buttons. Set the field value through `kAXValueAttribute` on the `AXTextField`, then press Create. After a new collection is created, Kindle opens an `Add Items to Collection: <name>` picker (heading, a Cancel button, and its own item list). Dismiss it by pressing Cancel before doing anything else. Wait for the database to list the collection before reporting success.
- **Remove collection.** From the library view, press the sidebar item `All collections`. Collection tiles are `AXButton` elements whose description looks like `<name>. Collection. <count> items`, and the tile grid may need paging. Perform `AXShowMenu` on the tile, press `Remove Collection` (identifier ends in `RemoveCollectionAction`), then press `Delete` in the Delete Collection? alert. Pressing the tile itself opens the collection. Wait for the database collection list to drop the name, then press `OOBAppChrome.library` to return to the library view. A leftover Add Items picker from a failed earlier step blocks the collection tiles: dismiss it with Cancel before looking for tiles.
- **Browsing a collection.** Pressing the sidebar item whose description equals the collection name opens that collection. A collection view has buttons for Download Collection, Edit Collection, Add Book, and, for rename, Rename Collection (`LibraryCollectionDetailsView*` identifiers). Edit Collection shows Done and Remove. The app does not need collection browsing for membership actions because the Add to Collection sheet is enough.
- Collection names can contain spaces. Match the exact name in the sheet rows, and for tiles match the prefix `<name>. Collection.`.

### Speech on macOS 27.3

- `AVSpeechSynthesizer.write` on macOS 27.3 can deliver all audio buffers and then never deliver the final zero-frame buffer. say-voice waited for that buffer until its 120 second timeout. say-voice now treats a one second gap after audio as the end of the utterance. This app pins say-voice at revision 8db07ca and bundles the generated script.
- If speech fails, the engine logs the error and continues. Speech must not block an action for minutes.

### Speech and diagnostics

- Speech is the opening and closing announcement only. Do not add interim announcements; they queued up, arrived late, and made finished runs look active. The opening announcement blocks before any click.
- A real keyboard Escape aborts at any check. Check the abort flag before and after every click, during every sleep, and before the menu press.
- Take a screenshot on any click that does not register. Use it when AX readings and visible state disagree. Screen Recording is optional for the app; capture skips and logs when the grant is absent.
- Write the AX tree on failures into the diagnostics folder: `actions-open.txt`, `click-failure-tree.txt`, `series-open-failure.txt`, and `series-back-failure.txt`.

### Kindle download behaviour

- The Kindle app downloads about three items at a time and only while it is open.
- The local database tracks the UI state almost at once: 0 cloud only, 1 downloading, 3 downloaded. The app reads it read-only to confirm results.
- The app download queue can stall. The engine stops waiting when no target changes state for 120 seconds, or after 1800 seconds in total, and reports the remaining targets as failed.

## 5. Build, permissions, and distribution

- `Package.swift` uses `swift-tools-version: 6.4`, `.macOS(.v27)`, and Swift language mode 5. Xcode 27.3 supplies Swift 6.4.4.
- Dependencies: `bevry-vibes/macos-tcc` 0.1.2 (`MacosTCC`) and `bevry-vibes/say-voice` pinned to a revision (`SayVoiceCore`, and the source of the bundled script).
- `scripts/build.sh` builds the release binary, creates the app bundle with `assets/Info.plist`, `assets/AppIcon.icns`, and the generated `say-voice.swift`, signs through macos-tcc's `sign-helper-app.sh`, installs to `~/Applications/Kindle macOS Automator.app`, registers it with LaunchServices, and links `/usr/local/bin/kindle-macos-automator` to the app binary.
- The CLI and the GUI are the same binary. Arguments that name a CLI command start the CLI. No arguments, `--background`, or a LaunchServices `-psn` argument start the app.
- Permissions for the app: Files & Folders access to the Kindle app data container (required for the library database), System & App Protection Override (required), Input Monitoring (required for Escape), Screen Recording (optional, diagnostics only). A new bundle id needs a one-time grant for the first three. The banner's Request Permissions button opens the Files & Folders pane and asks for System & App Protection Override and Input Monitoring.
- macOS 27 denies access to another app's data container by default and does not prompt. The user grants access to the specific folder in System Settings > Privacy & Security > Files & Folders. Full Disk Access also works, but it is a superset and is not required. See the permissions lesson in section 4.
- Release artifacts: zip the app with `ditto -c -k --keepParent` and attach a `.sha256` sidecar. Follow the release flow in bevry-vibes skills.

## 6. Decision register

| Decision | Reason | Reopen when |
| --- | --- | --- |
| SwiftUI views with Observation, AppKit windows and menus | One observable model feeds all views. AppKit keeps window reopen and background launch simple. | The table needs features that SwiftUI cannot give, or a cross-platform UI becomes a goal. |
| Custom-drawn toolbar row inside the window | Counts change with the table selection, and buttons with live counts and pull-down menus fit better in a scrollable row than in a native toolbar. | A native toolbar can show the same labels without crowding. |
| One app process owns the engine; the CLI uses a local socket | Two engines would fight over the Kindle window and selection. CLI actions appear in the GUI queue. | Never, unless Kindle gains a supported local API. |
| Unix domain socket in Application Support, mode 0600 | Local-only, no network listener, no port conflicts. | An MCP server or sandbox requires another transport. |
| Queue in memory only | No action starts after launch without a new request. | The user asks to resume a queue across restarts. |
| Requirement: macOS 27 and Swift 6.4 | The app is for the latest rolling release whose stable release is at least three months old. | A newer stable release passes the three-month age. |
| say-voice as a Swift Package dependency, script run by `/usr/bin/swift` | No external install. The script keeps Siri natural voices. | Apple lets third-party apps list Siri voices directly. |
| Table data from BookData.sqlite, actions through AX | The database is fast, complete for metadata, and read-only. Only actions need the UI. | Amazon changes the database schema. |
| Series from `ZGROUP` and `ZGROUPITEM`, with a discovered-series fallback | The database has the membership list without touching Kindle. The grid still gets the final word. | Kindle stores series only in the UI again. |
| Per-book context menus for Download, Remove Download, and Mark as Unread | Works with Kindle-only System & App Protection Override, needs no synthetic input, and has no selection state to lose. | Kindle removes a menu item, or bulk selection becomes available without input events. |
| Select in Kindle needs input-event access | Synthetic clicks are blocked under per-target System & App Protection Override on macOS 27.3. | Apple adds per-target event posting, or the user grants Override System Protections. |
| Collection membership through the per-book Add to Collection sheet | Works with Kindle-only System & App Protection Override, avoids selection limits, toggles through one sheet, and the database confirms every change. | Kindle exposes a direct collection action or bulk collection editing. |
| Collection creation and removal through sidebar and All collections menus | Pure AX actions, verified against the database, and no synthetic input is needed. | Kindle changes the sidebar or collection tile menus. |
| Create from Selection creates first, then adds books | One creation path, clear errors, and the same membership engine as manual Add to Collection. | The Add to New Collection sheet becomes faster or more reliable than the sidebar path. |
| Only, Select, and Unselect share `SelectionMode` in Core | One testable definition for union, replacement, and subtraction. | Selection rules gain another operation. |
| Automated reading collections are opt-in and off by default | Taking over an existing collection with the same name rewrites the user's manual membership. A single checkbox fits the request and keeps every other launch untouched. | Never make it run without the user's click. |
| Automated collections are Unread, Reading, and Read; Finished stays manual | Finished duplicates Read, so automating both would fight over the same books. Leaving Finished manual keeps the user's curated collection untouched. | The user asks to automate Finished or another collection. |
| Developer diagnostics over the local control socket | The socket is local and 0600. Tree dumps and element presses speed up Kindle UI discovery without a separate helper app. | The socket gains remote access or Kindle exposes a supported API. |

## 7. Open items and follow-ups

- Mark as Read: the toolbar button and count exist but are disabled.
- Automated reading collections: the rules and planner for Unread, Reading, and Read have unit tests, including a check that a manual Finished collection is never planned. Live verification is still needed with a library that has no manual collection named Unread, Reading, or Read, and the user should confirm the rules and thresholds before enabling the checkbox.
- Verify the per-book menu engine live: Download, Remove Download, and Mark as Unread against a Kindle window, including any confirmation dialog.
- Select in Kindle works only when input-event access is present. Document the override option or find a pure-AX selection path if Apple adds one.
- MCP server: `kindle-macos-automator mcp` over stdio, forwarding `books_list`, `enqueue_action`, `queue_status`, and `queue_wait` to the same socket.
- CI workflow: `swift build` and `swift test` on the pinned Xcode image, plus a bundle build check.
- Release workflow: version bump, annotated tag with the changelog, and zipped app artifact with a checksum.
- Confirm that a changed series list in the database is enough for every library, using the discovered-series fallback as the guard.

### Consideration: automated genre collections

- The Kindle database has no genre, subject, or BISAC column. `ZGROUP` holds series, not genres. The app cannot derive genres from the library alone, so genre collections are not viable as a pure database feature.
- Genres need an outside source: a metadata service keyed by ASIN or title and author (for example Open Library or Google Books subjects), Amazon product details, publisher ONIX subject codes, or a user-curated mapping file. External lookups mean network access, rate limits, and matching mistakes, which conflicts with the app's current design of no network connections and local-only data.
- A pragmatic follow-up is an opt-in local mapping file (ASIN or normalized title and author to genre names) that the user can fill or import from a script. A list-based planner would reuse the collection engine to keep one collection per mapped genre, with deduplication and a preview before applying. Keep this out of the current version until the user wants to curate or import the metadata.

### Consideration: Adler collections

- **How to Read a Book reading list** (Adler and Van Doren, 1972) is a curated list of recommended titles and authors, with some entries that are essays or chapters rather than whole books.
- **Great Books of the Western World** is a 54-volume set of works by many authors. Many volumes collect multiple works, so one Kindle title rarely maps one-to-one to one volume, and editions vary.
- **A Syntopicon** is the two-volume index of great ideas that opens the Great Books set. It is a reference index, not a reading list, and few readers own it as Kindle titles. It probably does not need its own maintained collection; if the owner has those volumes on Kindle, they can join a Great Books collection or stay out.
- Kindle has no metadata for any of these lists. Implementation needs a static curated bibliography in the repo or user data (title, author, optional ASIN, list membership, notes) and a matcher that maps entries to Kindle library books by normalized title and author, with an ASIN override when an edition title differs. Matching should run against the local library only and report unmatched entries rather than guessing.
- Best shape: one list-based planner over three separate curated lists, reusing the automated collection engine. Each list becomes its own collection (`How to Read a Book`, `Great Books`, optional `Syntopicon`) because the lists overlap and users browse them for different reasons; Kindle collections are tags, not folders, so overlap costs nothing. Keep creation and maintenance opt-in like the reading collections, and offer a one-shot create-from-list action instead of silently creating collections. A combined Adler collection adds little unless the owner wants one checklist, in which case it can be a fourth list built from the union.
