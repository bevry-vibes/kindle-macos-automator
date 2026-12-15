import Foundation
import Testing
@testable import KindleAutomatorCore

private func criterionBook(
	id: String,
	state: DownloadState = .cloudOnly,
	isUnread: Bool = false,
	type: BookType = .book,
	collections: [String] = []
) -> Book {
	Book(id: id, title: "Title \(id)", author: "Author", downloadState: state, type: type, collections: collections, isUnread: isUnread)
}

@Suite struct SelectionCriterionTests {
	@Test func criteriaMatchBooks() {
		let books = [
			criterionBook(id: "A", state: .cloudOnly, isUnread: false, type: .book, collections: ["Fiction"]),
			criterionBook(id: "B", state: .downloaded, isUnread: true, type: .sample, collections: ["Samples"]),
			criterionBook(id: "C", state: .downloading, isUnread: false, type: .document),
			criterionBook(id: "D", state: .downloaded, isUnread: false, type: .dictionary, collections: ["Fiction"]),
		]
		#expect(SelectionCriterion.all.ids(in: books) == ["A", "B", "C", "D"])
		#expect(SelectionCriterion.none.ids(in: books) == [])
		#expect(SelectionCriterion.read.ids(in: books) == ["A", "C", "D"])
		#expect(SelectionCriterion.unread.ids(in: books) == ["B"])
		#expect(SelectionCriterion.downloaded.ids(in: books) == ["B", "D"])
		#expect(SelectionCriterion.cloud.ids(in: books) == ["A"])
		#expect(SelectionCriterion.type(.sample).ids(in: books) == ["B"])
		#expect(SelectionCriterion.collection("Fiction").ids(in: books) == ["A", "D"])
		#expect(SelectionCriterion.collection("Missing").ids(in: books) == [])
	}

	@Test func catalogListsCollectionsAndTypes() {
		let books = [
			criterionBook(id: "A", collections: ["zeta", "Alpha"]),
			criterionBook(id: "B", collections: ["Alpha", "2 early", "10 later"]),
			criterionBook(id: "C", type: .sample),
		]
		#expect(BookCatalog.collections(in: books) == ["2 early", "10 later", "Alpha", "zeta"])
		#expect(BookCatalog.types(in: books) == [.book, .sample])
	}
}
