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

	/// Show the main window, creating it on first use.
	func showMainWindow() {
		if NSApp.activationPolicy() != .regular {
			NSApp.setActivationPolicy(.regular)
		}
		let window = mainWindow ?? makeMainWindow()
		if window.isMiniaturized { window.deminiaturize(nil) }
		NSApp.activate(ignoringOtherApps: true)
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
		window.makeKeyAndOrderFront(nil)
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
