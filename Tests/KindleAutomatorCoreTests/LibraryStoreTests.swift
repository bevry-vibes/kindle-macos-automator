import Foundation
import SQLite3
import Testing
@testable import KindleAutomatorCore

private func makeArchive(authors: Any?, contentKind: String = "EBOK") -> Data {
	var attributes: [String: Any] = ["cde_contenttype": contentKind]
	if let authors {
		attributes["authors"] = ["author": authors]
	}
	let root: [String: Any] = ["attributes": attributes]
	return (try? NSKeyedArchiver.archivedData(withRootObject: root, requiringSecureCoding: false)) ?? Data()
}

private func makeFixtureDatabase() throws -> URL {
	let url = FileManager.default.temporaryDirectory.appendingPathComponent("kindle-automator-test-\(UUID().uuidString).sqlite")
	var db: OpaquePointer?
	#expect(sqlite3_open(url.path, &db) == SQLITE_OK)
	guard let db else { throw LibraryStoreError("no db") }
	let schema = """
	CREATE TABLE ZBOOK (Z_PK INTEGER PRIMARY KEY, Z_OPT INTEGER, ZBOOKID VARCHAR, ZDISPLAYTITLE VARCHAR, ZRAWBOOKSTATE INTEGER, ZRAWBOOKTYPE INTEGER, ZRAWISDICTIONARY INTEGER, ZRAWISUNREAD INTEGER, ZPATH VARCHAR, ZMIMETYPE VARCHAR, ZSYNCMETADATAATTRIBUTES BLOB, ZRAWCURRENTPOSITION INTEGER, ZRAWMAXPOSITION INTEGER);
	CREATE TABLE ZGROUP (Z_PK INTEGER PRIMARY KEY, ZGROUPID VARCHAR, ZDISPLAYNAME VARCHAR);
	CREATE TABLE ZGROUPITEM (Z_PK INTEGER PRIMARY KEY, ZBOOK INTEGER, ZPARENTCONTAINER INTEGER, ZPOSITION INTEGER);
	CREATE TABLE ZCOLLECTIONV2 (Z_PK INTEGER PRIMARY KEY, ZNAME VARCHAR);
	CREATE TABLE ZCOLLECTIONITEM (Z_PK INTEGER PRIMARY KEY, ZBOOK INTEGER, ZCOLLECTION INTEGER);
	"""
	#expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

	func insertBook(pk: Int, bookID: String, title: String, state: Int, type: Int, dictionary: Int?, unread: Int?, path: String, archive: Data?) {
		var statement: OpaquePointer?
		let sql = "INSERT INTO ZBOOK (Z_PK, Z_OPT, ZBOOKID, ZDISPLAYTITLE, ZRAWBOOKSTATE, ZRAWBOOKTYPE, ZRAWISDICTIONARY, ZRAWISUNREAD, ZPATH, ZMIMETYPE, ZSYNCMETADATAATTRIBUTES) VALUES (?, 1, ?, ?, ?, ?, ?, ?, ?, 'application/x-kfx-ebook', ?)"
		#expect(sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK)
		sqlite3_bind_int(statement, 1, Int32(pk))
		sqlite3_bind_text(statement, 2, bookID, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
		sqlite3_bind_text(statement, 3, title, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
		sqlite3_bind_int(statement, 4, Int32(state))
		sqlite3_bind_int(statement, 5, Int32(type))
		if let dictionary { sqlite3_bind_int(statement, 6, Int32(dictionary)) } else { sqlite3_bind_null(statement, 6) }
		if let unread { sqlite3_bind_int(statement, 7, Int32(unread)) } else { sqlite3_bind_null(statement, 7) }
		sqlite3_bind_text(statement, 8, path, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
		if let archive {
			_ = archive.withUnsafeBytes { raw in
				sqlite3_bind_blob(statement, 9, raw.baseAddress, Int32(raw.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
			}
		} else {
			sqlite3_bind_null(statement, 9)
		}
		#expect(sqlite3_step(statement) == SQLITE_DONE)
		sqlite3_finalize(statement)
	}

	insertBook(pk: 1, bookID: "A:TESTBOOK01-0", title: "Alpha Book", state: 3, type: 10, dictionary: 0, unread: 0, path: "Library/eBooks/TESTBOOK01/abc", archive: makeArchive(authors: "Doe, Jane"))
	insertBook(pk: 2, bookID: "A:TESTSAMP02-1", title: "Beta Sample", state: 3, type: 11, dictionary: 0, unread: 1, path: "Library/eBooks/TESTSAMP02-sample/abc", archive: makeArchive(authors: ["Roe, Rick", "Poe, Pat"]))
	insertBook(pk: 3, bookID: "A:LONGDOCUMENTID000000000000000003-0", title: "Gamma Document", state: 3, type: 13, dictionary: 0, unread: 0, path: "Library/eBooks/LONGDOCUMENTID000000000000000003/abc", archive: makeArchive(authors: nil, contentKind: "PDOC"))
	insertBook(pk: 4, bookID: "A:TESTDICT04-0", title: "Delta Dictionary", state: 0, type: 16, dictionary: 1, unread: nil, path: "Library/eBooks/TESTDICT04/abc", archive: nil)
	insertBook(pk: 5, bookID: "A:TESTAUDIO5-0", title: "Epsilon Audio", state: 0, type: 17, dictionary: nil, unread: 1, path: "Library/eBooks/TESTAUDIO5/abc", archive: nil)
	insertBook(pk: 6, bookID: "A:TESTBOOK06-0", title: "Zeta Book", state: 1, type: 10, dictionary: nil, unread: 0, path: "Library/eBooks/TESTBOOK06/abc", archive: makeArchive(authors: "Doe, Jane"))

	let extra = """
	INSERT INTO ZGROUP (Z_PK, ZGROUPID, ZDISPLAYNAME) VALUES (10, 'urn:collection:1:asin-SERIESA', 'Series Alpha'), (11, 'urn:collection:1:asin-SERIESB', 'Series Beta');
	INSERT INTO ZGROUPITEM (Z_PK, ZBOOK, ZPARENTCONTAINER, ZPOSITION) VALUES (20, 1, 10, 1), (21, 6, 10, 2), (22, 2, 11, 1);
	INSERT INTO ZCOLLECTIONV2 (Z_PK, ZNAME) VALUES (30, 'zeta'), (31, 'Alpha'), (32, '10 later'), (33, '2 early');
	INSERT INTO ZCOLLECTIONITEM (Z_PK, ZBOOK, ZCOLLECTION) VALUES (40, 1, 30), (41, 1, 31), (42, 1, 32), (43, 1, 33), (44, 2, 31);
	"""
	#expect(sqlite3_exec(db, "UPDATE ZBOOK SET ZRAWCURRENTPOSITION = 25, ZRAWMAXPOSITION = 100 WHERE Z_PK = 1", nil, nil, nil) == SQLITE_OK)
	#expect(sqlite3_exec(db, extra, nil, nil, nil) == SQLITE_OK)
	sqlite3_close(db)
	return url
}

@Suite struct LibraryStoreTests {
	@Test func loadsBooksWithMetadata() throws {
		let url = try makeFixtureDatabase()
		defer { try? FileManager.default.removeItem(at: url) }
		let store = LibraryStore(databaseURL: url)
		let books = try store.load()
		#expect(books.count == 6)

		let alpha = try #require(books.first { $0.id == "TESTBOOK01" })
		#expect(alpha.title == "Alpha Book")
		#expect(alpha.author == "Doe, Jane")
		#expect(alpha.downloadState == .downloaded)
		#expect(alpha.type == .book)
		#expect(alpha.isUnread == false)
		#expect(alpha.readingProgress == 0.25)
		#expect(alpha.series == ["Series Alpha"])
		#expect(alpha.collections == ["2 early", "10 later", "Alpha", "zeta"])

		let sample = try #require(books.first { $0.id == "TESTSAMP02" })
		#expect(sample.author == "Roe, Rick; Poe, Pat")
		#expect(sample.type == .sample)
		#expect(sample.isUnread == true)
		#expect(sample.collections == ["Alpha"])

		let document = try #require(books.first { $0.id == "LONGDOCUMENTID000000000000000003" })
		#expect(document.type == .document)
		#expect(document.author == "")

		let dictionary = try #require(books.first { $0.id == "TESTDICT04" })
		#expect(dictionary.type == .dictionary)
		#expect(dictionary.downloadState == .cloudOnly)

		let audio = try #require(books.first { $0.id == "TESTAUDIO5" })
		#expect(audio.type == .audiobook)

		let zeta = try #require(books.first { $0.id == "TESTBOOK06" })
		#expect(zeta.downloadState == .downloading)
		#expect(zeta.series == ["Series Alpha"])
	}

	@Test func cachesRowsUntilTheyChange() throws {
		let url = try makeFixtureDatabase()
		defer { try? FileManager.default.removeItem(at: url) }
		let store = LibraryStore(databaseURL: url)
		let first = try store.load()
		#expect(first.count == 6)
		var db: OpaquePointer?
		#expect(sqlite3_open(url.path, &db) == SQLITE_OK)
		#expect(sqlite3_exec(db, "UPDATE ZBOOK SET ZRAWBOOKSTATE = 3, Z_OPT = 2 WHERE Z_PK = 4", nil, nil, nil) == SQLITE_OK)
		sqlite3_close(db)
		let second = try store.load()
		let dictionary = try #require(second.first { $0.id == "TESTDICT04" })
		#expect(dictionary.downloadState == .downloaded)
		#expect(try #require(second.first { $0.id == "TESTBOOK01" }) == #require(first.first { $0.id == "TESTBOOK01" }))
	}

	@Test func readsSeriesContainersWithMoreThanOneMember() throws {
		let url = try makeFixtureDatabase()
		defer { try? FileManager.default.removeItem(at: url) }
		let store = LibraryStore(databaseURL: url)
		let containers = try store.seriesContainers()
		#expect(containers.count == 1)
		let container = try #require(containers.first)
		#expect(container.groupID == "urn:collection:1:asin-SERIESA")
		#expect(container.name == "Series Alpha")
		#expect(container.representativeID == "TESTBOOK01")
		#expect(container.memberIDs == ["TESTBOOK01", "TESTBOOK06"])
	}

	@Test func pendingStateIsReportedAsError() {
		let store = LibraryStore(databaseURL: URL(fileURLWithPath: "/nonexistent/BookData.sqlite"))
		#expect(throws: LibraryStoreError.self) {
			_ = try store.load()
		}
	}

	@Test func contentIDRules() {
		#expect(LibraryStore.contentID(path: "Library/eBooks/ABCDEFGHIJ/file.kfx", bookID: nil) == "ABCDEFGHIJ")
		#expect(LibraryStore.contentID(path: "Library/eBooks/ABCDEFGHIJ-sample/file.kfx", bookID: nil) == "ABCDEFGHIJ")
		#expect(LibraryStore.contentID(path: "Library/eBooks/0123456789abcdef0123456789abcdef/file.pdf", bookID: nil) == "0123456789abcdef0123456789abcdef")
		#expect(LibraryStore.contentID(path: nil, bookID: "A:ABCDEFGHIJ-0") == "ABCDEFGHIJ")
		#expect(LibraryStore.alphanumericCompare("book 2", "book 10") == .orderedAscending)
		#expect(LibraryStore.splitList("beta\u{1f}alpha\u{1f}beta") == ["alpha", "beta"])
	}
}
