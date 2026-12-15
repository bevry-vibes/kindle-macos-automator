import Foundation

/// Counts by download state for the current library snapshot.
public struct LibraryCounts: Codable, Hashable, Sendable {
	public var total: Int
	public var cloudOnly: Int
	public var downloading: Int
	public var downloaded: Int
	public var unknown: Int

	public init(books: [Book]) {
		total = books.count
		cloudOnly = books.filter { $0.downloadState == .cloudOnly }.count
		downloading = books.filter { $0.downloadState == .downloading }.count
		downloaded = books.filter { $0.downloadState == .downloaded }.count
		unknown = books.filter { $0.downloadState == .unknown }.count
	}
}

/// A request from the CLI client to the running app.
public struct ControlRequest: Codable, Sendable {
	public var command: String
	public var kind: String?
	public var ids: [String]?
	public var notDownloaded: Bool?
	public var timeout: Double?
	public var quiet: Bool?
	public var actionID: String?
	public var actionIDs: [String]?
	public var filter: BookFilter?
	public var collection: String?
	public var identifier: String?
	public var label: String?
	public var name: String?
	public var asin: String?
	public var axAction: String?
	public var index: Int?

	public init(
		command: String,
		kind: String? = nil,
		ids: [String]? = nil,
		notDownloaded: Bool? = nil,
		timeout: Double? = nil,
		quiet: Bool? = nil,
		actionID: String? = nil,
		actionIDs: [String]? = nil,
		filter: BookFilter? = nil,
		collection: String? = nil,
		identifier: String? = nil,
		label: String? = nil,
		name: String? = nil,
		asin: String? = nil,
		axAction: String? = nil,
		index: Int? = nil
	) {
		self.command = command
		self.kind = kind
		self.ids = ids
		self.notDownloaded = notDownloaded
		self.timeout = timeout
		self.quiet = quiet
		self.actionID = actionID
		self.actionIDs = actionIDs
		self.filter = filter
		self.collection = collection
		self.identifier = identifier
		self.label = label
		self.name = name
		self.asin = asin
		self.axAction = axAction
		self.index = index
	}
}

/// A reply from the app to the CLI client.
public struct ControlResponse: Codable, Sendable {
	public var ok: Bool
	public var error: String?
	public var status: StatusPayload?
	public var books: [Book]?
	public var action: QueuedAction?
	public var queue: QueueSnapshot?
	public var timedOut: Bool?

	public init(
		ok: Bool = true,
		error: String? = nil,
		status: StatusPayload? = nil,
		books: [Book]? = nil,
		action: QueuedAction? = nil,
		queue: QueueSnapshot? = nil,
		timedOut: Bool? = nil
	) {
		self.ok = ok
		self.error = error
		self.status = status
		self.books = books
		self.action = action
		self.queue = queue
		self.timedOut = timedOut
	}

	public static func failure(_ message: String) -> ControlResponse {
		ControlResponse(ok: false, error: message)
	}
}

/// A pushed queue update for `queue watch`.
public struct QueueEvent: Codable, Sendable {
	public var event: String
	public var queue: QueueSnapshot

	public init(queue: QueueSnapshot) {
		self.event = "queue"
		self.queue = queue
	}
}

/// The app state included with `status`.
public struct StatusPayload: Codable, Sendable {
	public var version: String
	public var pid: Int32
	public var background: Bool
	public var kindleRunning: Bool
	public var accessibility: String
	public var inputMonitoring: String
	public var screenRecording: String
	public var fullDiskAccess: String
	/** Files and Folders access to the Kindle library folder: granted, denied, or unknown. */
	public var libraryAccess: String
	public var voiceEnabled: Bool
	public var libraryError: String?
	public var lastRefresh: Date?
	public var counts: LibraryCounts
	public var selectedCount: Int
	public var queue: QueueSnapshot

	public init(
		version: String,
		pid: Int32,
		background: Bool,
		kindleRunning: Bool,
		accessibility: String,
		inputMonitoring: String,
		screenRecording: String,
		fullDiskAccess: String,
		libraryAccess: String,
		voiceEnabled: Bool,
		libraryError: String?,
		lastRefresh: Date?,
		counts: LibraryCounts,
		selectedCount: Int,
		queue: QueueSnapshot
	) {
		self.version = version
		self.pid = pid
		self.background = background
		self.kindleRunning = kindleRunning
		self.accessibility = accessibility
		self.inputMonitoring = inputMonitoring
		self.screenRecording = screenRecording
		self.fullDiskAccess = fullDiskAccess
		self.libraryAccess = libraryAccess
		self.voiceEnabled = voiceEnabled
		self.libraryError = libraryError
		self.lastRefresh = lastRefresh
		self.counts = counts
		self.selectedCount = selectedCount
		self.queue = queue
	}
}

/// JSON coding shared by the app and the CLI.
public enum ControlCodec {
	public static func encoder() -> JSONEncoder {
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
		return encoder
	}

	public static func prettyEncoder() -> JSONEncoder {
		let encoder = JSONEncoder()
		encoder.dateEncodingStrategy = .iso8601
		encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
		return encoder
	}

	public static func decoder() -> JSONDecoder {
		let decoder = JSONDecoder()
		decoder.dateDecodingStrategy = .iso8601
		return decoder
	}

	public static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
		try encoder().encode(value)
	}
}
