import Foundation

/// Static identity and file locations for the app and its command-line client.
public enum AppInfo {
	public static let appName = "Kindle macOS Automator"
	public static let bundleIdentifier = "com.bevry.kindle-macos-automator"
	public static let version = "0.1.0"
	public static let kindleBundleIdentifier = "com.amazon.Lassen"
	public static let minimumMacOSVersion = "27.0"

	public static let supportDirectoryName = "Kindle macOS Automator"

	public static var supportDirectory: URL {
		FileManager.default.homeDirectoryForCurrentUser
			.appendingPathComponent("Library/Application Support/\(supportDirectoryName)", isDirectory: true)
	}

	public static var logURL: URL {
		supportDirectory.appendingPathComponent("log.txt")
	}

	public static var socketURL: URL {
		supportDirectory.appendingPathComponent("control.sock")
	}

	public static var diagnosticsDirectory: URL {
		supportDirectory.appendingPathComponent("diagnostics", isDirectory: true)
	}

	public static var kindleDatabaseURL: URL {
		FileManager.default.homeDirectoryForCurrentUser
			.appendingPathComponent("Library/Containers/\(kindleBundleIdentifier)/Data/Library/Protected/BookData.sqlite")
	}

	public static var installedAppURL: URL {
		FileManager.default.homeDirectoryForCurrentUser
			.appendingPathComponent("Applications/\(appName).app", isDirectory: true)
	}

	public static func ensureSupportDirectories() {
		let manager = FileManager.default
		for url in [supportDirectory, diagnosticsDirectory] {
			if !manager.fileExists(atPath: url.path) {
				try? manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
			}
		}
	}
}
