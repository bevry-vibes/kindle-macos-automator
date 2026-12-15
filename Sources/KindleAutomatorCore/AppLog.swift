import Foundation

/// Append-only log at ~/Library/Application Support/Kindle macOS Automator/log.txt.
public final class AppLog: @unchecked Sendable {
	public static let shared = AppLog(fileURL: AppInfo.logURL)

	public let fileURL: URL
	private let lock = NSLock()

	public init(fileURL: URL) {
		self.fileURL = fileURL
	}

	public func write(_ message: String) {
		lock.lock()
		defer { lock.unlock() }
		let timestamp = AppLog.timestamp()
		let clean = message.replacingOccurrences(of: "\n", with: " ⏎ ")
		let line = "[\(timestamp)] \(clean)\n"
		guard let data = line.data(using: .utf8) else { return }
		let directory = fileURL.deletingLastPathComponent()
		if !FileManager.default.fileExists(atPath: directory.path) {
			try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
		}
		if let handle = try? FileHandle(forWritingTo: fileURL) {
			do {
				try handle.seekToEnd()
				try handle.write(contentsOf: data)
				try handle.close()
			} catch {
				// Logging must never stop automation.
			}
		} else {
			try? data.write(to: fileURL, options: .atomic)
		}
	}

	public func readAll() -> String {
		lock.lock()
		defer { lock.unlock() }
		return (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
	}

	private static func timestamp() -> String {
		let formatter = DateFormatter()
		formatter.locale = Locale(identifier: "en_US_POSIX")
		formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
		return formatter.string(from: Date())
	}
}

/// Write one line to the shared app log.
public func appLog(_ message: String) {
	AppLog.shared.write(message)
}
