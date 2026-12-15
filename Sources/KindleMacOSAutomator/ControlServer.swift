import Foundation
import KindleAutomatorCore

/// Listens on the local control socket and forwards requests to the app model.
final class ControlServer: @unchecked Sendable {
	private weak var model: AppModel?
	private var server: LineSocketServer?

	init(model: AppModel) {
		self.model = model
	}

	func start() throws {
		AppInfo.ensureSupportDirectories()
		let socketServer = LineSocketServer(path: AppInfo.socketURL.path) { [weak self] socket in
			self?.handle(socket)
		}
		try socketServer.start()
		server = socketServer
	}

	func stop() {
		server?.stop()
		server = nil
	}

	private func handle(_ socket: LineSocket) {
		guard let line = try? socket.readLine(timeout: 10), !line.isEmpty else {
			socket.close()
			return
		}
		guard let request = try? ControlCodec.decoder().decode(ControlRequest.self, from: line) else {
			write(ControlResponse.failure("Invalid request. Send one JSON object per line."), to: socket)
			socket.close()
			return
		}
		if request.command == "queue.watch" {
			Task { @MainActor [weak self] in
				guard let self, let model = self.model else {
					socket.close()
					return
				}
				model.addWatcher(socket)
			}
			return
		}
		Task { @MainActor [weak self] in
			guard let self, let model = self.model else {
				socket.close()
				return
			}
			let response = await model.respond(to: request)
			self.write(response, to: socket)
			socket.close()
		}
	}

	private func write<T: Encodable>(_ value: T, to socket: LineSocket) {
		guard let data = try? ControlCodec.encodeLine(value) else { return }
		try? socket.writeLine(data)
	}
}
