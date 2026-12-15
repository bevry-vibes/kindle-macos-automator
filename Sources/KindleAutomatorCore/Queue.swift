import Foundation

/// A queued action type.
public enum ActionKind: String, Codable, CaseIterable, Sendable {
	case download
	case removeDownload = "remove-download"
	case markUnread = "mark-unread"
	case selectInKindle = "select-in-kindle"
	case addToCollection = "add-to-collection"
	case removeFromCollection = "remove-from-collection"
	case createCollection = "create-collection"
	case removeCollection = "remove-collection"
	case maintainCollections = "maintain-collections"

	public var title: String {
		switch self {
		case .download: return "Download"
		case .removeDownload: return "Remove Download"
		case .markUnread: return "Mark as Unread"
		case .selectInKindle: return "Select in Kindle"
		case .addToCollection: return "Add to Collection"
		case .removeFromCollection: return "Remove from Collection"
		case .createCollection: return "Create Collection"
		case .removeCollection: return "Remove Collection"
		case .maintainCollections: return "Maintain Reading Collections"
		}
	}

	public var progressVerb: String {
		switch self {
		case .download: return "Downloading"
		case .removeDownload: return "Removing download"
		case .markUnread: return "Marking as unread"
		case .selectInKindle: return "Selecting"
		case .addToCollection: return "Adding to collection"
		case .removeFromCollection: return "Removing from collection"
		case .createCollection: return "Creating collection"
		case .removeCollection: return "Removing collection"
		case .maintainCollections: return "Maintaining reading collections"
		}
	}

	public var doneVerb: String {
		switch self {
		case .download: return "Downloaded"
		case .removeDownload: return "Removed download"
		case .markUnread: return "Marked as unread"
		case .selectInKindle: return "Selected"
		case .addToCollection: return "Added to collection"
		case .removeFromCollection: return "Removed from collection"
		case .createCollection: return "Created collection"
		case .removeCollection: return "Removed collection"
		case .maintainCollections: return "Maintained reading collections"
		}
	}
}

public enum ActionStatus: String, Codable, Sendable {
	case pending
	case running
	case completed
	case failed
	case cancelled

	public var isFinished: Bool {
		self == .completed || self == .failed || self == .cancelled
	}
}

public struct BookResult: Codable, Hashable, Sendable {
	public enum Outcome: String, Codable, Sendable {
		case done
		case skipped
		case failed
		case cancelled
	}

	public var outcome: Outcome
	public var message: String?

	public init(_ outcome: Outcome, _ message: String? = nil) {
		self.outcome = outcome
		self.message = message
	}

	public var display: String {
		if let message, !message.isEmpty { return "\(outcome.rawValue): \(message)" }
		return outcome.rawValue
	}
}

/// One queued action and its live progress.
public struct QueuedAction: Identifiable, Codable, Hashable, Sendable {
	public var id: UUID
	public var kind: ActionKind
	public var bookIDs: [String]
	/// The target collection for collection actions.
	public var collection: String?
	public var quiet: Bool
	/// A live progress line for actions that do not work book by book, such as maintenance.
	public var progressNote: String?
	public var createdAt: Date
	public var startedAt: Date?
	public var finishedAt: Date?
	public var status: ActionStatus
	public var results: [String: BookResult]
	public var message: String?

	public init(
		id: UUID = UUID(),
		kind: ActionKind,
		bookIDs: [String],
		collection: String? = nil,
		quiet: Bool = false,
		progressNote: String? = nil,
		createdAt: Date = Date(),
		startedAt: Date? = nil,
		finishedAt: Date? = nil,
		status: ActionStatus = .pending,
		results: [String: BookResult] = [:],
		message: String? = nil
	) {
		self.id = id
		self.kind = kind
		var seen = Set<String>()
		self.bookIDs = bookIDs.filter { seen.insert($0).inserted }
		self.collection = collection
		self.quiet = quiet
		self.progressNote = progressNote
		self.createdAt = createdAt
		self.startedAt = startedAt
		self.finishedAt = finishedAt
		self.status = status
		self.results = results
		self.message = message
	}

	/// The books that have no result yet.
	public var remainingIDs: [String] {
		bookIDs.filter { results[$0] == nil }
	}

	public func count(of outcome: BookResult.Outcome) -> Int {
		bookIDs.reduce(0) { total, id in total + (results[id]?.outcome == outcome ? 1 : 0) }
	}

	public var hasFailures: Bool {
		count(of: .failed) > 0 || count(of: .cancelled) > 0
	}

	/// Set a result and report whether it changed.
	public mutating func setResult(_ result: BookResult, for bookID: String) {
		results[bookID] = result
	}

	/// Close the action and derive its final status from the results.
	///
	/// An action without book results is failed when it carries a message,
	/// unless a handler set its status explicitly.
	public mutating func finalize(at date: Date = Date(), message: String? = nil) {
		if let message { self.message = message }
		finishedAt = date
		if count(of: .cancelled) > 0 {
			status = .cancelled
		} else if count(of: .failed) > 0 {
			status = .failed
		} else if bookIDs.isEmpty, let message, !message.isEmpty, status != .cancelled {
			status = .failed
		} else {
			status = .completed
		}
	}

	/// The single line shown for this action in the queue drawer and the CLI.
	///
	/// Pending: `Queued: Download 2 books: id1, id2`
	/// Running: `Downloading 3/5 remaining books: id3, id4, id5`
	/// Finished: `Downloaded 5/5 books.` with skipped, failed, and cancelled details.
	public var progressText: String {
		let remaining = remainingIDs
		let total = bookIDs.count
		let scope = collection.map { " \"\($0)\"" } ?? ""
		switch status {
		case .pending:
			if kind == .maintainCollections {
				return "Queued: Maintain reading collections (Unread, Reading, Read, Finished)"
			}
			if kind == .createCollection {
				return total == 0 ? "Queued: Create collection\(scope)" : "Queued: Create collection\(scope) with \(QueueText.books(total)): \(bookIDs.joined(separator: ", "))"
			}
			if kind == .removeCollection { return "Queued: Remove collection\(scope)" }
			if total == 0 { return "Queued: \(kind.title) (no books)" }
			if let collection { return "Queued: \(kind.title) \"\(collection)\" \(QueueText.books(total)): \(remaining.joined(separator: ", "))" }
			return "Queued: \(kind.title) \(QueueText.books(total)): \(remaining.joined(separator: ", "))"
		case .running:
			if kind == .maintainCollections {
				return progressNote ?? "Maintaining reading collections"
			}
			if kind == .createCollection, total == 0 { return "Creating collection\(scope)" }
			if kind == .removeCollection { return "Removing collection\(scope)" }
			if remaining.isEmpty { return "\(kind.progressVerb)\(scope) \(total)/\(total) books." }
			return "\(kind.progressVerb)\(scope) \(remaining.count)/\(total) remaining books: \(remaining.joined(separator: ", "))"
		case .completed, .failed, .cancelled:
			let done = count(of: .done)
			let skipped = count(of: .skipped)
			let failed = count(of: .failed)
			let cancelled = count(of: .cancelled)
			var line: String
			if total == 0 {
				line = kind == .maintainCollections ? "Maintained reading collections." : "\(kind.doneVerb)\(scope)."
			} else {
				line = "\(kind.doneVerb)\(scope) \(done + skipped)/\(total) books."
			}
			if skipped > 0 {
				line += " Skipped: \(describe(.skipped))."
			}
			if failed > 0 {
				line += " Failed: \(describe(.failed))."
			}
			if cancelled > 0 {
				line += " Cancelled: \(describe(.cancelled))."
			}
			if let message, !message.isEmpty {
				line += " \(message)"
			}
			return line
		}
	}

	private func describe(_ outcome: BookResult.Outcome) -> String {
		bookIDs.compactMap { id -> String? in
			guard let result = results[id], result.outcome == outcome else { return nil }
			if let message = result.message, !message.isEmpty { return "\(id) (\(message))" }
			return id
		}.joined(separator: ", ")
	}
}

/// A point-in-time view of the queue for the GUI and the CLI.
public struct QueueSnapshot: Codable, Hashable, Sendable {
	public var paused: Bool
	public var running: Bool
	public var actions: [QueuedAction]

	public init(paused: Bool, running: Bool, actions: [QueuedAction]) {
		self.paused = paused
		self.running = running
		self.actions = actions
	}

	public var pendingCount: Int { actions.filter { $0.status == .pending }.count }
	public var runningCount: Int { actions.filter { $0.status == .running }.count }
	public var completedCount: Int { actions.filter { $0.status == .completed }.count }
	public var failedCount: Int { actions.filter { $0.status == .failed || $0.status == .cancelled }.count }
}

/// Text helpers shared by the GUI and the CLI.
public enum QueueText {
	public static func books(_ count: Int) -> String {
		count == 1 ? "1 book" : "\(count) books"
	}

	public static func actions(_ count: Int) -> String {
		count == 1 ? "1 action" : "\(count) actions"
	}

	public static func summaryLine(_ snapshot: QueueSnapshot) -> String {
		var parts: [String] = []
		let running = snapshot.runningCount
		let pending = snapshot.pendingCount
		if running > 0 { parts.append("\(running) running") }
		if pending > 0 { parts.append("\(pending) queued") }
		if parts.isEmpty { return "Queue is empty" }
		return parts.joined(separator: ", ")
	}
}
