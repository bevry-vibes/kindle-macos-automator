import AppKit
import KindleAutomatorCore
import SwiftUI

/// Owns the AppKit windows that host the SwiftUI views.
///
/// AppKit owns the window lifecycle so that a closed window can always reopen
/// from the Dock, the menu bar, or a CLI `open` command. SwiftUI owns the content.
@MainActor final class WindowCoordinator: NSObject {
	static let shared = WindowCoordinator()

	private var mainWindow: NSWindow?
	private var logWindow: NSWindow?
	private var permissionsHelpWindow: NSWindow?

	/// Show the main window, creating it on first use.
	func showMainWindow() {
		if NSApp.activationPolicy() != .regular {
			NSApp.setActivationPolicy(.regular)
		}
		let window = mainWindow ?? makeMainWindow()
		if window.isMiniaturized { window.deminiaturize(nil) }
		NSApp.activate(ignoringOtherApps: true)
		AppModel.shared.backgroundLaunch = false
		window.makeKeyAndOrderFront(nil)
	}

	/// Open the streaming log window, creating it on first use.
	func showLogWindow() {
		if NSApp.activationPolicy() != .regular {
			NSApp.setActivationPolicy(.regular)
		}
		let window = logWindow ?? makeLogWindow()
		if window.isMiniaturized { window.deminiaturize(nil) }
		NSApp.activate(ignoringOtherApps: true)
		AppModel.shared.backgroundLaunch = false
		window.makeKeyAndOrderFront(nil)
	}

	/// Show the persistent permission help window beside System Settings.
	func showPermissionsHelpWindow() {
		let window = permissionsHelpWindow ?? makePermissionsHelpWindow()
		window.orderFrontRegardless()
	}

	func closePermissionsHelpWindow() {
		permissionsHelpWindow?.orderOut(nil)
	}

	private func makePermissionsHelpWindow() -> NSWindow {
		let hosting = NSHostingView(rootView: PermissionsHelpView().environment(AppModel.shared))
		let size = NSSize(width: 520, height: 620)
		let window = NSWindow(
			contentRect: NSRect(origin: .zero, size: size),
			styleMask: [.titled, .closable, .miniaturizable, .resizable],
			backing: .buffered,
			defer: false
		)
		window.title = "Permission Steps"
		window.minSize = NSSize(width: 460, height: 420)
		window.contentView = hosting
		window.isReleasedWhenClosed = false
		window.level = .floating
		window.hidesOnDeactivate = false
		if let visible = NSScreen.main?.visibleFrame {
			window.setFrameOrigin(NSPoint(x: visible.maxX - size.width - 24, y: visible.maxY - size.height - 24))
		} else {
			window.center()
		}
		permissionsHelpWindow = window
		return window
	}

	private func makeMainWindow() -> NSWindow {
		let hosting = NSHostingView(rootView: MainWindowView().environment(AppModel.shared))
		let window = NSWindow(
			contentRect: NSRect(x: 0, y: 0, width: 1360, height: 860),
			styleMask: [.titled, .closable, .miniaturizable, .resizable],
			backing: .buffered,
			defer: false
		)
		window.title = AppInfo.appName
		window.minSize = NSSize(width: 1040, height: 660)
		window.contentView = hosting
		window.isReleasedWhenClosed = false
		window.center()
		window.setFrameAutosaveName("MainWindow")
		mainWindow = window
		return window
	}

	private func makeLogWindow() -> NSWindow {
		let hosting = NSHostingView(rootView: LogWindowView())
		let window = NSWindow(
			contentRect: NSRect(x: 0, y: 0, width: 960, height: 520),
			styleMask: [.titled, .closable, .miniaturizable, .resizable],
			backing: .buffered,
			defer: false
		)
		window.title = "Log — \(AppInfo.appName)"
		window.minSize = NSSize(width: 640, height: 320)
		window.contentView = hosting
		window.isReleasedWhenClosed = false
		window.center()
		window.setFrameAutosaveName("LogWindow")
		logWindow = window
		return window
	}
}
