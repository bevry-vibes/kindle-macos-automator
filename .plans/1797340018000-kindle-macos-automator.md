* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1797340018000-kindle-macos-automator.companion.md](1797340018000-kindle-macos-automator.companion.md)

# kindle-macos-automator: initial release

## goal

Move the Kindle for Mac download automation into its own public repository as a native app with a GUI and a CLI. Remove every link to the original private project, its history, its books, and its account. Keep the hard-won automation lessons as generic rules in [DESIGN.md](../DESIGN.md).

## agreed decisions

- **UI:** SwiftUI with Observation for views and state; AppKit for app lifecycle, windows, and menus. One `@Observable AppModel` feeds the toolbar, table, queue drawer, and status strip. No Liquid Glass work.
- **Platform:** macOS 27 and Swift 6.4 (Xcode 27.3). The target follows the latest rolling release whose stable release is at least three months old.
- **Window:** toolbar row at the top, library table in the middle, queue drawer below, status strip at the bottom. View > Show Log opens a streaming log window.
- **Queue:** in memory only. Actions start when queued unless paused. Pause stops new actions. Clear Queue cancels the active action and removes all actions. Clear Actions removes checked actions.
- **Actions:** Download, Remove Download, Mark as Unread, Select in Kindle, and (added later) Add to Collection, Remove from Collection, Create Collection, Remove Collection. Mark as Read is a disabled placeholder.
- **Download scope:** every cloud-only selected item counts, including samples, documents, dictionaries, and audio companions.
- **CLI:** the same binary acts as a CLI when the first argument is a command. It talks to the running app over `control.sock`. The app starts in the background on demand. Commands: `open`, `status`, `books`, `refresh`, `enqueue <action>`, `queue list|watch|pause|resume|clear`, `wait`, `quit`. Every command accepts `--json`. `queue watch` streams NDJSON. An MCP server is a later follow-up.
- **Speech:** the say-voice Swift Package is a required dependency. The build script generates the bundled `say-voice.swift` from the package checkout; the app runs it with `/usr/bin/swift`. Spoken start and finish per run cycle, with a Voice checkbox and `--quiet`.
- **Permissions:** `MacosTCC` from bevry-vibes/macos-tcc. Accessibility and Input Monitoring belong to the app. Screen Recording is optional for failure screenshots.
- **Bundle:** `com.bevry.kindle-macos-automator`, signed with `Bevry Self-Signing`, installed to `~/Applications/Kindle macOS Automator.app`. CLI symlink at `/usr/local/bin/kindle-macos-automator`.
- **Repo:** public `bevry-vibes/kindle-macos-automator`, RPL-1.5, fresh history.

## implementation

1. Core library: Book, LibraryStore (read-only SQLite with Z_OPT row cache; authors from the archived ZSYNCMETADATAATTRIBUTES plist; series from ZGROUP and ZGROUPITEM; collections sorted alphanumerically), queue model and progress text, selection rules and counts, filters, control protocol, log, Unix line socket client and server.
2. Engine library: KindleDriver (Accessibility helpers, safe-area scrolling, floating-bar guard, selection, Actions menu press by exact label, series navigation), EscapeMonitor, KindleScreenshot, Speaker and Announcer, AutomatorEngine (download, remove download, mark unread, select in kindle; download completion wait with stall and overall limits).
3. App: AppModel (library refresh, queue runner, cycle announcements, watchers, control request handling), ControlServer, WindowCoordinator (AppKit windows hosting SwiftUI views), AppDelegate (menus), MainWindowView (toolbar, table, queue drawer, banners, status strip), LogWindowView (file tail), CLI client, argument dispatch in main.swift.
4. Build and docs: Package.swift, assets (Info.plist, icon), scripts/build.sh, AGENTS.md, DESIGN.md, README.md, plan, tests.

## verification

- `swift test`: library store with synthetic database and archive, queue text, counts, filters, protocol round trip, socket line framing.
- `scripts/build.sh`: release build, bundle, sign, install, CLI symlink.
- `say-voice.swift --dry-run`: bundled script resolves a voice without speech.
- Launch the app: library loads from the real database, table shows all 549 rows, permission banner appears until grants exist.
- CLI against the running or background app: `status`, `books --json`, `refresh`, `queue list`, `queue watch`, `enqueue select-in-kindle --id … --wait` with permissions granted, log window streams.

## follow-ups

- Collection edits and Mark as Read.
- Live verification of Remove Download labels and any confirmation dialog.
- MCP server over stdio.
- CI and release workflows.


## status (2026-12-15 night)

- Built, signed, installed, and tested. 17 unit tests pass.
- Live checks passed on macOS 27.3 with Kindle-only Accessibility: library load (549 books), Mark as Unread via the per-book menu, Remove Download (state 3 to 0), Download (state 0 to 3), speech intro and outro via the bundled say-voice script, and power assertions active while running and released on quit.
- macOS 27.3 findings and revisions are recorded in [DESIGN.md](../DESIGN.md): Files & Folders for the Kindle container, per-target Accessibility through Choose Apps (set At Any Time), no synthetic input under Kindle-only access, per-book Accessibility menus for the three actions, say-voice idle completion fix (revision 8db07ca), and the stay-awake assertion while running.
- Select in Kindle needs input-event access (System & App Protection Override). It fails with a clear message under Kindle-only access. A future path is the Select Multiple Items context menu item.
- Open follow-ups: MCP server, CI and release workflows, Mark as Read, and a pure-Accessibility selection path.

## status (2026-12-16 morning)

- Added the **Only** pull-down menu between Select and Unselect. Only replaces the selection with the matching books. Select, Only, and Unselect share `SelectionMode` in Core, with unit tests.
- Added collection actions: Add to Collection, Remove from Collection, Create Collection (empty or from selection), and Remove Collection. The toolbar menus list the collections from the database with applicable counts; Remove Collection confirms before queueing. The engine drives Kindle's Add to Collection sheet, sidebar Add new dialog, and All collections tile menus through Accessibility and verifies each change in the database.
- Added CLI support for `add-to-collection`, `remove-from-collection`, `create-collection`, and `remove-collection` with `--collection <name>`.
- Live checks passed with Kindle-only Accessibility: add to and remove from the provided test collection, create an empty collection, create a collection from a selection, and remove throwaway collections. The collection list and membership were identical to the baseline afterwards.
- Added automated reading collections (Unread, Reading, Read, Finished) with a single View menu checkbox, off by default. Rules use the Kindle read flag and reading progress in the database, limited to full books. The planner has unit tests, including the retry-guard signature. Live maintenance was deliberately not enabled because turning it on would rewrite any existing manual collection with a matching name.
- Added `DESIGN.md` sections for collection UI lessons, automated reading collections, the decision register, and design considerations for automated genre collections and Adler collections (How to Read a Book, Great Books of the Western World, A Syntopicon).
- Developer diagnostics (`debug.*` control commands) stay on the local 0600 socket and are documented in DESIGN.md.
- `swift test`: 23 tests in 7 suites pass. Rebuilt, signed, installed, and verified the release app.
