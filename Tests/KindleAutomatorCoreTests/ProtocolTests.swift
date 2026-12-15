import Foundation
import Testing
@testable import KindleAutomatorCore

@Suite struct ProtocolTests {
	@Test func requestAndResponseRoundTrip() throws {
		let action = QueuedAction(kind: .download, bookIDs: ["A", "B"])
		let queue = QueueSnapshot(paused: false, running: true, actions: [action])
		let request = ControlRequest(command: "enqueue", kind: "download", ids: ["A", "B"], quiet: true)
		let encoded = try ControlCodec.encodeLine(request)
		#expect(!encoded.contains(0x0A))
		let decoded = try ControlCodec.decoder().decode(ControlRequest.self, from: encoded)
		#expect(decoded.command == "enqueue")
		#expect(decoded.ids == ["A", "B"])
		#expect(decoded.quiet == true)

		let response = ControlResponse(ok: true, action: action, queue: queue)
		let responseData = try ControlCodec.encoder().encode(response)
		let decodedResponse = try ControlCodec.decoder().decode(ControlResponse.self, from: responseData)
		#expect(decodedResponse.ok)
		#expect(decodedResponse.action?.id == action.id)
		#expect(decodedResponse.queue?.running == true)
		#expect(decodedResponse.action?.progressText == "Queued: Download 2 books: A, B")
	}

	@Test func countsFromBooks() {
		let books = [
			Book(id: "A", title: "A", author: "", downloadState: .cloudOnly, type: .book),
			Book(id: "B", title: "B", author: "", downloadState: .downloading, type: .sample),
			Book(id: "C", title: "C", author: "", downloadState: .downloaded, type: .book),
		]
		let counts = LibraryCounts(books: books)
		#expect(counts.total == 3)
		#expect(counts.cloudOnly == 1)
		#expect(counts.downloading == 1)
		#expect(counts.downloaded == 1)
	}
}
