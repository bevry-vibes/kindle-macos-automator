import Foundation
import Testing
@testable import KindleAutomatorCore

private func makeBook(
	id: String,
	state: DownloadState = .cloudOnly,
	isUnread: Bool = false,
	type: BookType = .book,
	collections: [String] = []
) -> Book {
	Book(id: id, title: "Title \(id)", author: "Author", downloadState: state, type: type, collections: collections, isUnread: isUnread)
}

@Suite struct QueueTests {
	@Test func progressTextForPendingRunningAndFinished() {
		var action = QueuedAction(kind: .download, bookIDs: ["A", "B", "C", "D", "E"])
		#expect(action.progressText == "Queued: Download 5 books: A, B, C, D, E")
		action.status = .running
		#expect(action.progressText == "Downloading 5/5 remaining books: A, B, C, D, E")
		action.setResult(BookResult(.done), for: "A")
		action.setResult(BookResult(.done), for: "B")
		#expect(action.progressText == "Downloading 3/5 remaining books: C, D, E")
		action.setResult(BookResult(.done), for: "C")
		action.setResult(BookResult(.failed, "Not found in Kindle library"), for: "D")
		action.setResult(BookResult(.done), for: "E")
		action.finalize()
		#expect(action.status == .failed)
		#expect(action.progressText == "Downloaded 4/5 books. Failed: D (Not found in Kindle library).")
	}

	@Test func skippedAndCancelledDetails() {
		var action = QueuedAction(kind: .download, bookIDs: ["A", "B"])
		action.status = .running
		action.setResult(BookResult(.skipped, "Already downloaded"), for: "A")
		action.setResult(BookResult(.cancelled, "Aborted"), for: "B")
		action.finalize()
		#expect(action.status == .cancelled)
		#expect(action.progressText == "Downloaded 1/2 books. Skipped: A (Already downloaded). Cancelled: B (Aborted).")
	}

	@Test func completedSummary() {
		var action = QueuedAction(kind: .selectInKindle, bookIDs: ["A", "B"])
		action.status = .running
		action.setResult(BookResult(.done), for: "A")
		#expect(action.progressText == "Selecting 1/2 remaining books: B")
		action.setResult(BookResult(.done), for: "B")
		action.finalize()
		#expect(action.status == .completed)
		#expect(action.progressText == "Selected 2/2 books.")
	}

	@Test func duplicateIDsAreRemoved() {
		let action = QueuedAction(kind: .download, bookIDs: ["A", "B", "A"])
		#expect(action.bookIDs == ["A", "B"])
	}

	@Test func selectionRulesAndCounts() {
		let selected = [
			makeBook(id: "cloud1", state: .cloudOnly, isUnread: false),
			makeBook(id: "cloud2", state: .cloudOnly, isUnread: true, type: .dictionary),
			makeBook(id: "done1", state: .downloaded, isUnread: true),
			makeBook(id: "down1", state: .downloading, isUnread: false),
		]
		let counts = ActionCounts(selected: selected)
		#expect(counts.download == 2)
		#expect(counts.removeDownload == 1)
		#expect(counts.markUnread == 2)
		#expect(counts.selectInKindle == 4)
		#expect(counts.downloadButtonTitle == "Download 2")
		#expect(counts.removeDownloadButtonTitle == "Remove 1 Download")
		#expect(counts.markUnreadButtonTitle == "Mark 2 as Unread")
		#expect(counts.selectInKindleButtonTitle == "Select 4 in Kindle")
		#expect(counts.clearActionsButtonTitle(selectedCount: 1) == "Clear 1 Action")
		#expect(counts.clearActionsButtonTitle(selectedCount: 3) == "Clear 3 Actions")

		#expect(SelectionRules.applicableIDs(for: .download, in: selected) == ["cloud1", "cloud2"])
		#expect(SelectionRules.applicableIDs(for: .removeDownload, in: selected) == ["done1"])
		#expect(SelectionRules.applicableIDs(for: .markUnread, in: selected) == ["cloud1", "down1"])
		#expect(SelectionRules.applicableIDs(for: .selectInKindle, in: selected) == ["cloud1", "cloud2", "done1", "down1"])

		let twoDownloads = ActionCounts(selected: [makeBook(id: "x", state: .downloaded), makeBook(id: "y", state: .downloaded)])
		#expect(twoDownloads.removeDownloadButtonTitle == "Remove 2 Downloads")
	}

	@Test func filters() {
		let books = [
			makeBook(id: "A", state: .cloudOnly, type: .book, collections: ["Fiction"]),
			makeBook(id: "B", state: .downloaded, type: .sample, collections: ["Samples"]),
			makeBook(id: "C", state: .downloaded, type: .book, collections: []),
		]
		#expect(BookFilter(downloaded: false).apply(to: books).map(\.id) == ["A"])
		#expect(BookFilter(downloaded: true).apply(to: books).map(\.id) == ["B", "C"])
		#expect(BookFilter(type: .sample).apply(to: books).map(\.id) == ["B"])
		#expect(BookFilter(collection: "Fiction").apply(to: books).map(\.id) == ["A"])
		#expect(BookFilter(ids: ["C", "A"]).apply(to: books).map(\.id) == ["A", "C"])
		#expect(BookFilter().apply(to: books).count == 3)
	}
}
