import Foundation
import Testing
@testable import KindleAutomatorCore

@Suite struct CollectionQueueTests {
	@Test func addAndRemoveProgressText() {
		var add = QueuedAction(kind: .addToCollection, bookIDs: ["A", "B"], collection: "test")
		#expect(add.progressText == "Queued: Add to Collection \"test\" 2 books: A, B")
		add.status = .running
		add.setResult(BookResult(.done), for: "A")
		#expect(add.progressText == "Adding to collection \"test\" 1/2 remaining books: B")
		add.setResult(BookResult(.skipped, "Already in collection"), for: "B")
		add.finalize()
		#expect(add.status == .completed)
		#expect(add.progressText == "Added to collection \"test\" 2/2 books. Skipped: B (Already in collection).")

		var remove = QueuedAction(kind: .removeFromCollection, bookIDs: ["A"], collection: "test")
		remove.status = .running
		remove.setResult(BookResult(.done), for: "A")
		remove.finalize()
		#expect(remove.progressText == "Removed from collection \"test\" 1/1 books.")
	}

	@Test func createAndRemoveCollectionText() {
		var create = QueuedAction(kind: .createCollection, bookIDs: [], collection: "New Shelf")
		#expect(create.progressText == "Queued: Create collection \"New Shelf\"")
		create.status = .running
		#expect(create.progressText == "Creating collection \"New Shelf\"")
		create.finalize()
		#expect(create.status == .completed)
		#expect(create.progressText == "Created collection \"New Shelf\".")

		var createWithBooks = QueuedAction(kind: .createCollection, bookIDs: ["A", "B"], collection: "New Shelf")
		#expect(createWithBooks.progressText == "Queued: Create collection \"New Shelf\" with 2 books: A, B")
		createWithBooks.status = .running
		createWithBooks.setResult(BookResult(.done), for: "A")
		createWithBooks.setResult(BookResult(.failed, "Collection not found in the Add to Collection list"), for: "B")
		createWithBooks.finalize()
		#expect(createWithBooks.status == .failed)
		#expect(createWithBooks.progressText == "Created collection \"New Shelf\" 1/2 books. Failed: B (Collection not found in the Add to Collection list).")

		var remove = QueuedAction(kind: .removeCollection, bookIDs: [], collection: "Old Shelf")
		remove.status = .running
		remove.finalize(message: "No collection named \"Old Shelf\" exists.")
		#expect(remove.status == .failed)
		#expect(remove.progressText == "Removed collection \"Old Shelf\". No collection named \"Old Shelf\" exists.")
	}

	@Test func collectionSelectionRules() {
		let a = Book(id: "A", title: "A", author: "", downloadState: .cloudOnly, type: .book, collections: ["test"])
		let b = Book(id: "B", title: "B", author: "", downloadState: .cloudOnly, type: .book, collections: [])
		#expect(SelectionRules.applicableIDs(for: .addToCollection, in: [a, b], collection: "test") == ["B"])
		#expect(SelectionRules.applicableIDs(for: .removeFromCollection, in: [a, b], collection: "test") == ["A"])
		#expect(SelectionRules.applicableIDs(for: .addToCollection, in: [a, b]) == ["A", "B"])
		#expect(SelectionRules.applicableIDs(for: .removeFromCollection, in: [a, b]) == ["A"])
		let counts = ActionCounts(selected: [a, b])
		#expect(counts.addToCollection == 2)
		#expect(counts.removeFromCollection == 1)
	}

	@Test func maintenanceTextNamesOnlyAutomatedCollections() {
		let maintain = QueuedAction(kind: .maintainCollections, bookIDs: [])
		#expect(maintain.progressText == "Queued: Maintain reading collections (Unread, Reading, Read)")
		#expect(!maintain.progressText.contains("Finished"))
	}
}
