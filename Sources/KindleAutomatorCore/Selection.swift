import Foundation

/// Which books a toolbar action applies to.
public enum SelectionRules {
	/// Download applies to cloud-only items, including samples, documents, and dictionaries.
	public static func downloadable(_ book: Book) -> Bool {
		book.downloadState == .cloudOnly
	}

	public static func removable(_ book: Book) -> Bool {
		book.downloadState == .downloaded
	}

	/// Mark as unread applies to books that are not already unread.
	public static func canMarkUnread(_ book: Book) -> Bool {
		!book.isUnread
	}

	public static func applies(_ kind: ActionKind, to book: Book) -> Bool {
		switch kind {
		case .download: return downloadable(book)
		case .removeDownload: return removable(book)
		case .markUnread: return canMarkUnread(book)
		case .selectInKindle: return true
		}
	}

	public static func applicableBooks(for kind: ActionKind, in selected: [Book]) -> [Book] {
		selected.filter { applies(kind, to: $0) }
	}

	public static func applicableIDs(for kind: ActionKind, in selected: [Book]) -> [String] {
		applicableBooks(for: kind, in: selected).map(\.id)
	}
}

/// The counts shown on the toolbar buttons for the current table selection.
public struct ActionCounts: Codable, Hashable, Sendable {
	public var download: Int
	public var removeDownload: Int
	public var addToCollection: Int
	public var removeFromCollection: Int
	public var markRead: Int
	public var markUnread: Int
	public var selectInKindle: Int

	public init(selected: [Book]) {
		download = selected.filter(SelectionRules.downloadable).count
		removeDownload = selected.filter(SelectionRules.removable).count
		addToCollection = selected.count
		removeFromCollection = selected.count
		markRead = selected.count
		markUnread = selected.filter(SelectionRules.canMarkUnread).count
		selectInKindle = selected.count
	}

	public var downloadButtonTitle: String { "Download \(download)" }

	public var removeDownloadButtonTitle: String {
		"Remove \(removeDownload) \(removeDownload == 1 ? "Download" : "Downloads")"
	}

	public var addToCollectionButtonTitle: String { "Add \(addToCollection) to Collection" }
	public var removeFromCollectionButtonTitle: String { "Remove \(removeFromCollection) from Collection" }
	public var markReadButtonTitle: String { "Mark \(markRead) as Read" }
	public var markUnreadButtonTitle: String { "Mark \(markUnread) as Unread" }
	public var selectInKindleButtonTitle: String { "Select \(selectInKindle) in Kindle" }

	public func clearActionsButtonTitle(selectedCount: Int) -> String {
		"Clear \(selectedCount) \(selectedCount == 1 ? "Action" : "Actions")"
	}
}

/// Filtering for CLI book listings.
public struct BookFilter: Codable, Hashable, Sendable {
	/// true keeps downloaded items, false keeps cloud-only items, nil keeps all.
	public var downloaded: Bool?
	public var type: BookType?
	public var collection: String?
	public var ids: [String]?

	public init(downloaded: Bool? = nil, type: BookType? = nil, collection: String? = nil, ids: [String]? = nil) {
		self.downloaded = downloaded
		self.type = type
		self.collection = collection
		self.ids = ids
	}

	public func matches(_ book: Book) -> Bool {
		if let downloaded {
			if downloaded {
				guard book.downloadState == .downloaded else { return false }
			} else {
				guard book.downloadState == .cloudOnly else { return false }
			}
		}
		if let type, book.type != type { return false }
		if let collection, !book.collections.contains(collection) { return false }
		if let ids, !ids.contains(book.id) { return false }
		return true
	}

	public func apply(to books: [Book]) -> [Book] {
		books.filter(matches)
	}
}
