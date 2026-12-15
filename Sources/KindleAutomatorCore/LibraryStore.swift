import Foundation
import SQLite3

/// An error while reading the Kindle library database.
public struct LibraryStoreError: Error, LocalizedError, Sendable {
	public var message: String
	/// True when macOS denied access to the Kindle container. The user must grant Files and Folders access.
	public var accessDenied: Bool

	public init(_ message: String, accessDenied: Bool = false) {
		self.message = message
		self.accessDenied = accessDenied
	}

	public var errorDescription: String? { message }
}

/// Reads the Kindle for Mac library from BookData.sqlite.
///
/// The store keeps a cache keyed by the SQLite row version (Z_OPT). A row that
/// did not change is not decoded again. Use one store from one queue at a time.
public final class LibraryStore: @unchecked Sendable {
	public static let defaultDatabaseURL = AppInfo.kindleDatabaseURL

	private struct CachedRow {
		var zopt: Int64
		var book: Book
	}

	private let databaseURL: URL
	private var cache: [Int64: CachedRow] = [:]
	private let lock = NSLock()

	public init(databaseURL: URL = LibraryStore.defaultDatabaseURL) {
		self.databaseURL = databaseURL
	}

	/// Read every library item. Changed rows are rebuilt and cached rows are reused.
	public func load() throws -> [Book] {
		lock.lock()
		defer { lock.unlock() }

		let db = try openDatabase()
		defer { sqlite3_close(db) }

		let sql = """
		SELECT b.Z_PK, b.Z_OPT, b.ZBOOKID, b.ZDISPLAYTITLE, b.ZRAWBOOKSTATE, b.ZRAWBOOKTYPE,
			b.ZRAWISDICTIONARY, b.ZRAWISUNREAD, b.ZPATH, b.ZMIMETYPE, b.ZSYNCMETADATAATTRIBUTES,
			(SELECT group_concat(g.ZDISPLAYNAME, char(31)) FROM ZGROUPITEM gi JOIN ZGROUP g ON g.Z_PK = gi.ZPARENTCONTAINER WHERE gi.ZBOOK = b.Z_PK),
			(SELECT group_concat(c.ZNAME, char(31)) FROM ZCOLLECTIONITEM ci JOIN ZCOLLECTIONV2 c ON c.Z_PK = ci.ZCOLLECTION WHERE ci.ZBOOK = b.Z_PK),
			b.ZRAWCURRENTPOSITION, b.ZRAWMAXPOSITION
		FROM ZBOOK b
		"""
		var statement: OpaquePointer?
		guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
			throw LibraryStoreError("Could not read the Kindle library: \(lastError(db))")
		}
		defer { sqlite3_finalize(statement) }

		var books: [Book] = []
		var seen = Set<Int64>()
		while true {
			let step = sqlite3_step(statement)
			if step == SQLITE_DONE { break }
			guard step == SQLITE_ROW else {
				throw LibraryStoreError("Could not read the Kindle library: \(lastError(db))")
			}
			let pk = sqlite3_column_int64(statement, 0)
			let zopt = sqlite3_column_int64(statement, 1)
			seen.insert(pk)
			if let cached = cache[pk], cached.zopt == zopt {
				books.append(cached.book)
				continue
			}
			let book = Book(
				id: LibraryStore.contentID(
					path: text(statement, 8),
					bookID: text(statement, 2)
				),
				title: LibraryStore.cleanTitle(text(statement, 3)),
				author: LibraryStore.parseAuthors(from: blob(statement, 10)).joined(separator: "; "),
				series: LibraryStore.splitList(text(statement, 11)),
				downloadState: DownloadState(rawBookState: Int(sqlite3_column_int64(statement, 4))),
				type: BookType.classify(
					rawBookType: Int(sqlite3_column_int64(statement, 5)),
					isDictionary: sqlite3_column_type(statement, 6) != SQLITE_NULL && sqlite3_column_int64(statement, 6) != 0
				),
				collections: LibraryStore.splitList(text(statement, 12)),
				isUnread: sqlite3_column_type(statement, 7) != SQLITE_NULL && sqlite3_column_int64(statement, 7) != 0,
				readingProgress: LibraryStore.progress(current: sqlite3_column_int64(statement, 13), maximum: sqlite3_column_int64(statement, 14)),
				rawBookState: Int(sqlite3_column_int64(statement, 4)),
				rawBookType: Int(sqlite3_column_int64(statement, 5))
			)
			cache[pk] = CachedRow(zopt: zopt, book: book)
			books.append(book)
		}
		cache = cache.filter { seen.contains($0.key) }
		return books
	}

	/// Read the series containers that hold more than one volume.
	///
	/// Kindle shows each of these as one series cell in the library grid.
	/// The cell identifier is the member at the lowest position.
	public func seriesContainers() throws -> [SeriesContainer] {
		lock.lock()
		defer { lock.unlock() }

		let db = try openDatabase()
		defer { sqlite3_close(db) }

		let groupSQL = """
		SELECT g.Z_PK, g.ZGROUPID, g.ZDISPLAYNAME FROM ZGROUP g
		"""
		var groupStatement: OpaquePointer?
		guard sqlite3_prepare_v2(db, groupSQL, -1, &groupStatement, nil) == SQLITE_OK, let groupStatement else {
			throw LibraryStoreError("Could not read the Kindle series: \(lastError(db))")
		}
		defer { sqlite3_finalize(groupStatement) }

		struct GroupRow {
			var pk: Int64
			var groupID: String
			var name: String
		}
		var groups: [Int64: GroupRow] = [:]
		while sqlite3_step(groupStatement) == SQLITE_ROW {
			let pk = sqlite3_column_int64(groupStatement, 0)
			let groupID = text(groupStatement, 1) ?? ""
			let name = LibraryStore.cleanTitle(text(groupStatement, 2) ?? "")
			groups[pk] = GroupRow(pk: pk, groupID: groupID, name: name)
		}

		let itemSQL = """
		SELECT gi.ZPARENTCONTAINER, gi.ZPOSITION, gi.Z_PK, b.ZPATH, b.ZBOOKID
		FROM ZGROUPITEM gi JOIN ZBOOK b ON b.Z_PK = gi.ZBOOK
		ORDER BY gi.ZPARENTCONTAINER, gi.ZPOSITION, gi.Z_PK
		"""
		var itemStatement: OpaquePointer?
		guard sqlite3_prepare_v2(db, itemSQL, -1, &itemStatement, nil) == SQLITE_OK, let itemStatement else {
			throw LibraryStoreError("Could not read the Kindle series: \(lastError(db))")
		}
		defer { sqlite3_finalize(itemStatement) }

		var members: [Int64: [String]] = [:]
		while sqlite3_step(itemStatement) == SQLITE_ROW {
			let parent = sqlite3_column_int64(itemStatement, 0)
			let id = LibraryStore.contentID(path: text(itemStatement, 3), bookID: text(itemStatement, 4))
			members[parent, default: []].append(id)
		}

		var containers: [SeriesContainer] = []
		for (pk, group) in groups {
			guard let memberIDs = members[pk], memberIDs.count > 1, let representative = memberIDs.first else { continue }
			containers.append(SeriesContainer(
				groupID: group.groupID,
				name: group.name,
				representativeID: representative,
				memberIDs: memberIDs
			))
		}
		containers.sort { left, right in
			LibraryStore.alphanumericCompare(left.name, right.name) == .orderedAscending
		}
		return containers
	}

	// MARK: - decoding helpers

	/// The content ID used in the Kindle grid: the path segment after /eBooks/
	/// without a trailing -sample. Long document IDs stay intact.
	public static func contentID(path: String?, bookID: String?) -> String {
		if let path, let range = path.range(of: "/eBooks/") {
			let rest = path[range.upperBound...]
			let segment = rest.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
			if segment.hasSuffix("-sample") {
				return String(segment.dropLast("-sample".count))
			}
			if !segment.isEmpty {
				return segment
			}
		}
		if let bookID, bookID.hasPrefix("A:") {
			var value = String(bookID.dropFirst(2))
			if let dash = value.lastIndex(of: "-") {
				let suffix = value[value.index(after: dash)...]
				if !suffix.isEmpty, suffix.allSatisfy({ $0.isNumber }) {
					value = String(value[..<dash])
				}
			}
			return value
		}
		return bookID ?? "unknown"
	}

	public static func cleanTitle(_ title: String?) -> String {
		let collapsed = (title ?? "")
			.replacingOccurrences(of: "\n", with: " ")
			.replacingOccurrences(of: "\r", with: " ")
			.replacingOccurrences(of: "\t", with: " ")
			.trimmingCharacters(in: .whitespacesAndNewlines)
		return collapsed.isEmpty ? "(Untitled)" : collapsed
	}

	public static func progress(current: Int64, maximum: Int64) -> Double? {
		guard maximum > 0 else { return nil }
		return min(1, max(0, Double(current) / Double(maximum)))
	}

	/// Every collection name in the Kindle library, sorted alphanumerically.
	public func collectionNames() throws -> [String] {
		lock.lock()
		defer { lock.unlock() }
		let db = try openDatabase()
		defer { sqlite3_close(db) }
		var statement: OpaquePointer?
		guard sqlite3_prepare_v2(db, "SELECT ZNAME FROM ZCOLLECTIONV2", -1, &statement, nil) == SQLITE_OK, let statement else {
			throw LibraryStoreError("Could not read the Kindle collections: \(lastError(db))")
		}
		defer { sqlite3_finalize(statement) }
		var names: [String] = []
		while sqlite3_step(statement) == SQLITE_ROW {
			if let name = text(statement, 0), !name.isEmpty { names.append(name) }
		}
		return names.sorted { LibraryStore.alphanumericCompare($0, $1) == .orderedAscending }
	}

	public static func alphanumericCompare(_ left: String, _ right: String) -> ComparisonResult {
		left.localizedStandardCompare(right)
	}

	/// Split a group_concat value (unit separator), remove duplicates, and sort alphanumerically.
	public static func splitList(_ raw: String?) -> [String] {
		guard let raw, !raw.isEmpty else { return [] }
		var seen = Set<String>()
		var values: [String] = []
		for part in raw.split(separator: Character(UnicodeScalar(31)), omittingEmptySubsequences: true) {
			let value = part.trimmingCharacters(in: .whitespacesAndNewlines)
			if value.isEmpty { continue }
			if seen.insert(value).inserted { values.append(value) }
		}
		return values.sorted { alphanumericCompare($0, $1) == .orderedAscending }
	}

	/// Read the author names from the archived ZSYNCMETADATAATTRIBUTES plist.
	///
	/// The archive is an NSKeyedArchiver binary plist. This walks the raw
	/// archive objects: the archived root has an attributes dictionary, which
	/// has an authors dictionary, which has an author string or array.
	public static func parseAuthors(from archive: Data) -> [String] {
		guard let root = resolveArchive(archive),
			let attributes = root["attributes"] as? [String: Any],
			let authors = attributes["authors"] as? [String: Any],
			let author = authors["author"] else {
			return []
		}
		if let single = author as? String {
			let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
			return trimmed.isEmpty ? [] : [trimmed]
		}
		if let list = author as? [Any] {
			return list.compactMap { item in
				guard let text = item as? String else { return nil }
				let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
				return trimmed.isEmpty ? nil : trimmed
			}
		}
		return []
	}

	/// The deployment target for the author fields, kept for documentation and tests.
	public static func contentKind(from archive: Data) -> String? {
		guard let root = resolveArchive(archive),
			let attributes = root["attributes"] as? [String: Any] else { return nil }
		return attributes["cde_contenttype"] as? String
	}

	private static func uidIndex(_ value: Any) -> Int? {
		if value is [String: Any] || value is [Any] || value is String || value is NSNumber { return nil }
		let text = String(describing: value)
		guard text.hasPrefix("<CFKeyedArchiverUID") else { return nil }
		guard let range = text.range(of: #"value = ([0-9]+)"#, options: .regularExpression) else { return nil }
		return Int(text[range].filter { $0.isNumber })
	}

	private static func resolveArchive(_ data: Data) -> [String: Any]? {
		guard let raw = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
			let plist = raw as? [String: Any],
			let objects = plist["$objects"] as? [Any],
			let top = plist["$top"] as? [String: Any],
			let root = top["root"] else { return nil }

		func resolve(_ value: Any, depth: Int) -> Any? {
			if depth > 24 { return nil }
			if let dictionary = value as? [String: Any] {
				if let keys = dictionary["NS.keys"] as? [Any], let values = dictionary["NS.objects"] as? [Any] {
					var output: [String: Any] = [:]
					for (key, item) in zip(keys, values) {
						if let name = resolve(key, depth: depth + 1) as? String, let itemValue = resolve(item, depth: depth + 1) {
							output[name] = itemValue
						}
					}
					return output
				}
				if let values = dictionary["NS.objects"] as? [Any] {
					return values.compactMap { resolve($0, depth: depth + 1) }
				}
				var output: [String: Any] = [:]
				for (key, item) in dictionary where !key.hasPrefix("$") {
					if let itemValue = resolve(item, depth: depth + 1) {
						output[key] = itemValue
					}
				}
				return output
			}
			if let list = value as? [Any] {
				return list.compactMap { resolve($0, depth: depth + 1) }
			}
			if let index = uidIndex(value) {
				guard index > 0, index < objects.count else { return nil }
				return resolve(objects[index], depth: depth + 1)
			}
			return value
		}
		return resolve(root, depth: 0) as? [String: Any]
	}

	// MARK: - sqlite helpers

	private func openDatabase() throws -> OpaquePointer {
		// Open the database directly. Do not check access with a separate call first:
		// macOS asks for App Data access when the process opens the file.
		var db: OpaquePointer?
		let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
		let result = sqlite3_open_v2(databaseURL.path, &db, flags, nil)
		guard result == SQLITE_OK, let db else {
			let message = db.map { lastError($0) } ?? "SQLite error \(result)"
			if let db { sqlite3_close(db) }
			let denied = result == SQLITE_AUTH || message.lowercased().contains("authorization denied")
		throw LibraryStoreError("Could not open the Kindle library database at \(databaseURL.path): \(message).", accessDenied: denied)
		}
		return db
	}

	private func lastError(_ db: OpaquePointer) -> String {
		String(cString: sqlite3_errmsg(db))
	}

	private func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
		guard sqlite3_column_type(statement, column) != SQLITE_NULL, let pointer = sqlite3_column_text(statement, column) else { return nil }
		return String(cString: pointer)
	}

	private func blob(_ statement: OpaquePointer, _ column: Int32) -> Data {
		guard sqlite3_column_type(statement, column) != SQLITE_NULL, let bytes = sqlite3_column_blob(statement, column) else { return Data() }
		return Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, column)))
	}
}
