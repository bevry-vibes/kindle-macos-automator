import Foundation
import Testing
@testable import KindleAutomatorCore

private func smartBook(
	id: String,
	unread: Bool,
	progress: Double?,
	type: BookType = .book,
	collections: [String] = []
) -> Book {
	Book(id: id, title: id, author: "", downloadState: .downloaded, type: type, collections: collections, isUnread: unread, readingProgress: progress)
}

@Suite struct SmartCollectionTests {
	@Test func rulesClassifyBooks() {
		#expect(SmartCollection.unread.includes(smartBook(id: "A", unread: true, progress: 0.5)))
		#expect(!SmartCollection.unread.includes(smartBook(id: "B", unread: false, progress: 0.5)))
		#expect(SmartCollection.reading.includes(smartBook(id: "A", unread: true, progress: 0.5)))
		#expect(!SmartCollection.reading.includes(smartBook(id: "C", unread: true, progress: 0.99)))
		#expect(!SmartCollection.reading.includes(smartBook(id: "D", unread: true, progress: 0)))
		#expect(SmartCollection.read.includes(smartBook(id: "B", unread: false, progress: 0)))
		#expect(!SmartCollection.read.includes(smartBook(id: "A", unread: true, progress: 0.5)))
		#expect(SmartCollection.finished.includes(smartBook(id: "C", unread: true, progress: 0.99)))
		#expect(!SmartCollection.finished.includes(smartBook(id: "A", unread: true, progress: 0.5)))
		// Samples never join reading collections.
		#expect(!SmartCollection.unread.includes(smartBook(id: "S", unread: true, progress: 0, type: .sample)))
		#expect(!SmartCollection.finished.includes(smartBook(id: "S2", unread: false, progress: 1, type: .sample)))
	}

	@Test func plannerComputesCreateAddAndRemove() {
		let books = [
			smartBook(id: "A", unread: true, progress: 0.5, collections: ["Unread"]),
			smartBook(id: "B", unread: false, progress: 0.0, collections: ["Unread", "Read"]),
			smartBook(id: "C", unread: true, progress: 0.995, collections: ["Finished"]),
			smartBook(id: "D", unread: true, progress: 0.0, collections: []),
		]
		let existing: Set<String> = ["Unread", "Read", "Finished"]
		let plans = SmartCollectionPlanner.plans(books: books, existingCollectionNames: existing)
		let unread = try! #require(plans.first { $0.collection == "Unread" })
		#expect(!unread.create)
		#expect(unread.add == ["C", "D"])
		#expect(unread.remove == ["B"])
		let reading = try! #require(plans.first { $0.collection == "Reading" })
		#expect(reading.create)
		#expect(reading.add == ["A"])
		#expect(reading.remove.isEmpty)
		let read = try! #require(plans.first { $0.collection == "Read" })
		#expect(read.isEmpty)
		let finished = try! #require(plans.first { $0.collection == "Finished" })
		#expect(finished.isEmpty)
		#expect(!SmartCollectionPlanner.signature(plans).isEmpty)

		// After the plan is applied, no work remains.
		let updated = [
			smartBook(id: "A", unread: true, progress: 0.5, collections: ["Unread", "Reading"]),
			smartBook(id: "B", unread: false, progress: 0.0, collections: ["Read"]),
			smartBook(id: "C", unread: true, progress: 0.995, collections: ["Finished", "Unread"]),
			smartBook(id: "D", unread: true, progress: 0.0, collections: ["Unread"]),
		]
		let settled = SmartCollectionPlanner.plans(books: updated, existingCollectionNames: existing.union(["Reading"]))
		#expect(SmartCollectionPlanner.signature(settled).isEmpty)
	}
}
