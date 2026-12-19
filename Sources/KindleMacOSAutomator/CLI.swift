import Foundation
import KindleAutomatorCore

enum CLIError: Error {
	case usage(String)
	case connection(String)
	case server(String)
	case actionFailed(String)
	case timeout(String)

	var message: String {
		switch self {
		case let .usage(message), let .connection(message), let .server(message), let .actionFailed(message), let .timeout(message):
			return message
		}
	}

	var exitCode: Int32 {
		switch self {
		case .usage: return 2
		case .connection, .server: return 3
		case .actionFailed: return 1
		case .timeout: return 4
		}
	}
}

/// The command-line client for the running app.
enum CLI {
	static let actionNames = ActionKind.allCases.map(\.rawValue)

	static let usage = """
	kindle-macos-automator — manage the Kindle for Mac library

	usage:
	  kindle-macos-automator open
	      Open the app window.
	  kindle-macos-automator status [--json]
	      Show the app, permission, library, and queue status.
	  kindle-macos-automator books [--json] [--downloaded | --not-downloaded] [--type <type>] [--collection <name>] [--id <id>...]
	      List library items. Types: book, sample, document, dictionary, audiobook, other.
	  kindle-macos-automator refresh [--json]
	      Reload the library from Kindle for Mac.
	  kindle-macos-automator enqueue <action> (--id <id>... | --not-downloaded | --stdin) [--collection <name>] [--wait] [--timeout <seconds>] [--quiet] [--json]
	      Queue an action. Actions: download, remove-download, mark-unread, select-in-kindle, add-to-collection, remove-from-collection, create-collection, remove-collection.
	      --collection names the target collection for collection actions. create-collection with --id books adds them, and without --id creates an empty collection.
	      --not-downloaded queues every cloud-only book for download.
	      --wait blocks until the action finishes. --quiet skips the voice announcements.
	  kindle-macos-automator queue list [--json]
	      Show the queue.
	  kindle-macos-automator queue watch [--json]
	      Stream queue updates as NDJSON events.
	  kindle-macos-automator queue pause | resume [--json]
	      Pause or resume the queue.
	  kindle-macos-automator queue clear [--action <action-id>...] [--json]
	      Clear the queue, or only the named actions.
	  kindle-macos-automator wait [--timeout <seconds>] [--action <action-id>] [--json]
	      Wait until an action finishes or the queue is idle. Timeout 0 waits indefinitely.
	  kindle-macos-automator quit
	      Quit the app.

	exit codes: 0 ok, 1 action failed, 2 usage, 3 connection or app error, 4 timeout
	"""

	/// True when the arguments select the command-line client instead of the app.
	static func shouldRun(_ arguments: [String]) -> Bool {
		guard let first = arguments.first else { return false }
		if first == "--background" || first.hasPrefix("-psn") { return false }
		return true
	}

	static func run(_ arguments: [String]) -> Int32 {
		do {
			return try dispatch(arguments)
		} catch let error as CLIError {
			writeError("error: \(error.message)")
			return error.exitCode
		} catch {
			writeError("error: \(error.localizedDescription)")
			return 3
		}
	}

	private static func dispatch(_ arguments: [String]) throws -> Int32 {
		guard let command = arguments.first else {
			emit(usage)
			return 0
		}
		let rest = Array(arguments.dropFirst())
		switch command {
		case "help", "--help", "-h":
			emit(usage)
			return 0
		case "version", "--version":
			emit("kindle-macos-automator \(AppInfo.version)")
			return 0
		case "open":
			return try runOpen(rest)
		case "status":
			return try runStatus(rest)
		case "books":
			return try runBooks(rest)
		case "refresh":
			return try runRefresh(rest)
		case "enqueue":
			return try runEnqueue(rest)
		case "queue":
			return try runQueue(rest)
		case "wait":
			return try runWait(rest)
		case "quit":
			return try runQuit(rest)
		default:
			throw CLIError.usage("Unknown command: \(command). Run kindle-macos-automator --help.")
		}
	}

	// MARK: - argument parsing

	private struct Parsed {
		var positional: [String] = []
		var flags: Set<String> = []
		var values: [String: [String]] = [:]

		func has(_ name: String) -> Bool { flags.contains(name) }
		func value(_ name: String) -> String? { values[name]?.last }
		func list(_ name: String) -> [String] { values[name] ?? [] }
	}

	private static func parse(_ arguments: [String], valueOptions: Set<String> = [], flagOptions: Set<String>) throws -> Parsed {
		var parsed = Parsed()
		var index = 0
		while index < arguments.count {
			let argument = arguments[index]
			if argument.hasPrefix("--") {
				let name = String(argument.dropFirst(2))
				if valueOptions.contains(name) {
					guard index + 1 < arguments.count else {
						throw CLIError.usage("Option --\(name) needs a value.")
					}
					parsed.values[name, default: []].append(arguments[index + 1])
					index += 2
					continue
				}
				if flagOptions.contains(name) {
					parsed.flags.insert(name)
					index += 1
					continue
				}
				throw CLIError.usage("Unknown option: \(argument).")
			}
			parsed.positional.append(argument)
			index += 1
		}
		return parsed
	}

	private static func splitIDs(_ raw: [String]) -> [String] {
		var ids: [String] = []
		for value in raw {
			for part in value.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
				let id = String(part).trimmingCharacters(in: .whitespacesAndNewlines)
				if !id.isEmpty { ids.append(id) }
			}
		}
		return ids
	}

	// MARK: - socket client

	private static func appBundleURL() -> URL {
		if let override = ProcessInfo.processInfo.environment["KINDLE_AUTOMATOR_APP"], !override.isEmpty {
			return URL(fileURLWithPath: override)
		}
		if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
			let bundle = executable.deletingLastPathComponent().deletingLastPathComponent()
			if bundle.pathExtension == "app", FileManager.default.fileExists(atPath: bundle.appendingPathComponent("Contents/Info.plist").path) {
				return bundle
			}
		}
		return AppInfo.installedAppURL
	}

	private static func canConnect() -> Bool {
		guard let socket = try? LineSocket.connect(path: AppInfo.socketURL.path) else { return false }
		socket.close()
		return true
	}

	private static func launchApp(arguments: [String]) throws {
		let appURL = appBundleURL()
		guard FileManager.default.fileExists(atPath: appURL.path) else {
			throw CLIError.connection("Kindle macOS Automator.app is not installed at \(appURL.path). Run scripts/build.sh first.")
		}
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
		process.arguments = ["-n", appURL.path] + (arguments.isEmpty ? [] : ["--args"] + arguments)
		do {
			try process.run()
			process.waitUntilExit()
		} catch {
			throw CLIError.connection("Could not run open: \(error.localizedDescription)")
		}
		guard process.terminationStatus == 0 else {
			throw CLIError.connection("open exited with status \(process.terminationStatus).")
		}
	}

	private static func ensureServer() throws {
		if canConnect() { return }
		// The CLI started the app: run without a window or Dock icon until someone opens it.
		try launchApp(arguments: ["--background"])
		for _ in 0..<150 {
			if canConnect() { return }
			usleep(100_000)
		}
		throw CLIError.connection("The app did not open its control socket at \(AppInfo.socketURL.path).")
	}

	private static func send(_ request: ControlRequest, timeout: TimeInterval? = 30) throws -> ControlResponse {
		try ensureServer()
		let socket: LineSocket
		do {
			socket = try LineSocket.connect(path: AppInfo.socketURL.path)
		} catch {
			throw CLIError.connection(error.localizedDescription)
		}
		defer { socket.close() }
		do {
			let data = try ControlCodec.encodeLine(request)
			try socket.writeLine(data)
			guard let line = try socket.readLine(timeout: timeout) else {
				throw CLIError.connection("The app closed the connection.")
			}
			let response = try ControlCodec.decoder().decode(ControlResponse.self, from: line)
			guard response.ok else {
				throw CLIError.server(response.error ?? "The app rejected the request.")
			}
			return response
		} catch let error as CLIError {
			throw error
		} catch {
			throw CLIError.connection(error.localizedDescription)
		}
	}

	// MARK: - output

	private static func emit(_ text: String) {
		FileHandle.standardOutput.write(Data((text + "\n").utf8))
	}

	private static func writeError(_ text: String) {
		FileHandle.standardError.write(Data((text + "\n").utf8))
	}

	private static func emitJSON<T: Encodable>(_ value: T) throws {
		let data = try ControlCodec.prettyEncoder().encode(value)
		FileHandle.standardOutput.write(data)
		FileHandle.standardOutput.write(Data([0x0A]))
	}

	private static func clean(_ value: String) -> String {
		value.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
	}

	private static func printStatus(_ status: StatusPayload) {
		emit("Version: \(status.version) (pid \(status.pid))\(status.background ? " · background" : "")")
		emit("Kindle for Mac: \(status.kindleRunning ? "running" : "not running")")
		emit("System & App Protection Override (Kindle for Mac): \(status.accessibility)")
		emit("Input Monitoring: \(status.inputMonitoring)")
		emit("Screen Recording: \(status.screenRecording)")
		emit("Full Disk Access: \(status.fullDiskAccess)")
		emit("Library access (Files & Folders): \(status.libraryAccess)")
		emit("Voice: \(status.voiceEnabled ? "on" : "off")")
		if let error = status.libraryError {
			emit("Library error: \(error)")
		}
		emit("Library: \(status.counts.total) books (\(status.counts.cloudOnly) cloud only, \(status.counts.downloading) downloading, \(status.counts.downloaded) downloaded)")
		emit("Selected: \(status.selectedCount)")
		let queue = status.queue
		emit("Queue: \(queue.paused ? "paused" : "active") · \(QueueText.summaryLine(queue))")
		for action in queue.actions {
			emit("  [\(action.status.rawValue)] \(action.id.uuidString) \(action.progressText)")
		}
	}

	private static func printQueue(_ snapshot: QueueSnapshot) {
		emit("Queue: \(snapshot.paused ? "paused" : "active") · \(QueueText.summaryLine(snapshot))")
		for action in snapshot.actions {
			emit("  [\(action.status.rawValue)] \(action.id.uuidString) \(action.progressText)")
		}
	}

	// MARK: - commands

	private static func runOpen(_ arguments: [String]) throws -> Int32 {
		_ = try parse(arguments, flagOptions: ["json"])
		if canConnect() {
			_ = try send(ControlRequest(command: "open"))
			return 0
		}
		try launchApp(arguments: [])
		return 0
	}

	private static func runStatus(_ arguments: [String]) throws -> Int32 {
		let options = try parse(arguments, flagOptions: ["json"])
		let response = try send(ControlRequest(command: "status"))
		guard let status = response.status else { throw CLIError.server("The app returned no status.") }
		if options.has("json") {
			try emitJSON(status)
		} else {
			printStatus(status)
		}
		return 0
	}

	private static func runRefresh(_ arguments: [String]) throws -> Int32 {
		let options = try parse(arguments, flagOptions: ["json"])
		let response = try send(ControlRequest(command: "refresh"))
		guard let status = response.status else { throw CLIError.server("The app returned no status.") }
		if options.has("json") {
			try emitJSON(status)
		} else {
			printStatus(status)
		}
		return 0
	}

	private static func runBooks(_ arguments: [String]) throws -> Int32 {
		let options = try parse(arguments, valueOptions: ["type", "collection", "id"], flagOptions: ["json", "downloaded", "not-downloaded"])
		if options.has("downloaded"), options.has("not-downloaded") {
			throw CLIError.usage("Use --downloaded or --not-downloaded, not both.")
		}
		var downloaded: Bool?
		if options.has("downloaded") { downloaded = true }
		if options.has("not-downloaded") { downloaded = false }
		var type: BookType?
		if let rawType = options.value("type") {
			guard let parsedType = BookType(rawValue: rawType.lowercased()) else {
				throw CLIError.usage("Unknown type: \(rawType). Use book, sample, document, dictionary, audiobook, or other.")
			}
			type = parsedType
		}
		let ids = options.list("id").isEmpty ? nil : splitIDs(options.list("id"))
		let filter = BookFilter(downloaded: downloaded, type: type, collection: options.value("collection"), ids: ids)
		let response = try send(ControlRequest(command: "books", filter: filter))
		let books = response.books ?? []
		if options.has("json") {
			try emitJSON(books)
		} else {
			emit(["id", "title", "author", "series", "downloaded", "type", "collections"].joined(separator: "\t"))
			for book in books {
				emit([book.id, book.title, book.author, book.seriesText, book.downloadStateText, book.typeText, book.collectionsText].map(clean).joined(separator: "\t"))
			}
		}
		return 0
	}

	private static func runEnqueue(_ arguments: [String]) throws -> Int32 {
		let options = try parse(arguments, valueOptions: ["id", "timeout", "collection"], flagOptions: ["json", "wait", "quiet", "not-downloaded", "stdin"])
		guard let kind = options.positional.first else {
			throw CLIError.usage("enqueue needs an action: \(actionNames.joined(separator: ", ")).")
		}
		guard options.positional.count == 1 else {
			throw CLIError.usage("Unexpected argument: \(options.positional[1]).")
		}
		if ["mark-read"].contains(kind) {
			throw CLIError.usage("\(kind) is not implemented yet.")
		}
		guard actionNames.contains(kind) else {
			throw CLIError.usage("Unknown action: \(kind). Use \(actionNames.joined(separator: ", ")).")
		}
		var ids = splitIDs(options.list("id"))
		if options.has("stdin") {
			let data = FileHandle.standardInput.readDataToEndOfFile()
			let text = String(decoding: data, as: UTF8.self)
			ids += text.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
		}
		let notDownloaded = options.has("not-downloaded")
		let collectionKinds = ["add-to-collection", "remove-from-collection", "remove-collection", "create-collection"]
		let collection = options.value("collection")
		if collectionKinds.contains(kind), (collection ?? "").isEmpty {
			throw CLIError.usage("Collection actions need --collection <name>.")
		}
		if kind != "create-collection", kind != "remove-collection", ids.isEmpty, !notDownloaded {
			throw CLIError.usage("Give book IDs with --id, --not-downloaded, or --stdin.")
		}
		var timeoutSeconds: Double = 600
		if let raw = options.value("timeout") {
			guard let parsed = Double(raw) else { throw CLIError.usage("Invalid timeout: \(raw).") }
			timeoutSeconds = parsed
		}
		let request = ControlRequest(
			command: "enqueue",
			kind: kind,
			ids: ids.isEmpty ? nil : ids,
			notDownloaded: notDownloaded ? true : nil,
			quiet: options.has("quiet") ? true : nil,
			collection: collection
		)
		let response = try send(request)
		guard let action = response.action else { throw CLIError.server("The app returned no action.") }
		if options.has("wait") {
			let waitResponse = try send(
				ControlRequest(command: "wait", timeout: timeoutSeconds, actionID: action.id.uuidString),
				timeout: timeoutSeconds > 0 ? timeoutSeconds + 20 : nil
			)
			if options.has("json") {
				try emitJSON(waitResponse)
			} else if let final = waitResponse.action {
				emit(final.progressText)
			}
			if waitResponse.timedOut == true {
				throw CLIError.timeout("Timed out after \(Int(timeoutSeconds)) seconds. The action is still in the queue.")
			}
			if let final = waitResponse.action, final.status == .failed || final.status == .cancelled {
				throw CLIError.actionFailed("The action ended with status \(final.status.rawValue).")
			}
			return 0
		}
		if options.has("json") {
			try emitJSON(response)
		} else {
			emit("Action: \(action.id.uuidString)")
			emit(action.progressText)
		}
		return 0
	}

	private static func runQueue(_ arguments: [String]) throws -> Int32 {
		guard let subcommand = arguments.first else {
			throw CLIError.usage("queue needs a subcommand: list, watch, pause, resume, or clear.")
		}
		let rest = Array(arguments.dropFirst())
		switch subcommand {
		case "list":
			let options = try parse(rest, flagOptions: ["json"])
			let response = try send(ControlRequest(command: "queue.list"))
			guard let snapshot = response.queue else { throw CLIError.server("The app returned no queue.") }
			if options.has("json") { try emitJSON(snapshot) } else { printQueue(snapshot) }
			return 0
		case "pause", "resume":
			let options = try parse(rest, flagOptions: ["json"])
			let response = try send(ControlRequest(command: "queue.\(subcommand)"))
			guard let snapshot = response.queue else { throw CLIError.server("The app returned no queue.") }
			if options.has("json") { try emitJSON(snapshot) } else { printQueue(snapshot) }
			return 0
		case "clear":
			let options = try parse(rest, valueOptions: ["action"], flagOptions: ["json"])
			let actionIDs = splitIDs(options.list("action"))
			let response = try send(ControlRequest(command: "queue.clear", actionIDs: actionIDs.isEmpty ? nil : actionIDs))
			guard let snapshot = response.queue else { throw CLIError.server("The app returned no queue.") }
			if options.has("json") { try emitJSON(snapshot) } else { printQueue(snapshot) }
			return 0
		case "watch":
			return try runWatch(rest)
		default:
			throw CLIError.usage("Unknown queue subcommand: \(subcommand).")
		}
	}

	private static func runWatch(_ arguments: [String]) throws -> Int32 {
		let options = try parse(arguments, flagOptions: ["json"])
		try ensureServer()
		let socket: LineSocket
		do {
			socket = try LineSocket.connect(path: AppInfo.socketURL.path)
		} catch {
			throw CLIError.connection(error.localizedDescription)
		}
		defer { socket.close() }
		try socket.writeLine(ControlCodec.encodeLine(ControlRequest(command: "queue.watch")))
		var lastText: [UUID: String] = [:]
		var lastPaused: Bool?
		var lastRunning: Bool?
		while let line = try socket.readLine(timeout: nil) {
			if options.has("json") {
				FileHandle.standardOutput.write(line)
				FileHandle.standardOutput.write(Data([0x0A]))
				continue
			}
			let event = try ControlCodec.decoder().decode(QueueEvent.self, from: line)
			let queue = event.queue
			if lastPaused != queue.paused {
				emit(queue.paused ? "Queue paused." : "Queue active.")
				lastPaused = queue.paused
			}
			_ = lastRunning
			lastRunning = queue.running
			for action in queue.actions {
				let text = action.progressText
				if lastText[action.id] != text {
					emit(text)
					lastText[action.id] = text
				}
			}
		}
		return 0
	}

	private static func runWait(_ arguments: [String]) throws -> Int32 {
		let options = try parse(arguments, valueOptions: ["timeout", "action"], flagOptions: ["json"])
		var timeoutSeconds: Double = 600
		if let raw = options.value("timeout") {
			guard let parsed = Double(raw) else { throw CLIError.usage("Invalid timeout: \(raw).") }
			timeoutSeconds = parsed
		}
		let actionID = options.value("action")
		let response = try send(
			ControlRequest(command: "wait", timeout: timeoutSeconds, actionID: actionID),
			timeout: timeoutSeconds > 0 ? timeoutSeconds + 20 : nil
		)
		if options.has("json") {
			try emitJSON(response)
		} else if let action = response.action {
			emit(action.progressText)
		} else {
			emit("Queue is idle.")
		}
		if response.timedOut == true {
			throw CLIError.timeout("Timed out after \(Int(timeoutSeconds)) seconds.")
		}
		if actionID != nil {
			if let action = response.action {
				let status = action.status
				if status == .failed || status == .cancelled {
					throw CLIError.actionFailed("The action ended with status \(status.rawValue).")
				}
			}
		} else if let queue = response.queue {
			let badCount = queue.actions.filter { $0.status == .failed || $0.status == .cancelled }.count
			if badCount > 0 {
				throw CLIError.actionFailed("The queue contains \(badCount) failed or cancelled actions.")
			}
		}
		return 0
	}

	private static func runQuit(_ arguments: [String]) throws -> Int32 {
		let options = try parse(arguments, flagOptions: ["json"])
		if !canConnect() {
			if options.has("json") { try emitJSON(ControlResponse()) } else { emit("The app is not running.") }
			return 0
		}
		let response = try send(ControlRequest(command: "quit"), timeout: 5)
		if options.has("json") {
			try emitJSON(response)
		} else {
			emit("Stopped the app.")
		}
		return 0
	}
}
