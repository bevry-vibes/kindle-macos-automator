import AppKit
import ApplicationServices
import Foundation
import KindleAutomatorCore
import MacosTCC

/// Errors that stop an action before it touches Kindle.
public enum EngineError: Error, LocalizedError {
	case permission(String)
	case kindleNotRunning
	case general(String)

	public var errorDescription: String? {
		switch self {
		case let .permission(message): return message
		case .kindleNotRunning: return "The Kindle app is not running. Open Kindle for Mac and try again."
		case let .general(message): return message
		}
	}
}

/// Tunable limits for one engine run.
public struct EngineSettings: Sendable {
	public var databaseURL: URL
	public var allowAudible: Bool
	/// Stop waiting for downloads when no book changes state for this many seconds.
	public var downloadStallTimeout: TimeInterval
	/// Stop waiting for downloads after this many seconds in total.
	public var downloadOverallTimeout: TimeInterval
	/// How long to wait for the local database to reflect a small state change.
	public var stateChangeTimeout: TimeInterval

	public init(
		databaseURL: URL = AppInfo.kindleDatabaseURL,
		allowAudible: Bool = true,
		downloadStallTimeout: TimeInterval = 120,
		downloadOverallTimeout: TimeInterval = 1800,
		stateChangeTimeout: TimeInterval = 20
	) {
		self.databaseURL = databaseURL
		self.allowAudible = allowAudible
		self.downloadStallTimeout = downloadStallTimeout
		self.downloadOverallTimeout = downloadOverallTimeout
		self.stateChangeTimeout = stateChangeTimeout
	}
}

/// Mutable state for one run. A reference type avoids overlapping access to an inout value.
private final class ActionRun: @unchecked Sendable {
	var action: QueuedAction
	private let onUpdate: @Sendable (QueuedAction) -> Void

	init(action: QueuedAction, onUpdate: @escaping @Sendable (QueuedAction) -> Void) {
		self.action = action
		self.onUpdate = onUpdate
	}

	func report() {
		onUpdate(action)
	}

	func failAllRemaining(_ message: String? = nil) {
		for id in action.remainingIDs {
			action.setResult(BookResult(.failed, message), for: id)
		}
	}

	func cancelAllRemaining(_ message: String) {
		for id in action.remainingIDs {
			action.setResult(BookResult(.cancelled, "Aborted"), for: id)
		}
		action.message = message
	}
}

/// Runs one queued action against the Kindle for Mac app.
///
/// The engine uses AX actions only. On macOS 27.3 the app holds per-target
/// System & App Protection Override for Kindle, which allows AX requests and menu
/// actions on Kindle but no synthetic input events. Download, Remove Download,
/// and Mark as Unread therefore use each book's context menu. Select in Kindle
/// needs synthetic clicks and runs only when input-event access is present.
///
/// Call `perform` from one background thread at a time. `cancel` is safe from
/// any thread, including the Escape event tap.
public final class AutomatorEngine: @unchecked Sendable {
	private let settings: EngineSettings
	private let lock = NSLock()
	private var abortRequested = false
	private var activeDriver: KindleDriver?

	public init(settings: EngineSettings = EngineSettings()) {
		self.settings = settings
	}

	/// Stop the active action at its next safe point.
	public func cancel() {
		lock.lock()
		abortRequested = true
		let driver = activeDriver
		lock.unlock()
		driver?.requestAbort()
	}

	private var isCancelled: Bool {
		lock.lock()
		defer { lock.unlock() }
		return abortRequested
	}

	private func attach(_ driver: KindleDriver?) {
		lock.lock()
		activeDriver = driver
		let cancelled = abortRequested
		lock.unlock()
		if cancelled { driver?.requestAbort() }
	}

	/// Execute the action and return the closed action with results.
	///
	/// `onUpdate` is called on the caller's thread with a snapshot of the action
	/// each time its results change. The caller sends these snapshots to the GUI.
	public func perform(action initialAction: QueuedAction, onUpdate: @escaping @Sendable (QueuedAction) -> Void) -> QueuedAction {
		lock.lock()
		abortRequested = false
		activeDriver = nil
		lock.unlock()

		let run = ActionRun(action: initialAction, onUpdate: onUpdate)
		run.action.status = .running
		run.action.startedAt = run.action.startedAt ?? Date()
		run.action.finishedAt = nil
		run.action.message = nil

		do {
			let driver = try prepareDriver()
			attach(driver)
			defer { attach(nil) }

			let store = LibraryStore(databaseURL: settings.databaseURL)
			switch run.action.kind {
			case .download:
				try performDownload(driver: driver, store: store, run: run)
			case .removeDownload:
				try performRemoveDownload(driver: driver, store: store, run: run)
			case .markUnread:
				try performMarkUnread(driver: driver, store: store, run: run)
			case .selectInKindle:
				try performSelectInKindle(driver: driver, store: store, run: run)
			case .addToCollection:
				try performCollectionMembership(driver: driver, store: store, run: run, adding: true)
			case .removeFromCollection:
				try performCollectionMembership(driver: driver, store: store, run: run, adding: false)
			case .createCollection:
				try performCreateCollection(driver: driver, store: store, run: run)
			case .removeCollection:
				try performRemoveCollection(driver: driver, store: store, run: run)
			case .maintainCollections:
				try performMaintainCollections(driver: driver, store: store, run: run)
			}
			if isCancelled || driver.isAborted {
				run.cancelAllRemaining("Stopped by Escape.")
			} else {
				run.failAllRemaining("No result")
			}
		} catch {
			if isCancelled || (error as? DriverError).map({ if case .aborted = $0 { return true }; return false }) == true {
				run.cancelAllRemaining("Stopped by Escape.")
			} else {
				let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
				appLog("action stopped: \(message)")
				run.failAllRemaining(nil)
				run.action.message = message
			}
		}

		run.action.finalize()
		run.report()
		return run.action
	}

	// MARK: - setup

	private func prepareDriver() throws -> KindleDriver {
		guard KindleAccess.accessibilityStatus() == .granted else {
			_ = KindleAccess.requestAccessibility()
			throw EngineError.permission("System & App Protection Override for Kindle for Mac is not granted to Kindle macOS Automator. Allow Kindle macOS Automator to control Kindle for Mac in System Settings > Privacy & Security > System & App Protection Override, then run the action again.")
		}
		guard MacosTCC.inputMonitoring() == .granted else {
			_ = MacosTCC.request(.inputMonitoring)
			throw EngineError.permission("Input Monitoring is not granted to Kindle macOS Automator. Allow it in System Settings, then run the action again.")
		}
		guard EscapeMonitor.shared.install(onEscape: { [weak self] in self?.cancel() }) else {
			throw EngineError.permission("Could not install the Escape key monitor. Allow Input Monitoring for Kindle macOS Automator, then run the action again.")
		}
		guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.kindleBundleIdentifier).first else {
			throw EngineError.kindleNotRunning
		}
		app.activate(options: [.activateAllWindows])
		Thread.sleep(forTimeInterval: 0.8)
		let appElement = AXUIElementCreateApplication(app.processIdentifier)
		appLog("access: postEvent=\(CGPreflightPostEventAccess()) targetAX=\(KindleAccess.accessibilityStatus()) inputMonitoring=\(MacosTCC.inputMonitoring())")
		return KindleDriver(appElement: appElement, kindlePID: app.processIdentifier)
	}

	// MARK: - shared helpers

	private struct SeriesTask {
		var cellASIN: String
		var targetIDs: [String]
	}

	private func snapshotMap(_ store: LibraryStore) -> [String: Book] {
		let books = (try? store.load()) ?? []
		return Dictionary(books.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
	}

	private func multiContainers(_ store: LibraryStore) -> [SeriesContainer] {
		((try? store.seriesContainers()) ?? []).filter { $0.memberIDs.count > 1 }
	}

	/// Split target IDs into main-library targets and series tasks.
	private func splitTargets(_ activeIDs: [String], containers: [SeriesContainer]) -> (library: [String], tasks: [SeriesTask]) {
		var libraryTargets: [String] = []
		var tasks: [SeriesTask] = []
		for id in activeIDs {
			if let container = containers.first(where: { $0.memberIDs.contains(id) }) {
				if let index = tasks.firstIndex(where: { $0.cellASIN == container.representativeID }) {
					tasks[index].targetIDs.append(id)
				} else {
					tasks.append(SeriesTask(cellASIN: container.representativeID, targetIDs: [id]))
				}
			} else {
				libraryTargets.append(id)
			}
		}
		return (libraryTargets, tasks)
	}

	private func sleepWhileRunning(_ seconds: Double) {
		let steps = max(1, Int(seconds / 0.1))
		for _ in 0..<steps {
			if isCancelled { return }
			usleep(100_000)
		}
	}

	/// Visit every target cell once with its per-item context menu open.
	///
	/// Library cells come first. Series members are handled inside their series view.
	/// The visit closure must either press a menu item or close the menu.
	private func visitTargets(
		driver: KindleDriver,
		store: LibraryStore,
		targets: [String],
		onMissing: (String) -> Void,
		visit: (String) throws -> Void
	) throws {
		let containers = multiContainers(store)
		let (libraryTargets, tasks) = splitTargets(targets, containers: containers)
		try driver.resetToLibrary()
		if !libraryTargets.isEmpty {
			for id in libraryTargets {
				try driver.checkAbort()
				if try driver.openContextMenu(asin: id) {
					try visit(id)
				} else {
					onMissing(id)
				}
			}
			driver.closeContextMenu()
		}
		for task in tasks {
			try driver.checkAbort()
			if driver.inSeriesView() { try driver.leaveSeriesView() }
			try driver.resetToLibrary()
			try driver.openSeriesView(representativeASIN: task.cellASIN)
			for id in task.targetIDs {
				try driver.checkAbort()
				if try driver.openContextMenu(asin: id) {
					try visit(id)
				} else {
					onMissing(id)
				}
			}
			driver.closeContextMenu()
			try driver.leaveSeriesView()
		}
	}

	/// Press the first matching item of the open context menu. Exact labels only.
	private func pressContextItem(driver: KindleDriver, labels: [String]) -> String? {
		guard let item = driver.contextMenuItem(labels: labels) else { return nil }
		guard driver.press(item.element) else { return nil }
		Thread.sleep(forTimeInterval: 0.4)
		driver.closeContextMenu()
		return item.label
	}

	private func waitForState(store: LibraryStore, id: String, timeout: TimeInterval, predicate: (Book) -> Bool) -> Bool {
		let deadline = Date().addingTimeInterval(timeout)
		while Date() < deadline {
			if isCancelled { return false }
			if let book = snapshotMap(store)[id], predicate(book) { return true }
			sleepWhileRunning(0.25)
		}
		return false
	}

	// MARK: - download

	private func performDownload(driver: KindleDriver, store: LibraryStore, run: ActionRun) throws {
		let snapshot = snapshotMap(store)
		var targetIDs: [String] = []
		var waitingIDs = Set<String>()
		for id in run.action.bookIDs where run.action.results[id] == nil {
			if let book = snapshot[id] {
				switch book.downloadState {
				case .downloaded:
					run.action.setResult(BookResult(.skipped, "Already downloaded"), for: id)
				case .downloading:
					waitingIDs.insert(id)
				default:
					targetIDs.append(id)
				}
			} else {
				targetIDs.append(id)
			}
		}
		run.report()

		if !targetIDs.isEmpty {
			try visitTargets(driver: driver, store: store, targets: targetIDs, onMissing: { id in
				run.action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
				run.report()
			}, visit: { id in
				var pressed = pressContextItem(driver: driver, labels: ["Download", "Download Selected"])
				if pressed == nil, settings.allowAudible {
					pressed = pressContextItem(driver: driver, labels: ["Download with Audible"])
				}
				if let pressed {
					appLog("download item pressed for \(id): \(pressed)")
					waitingIDs.insert(id)
					return
				}
				let menu = driver.contextMenuLabels()
				driver.closeContextMenu()
				if let book = snapshotMap(store)[id], book.downloadState == .downloaded {
					run.action.setResult(BookResult(.skipped, "Already downloaded"), for: id)
				} else {
					let detail = menu.isEmpty ? "no menu items" : menu.joined(separator: ", ")
					run.action.setResult(BookResult(.failed, "Kindle offered no Download item (menu: \(detail))"), for: id)
				}
				run.report()
			})
		}

		let pendingIDs = run.action.bookIDs.filter { waitingIDs.contains($0) && run.action.results[$0] == nil }
		guard !pendingIDs.isEmpty else { return }
		var remaining = Set(pendingIDs)
		run.report()
		var lastProgress = Date()
		let overallDeadline = Date().addingTimeInterval(settings.downloadOverallTimeout)
		while !remaining.isEmpty {
			if isCancelled || driver.isAborted {
				for id in run.action.bookIDs where remaining.contains(id) {
					run.action.setResult(BookResult(.cancelled, "Aborted"), for: id)
				}
				run.action.message = "Stopped by Escape."
				run.report()
				return
			}
			let refreshed = snapshotMap(store)
			var progressed = false
			for id in run.action.bookIDs where remaining.contains(id) {
				if let book = refreshed[id], book.downloadState == .downloaded {
					run.action.setResult(BookResult(.done), for: id)
					remaining.remove(id)
					progressed = true
				}
			}
			if progressed {
				lastProgress = Date()
				run.report()
			}
			if remaining.isEmpty { break }
			let now = Date()
			if now > overallDeadline {
				for id in run.action.bookIDs where remaining.contains(id) {
					run.action.setResult(BookResult(.failed, "Timed out waiting for the download"), for: id)
				}
				run.report()
				break
			}
			if now.timeIntervalSince(lastProgress) > settings.downloadStallTimeout {
				for id in run.action.bookIDs where remaining.contains(id) {
					run.action.setResult(BookResult(.failed, "Timed out waiting for Kindle to download"), for: id)
				}
				run.report()
				break
			}
			sleepWhileRunning(0.5)
		}
	}

	// MARK: - remove download

	private func performRemoveDownload(driver: KindleDriver, store: LibraryStore, run: ActionRun) throws {
		let snapshot = snapshotMap(store)
		var targetIDs: [String] = []
		for id in run.action.bookIDs where run.action.results[id] == nil {
			if let book = snapshot[id], book.downloadState == .downloaded {
				targetIDs.append(id)
			} else {
				run.action.setResult(BookResult(.skipped, "Not downloaded"), for: id)
			}
		}
		run.report()
		guard !targetIDs.isEmpty else { return }

		try visitTargets(driver: driver, store: store, targets: targetIDs, onMissing: { id in
			run.action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
			run.report()
		}, visit: { id in
			guard let pressed = pressContextItem(driver: driver, labels: ["Remove Download"]) else {
				let menu = driver.contextMenuLabels()
				driver.closeContextMenu()
				let detail = menu.isEmpty ? "no menu items" : menu.joined(separator: ", ")
				run.action.setResult(BookResult(.failed, "Kindle offered no Remove Download item (menu: \(detail))"), for: id)
				run.report()
				return
			}
			appLog("remove-download item pressed for \(id): \(pressed)")
			let changed = waitForState(store: store, id: id, timeout: settings.stateChangeTimeout) { $0.downloadState == .cloudOnly }
			try driver.checkAbort()
			if changed {
				run.action.setResult(BookResult(.done), for: id)
			} else {
				run.action.setResult(BookResult(.failed, "Kindle did not remove the download"), for: id)
			}
			run.report()
		})
	}

	// MARK: - mark unread

	private func performMarkUnread(driver: KindleDriver, store: LibraryStore, run: ActionRun) throws {
		let snapshot = snapshotMap(store)
		var targetIDs: [String] = []
		for id in run.action.bookIDs where run.action.results[id] == nil {
			if let book = snapshot[id], book.isUnread {
				run.action.setResult(BookResult(.skipped, "Already unread"), for: id)
			} else {
				targetIDs.append(id)
			}
		}
		run.report()
		guard !targetIDs.isEmpty else { return }

		try visitTargets(driver: driver, store: store, targets: targetIDs, onMissing: { id in
			run.action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
			run.report()
		}, visit: { id in
			guard let pressed = pressContextItem(driver: driver, labels: ["Mark as Unread"]) else {
				let menu = driver.contextMenuLabels()
				driver.closeContextMenu()
				if menu.contains("Mark as Read") {
					// Kindle shows Mark as Read only for a book that is already unread.
					run.action.setResult(BookResult(.skipped, "Already unread"), for: id)
				} else {
					let detail = menu.isEmpty ? "no menu items" : menu.joined(separator: ", ")
					run.action.setResult(BookResult(.failed, "Kindle offered no Mark as Unread item (menu: \(detail))"), for: id)
				}
				run.report()
				return
			}
			appLog("mark-unread item pressed for \(id): \(pressed)")
			let confirmed = waitForState(store: store, id: id, timeout: min(settings.stateChangeTimeout, 6)) { $0.isUnread }
			try driver.checkAbort()
			if !confirmed {
				appLog("mark-unread: local database has not shown the unread flag for \(id) yet")
			}
			run.action.setResult(BookResult(.done), for: id)
			run.report()
		})
	}

	// MARK: - select in kindle

	private func performSelectInKindle(driver: KindleDriver, store: LibraryStore, run: ActionRun) throws {
		let active = run.action.bookIDs.filter { run.action.results[$0] == nil }
		guard !active.isEmpty else { return }
		guard CGPreflightPostEventAccess() else {
			throw EngineError.permission("Selecting cells in Kindle needs input-event access, which macOS 27.3 grants only with System & App Protection Override. With Kindle-only access, Kindle macOS Automator can run book menu actions but cannot click cells to select them.")
		}
		let containers = multiContainers(store)
		let (libraryTargets, tasks) = splitTargets(active, containers: containers)

		func markDone(_ id: String) {
			guard run.action.results[id] == nil else { return }
			run.action.setResult(BookResult(.done), for: id)
			run.report()
		}

		if !libraryTargets.isEmpty {
			if !tasks.isEmpty {
				for task in tasks {
					for id in task.targetIDs {
						run.action.setResult(BookResult(.skipped, "Kindle keeps a selection in one view at a time"), for: id)
					}
				}
				run.report()
			}
			try driver.resetToLibrary()
			try driver.clearSelection(insideSeries: false)
			let outcome = try driver.selectCells(targets: Set(libraryTargets), insideSeries: false, progress: markDone)
			for id in outcome.missing {
				run.action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
			}
			run.report()
			return
		}

		guard let lastTask = tasks.last else { return }
		if tasks.count > 1 {
			for task in tasks.dropLast() {
				for id in task.targetIDs {
					run.action.setResult(BookResult(.skipped, "Kindle keeps a selection in one view at a time"), for: id)
				}
			}
			run.report()
		}
		if driver.inSeriesView() { try driver.leaveSeriesView() }
		try driver.resetToLibrary()
		try driver.openSeriesView(representativeASIN: lastTask.cellASIN)
		try driver.clearSelection(insideSeries: true)
		let outcome = try driver.selectCells(targets: Set(lastTask.targetIDs), insideSeries: true, progress: markDone)
		for id in outcome.missing {
			run.action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
		}
		run.report()
	}

	// MARK: - collection actions

	private func normalizedCollectionName(_ action: inout QueuedAction) throws -> String {
		let name = (action.collection ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
		guard !name.isEmpty else { throw EngineError.general("No collection name was given.") }
		action.collection = name
		return name
	}

	private func waitForDatabase(_ store: LibraryStore, timeout: TimeInterval, condition: ([Book], [String]) -> Bool) -> Bool {
		let deadline = Date().addingTimeInterval(timeout)
		while Date() < deadline {
			if isCancelled { return false }
			if let books = try? store.load(), let names = try? store.collectionNames(), condition(books, names) { return true }
			sleepWhileRunning(0.25)
		}
		return false
	}

	/// Toggle one book's membership in a collection through the Add to Collection sheet.
	/// The book's context menu must already be open.
	private func toggleCollectionInOpenMenu(driver: KindleDriver, store: LibraryStore, bookID: String, collection: String, expectMember: Bool) throws -> BookResult {
		guard pressContextItem(driver: driver, labels: ["Add to Collection"]) != nil else {
			driver.closeContextMenu()
			return BookResult(.failed, "Kindle offered no Add to Collection item")
		}
		var sheetOpen = false
		for _ in 0..<24 {
			if driver.addToCollectionSheetOpen() { sheetOpen = true; break }
			Thread.sleep(forTimeInterval: 0.15)
		}
		guard sheetOpen else { return BookResult(.failed, "The Add to Collection sheet did not open") }
		let found = try driver.pressAddToCollectionRow(collection: collection)
		guard found else {
			_ = driver.pressAddToCollectionDone()
			return BookResult(.failed, "Collection not found in the Add to Collection list")
		}
		Thread.sleep(forTimeInterval: 0.35)
		_ = driver.pressAddToCollectionDone()
		let confirmed = waitForDatabase(store, timeout: 4) { books, _ in
			guard let book = books.first(where: { $0.id == bookID }) else { return false }
			return book.collections.contains(collection) == expectMember
		}
		if confirmed { return BookResult(.done) }
		return BookResult(.failed, "Kindle did not update the collection membership")
	}

	private func performAddBooksToCollection(driver: KindleDriver, store: LibraryStore, run: ActionRun, collection: String, ids: [String]) throws {
		let snapshot = snapshotMap(store)
		var targets: [String] = []
		for id in ids where run.action.results[id] == nil {
			if let book = snapshot[id], book.collections.contains(collection) {
				run.action.setResult(BookResult(.skipped, "Already in collection"), for: id)
			} else {
				targets.append(id)
			}
		}
		run.report()
		guard !targets.isEmpty else { return }
		try visitTargets(driver: driver, store: store, targets: targets, onMissing: { id in
			run.action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
			run.report()
		}, visit: { id in
			try driver.checkAbort()
			let result = try toggleCollectionInOpenMenu(driver: driver, store: store, bookID: id, collection: collection, expectMember: true)
			run.action.setResult(result, for: id)
			run.report()
		})
	}

	private func performCollectionMembership(driver: KindleDriver, store: LibraryStore, run: ActionRun, adding: Bool) throws {
		let collection = try normalizedCollectionName(&run.action)
		run.report()
		let names = (try? store.collectionNames()) ?? []
		guard names.contains(collection) else {
			throw EngineError.general("No collection named \"\(collection)\" exists.")
		}
		if adding {
			try performAddBooksToCollection(driver: driver, store: store, run: run, collection: collection, ids: run.action.bookIDs)
			return
		}
		let snapshot = snapshotMap(store)
		var targets: [String] = []
		for id in run.action.bookIDs where run.action.results[id] == nil {
			if let book = snapshot[id], !book.collections.contains(collection) {
				run.action.setResult(BookResult(.skipped, "Not in collection"), for: id)
			} else {
				targets.append(id)
			}
		}
		run.report()
		guard !targets.isEmpty else { return }
		try visitTargets(driver: driver, store: store, targets: targets, onMissing: { id in
			run.action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
			run.report()
		}, visit: { id in
			try driver.checkAbort()
			let result = try toggleCollectionInOpenMenu(driver: driver, store: store, bookID: id, collection: collection, expectMember: false)
			run.action.setResult(result, for: id)
			run.report()
		})
	}

	/// Press Cancel in the Add Items to Collection picker that appears after a new collection is created.
	private func dismissAddItemsPickerIfNeeded(_ driver: KindleDriver) {
		let heading = driver.findElement(driver.appElement, maxDepth: 14) { element in
			driver.stringAttr(element, kAXRoleAttribute) == "AXHeading"
				&& driver.stringAttr(element, kAXDescriptionAttribute).hasPrefix("Add Items to Collection")
		}
		guard heading != nil else { return }
		if let cancel = driver.pressableButton(label: "Cancel") {
			_ = driver.press(cancel)
			Thread.sleep(forTimeInterval: 0.9)
		}
	}

	/// Create one empty collection through the library sidebar. Returns true when the database shows it.
	private func createEmptyCollection(driver: KindleDriver, store: LibraryStore, name: String) throws -> Bool {
		try driver.resetToLibrary()
		guard let addNew = driver.sidebarItem(label: "Add new") else {
			throw EngineError.general("The Add new collection control was not found.")
		}
		_ = driver.press(addNew)
		Thread.sleep(forTimeInterval: 1.0)
		guard driver.setVisibleTextField(name) else { throw EngineError.general("The collection name dialog did not open.") }
		Thread.sleep(forTimeInterval: 0.25)
		guard let create = driver.pressableButton(label: "Create") else {
			throw EngineError.general("The Create button was not found in the collection dialog.")
		}
		_ = driver.press(create)
		let created = waitForDatabase(store, timeout: 6) { _, names in names.contains(name) }
		if !created {
			if let cancel = driver.pressableButton(label: "Cancel") { _ = driver.press(cancel) }
			Thread.sleep(forTimeInterval: 0.4)
		} else {
			Thread.sleep(forTimeInterval: 0.4)
			dismissAddItemsPickerIfNeeded(driver)
		}
		return created
	}

	private func performCreateCollection(driver: KindleDriver, store: LibraryStore, run: ActionRun) throws {
		let name = try normalizedCollectionName(&run.action)
		run.report()
		let existing = (try? store.collectionNames()) ?? []
		guard !existing.contains(name) else {
			throw EngineError.general("A collection named \"\(name)\" already exists.")
		}
		let created = try createEmptyCollection(driver: driver, store: store, name: name)
		guard created else {
			throw EngineError.general("Kindle did not create the collection \"\(name)\".")
		}
		if !run.action.bookIDs.isEmpty {
			try performAddBooksToCollection(driver: driver, store: store, run: run, collection: name, ids: run.action.bookIDs)
		}
	}

	private func performRemoveCollection(driver: KindleDriver, store: LibraryStore, run: ActionRun) throws {
		let name = try normalizedCollectionName(&run.action)
		run.report()
		let existing = (try? store.collectionNames()) ?? []
		guard existing.contains(name) else {
			throw EngineError.general("No collection named \"\(name)\" exists.")
		}
		try driver.resetToLibrary()
		guard let allCollections = driver.sidebarItem(label: "All collections") else {
			throw EngineError.general("The All collections control was not found.")
		}
		_ = driver.press(allCollections)
		Thread.sleep(forTimeInterval: 1.4)
		var tile: AXUIElement?
		for _ in 0..<12 {
			try driver.checkAbort()
			tile = driver.collectionTile(named: name)
			if tile != nil { break }
			guard let grid = driver.findGrid() else { break }
			_ = AXUIElementPerformAction(grid, "AXScrollDownByPage" as CFString)
			Thread.sleep(forTimeInterval: 0.45)
		}
		guard let tile else {
			if let library = driver.pressableElement(identifier: "OOBAppChrome.library") { _ = driver.press(library) }
			throw EngineError.general("Collection \"\(name)\" was not found in All collections.")
		}
		_ = AXUIElementPerformAction(tile, "AXShowMenu" as CFString)
		Thread.sleep(forTimeInterval: 0.9)
		guard let removeItem = driver.pressableButton(label: "Remove Collection") ?? driver.pressableElement(identifier: "RemoveCollectionAction") else {
			throw EngineError.general("Kindle offered no Remove Collection item for \"\(name)\".")
		}
		_ = driver.press(removeItem)
		Thread.sleep(forTimeInterval: 0.9)
		guard let deleteButton = driver.pressableButton(label: "Delete") else {
			throw EngineError.general("The Delete Collection confirmation did not appear.")
		}
		_ = driver.press(deleteButton)
		let removed = waitForDatabase(store, timeout: 6) { _, names in !names.contains(name) }
		Thread.sleep(forTimeInterval: 0.5)
		if let library = driver.pressableElement(identifier: "OOBAppChrome.library") { _ = driver.press(library) }
		guard removed else {
			throw EngineError.general("Kindle did not remove the collection \"\(name)\".")
		}
	}

	// MARK: - automated reading collections

	/// Add or remove books for a collection. Returns failure descriptions and reports progress counts.
	private func updateMembership(driver: KindleDriver, store: LibraryStore, collection: String, ids: [String], member: Bool, onProgress: (Int) -> Void) throws -> [String] {
		guard !ids.isEmpty else { return [] }
		var failures: [String] = []
		var processed = 0
		try visitTargets(driver: driver, store: store, targets: ids, onMissing: { id in
			failures.append("\(id) (not found)")
			processed += 1
			onProgress(processed)
		}, visit: { id in
			try driver.checkAbort()
			let result = try toggleCollectionInOpenMenu(driver: driver, store: store, bookID: id, collection: collection, expectMember: member)
			if result.outcome != .done { failures.append("\(id) (\(result.message ?? "failed"))") }
			processed += 1
			onProgress(processed)
		})
		return failures
	}

	private func performMaintainCollections(driver: KindleDriver, store: LibraryStore, run: ActionRun) throws {
		func note(_ text: String) {
			run.action.progressNote = text
			run.report()
		}
		guard let books = try? store.load() else {
			throw EngineError.general("The Kindle library database could not be read.")
		}
		let existing = Set((try? store.collectionNames()) ?? [])
		let plans = SmartCollectionPlanner.plans(books: books, existingCollectionNames: existing)
		var failures: [String] = []
		for plan in plans where !plan.isEmpty {
			try driver.checkAbort()
			if plan.create {
				note("Creating collection \"\(plan.collection)\"")
				if (try? createEmptyCollection(driver: driver, store: store, name: plan.collection)) != true {
					failures.append("create \(plan.collection)")
					continue
				}
			}
			if !plan.add.isEmpty {
				note("Adding to \"\(plan.collection)\": 0/\(plan.add.count) books")
				let addFailures = try updateMembership(driver: driver, store: store, collection: plan.collection, ids: plan.add, member: true) { count in
					note("Adding to \"\(plan.collection)\": \(count)/\(plan.add.count) books")
				}
				if !addFailures.isEmpty { failures.append("add \(plan.collection): \(addFailures.count) failed") }
			}
			if !plan.remove.isEmpty {
				note("Removing from \"\(plan.collection)\": 0/\(plan.remove.count) books")
				let removeFailures = try updateMembership(driver: driver, store: store, collection: plan.collection, ids: plan.remove, member: false) { count in
					note("Removing from \"\(plan.collection)\": \(count)/\(plan.remove.count) books")
				}
				if !removeFailures.isEmpty { failures.append("remove \(plan.collection): \(removeFailures.count) failed") }
			}
		}
		run.action.progressNote = nil
		if !failures.isEmpty {
			throw EngineError.general("\(failures.count) collection steps failed: \(failures.prefix(3).joined(separator: "; ")).")
		}
		run.report()
	}
}
