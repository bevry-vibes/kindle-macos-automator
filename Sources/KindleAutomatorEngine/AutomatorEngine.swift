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

/// Runs one queued action against the Kindle for Mac app.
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

		var action = initialAction
		action.status = .running
		action.startedAt = action.startedAt ?? Date()
		action.finishedAt = nil
		action.message = nil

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

		do {
			let driver = try prepareDriver()
			attach(driver)
			defer { attach(nil) }

			let store = LibraryStore(databaseURL: settings.databaseURL)
			switch action.kind {
			case .download:
				try performDownload(driver: driver, store: store, action: &action, report: report)
			case .removeDownload:
				try performRemoveDownload(driver: driver, store: store, action: &action, report: report)
			case .markUnread:
				try performMarkUnread(driver: driver, store: store, action: &action, report: report)
			case .selectInKindle:
				try performSelectInKindle(driver: driver, store: store, action: &action, report: report)
			}
			if isCancelled || driver.isAborted {
				cancelAllRemaining("Stopped by Escape.")
			} else {
				failAllRemaining("No result")
			}
		} catch {
			if isCancelled || (error as? DriverError).map({ if case .aborted = $0 { return true }; return false }) == true {
				cancelAllRemaining("Stopped by Escape.")
			} else {
				let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
				appLog("action stopped: \(message)")
				failAllRemaining(nil)
				action.message = message
			}
		}

		action.finalize()
		report()
		return action
	}

	// MARK: - setup

	private func prepareDriver() throws -> KindleDriver {
		guard MacosTCC.accessibility() == .granted else {
			_ = MacosTCC.request(.accessibility)
			throw EngineError.permission("Accessibility is not granted to Kindle macOS Automator. Allow it in System Settings, then run the action again.")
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
		return KindleDriver(appElement: appElement, kindlePID: app.processIdentifier)
	}

	// MARK: - shared helpers

	private struct SeriesTask {
		var cellASIN: String
		var targetIDs: [String]
		var discovered: Bool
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
					tasks.append(SeriesTask(cellASIN: container.representativeID, targetIDs: [id], discovered: false))
				}
			} else {
				libraryTargets.append(id)
			}
		}
		return (libraryTargets, tasks)
	}

	/// Select the active IDs in the library view and in every series view that holds them.
	/// Press the Actions menu item in every view that selected at least one item.
	@discardableResult
	private func runSelection(
		driver: KindleDriver,
		activeIDs: [String],
		containers: [SeriesContainer],
		menuLabels: [String]?,
		allowAudible: Bool,
		onClick: (String) -> Void,
		onMenu: ([String], MenuOutcome) -> Void
	) throws -> (clicked: [String], missing: [String]) {
		let (libraryTargets, initialTasks) = splitTargets(activeIDs, containers: containers)
		var tasks = initialTasks
		let knownRepresentatives = Set(containers.map(\.representativeID))
		var clickedAll: [String] = []
		var missingAll: [String] = []
		var handled = Set<String>()

		func pressIfNeeded(_ outcome: SelectionOutcome) throws {
			missingAll.append(contentsOf: outcome.missing)
			guard !outcome.clicked.isEmpty, let menuLabels else { return }
			clickedAll.append(contentsOf: outcome.clicked)
			let menu = try driver.pressActionMenuItem(labels: menuLabels, allowAudible: allowAudible)
			onMenu(outcome.clicked, menu)
		}

		try driver.resetToLibrary()
		if !libraryTargets.isEmpty {
			let outcome = try driver.selectCells(targets: Set(libraryTargets), insideSeries: false, progress: onClick)
			handled.formUnion(outcome.clicked)
			handled.formUnion(outcome.missing)
			try pressIfNeeded(outcome)
			if menuLabels != nil {
				// Series cells that the database does not know: try them for the unresolved targets.
				let planned = Set(tasks.flatMap(\.targetIDs))
				for (seriesASIN, _) in outcome.seriesCells where !knownRepresentatives.contains(seriesASIN) {
					let unresolved = activeIDs.filter { !handled.contains($0) && !planned.contains($0) }
					guard !unresolved.isEmpty else { break }
					guard !tasks.contains(where: { $0.cellASIN == seriesASIN }) else { continue }
					tasks.append(SeriesTask(cellASIN: seriesASIN, targetIDs: unresolved, discovered: true))
				}
			}
		}

		for task in tasks {
			let targets = task.discovered
				? activeIDs.filter { !handled.contains($0) }
				: task.targetIDs.filter { !handled.contains($0) }
			guard !targets.isEmpty else { continue }
			try driver.checkAbort()
			if driver.inSeriesView() { try driver.backFromSeries() }
			try driver.resetToLibrary()
			try driver.openSeries(cellASIN: task.cellASIN)
			try driver.clearSelection(insideSeries: true)
			let outcome = try driver.selectCells(targets: Set(targets), insideSeries: true, progress: onClick)
			handled.formUnion(outcome.clicked)
			handled.formUnion(outcome.missing)
			try pressIfNeeded(outcome)
			try driver.backFromSeries()
		}
		return (clickedAll, missingAll)
	}

	private func sleepWhileRunning(_ seconds: Double) {
		let steps = max(1, Int(seconds / 0.1))
		for _ in 0..<steps {
			if isCancelled { return }
			usleep(100_000)
		}
	}

	// MARK: - download

	private func performDownload(driver: KindleDriver, store: LibraryStore, action: inout QueuedAction, report: () -> Void) throws {
		let snapshot = snapshotMap(store)
		var clickTargets: [String] = []
		var waitingIDs = Set<String>()
		for id in action.bookIDs where action.results[id] == nil {
			if let book = snapshot[id] {
				switch book.downloadState {
				case .downloaded:
					action.setResult(BookResult(.skipped, "Already downloaded"), for: id)
				case .downloading:
					waitingIDs.insert(id)
				default:
					clickTargets.append(id)
				}
			} else {
				clickTargets.append(id)
			}
		}
		report()

		if !clickTargets.isEmpty {
			let containers = multiContainers(store)
			let result = try runSelection(
				driver: driver,
				activeIDs: clickTargets,
				containers: containers,
				menuLabels: ["Download Selected", "Download"],
				allowAudible: settings.allowAudible,
				onClick: { _ in },
				onMenu: { clicked, outcome in
					switch outcome {
					case let .pressed(label):
						appLog("download item pressed: \(label)")
						waitingIDs.formUnion(clicked)
					case let .absent(items):
						// The selection had no items that Kindle can download. Check the database once.
						let refreshed = snapshotMap(store)
						let reason = items.contains("Download with Audible")
							? "Kindle offers only Download with Audible for this item"
							: "Kindle offered no Download item for this selection"
						for id in clicked {
							if let book = refreshed[id], book.downloadState == .downloaded {
								action.setResult(BookResult(.skipped, "Already downloaded"), for: id)
							} else {
								action.setResult(BookResult(.failed, reason), for: id)
							}
						}
						report()
					}
				}
			)
			for id in result.missing {
				action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
			}
			report()
		}

		let pendingIDs = action.bookIDs.filter { waitingIDs.contains($0) && action.results[$0] == nil }
		guard !pendingIDs.isEmpty else { return }
		var remaining = Set(pendingIDs)
		var lastProgress = Date()
		let overallDeadline = Date().addingTimeInterval(settings.downloadOverallTimeout)
		while !remaining.isEmpty {
			if isCancelled || driver.isAborted {
				for id in action.bookIDs where remaining.contains(id) {
					action.setResult(BookResult(.cancelled, "Aborted"), for: id)
				}
				action.message = "Stopped by Escape."
				report()
				return
			}
			let refreshed = snapshotMap(store)
			var progressed = false
			for id in action.bookIDs where remaining.contains(id) {
				if let book = refreshed[id], book.downloadState == .downloaded {
					action.setResult(BookResult(.done), for: id)
					remaining.remove(id)
					progressed = true
				}
			}
			if progressed {
				lastProgress = Date()
				report()
			}
			if remaining.isEmpty { break }
			let now = Date()
			if now > overallDeadline {
				for id in action.bookIDs where remaining.contains(id) {
					action.setResult(BookResult(.failed, "Timed out waiting for the download"), for: id)
				}
				report()
				break
			}
			if now.timeIntervalSince(lastProgress) > settings.downloadStallTimeout {
				for id in action.bookIDs where remaining.contains(id) {
					action.setResult(BookResult(.failed, "Timed out waiting for Kindle to download"), for: id)
				}
				report()
				break
			}
			sleepWhileRunning(0.5)
		}
	}

	// MARK: - remove download

	private func performRemoveDownload(driver: KindleDriver, store: LibraryStore, action: inout QueuedAction, report: () -> Void) throws {
		let snapshot = snapshotMap(store)
		var active: [String] = []
		for id in action.bookIDs where action.results[id] == nil {
			if let book = snapshot[id], book.downloadState == .downloaded {
				active.append(id)
			} else {
				action.setResult(BookResult(.skipped, "Not downloaded"), for: id)
			}
		}
		report()
		guard !active.isEmpty else { return }

		var pressedIDs: [String] = []
		let containers = multiContainers(store)
		let result = try runSelection(
			driver: driver,
			activeIDs: active,
			containers: containers,
			menuLabels: ["Remove Download", "Remove Downloads", "Remove Selected Downloads"],
			allowAudible: false,
			onClick: { _ in },
			onMenu: { clicked, outcome in
				switch outcome {
				case let .pressed(label):
					appLog("remove-download item pressed: \(label)")
					pressedIDs.append(contentsOf: clicked)
				case let .absent(items):
					let reason = "Kindle offered no Remove Download item (menu: \(items.joined(separator: ", ")))"
					for id in clicked {
						action.setResult(BookResult(.failed, reason), for: id)
					}
					report()
				}
			}
		)
		for id in result.missing {
			action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
		}
		report()
		guard !pressedIDs.isEmpty else { return }

		var remaining = Set(pressedIDs.filter { action.results[$0] == nil })
		let deadline = Date().addingTimeInterval(settings.stateChangeTimeout)
		while !remaining.isEmpty {
			if isCancelled || driver.isAborted {
				for id in action.bookIDs where remaining.contains(id) {
					action.setResult(BookResult(.cancelled, "Aborted"), for: id)
				}
				action.message = "Stopped by Escape."
				report()
				return
			}
			let refreshed = snapshotMap(store)
			var progressed = false
			for id in action.bookIDs where remaining.contains(id) {
				if let book = refreshed[id], book.downloadState == .cloudOnly {
					action.setResult(BookResult(.done), for: id)
					remaining.remove(id)
					progressed = true
				}
			}
			if progressed { report() }
			if remaining.isEmpty { break }
			if Date() > deadline {
				for id in action.bookIDs where remaining.contains(id) {
					action.setResult(BookResult(.failed, "Kindle did not remove the download"), for: id)
				}
				report()
				break
			}
			sleepWhileRunning(0.25)
		}
	}

	// MARK: - mark unread

	private func performMarkUnread(driver: KindleDriver, store: LibraryStore, action: inout QueuedAction, report: () -> Void) throws {
		let snapshot = snapshotMap(store)
		var active: [String] = []
		for id in action.bookIDs where action.results[id] == nil {
			if let book = snapshot[id], book.isUnread {
				action.setResult(BookResult(.skipped, "Already unread"), for: id)
			} else {
				active.append(id)
			}
		}
		report()
		guard !active.isEmpty else { return }

		var pressedIDs: [String] = []
		let containers = multiContainers(store)
		let result = try runSelection(
			driver: driver,
			activeIDs: active,
			containers: containers,
			menuLabels: ["Mark as Unread"],
			allowAudible: false,
			onClick: { _ in },
			onMenu: { clicked, outcome in
				switch outcome {
				case let .pressed(label):
					appLog("mark-unread item pressed: \(label)")
					pressedIDs.append(contentsOf: clicked)
				case let .absent(items):
					let reason = "Kindle offered no Mark as Unread item (menu: \(items.joined(separator: ", ")))"
					for id in clicked {
						action.setResult(BookResult(.failed, reason), for: id)
					}
					report()
				}
			}
		)
		for id in result.missing {
			action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
		}
		report()
		guard !pressedIDs.isEmpty else { return }

		// Give the local database a moment to record the unread flag, then accept the press.
		var remaining = Set(pressedIDs.filter { action.results[$0] == nil })
		let deadline = Date().addingTimeInterval(min(settings.stateChangeTimeout, 5))
		var confirmed = Set<String>()
		while !remaining.isEmpty && Date() < deadline && !isCancelled {
			let refreshed = snapshotMap(store)
			for id in remaining {
				if let book = refreshed[id], book.isUnread == true {
					confirmed.insert(id)
				}
			}
			remaining.subtract(confirmed)
			if !remaining.isEmpty { sleepWhileRunning(0.25) }
		}
		for id in pressedIDs where action.results[id] == nil {
			if !confirmed.contains(id) {
				appLog("mark-unread: local database has not shown the unread flag for \(id) yet")
			}
			action.setResult(BookResult(.done), for: id)
		}
		report()
	}

	// MARK: - select in kindle

	private func performSelectInKindle(driver: KindleDriver, store: LibraryStore, action: inout QueuedAction, report: () -> Void) throws {
		let active = action.bookIDs.filter { action.results[$0] == nil }
		guard !active.isEmpty else { return }
		let containers = multiContainers(store)
		let (libraryTargets, tasks) = splitTargets(active, containers: containers)

		func markDone(_ id: String) {
			guard action.results[id] == nil else { return }
			action.setResult(BookResult(.done), for: id)
			report()
		}

		if !libraryTargets.isEmpty {
			if !tasks.isEmpty {
				// Kindle keeps a selection in one view at a time. The library selection stays visible.
				for task in tasks {
					for id in task.targetIDs {
						action.setResult(BookResult(.skipped, "Kindle keeps a selection in one view at a time"), for: id)
					}
				}
				report()
			}
			try driver.resetToLibrary()
			let outcome = try driver.selectCells(targets: Set(libraryTargets), insideSeries: false, progress: markDone)
			for id in outcome.missing {
				action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
			}
			report()
			return
		}

		guard let lastTask = tasks.last else { return }
		if tasks.count > 1 {
			for task in tasks.dropLast() {
				for id in task.targetIDs {
					action.setResult(BookResult(.skipped, "Kindle keeps a selection in one view at a time"), for: id)
				}
			}
			report()
		}
		// Leave the series view open with the selection active.
		if driver.inSeriesView() { try driver.backFromSeries() }
		try driver.resetToLibrary()
		try driver.openSeries(cellASIN: lastTask.cellASIN)
		try driver.clearSelection(insideSeries: true)
		let outcome = try driver.selectCells(targets: Set(lastTask.targetIDs), insideSeries: true, progress: markDone)
		for id in outcome.missing {
			action.setResult(BookResult(.failed, "Not found in Kindle library"), for: id)
		}
		report()
	}
}
