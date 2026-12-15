import AppKit
import Foundation
import KindleAutomatorCore
import KindleAutomatorEngine
import MacosTCC
import Observation

/// A snapshot of the permissions that automation depends on.
struct PermissionSnapshot: Hashable {
	var accessibility: String = "unknown"
	var inputMonitoring: String = "unknown"
	var screenRecording: String = "unknown"
	var fullDiskAccess: String = "unknown"

	var accessibilityGranted: Bool { accessibility == TCCStatus.granted.rawValue }
	var inputMonitoringGranted: Bool { inputMonitoring == TCCStatus.granted.rawValue }
	var fullDiskAccessGranted: Bool { fullDiskAccess == TCCStatus.granted.rawValue }
}

/// The single source of truth for the GUI and the control socket.
@MainActor @Observable final class AppModel {
	static let shared = AppModel()

	// Library
	var books: [Book] = []
	var libraryError: String?
	/** granted, denied, or unknown: whether Files and Folders access to the Kindle container works. */
	var libraryAccess: String = "unknown"
	var lastRefresh: Date?
	var isRefreshing = false

	// Table
	var selection: Set<String> = []
	var sortOrder: [KeyPathComparator<Book>] = [KeyPathComparator(\Book.title, order: .forward)]

	// Queue
	var queue: [QueuedAction] = []
	var selectedQueueActions: Set<UUID> = []
	var isPaused = false
	var isRunning = false

	// Settings
	var voiceEnabled: Bool {
		didSet { UserDefaults.standard.set(voiceEnabled, forKey: Self.voiceDefaultsKey) }
	}
	var backgroundLaunch: Bool

	/// When on, the app keeps the Unread, Reading, and Read collections in sync with Kindle state. Finished stays manual.
	var maintainSmartCollections: Bool {
		didSet {
			UserDefaults.standard.set(maintainSmartCollections, forKey: Self.maintainDefaultsKey)
			appLog("maintain reading collections: \(maintainSmartCollections)")
			if maintainSmartCollections {
				smartMaintenanceAttemptedSignature = nil
				scheduleSmartMaintenanceIfNeeded()
			} else {
				cancelPendingSmartMaintenance()
			}
		}
	}

	// Environment status
	var permissions = PermissionSnapshot()
	var kindleRunning = false

	@ObservationIgnored let store = LibraryStore()
	@ObservationIgnored let engine = AutomatorEngine()
	@ObservationIgnored private let engineQueue = DispatchQueue(label: "com.bevry.kindle-macos-automator.engine", qos: .userInitiated)
	@ObservationIgnored private let libraryQueue = DispatchQueue(label: "com.bevry.kindle-macos-automator.library", qos: .utility)
	@ObservationIgnored private let announcementQueue = DispatchQueue(label: "com.bevry.kindle-macos-automator.announcement", qos: .userInitiated)
	@ObservationIgnored private var cycleActive = false
	@ObservationIgnored private var cycleAnnounced = false
	@ObservationIgnored private var cycleCompleted = 0
	@ObservationIgnored private var cycleFailed = 0
	@ObservationIgnored private var cycleCancelled = 0
	@ObservationIgnored private var isWorking = false
	@ObservationIgnored private var tickTask: Task<Void, Never>?
	@ObservationIgnored private var server: ControlServer?
	@ObservationIgnored private var watchers: [LineSocket] = []
	@ObservationIgnored var onShowMainWindow: (() -> Void)?

	private static let voiceDefaultsKey = "voiceEnabled"
	private static let maintainDefaultsKey = "maintainSmartCollections"
	@ObservationIgnored private var smartMaintenanceAttemptedSignature: String?

	private init() {
		let defaults = UserDefaults.standard
		if defaults.object(forKey: Self.voiceDefaultsKey) == nil {
			voiceEnabled = true
		} else {
			voiceEnabled = defaults.bool(forKey: Self.voiceDefaultsKey)
		}
		maintainSmartCollections = defaults.bool(forKey: Self.maintainDefaultsKey)
		backgroundLaunch = LaunchOptions.isBackground
		AppInfo.ensureSupportDirectories()
		refreshPermissions()
		refreshLibrary()
		startTicking()
	}

	// MARK: - derived values

	var selectedBooks: [Book] {
		books.filter { selection.contains($0.id) }
	}

	var counts: ActionCounts {
		ActionCounts(selected: selectedBooks)
	}

	var selectedQueueActionCount: Int {
		queue.reduce(0) { total, action in total + (selectedQueueActions.contains(action.id) ? 1 : 0) }
	}

	var queueHasRunning: Bool {
		queue.contains { $0.status == .running }
	}

	var libraryCounts: LibraryCounts {
		LibraryCounts(books: books)
	}

	/// True when every permission the app needs is granted.
	var permissionsComplete: Bool {
		permissions.accessibilityGranted && permissions.inputMonitoringGranted && libraryAccess == "granted"
	}

	// MARK: - periodic work

	private func startTicking() {
		tickTask = Task { [weak self] in
			while !Task.isCancelled {
				try? await Task.sleep(for: .seconds(1))
				self?.tick()
			}
		}
	}

	private func tick() {
		refreshPermissions()
		// Retry the library while it is not granted or has an error, so a new Files & Folders grant is picked up without a click.
		if isWorking || libraryAccess != "granted" || libraryError != nil {
			refreshLibrary()
		}
	}

	func refreshPermissions() {
		permissions = PermissionSnapshot(
			accessibility: KindleAccess.accessibilityStatus().rawValue,
			inputMonitoring: MacosTCC.status(.inputMonitoring).rawValue,
			screenRecording: MacosTCC.status(.screenCapture).rawValue,
		fullDiskAccess: MacosTCC.status(.fullDiskAccess).rawValue
		)
		kindleRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.kindleBundleIdentifier).isEmpty
	}

	func requestPermissions() {
		// Open the help window first, then the pane for the first missing permission.
		WindowCoordinator.shared.showPermissionsHelpWindow()
		if libraryAccess != "granted" {
			AppModel.openFilesAndFoldersSettings()
		} else if KindleAccess.accessibilityStatus() != .granted {
			// Ask macOS for the prompt where a prompt is available, then open the pane.
			_ = KindleAccess.requestAccessibility()
			AppModel.openAccessibilitySettings()
		} else if MacosTCC.status(.inputMonitoring) != .granted {
			_ = MacosTCC.request(.inputMonitoring)
			AppModel.openInputMonitoringSettings()
		} else {
			AppModel.openFilesAndFoldersSettings()
		}
		refreshPermissions()
		appLog("permission request: accessibility=\(permissions.accessibility) inputMonitoring=\(permissions.inputMonitoring) libraryAccess=\(libraryAccess)")
	}

	static func openAccessibilitySettings() {
		if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility") {
			NSWorkspace.shared.open(url)
		}
	}

	static func openInputMonitoringSettings() {
		if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ListenEvent") {
			NSWorkspace.shared.open(url)
		}
	}

	static func openFilesAndFoldersSettings() {
		if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders") {
			NSWorkspace.shared.open(url)
		}
	}

	// MARK: - library

	func refreshLibrary() {
		guard !isRefreshing else { return }
		isRefreshing = true
		let store = self.store
		libraryQueue.async { [weak self] in
			let result: Result<[Book], Error>
			do {
				result = .success(try store.load())
			} catch {
				result = .failure(error)
			}
			DispatchQueue.main.async {
				self?.applyLibrary(result)
			}
		}
	}

	func reloadLibrarySync() {
		let result: Result<[Book], Error>
		do {
			result = .success(try store.load())
		} catch {
			result = .failure(error)
		}
		applyLibrary(result)
	}

	private func applyLibrary(_ result: Result<[Book], Error>) {
		isRefreshing = false
		switch result {
		case let .success(books):
			let ids = Set(books.map(\.id))
			selection.formIntersection(ids)
			self.books = books
			libraryError = nil
			libraryAccess = "granted"
			lastRefresh = Date()
			if maintainSmartCollections { scheduleSmartMaintenanceIfNeeded() }
		case let .failure(error):
			let raw = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
			let message: String
			if (error as? LibraryStoreError)?.accessDenied == true {
				libraryAccess = "denied"
				message = "Files & Folders access is needed for the Kindle library folder. In System Settings > Privacy & Security > Files & Folders, turn on Kindle macOS Automator for the Kindle container folder (or add \(LibraryStore.defaultDatabaseURL.deletingLastPathComponent().path)), then press Refresh Library. (\(raw))"
			} else {
				message = raw
			}
			if libraryError != message {
				appLog("library refresh failed: \(message)")
			}
			libraryError = message
		}
	}

	/// Wait for the first library load. Commands that read the library call this first.
	func ensureLibraryLoaded() async {
		if lastRefresh == nil && libraryError == nil {
			for _ in 0..<40 {
				if lastRefresh != nil || libraryError != nil { break }
				try? await Task.sleep(for: .milliseconds(50))
			}
		}
		reloadLibrarySync()
	}

	// MARK: - table actions

	/// Apply the Select menu criterion.
	func select(_ criterion: SelectionCriterion) {
		selection = SelectionMode.select.apply(criterion, to: selection, books: books)
	}

	/// Apply the Unselect menu criterion.
	func unselect(_ criterion: SelectionCriterion) {
		selection = SelectionMode.unselect.apply(criterion, to: selection, books: books)
	}

	/// Apply the Only menu criterion: clear the selection, then select the matches.
	func only(_ criterion: SelectionCriterion) {
		selection = SelectionMode.only.apply(criterion, to: selection, books: books)
	}

	var collectionNames: [String] {
		BookCatalog.collections(in: books)
	}

	var presentTypes: [BookType] {
		BookCatalog.types(in: books)
	}

	func enqueueFromSelection(_ kind: ActionKind) {
		let ids = SelectionRules.applicableIDs(for: kind, in: selectedBooks)
		_ = enqueue(kind: kind, ids: ids)
	}

	// MARK: - queue control

	@discardableResult
	func enqueue(kind: ActionKind, ids: [String], collection: String? = nil, quiet: Bool = false) -> QueuedAction? {
		var seen = Set<String>()
		let unique = ids.filter { seen.insert($0).inserted }
		if unique.isEmpty, kind != .createCollection, kind != .removeCollection, kind != .maintainCollections { return nil }
		let action = QueuedAction(kind: kind, bookIDs: unique, collection: collection, quiet: quiet)
		queue.append(action)
		appLog("queued \(kind.rawValue) action \(action.id.uuidString.prefix(8)) with \(unique.count) books")
		notifyQueueChanged()
		kick()
		return action
	}

	func togglePause() {
		isPaused.toggle()
		appLog(isPaused ? "queue paused" : "queue resumed")
		if !isPaused { kick() }
		notifyQueueChanged()
	}

	func selectAllQueueActions() {
		selectedQueueActions = Set(queue.map(\.id))
	}

	func selectNoneQueueActions() {
		selectedQueueActions = []
	}

	func toggleQueueActionSelection(_ id: UUID) {
		if selectedQueueActions.contains(id) {
			selectedQueueActions.remove(id)
		} else {
			selectedQueueActions.insert(id)
		}
	}

	func clearSelectedQueueActions() {
		clearQueue(actionIDs: selectedQueueActions.map(\.uuidString))
	}

	func clearAllQueueActions() {
		clearQueue(actionIDs: nil)
	}

	func clearQueue(actionIDs: [String]?) {
		let targets: Set<UUID>
		if let actionIDs, !actionIDs.isEmpty {
			let wanted = Set(actionIDs.compactMap { UUID(uuidString: $0) })
			targets = Set(queue.filter { wanted.contains($0.id) }.map(\.id))
		} else {
			targets = Set(queue.map(\.id))
		}
		guard !targets.isEmpty else { return }
		let runningRemoved = queue.contains { targets.contains($0.id) && $0.status == .running }
		if runningRemoved {
			engine.cancel()
		}
		queue.removeAll { targets.contains($0.id) }
		selectedQueueActions.subtract(targets)
		appLog("cleared \(targets.count) queued actions")
		notifyQueueChanged()
		kick()
	}

	/// Start the next pending action when the engine is free and the queue is not paused.
	private func kick() {
		guard !isWorking else { return }
		guard let index = queue.firstIndex(where: { $0.status == .pending }) else {
			if cycleActive { endCycle() }
			return
		}
		guard !isPaused else { return }

		queue[index].status = .running
		queue[index].startedAt = Date()
		let action = queue[index]
		let announceStart = !cycleActive
		if announceStart {
			cycleActive = true
			cycleCompleted = 0
			cycleFailed = 0
			cycleCancelled = 0
			cycleAnnounced = voiceEnabled && !action.quiet
		}
		let speakStart = announceStart && cycleAnnounced
		isWorking = true
		isRunning = true
		notifyQueueChanged()

		let engine = self.engine
		engineQueue.async { [weak self] in
			if speakStart {
				appLog("queue cycle start")
				Announcer.commence("the Kindle queue")
			}
			let finished = engine.perform(action: action) { snapshot in
				DispatchQueue.main.async {
					self?.applyEngineUpdate(snapshot)
				}
			}
			DispatchQueue.main.async {
				self?.actionFinished(finished)
			}
		}
	}

	private func applyEngineUpdate(_ snapshot: QueuedAction) {
		guard let index = queue.firstIndex(where: { $0.id == snapshot.id }) else { return }
		guard queue[index].status == .running else { return }
		queue[index] = snapshot
		notifyQueueChanged()
	}

	private func actionFinished(_ finished: QueuedAction) {
		isWorking = false
		isRunning = false
		let index = queue.firstIndex(where: { $0.id == finished.id })
		let stoppedByEscape = finished.status == .cancelled && finished.message == "Stopped by Escape."

		if let index {
			queue[index] = finished
			switch finished.status {
			case .completed: cycleCompleted += 1
			case .failed: cycleFailed += 1
			case .cancelled: cycleCancelled += 1
			default: break
			}
		} else {
			// The action was removed with Clear Queue while it ran.
			cycleCancelled += 1
		}
		appLog("action \(finished.kind.rawValue) \(finished.id.uuidString.prefix(8)) ended: \(finished.progressText)")

		if stoppedByEscape {
			isPaused = true
			if cycleAnnounced {
				announcementQueue.async {
					Announcer.finish("Stopped.")
				}
			}
			endCycle(speak: false)
		} else {
			kick()
		}
		notifyQueueChanged()
		refreshLibrary()
	}

	private func endCycle(speak: Bool = true) {
		let wasAnnounced = cycleAnnounced
		let completed = cycleCompleted
		let failed = cycleFailed
		let cancelled = cycleCancelled
		cycleActive = false
		cycleAnnounced = false
		cycleCompleted = 0
		cycleFailed = 0
		cycleCancelled = 0
		isRunning = false
		if speak && wasAnnounced && voiceEnabled {
			var parts: [String] = []
			if completed > 0 { parts.append("\(completed) finished") }
			if failed > 0 { parts.append("\(failed) failed") }
			if cancelled > 0 { parts.append("\(cancelled) cancelled") }
			let detail = parts.isEmpty ? "Queue is empty." : "Queue complete. \(parts.joined(separator: ", "))."
			appLog("queue cycle end: \(detail)")
			announcementQueue.async {
				Announcer.finish(detail)
			}
		}
	}

	/// Wait until an action finishes, or until the whole queue is idle when actionID is nil.
	func waitFor(actionID: UUID?, timeout: TimeInterval) async -> (action: QueuedAction?, timedOut: Bool) {
		let deadline = timeout > 0 ? Date().addingTimeInterval(timeout) : nil
		while true {
			if let actionID {
				if let action = queue.first(where: { $0.id == actionID }) {
					if action.status.isFinished { return (action, false) }
				} else {
					return (nil, false)
				}
			} else {
				let busy = queue.contains { $0.status == .pending || $0.status == .running }
				if !busy { return (nil, false) }
			}
			if let deadline, Date() >= deadline {
				let action = actionID.flatMap { id in queue.first { $0.id == id } }
				return (action, true)
			}
			try? await Task.sleep(for: .milliseconds(100))
		}
	}

	func enqueueCollectionMembership(_ kind: ActionKind, collection: String) {
		let ids = SelectionRules.applicableIDs(for: kind, in: selectedBooks, collection: collection)
		_ = enqueue(kind: kind, ids: ids, collection: collection)
	}

	// MARK: - automated reading collections

	func scheduleSmartMaintenanceIfNeeded() {
		guard maintainSmartCollections else { return }
		guard !queue.contains(where: { $0.kind == .maintainCollections && ($0.status == .pending || $0.status == .running) }) else { return }
		guard let existing = try? store.collectionNames(), let snapshot = try? store.load() else { return }
		let plans = SmartCollectionPlanner.plans(books: snapshot, existingCollectionNames: Set(existing))
		let signature = SmartCollectionPlanner.signature(plans)
		guard !signature.isEmpty else { return }
		guard signature != smartMaintenanceAttemptedSignature else { return }
		smartMaintenanceAttemptedSignature = signature
		appLog("smart collections: queueing maintenance")
		_ = enqueue(kind: .maintainCollections, ids: [], quiet: true)
	}

	private func cancelPendingSmartMaintenance() {
		let pending = queue.filter { $0.kind == .maintainCollections && $0.status == .pending }.map(\.id)
		let running = queue.contains { $0.kind == .maintainCollections && $0.status == .running }
		if !pending.isEmpty {
			queue.removeAll { pending.contains($0.id) }
			notifyQueueChanged()
		}
		if running { engine.cancel() }
		smartMaintenanceAttemptedSignature = nil
	}

	// MARK: - control socket

	func startControlServer() {
		let server = ControlServer(model: self)
		do {
			try server.start()
			self.server = server
			appLog("control server listening on \(AppInfo.socketURL.path)")
		} catch {
			appLog("control server failed: \(error.localizedDescription)")
		}
	}

	func shutdown() {
		server?.stop()
		server = nil
		engine.cancel()
		PowerAssertion.shared.release()
		appLog("shutdown")
	}

	func makeQueueSnapshot() -> QueueSnapshot {
		QueueSnapshot(paused: isPaused, running: isWorking, actions: queue)
	}

	func makeStatus() -> StatusPayload {
		refreshPermissions()
		return StatusPayload(
			version: AppInfo.version,
			pid: ProcessInfo.processInfo.processIdentifier,
			background: backgroundLaunch,
			kindleRunning: kindleRunning,
			accessibility: permissions.accessibility,
			inputMonitoring: permissions.inputMonitoring,
			screenRecording: permissions.screenRecording,
			fullDiskAccess: MacosTCC.status(.fullDiskAccess).rawValue,
			libraryAccess: libraryAccess,
			voiceEnabled: voiceEnabled,
			libraryError: libraryError,
			lastRefresh: lastRefresh,
			counts: LibraryCounts(books: books),
			selectedCount: selection.count,
			queue: makeQueueSnapshot()
		)
	}

	func addWatcher(_ socket: LineSocket) {
		watchers.append(socket)
		writeQueueSnapshot(to: socket)
	}

	private func writeQueueSnapshot(to socket: LineSocket) {
		let event = QueueEvent(queue: makeQueueSnapshot())
		guard let data = try? ControlCodec.encodeLine(event) else { return }
		try? socket.writeLine(data)
	}

	func notifyQueueChanged() {
		guard !watchers.isEmpty else { return }
		let snapshot = makeQueueSnapshot()
		let data = try? ControlCodec.encodeLine(QueueEvent(queue: snapshot))
		var alive: [LineSocket] = []
		for watcher in watchers {
			if let data {
				do {
					try watcher.writeLine(data)
					alive.append(watcher)
				} catch {
					watcher.close()
				}
			} else {
				alive.append(watcher)
			}
		}
		watchers = alive
	}

	func respond(to request: ControlRequest) async -> ControlResponse {
		switch request.command {
		case "status":
			return ControlResponse(status: makeStatus())
		case "books":
			await ensureLibraryLoaded()
			let filter = request.filter ?? BookFilter()
			return ControlResponse(books: filter.apply(to: books))
		case "refresh":
			await ensureLibraryLoaded()
			return ControlResponse(status: makeStatus())
		case "enqueue":
			guard let rawKind = request.kind, let kind = ActionKind(rawValue: rawKind) else {
				return .failure("Unknown action kind: \(request.kind ?? "").")
			}
			var ids = request.ids ?? []
			if request.notDownloaded == true {
				guard kind == .download else {
					return .failure("--not-downloaded applies only to download.")
				}
				await ensureLibraryLoaded()
				ids += books.filter { $0.downloadState == .cloudOnly }.map(\.id)
			}
			let collection = request.collection?.trimmingCharacters(in: .whitespacesAndNewlines)
			let collectionKinds: Set<ActionKind> = [.addToCollection, .removeFromCollection, .createCollection, .removeCollection]
			if collectionKinds.contains(kind), collection?.isEmpty ?? true {
				return .failure("This action needs a collection name. Use --collection.")
			}
			if kind == .maintainCollections {
				return .failure("Maintain reading collections runs from the app menu only.")
			}
			if ids.isEmpty, kind != .createCollection, kind != .removeCollection {
				return .failure("No book IDs given. Use --id, --not-downloaded, or --stdin.")
			}
			guard let action = enqueue(kind: kind, ids: ids, collection: collection, quiet: request.quiet ?? false) else {
				return .failure("No book IDs given.")
			}
			return ControlResponse(action: action, queue: makeQueueSnapshot())
		case "queue.list":
			return ControlResponse(queue: makeQueueSnapshot())
		case "queue.pause":
			isPaused = true
			notifyQueueChanged()
			return ControlResponse(queue: makeQueueSnapshot())
		case "queue.resume":
			isPaused = false
			kick()
			notifyQueueChanged()
			return ControlResponse(queue: makeQueueSnapshot())
		case "queue.clear":
			clearQueue(actionIDs: request.actionIDs)
			return ControlResponse(queue: makeQueueSnapshot())
		case "wait":
			let actionID = request.actionID.flatMap { UUID(uuidString: $0) }
			if request.actionID != nil, actionID == nil {
				return .failure("Invalid action ID: \(request.actionID ?? "")")
			}
			let timeout = request.timeout ?? 600
			let result = await waitFor(actionID: actionID, timeout: timeout)
			return ControlResponse(action: result.action, queue: makeQueueSnapshot(), timedOut: result.timedOut)
		case "debug.tree":
			let name = request.name ?? "debug-tree.txt"
			guard DebugAX.dumpTree(name: name) != nil else { return .failure("Kindle is not running.") }
			return ControlResponse(queue: makeQueueSnapshot())
		case "debug.press":
			let pressed = DebugAX.press(identifier: request.identifier, label: request.label, index: request.index ?? 0)
			return pressed ? ControlResponse(queue: makeQueueSnapshot()) : .failure("No pressable element matched.")
		case "debug.type":
			guard let text = request.name else { return .failure("debug.type needs name as the text.") }
			return DebugAX.setTextField(text) ? ControlResponse(queue: makeQueueSnapshot()) : .failure("No text field found.")
		case "debug.act":
			guard let action = request.axAction else { return .failure("debug.act needs axAction.") }
			let performed = DebugAX.act(label: request.label, identifier: request.identifier, action: action, index: request.index ?? 0)
			return performed ? ControlResponse(queue: makeQueueSnapshot()) : .failure("No element with that action matched.")
		case "debug.ax":
			guard let asin = request.asin, let action = request.axAction else { return .failure("debug.ax needs asin and axAction.") }
			let performed = DebugAX.perform(asin: asin, action: action)
			return performed ? ControlResponse(queue: makeQueueSnapshot()) : .failure("Element or action not found.")
		case "open":
			onShowMainWindow?()
			return ControlResponse()
		case "quit":
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
				NSApp.terminate(nil)
			}
			return ControlResponse()
		default:
			return .failure("Unknown command: \(request.command)")
		}
	}
}

/// Launch arguments that the GUI reads.
enum LaunchOptions {
	static var isBackground: Bool {
		CommandLine.arguments.contains("--background")
	}
}
