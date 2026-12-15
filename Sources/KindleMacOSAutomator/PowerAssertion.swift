import Foundation
import IOKit.pwr_mgt
import KindleAutomatorCore

/// Keeps the display and system awake while the app runs, like `caffeinate -d -i`.
///
/// Acquire on launch and release on quit (shutdown). The assertions are named so
/// they appear in `pmset -g assertions`.
@MainActor final class PowerAssertion {
	static let shared = PowerAssertion()

	private var assertionIDs: [IOPMAssertionID] = []
	private var active = false
	private let reason = "Kindle macOS Automator is running"

	private init() {}

	func acquire() {
		guard !active else { return }
		active = true
		let types = [
			kIOPMAssertionTypePreventUserIdleDisplaySleep as String,
			kIOPMAssertionTypePreventUserIdleSystemSleep as String,
		]
		for type in types {
			var id: IOPMAssertionID = 0
			let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn), reason as CFString, &id)
			if result == kIOReturnSuccess {
				assertionIDs.append(id)
			} else {
				appLog("power assertion \(type) failed: \(result)")
			}
		}
		appLog("power assertions acquired: \(assertionIDs.count) (display and system sleep prevented while running)")
	}

	func release() {
		guard active else { return }
		for id in assertionIDs {
			IOPMAssertionRelease(id)
		}
		assertionIDs.removeAll()
		active = false
		appLog("power assertions released")
	}
}
