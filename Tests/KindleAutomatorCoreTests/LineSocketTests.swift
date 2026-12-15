import Foundation
import Testing
@testable import KindleAutomatorCore

@Suite struct LineSocketTests {
	@Test func lineRoundTripAndStreaming() throws {
		let path = FileManager.default.temporaryDirectory.appendingPathComponent("kma-socket-\(UUID().uuidString).sock").path
		let server = LineSocketServer(path: path) { socket in
			guard let line = try? socket.readLine(timeout: 5) else {
				socket.close()
				return
			}
			_ = try? socket.writeLine(line + Data(" pong".utf8))
			_ = try? socket.writeLine(Data("event1".utf8))
			_ = try? socket.writeLine(Data("event2".utf8))
			socket.close()
		}
		try server.start()
		defer { server.stop() }

		let client = try LineSocket.connect(path: path)
		defer { client.close() }
		try client.writeLine(Data("ping".utf8))
		let first = try client.readLine(timeout: 2)
		let second = try client.readLine(timeout: 2)
		let third = try client.readLine(timeout: 2)
		let end = try client.readLine(timeout: 2)
		#expect(first.map { String(decoding: $0, as: UTF8.self) } == "ping pong")
		#expect(second.map { String(decoding: $0, as: UTF8.self) } == "event1")
		#expect(third.map { String(decoding: $0, as: UTF8.self) } == "event2")
		#expect(end == nil)
	}

	@Test func connectFailsWhenNoServer() {
		let path = FileManager.default.temporaryDirectory.appendingPathComponent("kma-missing-\(UUID().uuidString).sock").path
		#expect(throws: (any Error).self) {
			_ = try LineSocket.connect(path: path, timeout: 1)
		}
	}
}
