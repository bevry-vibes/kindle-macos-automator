import CoreGraphics
import Foundation
import KindleAutomatorCore

/// Listens for a real keyboard Escape press during automation.
///
/// The monitor ignores the synthetic Escape events that this app posts. It
/// needs the Input Monitoring permission for the app bundle.
public final class EscapeMonitor: @unchecked Sendable {
	public static let shared = EscapeMonitor()
	public static let syntheticEventMarker: Int64 = 0x4B44484C

	private let lock = NSLock()
	private var tap: CFMachPort?
	private var source: CFRunLoopSource?
	private var onEscape: (@Sendable () -> Void)?

	private init() {}

	/// Install the event tap once. Returns false when Input Monitoring is not granted.
	public func install(onEscape: @escaping @Sendable () -> Void) -> Bool {
		lock.lock()
		defer { lock.unlock() }
		self.onEscape = onEscape
		if !CGPreflightListenEventAccess() {
			_ = CGRequestListenEventAccess()
		}
		guard CGPreflightListenEventAccess() else { return false }
		guard tap == nil else { return true }

		let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
		let callback: CGEventTapCallBack = { _, type, event, refcon in
			guard let refcon else { return Unmanaged.passUnretained(event) }
			let monitor = Unmanaged<EscapeMonitor>.fromOpaque(refcon).takeUnretainedValue()
			monitor.handle(type: type, event: event)
			return Unmanaged.passUnretained(event)
		}
		guard let createdTap = CGEvent.tapCreate(
			tap: .cgSessionEventTap,
			place: .headInsertEventTap,
			options: .listenOnly,
			eventsOfInterest: mask,
			callback: callback,
			userInfo: Unmanaged.passUnretained(self).toOpaque()
		) else { return false }
		tap = createdTap
		let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdTap, 0)
		source = runLoopSource
		let thread = Thread {
			let runLoop = CFRunLoopGetCurrent()
			CFRunLoopAddSource(runLoop, runLoopSource, .commonModes)
			CGEvent.tapEnable(tap: createdTap, enable: true)
			CFRunLoopRun()
		}
		thread.name = "EscapeMonitor"
		thread.start()
		return true
	}

	private func handle(type: CGEventType, event: CGEvent) {
		if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
			lock.lock()
			let currentTap = tap
			lock.unlock()
			if let currentTap { CGEvent.tapEnable(tap: currentTap, enable: true) }
			return
		}
		guard type == .keyDown else { return }
		guard event.getIntegerValueField(.eventSourceUserData) != Self.syntheticEventMarker else { return }
		guard event.getIntegerValueField(.keyboardEventKeycode) == 53 else { return }
		lock.lock()
		let handler = onEscape
		lock.unlock()
		appLog("escape from real keyboard")
		handler?()
	}
}
