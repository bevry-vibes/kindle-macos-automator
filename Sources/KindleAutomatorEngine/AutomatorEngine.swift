import AppKit
import ApplicationServices
import Foundation
import KindleAutomatorCore
import MacosTCC

/// Errors that stop an action before it touches Kindle.
public enum EngineError: Error, LocalizedError {
	case permission(String)
	case kindleNotRunning

	public var errorDescription: String? {
		switch self {
		case let .permission(message): return message
		case .kindleNotRunning: return "The Kindle app is not running. Open Kindle for Mac and try again."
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
/// The engine uses Accessibility only. On macOS 27.3 the app holds per-target
/// Accessibility for Kindle, which allows Accessibility requests and menu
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
			throw EngineError.permission("Accessibility to control Kindle for Mac is not granted to Kindle macOS Automator. Allow Kindle macOS Automator to control Kindle for Mac in System Settings, then run the action again.")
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
}
