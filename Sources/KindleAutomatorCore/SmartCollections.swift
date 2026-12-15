import Foundation

/// The three reading-state collections that the app can maintain automatically.
///
/// Finished is deliberately absent. It stays a manual collection and the app never touches it.
public enum SmartCollection: String, CaseIterable, Sendable {
	case unread = "Unread"
	case reading = "Reading"
	case read = "Read"

	public var name: String { rawValue }

	/// Only full books count. Samples, documents, dictionaries, and audio companions stay out.
	public func includes(_ book: Book) -> Bool {
		guard book.type == .book else { return false }
		let progress = book.readingProgress ?? 0
		switch self {
		case .unread: return book.isUnread
		case .reading: return progress > 0 && progress < 0.99
		case .read: return !book.isUnread
		}
	}
}

/// The changes needed to make one collection match its rule.
public struct CollectionPlan: Hashable, Sendable {
	public var collection: String
	public var create: Bool
	public var add: [String]
	public var remove: [String]

	public var isEmpty: Bool { !create && add.isEmpty && remove.isEmpty }
}

public enum SmartCollectionPlanner {
	/// Plan the create, add, and remove steps for each smart collection.
	public static func plans(books: [Book], existingCollectionNames: Set<String>) -> [CollectionPlan] {
		SmartCollection.allCases.map { smart in
			let desired = books.filter { smart.includes($0) }.map(\.id)
			let desiredSet = Set(desired)
			let current = books.filter { $0.collections.contains(smart.name) }.map(\.id)
			let currentSet = Set(current)
			return CollectionPlan(
				collection: smart.name,
				create: !existingCollectionNames.contains(smart.name),
				add: desired.filter { !currentSet.contains($0) },
				remove: current.filter { !desiredSet.contains($0) }
			)
		}
	}

	/// A stable text signature of the pending work, for retry guards.
	public static func signature(_ plans: [CollectionPlan]) -> String {
		plans.filter { !$0.isEmpty }.map { plan in
			"\(plan.collection):\(plan.create ? "create" : "-"):\(plan.add.joined(separator: ",")):\(plan.remove.joined(separator: ","))"
		}.joined(separator: "|")
	}
}
