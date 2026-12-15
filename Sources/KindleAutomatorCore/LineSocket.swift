import Foundation
import Darwin

/// Errors from the local control socket.
public enum SocketError: Error, LocalizedError, Sendable {
	case invalidPath
	case connectFailed(String)
	case bindFailed(String)
	case listenFailed(String)
	case closed
	case timeout
	case io(String)

	static func text() -> String {
		String(cString: strerror(errno))
	}

	public var errorDescription: String? {
		switch self {
		case .invalidPath: return "The socket path is too long."
		case let .connectFailed(message): return "Could not connect: \(message)"
		case let .bindFailed(message): return "Could not bind: \(message)"
		case let .listenFailed(message): return "Could not listen: \(message)"
		case .closed: return "The connection is closed."
		case .timeout: return "The connection timed out."
		case let .io(message): return "Socket error: \(message)"
		}
	}
}

/// A stream socket with newline-delimited JSON messages.
public final class LineSocket: @unchecked Sendable {
	private var descriptor: Int32
	private var buffer = Data()
	private let writeLock = NSLock()
	private let readLock = NSLock()
	private var closed = false

	public init(descriptor: Int32) {
		self.descriptor = descriptor
		var on: Int32 = 1
		setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
	}

	deinit {
		close()
	}

	/// Connect to a local Unix domain socket.
	public static func connect(path: String, timeout: TimeInterval = 5) throws -> LineSocket {
		let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
		guard descriptor >= 0 else { throw SocketError.connectFailed(SocketError.text()) }
		var address = sockaddr_un()
		address.sun_family = sa_family_t(AF_UNIX)
		address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
		let bytes = Array(path.utf8)
		guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
			Darwin.close(descriptor)
			throw SocketError.invalidPath
		}
		withUnsafeMutableBytes(of: &address.sun_path) { destination in
			destination.copyBytes(from: bytes)
		}
		let result = withUnsafePointer(to: &address) { pointer in
			pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
				Darwin.connect(descriptor, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
			}
		}
		guard result == 0 else {
			let message = SocketError.text()
			Darwin.close(descriptor)
			throw SocketError.connectFailed(message)
		}
		return LineSocket(descriptor: descriptor)
	}

	/// Write one JSON message followed by a newline.
	public func writeLine(_ data: Data) throws {
		writeLock.lock()
		defer { writeLock.unlock() }
		guard !closed else { throw SocketError.closed }
		var payload = data
		payload.append(0x0A)
		try payload.withUnsafeBytes { raw in
			guard let base = raw.baseAddress else { return }
			var offset = 0
			while offset < raw.count {
				let written = Darwin.write(descriptor, base.advanced(by: offset), raw.count - offset)
				if written < 0 {
					if errno == EINTR { continue }
					throw SocketError.io(SocketError.text())
				}
				offset += written
			}
		}
	}

	/// Read one line, optionally with a timeout. Returns nil at end of stream.
	public func readLine(timeout: TimeInterval? = nil) throws -> Data? {
		readLock.lock()
		defer { readLock.unlock() }
		let deadline = timeout.map { Date().addingTimeInterval($0) }
		while true {
			if let index = buffer.firstIndex(of: 0x0A) {
				let line = buffer.subdata(in: buffer.startIndex..<index)
				buffer.removeSubrange(buffer.startIndex...index)
				return line
			}
			var pollDescriptor = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
			let waitMilliseconds: Int32
			if let deadline {
				let remaining = deadline.timeIntervalSinceNow
				if remaining <= 0 { throw SocketError.timeout }
				waitMilliseconds = Int32(min(remaining, 1.0) * 1000) + 1
			} else {
				waitMilliseconds = -1
			}
			let polled = Darwin.poll(&pollDescriptor, 1, waitMilliseconds)
			if polled < 0 {
				if errno == EINTR { continue }
				throw SocketError.io(SocketError.text())
			}
			if polled == 0 { continue }
			var chunk = [UInt8](repeating: 0, count: 8192)
			let count = Darwin.read(descriptor, &chunk, chunk.count)
			if count < 0 {
				if errno == EINTR { continue }
				throw SocketError.io(SocketError.text())
			}
			if count == 0 {
				if buffer.isEmpty { return nil }
				let line = buffer
				buffer.removeAll()
				return line
			}
			buffer.append(contentsOf: chunk[0..<count])
		}
	}

	public func close() {
		writeLock.lock()
		defer { writeLock.unlock() }
		if !closed {
			closed = true
			Darwin.close(descriptor)
			descriptor = -1
		}
	}
}

/// Accepts local Unix domain socket connections on a background thread.
public final class LineSocketServer: @unchecked Sendable {
	private let path: String
	private let handler: @Sendable (LineSocket) -> Void
	private let lock = NSLock()
	private var listenDescriptor: Int32 = -1

	public init(path: String, handler: @escaping @Sendable (LineSocket) -> Void) {
		self.path = path
		self.handler = handler
	}

	public func start() throws {
		try FileManager.default.createDirectory(
			at: URL(fileURLWithPath: path).deletingLastPathComponent(),
			withIntermediateDirectories: true,
			attributes: [.posixPermissions: 0o700]
		)
		let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
		guard descriptor >= 0 else { throw SocketError.bindFailed(SocketError.text()) }
		var address = sockaddr_un()
		address.sun_family = sa_family_t(AF_UNIX)
		address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
		let bytes = Array(path.utf8)
		guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
			Darwin.close(descriptor)
			throw SocketError.invalidPath
		}
		withUnsafeMutableBytes(of: &address.sun_path) { destination in
			destination.copyBytes(from: bytes)
		}
		unlink(path)
		let bound = withUnsafePointer(to: &address) { pointer in
			pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
				Darwin.bind(descriptor, socketAddress, socklen_t(MemoryLayout<sockaddr_un>.size))
			}
		}
		guard bound == 0 else {
			let message = SocketError.text()
			Darwin.close(descriptor)
			throw SocketError.bindFailed(message)
		}
		chmod(path, 0o600)
		guard Darwin.listen(descriptor, 16) == 0 else {
			let message = SocketError.text()
			Darwin.close(descriptor)
			throw SocketError.listenFailed(message)
		}
		lock.lock()
		listenDescriptor = descriptor
		lock.unlock()
		Thread.detachNewThread { [weak self] in
			self?.acceptLoop(descriptor)
		}
	}

	public func stop() {
		lock.lock()
		let descriptor = listenDescriptor
		listenDescriptor = -1
		lock.unlock()
		if descriptor >= 0 {
			Darwin.close(descriptor)
		}
		unlink(path)
	}

	private func acceptLoop(_ descriptor: Int32) {
		while true {
			let client = Darwin.accept(descriptor, nil, nil)
			if client < 0 {
				if errno == EINTR { continue }
				break
			}
			let socket = LineSocket(descriptor: client)
			let handler = self.handler
			DispatchQueue.global(qos: .userInitiated).async {
				handler(socket)
			}
		}
	}
}
