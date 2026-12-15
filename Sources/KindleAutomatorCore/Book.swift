import Foundation

/// The download state of a Kindle library item, from ZRAWBOOKSTATE.
public enum DownloadState: String, Codable, Sendable, CaseIterable {
	case cloudOnly
	case downloading
	case downloaded
	case unknown

	public init(rawBookState: Int) {
		switch rawBookState {
		case 0: self = .cloudOnly
		case 1: self = .downloading
		case 3: self = .downloaded
		default: self = .unknown
		}
	}

	/// The value shown in the Downloaded column.
	public var label: String {
		switch self {
		case .cloudOnly: return "No"
		case .downloading: return "Downloading"
		case .downloaded: return "Yes"
		case .unknown: return "Unknown"
		}
	}

	public var detail: String {
		switch self {
		case .cloudOnly: return "Cloud only"
		case .downloading: return "Downloading"
		case .downloaded: return "Downloaded"
		case .unknown: return "Unknown"
		}
	}
}

/// The kind of a Kindle library item, from ZRAWBOOKTYPE and the content tag.
public enum BookType: String, Codable, Sendable, CaseIterable {
	case book
	case sample
	case document
	case dictionary
	case audiobook
	case other

	public static func classify(rawBookType: Int, isDictionary: Bool) -> BookType {
		if isDictionary { return .dictionary }
		switch rawBookType {
		case 10, 19: return .book
		case 11: return .sample
		case 13: return .document
		case 16: return .dictionary
		case 17: return .audiobook
		default: return .other
		}
	}

	public var label: String {
		switch self {
		case .book: return "Book"
		case .sample: return "Sample"
		case .document: return "Document"
		case .dictionary: return "Dictionary"
		case .audiobook: return "Audiobook"
		case .other: return "Other"
		}
	}
}

/// One row in the Kindle for Mac library.
public struct Book: Identifiable, Hashable, Codable, Sendable {
	public var id: String
	public var title: String
	public var author: String
	public var series: [String]
	public var downloadState: DownloadState
	public var type: BookType
	public var collections: [String]
	public var isUnread: Bool
	/// Reading progress from 0 to 1, when Kindle reports a maximum position.
	public var readingProgress: Double?
	public var rawBookState: Int
	public var rawBookType: Int

	public init(
		id: String,
		title: String,
		author: String,
		series: [String] = [],
		downloadState: DownloadState,
		type: BookType,
		collections: [String] = [],
		isUnread: Bool = false,
		readingProgress: Double? = nil,
		rawBookState: Int = 0,
		rawBookType: Int = 0
	) {
		self.id = id
		self.title = title
		self.author = author
		self.series = series
		self.downloadState = downloadState
		self.type = type
		self.collections = collections
		self.isUnread = isUnread
		self.readingProgress = readingProgress
		self.rawBookState = rawBookState
		self.rawBookType = rawBookType
	}

	public var seriesText: String { series.joined(separator: ", ") }
	public var collectionsText: String { collections.joined(separator: ", ") }
	public var downloadStateText: String { downloadState.label }
	public var typeText: String { type.label }
}

/// A series container with more than one volume. Kindle shows these as one series cell.
public struct SeriesContainer: Hashable, Codable, Sendable {
	public var groupID: String
	public var name: String
	/// The member at the lowest position. Its cell opens the series view.
	public var representativeID: String
	public var memberIDs: [String]

	public init(groupID: String, name: String, representativeID: String, memberIDs: [String]) {
		self.groupID = groupID
		self.name = name
		self.representativeID = representativeID
		self.memberIDs = memberIDs
	}
}
