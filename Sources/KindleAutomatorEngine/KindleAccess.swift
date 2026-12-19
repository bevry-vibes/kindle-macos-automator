import ApplicationServices
import Foundation
import KindleAutomatorCore
import MacosTCC

/// System & App Protection Override access limited to the Kindle for Mac app.
///
/// macOS 27.3 lets the user allow an app to control a specific app instead of
/// every app on the Mac. The app asks for Kindle only. On macOS 27.0 to 27.2
/// the global System & App Protection Override check is the only option.
public enum KindleAccess {
	public static let targetBundleIdentifier = AppInfo.kindleBundleIdentifier

	/// Whether this app may send AX requests to Kindle for Mac.
	public static func accessibilityStatus() -> TCCStatus {
		if #available(macOS 27.3, *) {
			let options = [targetOption: targetBundleIdentifier] as CFDictionary
			return AXIsProcessTrustedWithOptions(options) ? .granted : .notGranted
		}
		return MacosTCC.status(.accessibility)
	}

	/// Ask the user to allow this app to control Kindle for Mac only.
	@discardableResult
	public static func requestAccessibility() -> TCCStatus {
		if #available(macOS 27.3, *) {
			let options = [
				promptOption: true,
				targetOption: targetBundleIdentifier,
			] as CFDictionary
			return AXIsProcessTrustedWithOptions(options) ? .granted : .notGranted
		}
		return MacosTCC.request(.accessibility)
	}

	@available(macOS 27.3, *)
	private static var promptOption: String {
		kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
	}

	@available(macOS 27.3, *)
	private static var targetOption: String {
		kAXTrustedCheckOptionTargetBundleIdentifier as String
	}
}
