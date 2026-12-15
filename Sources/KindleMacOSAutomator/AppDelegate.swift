import AppKit
import KindleAutomatorCore

/// AppKit application lifecycle, menus, and window commands.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
	private let model = AppModel.shared
	private var maintainItem: NSMenuItem?

	func applicationDidFinishLaunching(_ notification: Notification) {
		model.onShowMainWindow = {
			WindowCoordinator.shared.showMainWindow()
		}
		model.startControlServer()
		PowerAssertion.shared.acquire()
		buildMenu()
		appLog("app launched: version \(AppInfo.version) background=\(LaunchOptions.isBackground) pid=\(ProcessInfo.processInfo.processIdentifier)")
		if LaunchOptions.isBackground {
			NSApp.setActivationPolicy(.accessory)
		} else {
			WindowCoordinator.shared.showMainWindow()
		}
	}

	func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
		false
	}

	func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
		WindowCoordinator.shared.showMainWindow()
		return true
	}

	func applicationWillTerminate(_ notification: Notification) {
		model.shutdown()
	}

	// MARK: - menu

	private func buildMenu() {
		let mainMenu = NSMenu()

		let appMenuItem = NSMenuItem()
		let appMenu = NSMenu()
		appMenu.addItem(withTitle: "About \(AppInfo.appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
		appMenu.addItem(.separator())
		appMenu.addItem(withTitle: "Hide \(AppInfo.appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
		let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
		hideOthers.keyEquivalentModifierMask = [.command, .option]
		appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
		appMenu.addItem(.separator())
		appMenu.addItem(withTitle: "Quit \(AppInfo.appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
		appMenuItem.submenu = appMenu
		mainMenu.addItem(appMenuItem)

		let editMenuItem = NSMenuItem()
		let editMenu = NSMenu(title: "Edit")
		editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
		editMenuItem.submenu = editMenu
		mainMenu.addItem(editMenuItem)

		let viewMenuItem = NSMenuItem()
		let viewMenu = NSMenu(title: "View")
		let refreshItem = viewMenu.addItem(withTitle: "Refresh Library", action: #selector(refreshLibrary(_:)), keyEquivalent: "r")
		refreshItem.target = self
		let logItem = viewMenu.addItem(withTitle: "Show Log", action: #selector(showLog(_:)), keyEquivalent: "l")
		logItem.target = self
		viewMenu.addItem(.separator())
		let maintainItem = viewMenu.addItem(withTitle: "Maintain Reading Collections (Unread, Reading, Read, Finished)", action: #selector(toggleMaintainCollections(_:)), keyEquivalent: "")
		maintainItem.target = self
		maintainItem.state = model.maintainSmartCollections ? .on : .off
		self.maintainItem = maintainItem
		viewMenuItem.submenu = viewMenu
		mainMenu.addItem(viewMenuItem)

		let windowMenuItem = NSMenuItem()
		let windowMenu = NSMenu(title: "Window")
		windowMenu.addItem(withTitle: "Show Main Window", action: #selector(showMainWindow(_:)), keyEquivalent: "0").target = self
		windowMenu.addItem(.separator())
		windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
		windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
		windowMenu.addItem(.separator())
		windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
		windowMenuItem.submenu = windowMenu
		mainMenu.addItem(windowMenuItem)

		NSApp.mainMenu = mainMenu
		NSApp.windowsMenu = windowMenu
	}

	@objc private func refreshLibrary(_ sender: Any?) {
		model.refreshLibrary()
	}

	@objc private func showLog(_ sender: Any?) {
		WindowCoordinator.shared.showLogWindow()
	}

	@objc private func showMainWindow(_ sender: Any?) {
		WindowCoordinator.shared.showMainWindow()
	}

	@objc private func toggleMaintainCollections(_ sender: Any?) {
		model.maintainSmartCollections.toggle()
		maintainItem?.state = model.maintainSmartCollections ? .on : .off
	}
}
