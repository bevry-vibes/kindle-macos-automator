import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import KindleAutomatorCore

/// Errors from the Kindle UI driver.
public enum DriverError: Error, LocalizedError {
	case aborted
	case libraryGridNotFound
	case kindleWindowUnavailable
	case selectionNotActive
	case clickDidNotRegister(String)
	case actionsMenuCollapsed(String)
	case seriesViewNotOpened(String)
	case stillInSeriesView
	case readerOpened
	case couldNotClearSelection
	case general(String)

	public var errorDescription: String? {
		switch self {
		case .aborted: return "Stopped by Escape."
		case .libraryGridNotFound: return "The Kindle library grid is not visible. Open the Library view in Kindle for Mac."
		case .kindleWindowUnavailable: return "The Kindle window frame is not available."
		case .selectionNotActive: return "The Kindle selection is not active."
		case let .clickDidNotRegister(id): return "A click on \(id) did not register in Kindle."
		case let .actionsMenuCollapsed(detail): return "The Kindle Actions menu is collapsed (\(detail)). Restart Kindle for Mac and try again."
		case let .seriesViewNotOpened(id): return "Kindle did not open the series view for \(id)."
		case .stillInSeriesView: return "Kindle did not return to the library from the series view."
		case .readerOpened: return "A book opened in the reader during selection."
		case .couldNotClearSelection: return "Could not clear the current selection in Kindle."
		case let .general(message): return message
		}
	}
}

/// The result of selecting cells in the current Kindle grid view.
public struct SelectionOutcome {
	/// Content IDs that were clicked and registered in the selection, in click order.
	public var clicked: [String]
	/// Target IDs that were not found in this grid view.
	public var missing: [String]
	/// Series cell identifiers seen in the library view (content ID to description).
	public var seriesCells: [String: String]
	/// The selection count reported by the selection bar at the end.
	public var selectedCount: Int
}

/// The result of pressing an item in the Kindle Actions menu.
public enum MenuOutcome {
	/// The pressed item label.
	case pressed(String)
	/// No wanted item exists. Carries the labels that the menu does show.
	case absent([String])
}

/// Controls the Kindle for Mac app through Accessibility.
///
/// Every rule in this file comes from the lessons in DESIGN.md. Do not remove
/// a guard without a live reproduction of the failure that the guard prevents.
public final class KindleDriver {
	public static let syntheticEventMarker = EscapeMonitor.syntheticEventMarker

	public let appElement: AXUIElement
	public let kindlePID: pid_t

	private let stateLock = NSLock()
	private var abortFlag = false
	private var observedFloatingTop: CGFloat?

	public init(appElement: AXUIElement, kindlePID: pid_t) {
		self.appElement = appElement
		self.kindlePID = kindlePID
	}

	// MARK: - abort control

	public var isAborted: Bool {
		stateLock.lock()
		defer { stateLock.unlock() }
		return abortFlag
	}

	public func requestAbort() {
		stateLock.lock()
		abortFlag = true
		stateLock.unlock()
	}

	public func clearAbort() {
		stateLock.lock()
		abortFlag = false
		stateLock.unlock()
	}

	public func checkAbort() throws {
		if isAborted { throw DriverError.aborted }
	}

	/// Sleep in small steps so Escape stops the wait quickly.
	public func sleepInterruptible(_ seconds: Double) {
		let steps = max(1, Int(seconds * 20))
		for _ in 0..<steps {
			if isAborted { return }
			usleep(50_000)
		}
	}

	// MARK: - accessibility primitives

	public func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
		var value: CFTypeRef?
		let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
		return error == .success ? value : nil
	}

	public func stringAttr(_ element: AXUIElement, _ name: String) -> String {
		if let value = attr(element, name) as? String { return value }
		return ""
	}

	public func children(_ element: AXUIElement) -> [AXUIElement] {
		if let value = attr(element, kAXChildrenAttribute) as? [AXUIElement] { return value }
		return []
	}

	public func actionNames(_ element: AXUIElement) -> [String] {
		var names: CFArray?
		let error = AXUIElementCopyActionNames(element, &names)
		if error == .success, let list = names as? [String] { return list }
		return []
	}

	public func pointAttr(_ element: AXUIElement, _ name: String) -> CGPoint? {
		guard let value = attr(element, name) else { return nil }
		if CFGetTypeID(value) != AXValueGetTypeID() { return nil }
		var point = CGPoint.zero
		if AXValueGetValue(value as! AXValue, .cgPoint, &point) { return point }
		return nil
	}

	public func sizeAttr(_ element: AXUIElement, _ name: String) -> CGSize? {
		guard let value = attr(element, name) else { return nil }
		if CFGetTypeID(value) != AXValueGetTypeID() { return nil }
		var size = CGSize.zero
		if AXValueGetValue(value as! AXValue, .cgSize, &size) { return size }
		return nil
	}

	public func selectedAttr(_ element: AXUIElement) -> Bool {
		if let value = attr(element, kAXSelectedAttribute) as? Bool { return value }
		return false
	}

	public func findElements(_ root: AXUIElement, maxDepth: Int, predicate: (AXUIElement) -> Bool) -> [AXUIElement] {
		var results: [AXUIElement] = []
		func walk(_ element: AXUIElement, _ depth: Int) {
			if depth > maxDepth { return }
			if predicate(element) { results.append(element) }
			for child in children(element) {
				walk(child, depth + 1)
			}
		}
		walk(root, 0)
		return results
	}

	public func findElement(_ root: AXUIElement, maxDepth: Int, predicate: (AXUIElement) -> Bool) -> AXUIElement? {
		findElements(root, maxDepth: maxDepth, predicate: predicate).first
	}

	public func label(of element: AXUIElement) -> String {
		let title = stringAttr(element, kAXTitleAttribute)
		let description = stringAttr(element, kAXDescriptionAttribute)
		return title.isEmpty ? description : title
	}

	public func press(_ element: AXUIElement) -> Bool {
		AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
	}

	public func dumpTree(_ element: AXUIElement, maxDepth: Int = 14) -> [String] {
		var lines: [String] = []
		func walk(_ node: AXUIElement, _ depth: Int) {
			if depth > maxDepth { return }
			let indent = String(repeating: "  ", count: depth)
			let role = stringAttr(node, kAXRoleAttribute)
			let subrole = stringAttr(node, kAXSubroleAttribute)
			let title = stringAttr(node, kAXTitleAttribute)
			let description = stringAttr(node, kAXDescriptionAttribute)
			let identifier = stringAttr(node, kAXIdentifierAttribute)
			let value = stringAttr(node, kAXValueAttribute)
			let position = pointAttr(node, kAXPositionAttribute).map { "\(Int($0.x)),\(Int($0.y))" } ?? ""
			let size = sizeAttr(node, kAXSizeAttribute).map { "\(Int($0.width))x\(Int($0.height))" } ?? ""
			let actions = actionNames(node).joined(separator: ",")
			let selected = selectedAttr(node) ? " SELECTED" : ""
			var line = "\(indent)\(role) sub=\(subrole) title=\(title) desc=\(description) id=\(identifier) value=\(value) pos=\(position) size=\(size) actions=\(actions)\(selected)"
			line = line.replacingOccurrences(of: "\n", with: " ")
			lines.append(line)
			for child in children(node) {
				walk(child, depth + 1)
			}
		}
		walk(element, 0)
		return lines
	}

	/// Write the current Accessibility tree to the diagnostics folder.
	@discardableResult
	public func writeTree(_ name: String) -> URL? {
		AppInfo.ensureSupportDirectories()
		let url = AppInfo.diagnosticsDirectory.appendingPathComponent(name)
		try? dumpTree(appElement).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
		return url
	}

	// MARK: - scrolling and geometry

	public func verticalScrollBar(_ root: AXUIElement) -> AXUIElement? {
		findElement(root, maxDepth: 14) { element in
			self.stringAttr(element, kAXRoleAttribute) == kAXScrollBarRole as String
				&& self.stringAttr(element, kAXOrientationAttribute) == "AXVerticalOrientation"
		}
	}

	public func scrollValue(_ element: AXUIElement) -> Double? {
		if let number = attr(element, kAXValueAttribute) as? NSNumber { return number.doubleValue }
		return nil
	}

	public func scrollPixels(_ amount: Int32, in grid: AXUIElement) {
		guard let position = pointAttr(grid, kAXPositionAttribute),
			let size = sizeAttr(grid, kAXSizeAttribute) else { return }
		let center = CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2)
		let source = CGEventSource(stateID: .hidSystemState)
		if let move = CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: .left) {
			move.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(move)
		}
		usleep(40_000)
		if let scroll = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1, wheel1: amount, wheel2: 0, wheel3: 0) {
			scroll.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(scroll)
		}
		usleep(120_000)
	}

	/// The top of the usable grid content: the bottom of every overlay inside the grid.
	public func visibleContentTop(grid: AXUIElement, gridPosition: CGPoint) -> CGFloat {
		var top = gridPosition.y
		guard let gridSize = sizeAttr(grid, kAXSizeAttribute) else { return top }
		let right = gridPosition.x + gridSize.width
		let bottom = gridPosition.y + gridSize.height

		let overlays = findElements(appElement, maxDepth: 10) { element in
			let subrole = self.stringAttr(element, kAXSubroleAttribute)
			let description = self.stringAttr(element, kAXDescriptionAttribute)
			let identifier = self.stringAttr(element, kAXIdentifierAttribute)
			return subrole == "AXSearchField"
				|| description == "Search Kindle"
				|| identifier == "refinementBarAutomationIdentifier"
				|| identifier.contains("items selected")
				|| identifier.contains("item selected")
		}
		for overlay in overlays {
			guard let position = pointAttr(overlay, kAXPositionAttribute),
				let size = sizeAttr(overlay, kAXSizeAttribute),
				size.width > 100, size.height > 0,
				position.x >= gridPosition.x - 1, position.x + size.width <= right + 1,
				position.y >= gridPosition.y - 1, position.y + size.height <= bottom + 1 else { continue }
			top = max(top, position.y + size.height)
		}
		return top
	}

	/// The click point must stay 8 points below the visible top and above the bottom band.
	public func safeClickPoint(_ point: CGPoint, visibleTop: CGFloat, exclusionTop: CGFloat) -> Bool {
		point.y >= visibleTop + 8 && point.y <= exclusionTop - 8
	}

	public enum ScrollResult {
		case ready
		case failed(String)
	}

	/// Move a row into the safe part of the grid without ever scrolling back.
	public func scrollCellIntoSafeArea(grid: AXUIElement, cellIdentifier: String) -> ScrollResult {
		guard let windowRect = appWindowRect() else { return .failed("Kindle window frame unavailable") }
		for attempt in 0..<3 {
			if isAborted { return .failed("aborted") }
			guard let cell = findCell(grid, cellIdentifier),
				let position = pointAttr(cell, kAXPositionAttribute),
				let size = sizeAttr(cell, kAXSizeAttribute),
				let gridPosition = pointAttr(grid, kAXPositionAttribute) else {
				return .failed("cell geometry unavailable")
			}
			let cellRect = CGRect(origin: position, size: size)
			let visibleTop = visibleContentTop(grid: grid, gridPosition: gridPosition)
			let exclusionTop = floatingExclusionTop(windowRect: windowRect)
			let clickY = cellRect.midY
			appLog("scroll-safe attempt=\(attempt) cellY=\(Int(cellRect.minY)) visibleTop=\(Int(visibleTop)) exclusionTop=\(Int(exclusionTop)) clickY=\(Int(clickY))")
			if safeClickPoint(CGPoint(x: cellRect.midX, y: clickY), visibleTop: visibleTop, exclusionTop: exclusionTop) {
				return .ready
			}
			let delta = Int32((cellRect.minY - visibleTop).rounded())
			if delta <= 0 {
				return .failed("row is above the visible top and cannot be scrolled into view safely")
			}
			let beforeY = cellRect.minY
			scrollPixels(-delta, in: grid)
			sleepInterruptible(0.45)
			guard let moved = findCell(grid, cellIdentifier),
				let movedPosition = pointAttr(moved, kAXPositionAttribute),
				let movedSize = sizeAttr(moved, kAXSizeAttribute) else {
				return .failed("cell disappeared after scrolling")
			}
			let movedBy = beforeY - movedPosition.y
			appLog("scroll-safe moved=\(Int(movedBy)) requested=\(delta)")
			if movedBy < 5 {
				let movedRect = CGRect(origin: movedPosition, size: movedSize)
				if safeClickPoint(CGPoint(x: movedRect.midX, y: movedRect.midY), visibleTop: visibleTop, exclusionTop: exclusionTop) {
					appLog("scroll-safe accepted at bottom limit y=\(Int(movedRect.minY))")
					return .ready
				}
				return .failed("row is stuck at the scroll limit under the floating bar")
			}
		}
		return .failed("row could not be scrolled above the floating bar")
	}

	// MARK: - synthetic input

	/// Post one synthetic event. When the app lacks broad post-event access, the event goes
	/// to the Kindle process only, which matches the per-target Accessibility grant.
	private func post(_ event: CGEvent) {
		if CGPreflightPostEventAccess() {
			event.post(tap: .cghidEventTap)
		} else {
			event.postToPid(kindlePID)
		}
	}

	public func plainClick(_ point: CGPoint) {
		let source = CGEventSource(stateID: .hidSystemState)
		if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left) {
			down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(down)
		}
		usleep(35_000)
		if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
			up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(up)
		}
		usleep(60_000)
	}

	public func cmdClick(_ point: CGPoint) {
		let source = CGEventSource(stateID: .hidSystemState)
		if let commandDown = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: true) {
			commandDown.flags = .maskCommand
			commandDown.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(commandDown)
		}
		usleep(25_000)
		if let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left) {
			down.flags = .maskCommand
			down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(down)
		}
		usleep(35_000)
		if let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
			up.flags = .maskCommand
			up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(up)
		}
		usleep(25_000)
		if let commandUp = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false) {
			commandUp.flags = []
			commandUp.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(commandUp)
		}
		usleep(20_000)
	}

	public func rightClick(_ point: CGPoint) {
		let source = CGEventSource(stateID: .hidSystemState)
		if let down = CGEvent(mouseEventSource: source, mouseType: .rightMouseDown, mouseCursorPosition: point, mouseButton: .right) {
			down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(down)
		}
		usleep(50_000)
		if let up = CGEvent(mouseEventSource: source, mouseType: .rightMouseUp, mouseCursorPosition: point, mouseButton: .right) {
			up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(up)
		}
		usleep(80_000)
	}

	public func key(_ code: CGKeyCode, flags: CGEventFlags) {
		let source = CGEventSource(stateID: .hidSystemState)
		if let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true) {
			down.flags = flags
			down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(down)
		}
		usleep(80_000)
		if let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) {
			up.flags = flags
			up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventMarker)
			post(up)
		}
	}

	// MARK: - window, grid, and floating bar

	public func appWindowRect() -> CGRect? {
		let windows = findElements(appElement, maxDepth: 2) { self.stringAttr($0, kAXRoleAttribute) == kAXWindowRole as String }
		guard let window = windows.first,
			let position = pointAttr(window, kAXPositionAttribute),
			let size = sizeAttr(window, kAXSizeAttribute) else { return nil }
		return CGRect(origin: position, size: size)
	}

	public func floatingBarElements() -> [AXUIElement] {
		findElements(appElement, maxDepth: 14) { element in
			self.stringAttr(element, kAXIdentifierAttribute).lowercased().contains("floating")
		}
	}

	public func floatingBarRects() -> [CGRect] {
		floatingBarElements().compactMap { bar in
			guard let position = pointAttr(bar, kAXPositionAttribute),
				let size = sizeAttr(bar, kAXSizeAttribute),
				size.width > 0, size.height > 0 else { return nil }
			return CGRect(origin: position, size: size)
		}
	}

	/// The bottom band that the driver never clicks. AX can omit the bar, so the
	/// driver remembers the highest bar top seen and keeps a 56-point floor.
	public func floatingExclusionTop(windowRect: CGRect) -> CGFloat {
		let geometricFloor = windowRect.maxY - 56
		let observed = floatingBarRects().map(\.minY).min()
		if let observed {
			observedFloatingTop = min(observedFloatingTop ?? observed, observed)
		}
		let remembered = observedFloatingTop.map { $0 - 4 } ?? windowRect.maxY
		return min(geometricFloor, remembered)
	}

	public func readerOpen() -> Bool {
		findElement(appElement, maxDepth: 14) { self.stringAttr($0, kAXIdentifierAttribute) == "ReaderView" } != nil
	}

	public func findGrid() -> AXUIElement? {
		findElement(appElement, maxDepth: 14) { self.stringAttr($0, kAXIdentifierAttribute) == "LibraryGridView" }
	}

	public func inSeriesView() -> Bool {
		findElement(appElement, maxDepth: 10) { element in
			self.stringAttr(element, kAXDescriptionAttribute).lowercased().contains("items in this series")
		} != nil
	}

	public func cellElements() -> [AXUIElement] {
		findElements(appElement, maxDepth: 14) { self.stringAttr($0, kAXIdentifierAttribute).hasPrefix("Cell(asin:") }
	}

	public func findCell(_ root: AXUIElement, _ identifier: String) -> AXUIElement? {
		findElement(root, maxDepth: 14) { self.stringAttr($0, kAXIdentifierAttribute) == identifier }
	}

	public func cellASIN(_ identifier: String) -> String? {
		guard identifier.hasPrefix("Cell(asin:"), identifier.hasSuffix(")") else { return nil }
		return String(identifier.dropFirst("Cell(asin:".count).dropLast())
	}

	public func isSeriesCell(_ element: AXUIElement) -> Bool {
		let value = stringAttr(element, kAXValueAttribute).lowercased()
		return value.range(of: #"^\d+\s+issues?$"#, options: .regularExpression) != nil
	}

	public func downloadState(_ element: AXUIElement) -> DownloadState {
		let value = stringAttr(element, kAXValueAttribute).lowercased()
		if value.contains("not downloaded") { return .cloudOnly }
		if value.contains("downloading") || value.contains("queued") || value.contains("pending") { return .downloading }
		if value.contains("downloaded") { return .downloaded }
		return .unknown
	}

	public func gridTopCellY(_ grid: AXUIElement) -> CGFloat? {
		let cells = findElements(grid, maxDepth: 6) { self.stringAttr($0, kAXIdentifierAttribute).hasPrefix("Cell(asin:") }
		return cells.first.flatMap { pointAttr($0, kAXPositionAttribute)?.y }
	}

	public func gridIsAtTop(_ grid: AXUIElement) -> Bool {
		guard let y = gridTopCellY(grid), let position = pointAttr(grid, kAXPositionAttribute) else { return true }
		return y >= position.y + 100
	}

	/// Scroll one page up only when the grid is not at the top.
	/// An upward scroll at the top triggers pull-to-refresh and moves every cell.
	public func scrollUpPageIfNeeded(_ grid: AXUIElement) -> Bool {
		guard !gridIsAtTop(grid) else { return false }
		_ = AXUIElementPerformAction(grid, "AXScrollUpByPage" as CFString)
		sleepInterruptible(0.3)
		return true
	}

	/// Scroll the grid to the top without ever triggering pull-to-refresh.
	public func scrollGridToTop(_ grid: AXUIElement) throws {
		if let bar = verticalScrollBar(grid), var value = scrollValue(bar) {
			var attempts = 0
			while value > 0.001 && attempts < 20 {
				try checkAbort()
				if !scrollUpPageIfNeeded(grid) { break }
				value = scrollValue(bar) ?? 0
				attempts += 1
			}
			appLog("scroll top attempts=\(attempts) value=\(value)")
		} else {
			for _ in 0..<25 {
				try checkAbort()
				if !scrollUpPageIfNeeded(grid) { break }
			}
		}
	}

	public func findCellAcrossPages(_ grid: AXUIElement, identifier: String) -> AXUIElement? {
		if let cell = findCell(appElement, identifier) { return cell }
		do { try scrollGridToTop(grid) } catch { return nil }
		for _ in 0..<25 {
			if isAborted { return nil }
			if let cell = findCell(appElement, identifier) { return cell }
			_ = AXUIElementPerformAction(grid, "AXScrollDownByPage" as CFString)
			sleepInterruptible(0.35)
		}
		return nil
	}

	// MARK: - selection bar and Actions menu

	public func selectionBar() -> AXUIElement? {
		findElement(appElement, maxDepth: 7) { element in
			let text = self.stringAttr(element, kAXDescriptionAttribute) + " " + self.stringAttr(element, kAXIdentifierAttribute)
			return text.contains("items selected") || text.contains("item selected")
		}
	}

	public func countFromBar(_ bar: AXUIElement) -> Int? {
		let text = stringAttr(bar, kAXIdentifierAttribute) + " " + stringAttr(bar, kAXDescriptionAttribute)
		guard let range = text.range(of: "[0-9]+", options: .regularExpression) else { return nil }
		return Int(text[range])
	}

	public func selectedCount() -> Int {
		guard let bar = selectionBar(), let count = countFromBar(bar) else { return 0 }
		return count
	}

	public func closeActionsMenu() {
		let closers = findElements(appElement, maxDepth: 10) { element in
			self.stringAttr(element, kAXRoleAttribute) == kAXButtonRole as String
				&& self.stringAttr(element, kAXDescriptionAttribute) == "Close menu"
		}
		if let closer = closers.first { _ = press(closer) }
		Thread.sleep(forTimeInterval: 0.3)
	}

	public func actionsMenuState() -> (collapsed: Bool, detail: String) {
		let bars = findElements(appElement, maxDepth: 10) { element in
			let identifier = self.stringAttr(element, kAXIdentifierAttribute)
			let description = self.stringAttr(element, kAXDescriptionAttribute)
			return identifier.contains("OOBMultiSelect.ActionsViewMenu") || description == "Actions"
		}
		if bars.isEmpty { return (true, "container missing") }
		let heights = bars.compactMap { sizeAttr($0, kAXSizeAttribute)?.height }
		if heights.isEmpty { return (true, "no size") }
		let detail = "heights=\(heights.map { String(Int($0)) }.joined(separator: ","))"
		return (heights.allSatisfy { $0 <= 12 }, detail)
	}

	public func actionsMenuItems() -> [String] {
		let containers = findElements(appElement, maxDepth: 10) { element in
			self.stringAttr(element, kAXIdentifierAttribute).contains("OOBMultiSelect.ActionsViewMenu")
		}
		guard let container = containers.first else { return [] }
		let items = findElements(container, maxDepth: 8) { element in
			let role = self.stringAttr(element, kAXRoleAttribute)
			return role == "AXMenuItem" || role == kAXButtonRole as String
		}
		return items.compactMap { item in
			let text = label(of: item)
			return text.isEmpty ? nil : text
		}
	}

	/// Find a pressable menu item by its exact label.
	public func menuItem(labels: [String]) -> AXUIElement? {
		let candidates = findElements(appElement, maxDepth: 10) { element in
			labels.contains(self.label(of: element)) && self.actionNames(element).contains(kAXPressAction as String)
		}
		for wanted in labels {
			if let match = candidates.first(where: { self.label(of: $0) == wanted }) { return match }
		}
		return nil
	}

	/// Open the Actions menu for the live selection and press the first matching label.
	///
	/// Exact labels only. "Remove Download" contains "Download", so a substring
	/// match could remove a download when a download is requested.
	public func pressActionMenuItem(labels: [String], allowAudible: Bool) throws -> MenuOutcome {
		guard let bar = selectionBar(),
			let barPosition = pointAttr(bar, kAXPositionAttribute),
			let barSize = sizeAttr(bar, kAXSizeAttribute) else {
			throw DriverError.selectionNotActive
		}
		_ = AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
		let dotsPoint = CGPoint(x: barPosition.x + barSize.width - 26, y: barPosition.y + barSize.height / 2)
		appLog("three-dots click at \(Int(dotsPoint.x)),\(Int(dotsPoint.y)) bar=\(Int(barPosition.x)),\(Int(barPosition.y)),\(Int(barSize.width))x\(Int(barSize.height))")
		plainClick(dotsPoint)
		Thread.sleep(forTimeInterval: 0.8)

		if menuItem(labels: labels) == nil {
			Thread.sleep(forTimeInterval: 1.2)
		}
		if let item = menuItem(labels: labels) {
			let itemLabel = label(of: item)
			appLog("menu item found: \(itemLabel)")
			if press(item) {
				Thread.sleep(forTimeInterval: 0.4)
				return .pressed(itemLabel)
			}
			if let position = pointAttr(item, kAXPositionAttribute), let size = sizeAttr(item, kAXSizeAttribute) {
				plainClick(CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2))
				Thread.sleep(forTimeInterval: 0.4)
				return .pressed(itemLabel)
			}
		}

		writeTree("actions-open.txt")
		let menuState = actionsMenuState()
		appLog("actions menu collapsed=\(menuState.collapsed) \(menuState.detail)")
		if menuState.collapsed {
			throw DriverError.actionsMenuCollapsed(menuState.detail)
		}

		if allowAudible, let audibleItem = menuItem(labels: ["Download with Audible"]) {
			appLog("pressing Download with Audible in the Actions menu")
			var pressedAudible = press(audibleItem)
			if !pressedAudible, let position = pointAttr(audibleItem, kAXPositionAttribute), let size = sizeAttr(audibleItem, kAXSizeAttribute) {
				plainClick(CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2))
				pressedAudible = true
			}
			Thread.sleep(forTimeInterval: 0.4)
			if pressedAudible { return .pressed("Download with Audible") }
		}

		let items = actionsMenuItems()
		closeActionsMenu()
		return .absent(items)
	}


	// MARK: - per-item context menus (pure Accessibility)

	/// The cell element in the current view for a content ID.
	public func cellElement(asin: String) -> AXUIElement? {
		let identifier = "Cell(asin:\(asin))"
		return findElement(appElement, maxDepth: 14) { self.stringAttr($0, kAXIdentifierAttribute) == identifier }
	}

	/// Find a cell by scrolling the current grid from the top, one Accessibility page at a time.
	public func findCellElement(asin: String) throws -> AXUIElement? {
		if let cell = cellElement(asin: asin) { return cell }
		guard let grid = findGrid() else { throw DriverError.libraryGridNotFound }
		try scrollGridToTop(grid)
		for _ in 0..<45 {
			try checkAbort()
			if let cell = cellElement(asin: asin) { return cell }
			_ = AXUIElementPerformAction(grid, "AXScrollDownByPage" as CFString)
			sleepInterruptible(0.35)
		}
		return cellElement(asin: asin)
	}

	/// The Cancel button of the open per-item context menu, when there is one.
	public func contextMenuCloseButton() -> AXUIElement? {
		findElement(appElement, maxDepth: 14) { self.stringAttr($0, kAXIdentifierAttribute) == "CancelBookSelectionAction" }
	}

	/// The labels of the open per-item context menu.
	public func contextMenuLabels() -> [String] {
		findElements(appElement, maxDepth: 14) { element in
			let identifier = self.stringAttr(element, kAXIdentifierAttribute)
			return self.stringAttr(element, kAXRoleAttribute) == kAXButtonRole as String
				&& identifier.hasSuffix("Action")
				&& identifier != "CancelBookSelectionAction"
				&& self.actionNames(element).contains(kAXPressAction as String)
		}.map { label(of: $0) }.filter { !$0.isEmpty }
	}

	/// A pressable item of the open per-item context menu that matches one of the exact labels.
	public func contextMenuItem(labels: [String]) -> (element: AXUIElement, label: String)? {
		let candidates = findElements(appElement, maxDepth: 14) { element in
			let identifier = self.stringAttr(element, kAXIdentifierAttribute)
			return self.stringAttr(element, kAXRoleAttribute) == kAXButtonRole as String
				&& identifier.hasSuffix("Action")
				&& identifier != "CancelBookSelectionAction"
				&& labels.contains(self.label(of: element))
				&& self.actionNames(element).contains(kAXPressAction as String)
		}
		for wanted in labels {
			if let element = candidates.first(where: { self.label(of: $0) == wanted }) {
				return (element, wanted)
			}
		}
		return nil
	}

	/// Open the per-item context menu for one cell with AXShowMenu. Returns false when the cell is not in the grid.
	public func openContextMenu(asin: String) throws -> Bool {
		guard let found = try findCellElement(asin: asin) else { return false }
		var cell = found
		var opened = AXUIElementPerformAction(cell, "AXShowMenu" as CFString) == .success
		Thread.sleep(forTimeInterval: 0.7)
		let firstTryWorked = opened && (contextMenuCloseButton() != nil || !contextMenuLabels().isEmpty)
		if !firstTryWorked {
			// Bring the cell on screen with the Accessibility scroll action, then try again.
			_ = AXUIElementPerformAction(cell, "AXScrollToVisible" as CFString)
			Thread.sleep(forTimeInterval: 0.5)
			if let fresh = cellElement(asin: asin) { cell = fresh }
			opened = AXUIElementPerformAction(cell, "AXShowMenu" as CFString) == .success
			Thread.sleep(forTimeInterval: 0.8)
			_ = opened
		}
		return contextMenuCloseButton() != nil || !contextMenuLabels().isEmpty
	}

	/// Close the open per-item context menu, if any.
	public func closeContextMenu() {
		if let cancel = contextMenuCloseButton() {
			_ = press(cancel)
			Thread.sleep(forTimeInterval: 0.35)
		}
	}

	/// Open a series view by pressing its series cell. Pure Accessibility.
	public func openSeriesView(representativeASIN: String) throws {
		try checkAbort()
		guard let cell = try findCellElement(asin: representativeASIN) else {
			throw DriverError.seriesViewNotOpened("Cell(asin:\(representativeASIN))")
		}
		appLog("open series view \(representativeASIN)")
		_ = press(cell)
		Thread.sleep(forTimeInterval: 1.2)
		guard inSeriesView() else {
			if readerOpen() {
				closeReader()
				throw DriverError.readerOpened
			}
			throw DriverError.seriesViewNotOpened("Cell(asin:\(representativeASIN))")
		}
	}

	/// Return to the library from a series view with the Back button. Pure Accessibility.
	public func leaveSeriesView() throws {
		try checkAbort()
		guard inSeriesView() else { return }
		if let back = findElement(appElement, maxDepth: 12, predicate: { self.stringAttr($0, kAXIdentifierAttribute) == "OutOfBookNavigationBar.BackButton" }) {
			_ = press(back)
		}
		Thread.sleep(forTimeInterval: 1.0)
		guard !inSeriesView() else {
			writeTree("series-back-failure.txt")
			throw DriverError.stillInSeriesView
		}
	}

	// MARK: - collection sheets and dialogs (pure Accessibility)

	/// True when the Add to Collection sheet is open.
	public func addToCollectionSheetOpen() -> Bool {
		findElement(appElement, maxDepth: 16) { self.stringAttr($0, kAXIdentifierAttribute) == "OOBCollectionAddition.DoneButton" } != nil
	}

	/// Press Done in the Add to Collection sheet.
	public func pressAddToCollectionDone() -> Bool {
		guard let done = findElement(appElement, maxDepth: 16, predicate: { self.stringAttr($0, kAXIdentifierAttribute) == "OOBCollectionAddition.DoneButton" }) else { return false }
		let result = press(done)
		Thread.sleep(forTimeInterval: 0.45)
		return result
	}

	/// In the open Add to Collection sheet, press the row for one collection.
	///
	/// The sheet list is virtual: scroll it one page at a time until the row appears.
	/// Returns false when the collection is not in the list. The sheet stays open.
	public func pressAddToCollectionRow(collection: String) throws -> Bool {
		func sheetRows() -> [AXUIElement] {
			findElements(appElement, maxDepth: 16) { element in
				self.stringAttr(element, kAXRoleAttribute) == "AXStaticText"
					&& self.actionNames(element).contains("AXScrollDownByPage")
					&& self.actionNames(element).contains(kAXPressAction as String)
			}
		}
		func findRow() -> AXUIElement? {
			sheetRows().first { self.stringAttr($0, kAXDescriptionAttribute) == collection }
		}
		if let row = findRow() { return press(row) }
		var lastTop: String?
		var unchanged = 0
		for _ in 0..<16 {
			try checkAbort()
			let rows = sheetRows()
			guard let first = rows.first else { break }
			let top = self.stringAttr(first, kAXDescriptionAttribute) + String(Int(self.pointAttr(first, kAXPositionAttribute)?.y ?? 0))
			_ = AXUIElementPerformAction(first, "AXScrollDownByPage" as CFString)
			Thread.sleep(forTimeInterval: 0.45)
			if let row = findRow() { return press(row) }
			let after = sheetRows().first.map { self.stringAttr($0, kAXDescriptionAttribute) + String(Int(self.pointAttr($0, kAXPositionAttribute)?.y ?? 0)) }
			if after == top || top == lastTop { unchanged += 1 } else { unchanged = 0 }
			lastTop = top
			if unchanged >= 2 { break }
		}
		return false
	}

	/// Set the value of the visible text field, such as the collection name dialog.
	public func setVisibleTextField(_ value: String) -> Bool {
		guard let field = findElement(appElement, maxDepth: 16, predicate: { self.stringAttr($0, kAXRoleAttribute) == "AXTextField" }) else { return false }
		_ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
		return AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, value as CFString) == .success
	}

	/// A pressable sidebar item with this exact description, such as "Add new" or "All collections".
	public func sidebarItem(label: String) -> AXUIElement? {
		findElement(appElement, maxDepth: 14) { element in
			self.stringAttr(element, kAXRoleAttribute) == "AXStaticText"
				&& self.stringAttr(element, kAXDescriptionAttribute) == label
				&& self.actionNames(element).contains(kAXPressAction as String)
		}
	}

	/// The pressable collection tile in the All collections view.
	public func collectionTile(named name: String) -> AXUIElement? {
		findElement(appElement, maxDepth: 14) { element in
			guard self.stringAttr(element, kAXRoleAttribute) == kAXButtonRole as String else { return false }
			let description = self.stringAttr(element, kAXDescriptionAttribute)
			return description.hasPrefix(name + ". Collection.") && self.actionNames(element).contains(kAXPressAction as String)
		}
	}

	/// A pressable button with this exact title or description.
	public func pressableButton(label: String) -> AXUIElement? {
		findElement(appElement, maxDepth: 16) { element in
			self.stringAttr(element, kAXRoleAttribute) == kAXButtonRole as String
				&& (self.stringAttr(element, kAXTitleAttribute) == label || self.stringAttr(element, kAXDescriptionAttribute) == label)
				&& self.actionNames(element).contains(kAXPressAction as String)
		}
	}

	/// A pressable button with this exact Accessibility identifier.
	public func pressableElement(identifier: String) -> AXUIElement? {
		findElement(appElement, maxDepth: 16) { element in
			self.stringAttr(element, kAXIdentifierAttribute) == identifier
				&& self.actionNames(element).contains(kAXPressAction as String)
		}
	}

	// MARK: - navigation

	/// Return to the library view and clear every active selection.
	/// Close the reader when a book is open, so the library grid comes back.
	private func closeReader() {
		for _ in 0..<2 {
			guard readerOpen() else { return }
			if let close = findElement(appElement, maxDepth: 14, predicate: { self.stringAttr($0, kAXIdentifierAttribute) == "Close Book" }) {
				_ = press(close)
				Thread.sleep(forTimeInterval: 0.9)
			}
			if readerOpen(), let reader = findElement(appElement, maxDepth: 14, predicate: { self.stringAttr($0, kAXIdentifierAttribute) == "ReaderView" }) {
				_ = AXUIElementPerformAction(reader, "AXCancel" as CFString)
				Thread.sleep(forTimeInterval: 0.9)
			}
			if readerOpen() {
				key(53, flags: [])
				Thread.sleep(forTimeInterval: 0.9)
			}
		}
	}

	public func resetToLibrary() throws {
		closeActionsMenu()
		if readerOpen() {
			appLog("resetToLibrary: closing the open book")
			closeReader()
		}
		key(53, flags: [])
		Thread.sleep(forTimeInterval: 0.2)

		if let library = findElement(appElement, maxDepth: 14, predicate: { self.stringAttr($0, kAXIdentifierAttribute) == "OOBAppChrome.library" }) {
			_ = press(library)
			Thread.sleep(forTimeInterval: 0.4)
		}
		try clearSelection(insideSeries: false)

		if findGrid() == nil {
			for _ in 0..<2 {
				try checkAbort()
				pressCancelButton()
				key(53, flags: [])
				Thread.sleep(forTimeInterval: 0.3)
				if let library = findElement(appElement, maxDepth: 14, predicate: { self.stringAttr($0, kAXIdentifierAttribute) == "OOBAppChrome.library" }) {
					_ = press(library)
				}
				Thread.sleep(forTimeInterval: 0.6)
				if findGrid() != nil { break }
			}
		}
		guard findGrid() != nil else {
			writeTree("grid-missing-tree.txt")
			throw DriverError.libraryGridNotFound
		}
	}

	private func pressCancelButton() {
		let cancels = findElements(appElement, maxDepth: 14) { element in
			self.stringAttr(element, kAXRoleAttribute) == kAXButtonRole as String
				&& self.stringAttr(element, kAXDescriptionAttribute) == "Cancel"
		}
		if let cancel = cancels.first { _ = press(cancel) }
	}

	/// Clear the active selection. Inside a series view, do not send Escape or press Library.
	public func clearSelection(insideSeries: Bool) throws {
		pressCancelButton()
		Thread.sleep(forTimeInterval: 0.3)
		if selectionBar() != nil {
			pressCancelButton()
			Thread.sleep(forTimeInterval: 0.3)
			if selectionBar() != nil, !insideSeries {
				key(53, flags: [])
				Thread.sleep(forTimeInterval: 0.3)
			}
			if selectionBar() != nil, insideSeries {
				pressCancelButton()
				Thread.sleep(forTimeInterval: 0.3)
			}
			if selectionBar() != nil {
				throw DriverError.couldNotClearSelection
			}
		}
		appLog("selection cleared")
	}

	/// Click every target cell in the current grid view.
	///
	/// In the library view, series cells are skipped and reported. Inside a
	/// series view every cell is a normal selectable book cell.
	public func selectCells(
		targets: Set<String>,
		insideSeries: Bool,
		progress: (String) -> Void
	) throws -> SelectionOutcome {
		try checkAbort()
		guard let grid = findGrid(),
			let gridPosition = pointAttr(grid, kAXPositionAttribute),
			let gridSize = sizeAttr(grid, kAXSizeAttribute) else {
			throw DriverError.libraryGridNotFound
		}
		let gridRect = CGRect(origin: gridPosition, size: gridSize)
		guard let windowRect = appWindowRect() else { throw DriverError.kindleWindowUnavailable }
		appLog("grid=\(Int(gridRect.minX)),\(Int(gridRect.minY)),\(Int(gridRect.width))x\(Int(gridRect.height)) window=\(Int(windowRect.minY)),\(Int(windowRect.height))")

		try scrollGridToTop(grid)
		// Let any pull-to-refresh finish and the grid stop moving.
		sleepInterruptible(0.6)
		var settleIDs = Set<String>()
		var settleCount = 0
		for _ in 0..<20 {
			try checkAbort()
			let ids = Set(cellElements().map { stringAttr($0, kAXIdentifierAttribute) })
			if ids == settleIDs && !ids.isEmpty { settleCount += 1 } else { settleCount = 0 }
			settleIDs = ids
			if settleCount >= 2 { break }
			sleepInterruptible(0.2)
		}
		appLog("grid settled with \(settleIDs.count) cells")

		var seen = Set<String>()
		var remaining = targets
		var clickedIdentifiers: [String] = []
		var seriesCells: [String: String] = [:]
		var clicked = 0
		var pages = 0
		var stagnant = 0
		var lastPageIDs = Set<String>()
		var selectedCountValue = 0

		pageLoop: for pageIndex in 0..<100 {
			try checkAbort()
			let cells = cellElements()
			let pageIDs = Set(cells.map { stringAttr($0, kAXIdentifierAttribute) })
			var newOnPage = 0
			for identifier in cells.map({ stringAttr($0, kAXIdentifierAttribute) }) {
				if seen.contains(identifier) { continue }
				guard let asin = cellASIN(identifier) else { continue }
				if !remaining.contains(asin) {
					seen.insert(identifier)
					continue
				}
				let freshCell = findCell(grid, identifier) ?? findElement(appElement, maxDepth: 14, predicate: { self.stringAttr($0, kAXIdentifierAttribute) == identifier })
				guard let cell = freshCell else { continue }
				let isSeries = !insideSeries && isSeriesCell(cell)
				if isSeries {
					seen.insert(identifier)
					seriesCells[asin] = stringAttr(cell, kAXDescriptionAttribute)
					appLog("series cell skipped for direct selection: \(identifier)")
					continue
				}
				guard let position = pointAttr(cell, kAXPositionAttribute), let size = sizeAttr(cell, kAXSizeAttribute) else { continue }
				guard let liveGridPosition = pointAttr(grid, kAXPositionAttribute), let liveGridSize = sizeAttr(grid, kAXSizeAttribute) else { continue }
				let liveGridRect = CGRect(origin: liveGridPosition, size: liveGridSize)
				let cellRect = CGRect(origin: position, size: size)
				let clickPoint = CGPoint(x: cellRect.midX, y: cellRect.midY)
				let visibleTop = visibleContentTop(grid: grid, gridPosition: liveGridPosition)
				let exclusionTop = floatingExclusionTop(windowRect: windowRect)
				let unsafe = !safeClickPoint(clickPoint, visibleTop: visibleTop, exclusionTop: exclusionTop) || !liveGridRect.contains(clickPoint)
				if unsafe {
					appLog("moving row into safe area for \(identifier) cellY=\(Int(cellRect.minY)) exclusionTop=\(Int(exclusionTop))")
					switch scrollCellIntoSafeArea(grid: grid, cellIdentifier: identifier) {
					case .ready:
						continue pageLoop
					case let .failed(reason):
						if isAborted { throw DriverError.aborted }
						throw DriverError.general("Could not scroll the row above the floating bar: \(reason)")
					}
				}

				let before = selectedCountValue
				let useCommand = clicked == 0 || selectionBar() == nil || isSeries
				appLog("click \(identifier) at \(Int(clickPoint.x)),\(Int(clickPoint.y)) command=\(useCommand) visibleTop=\(Int(visibleTop)) exclusionTop=\(Int(exclusionTop))")
				if useCommand { cmdClick(clickPoint) } else { plainClick(clickPoint) }
				clicked += 1
				newOnPage += 1

				var registered = false
				let deadline = Date().addingTimeInterval(clicked == 1 ? 0.9 : 0.45)
				while Date() < deadline {
					try checkAbort()
					if let bar = selectionBar(), let count = countFromBar(bar), count > before {
						selectedCountValue = count
						registered = true
						break
					}
					if let selected = attr(cell, kAXSelectedAttribute) as? Bool, selected {
						selectedCountValue = max(selectedCountValue, before + 1)
						registered = true
						break
					}
					usleep(10_000)
				}
				if !registered {
					writeTree("click-failure-tree.txt")
					_ = KindleScreenshot.capture(pid: kindlePID, to: AppInfo.diagnosticsDirectory.appendingPathComponent("click-failure.png"))
					if readerOpen() { throw DriverError.readerOpened }
					throw DriverError.clickDidNotRegister(asin)
				}

				seen.insert(identifier)
				clickedIdentifiers.append(asin)
				remaining.remove(asin)
				progress(asin)
				if clicked == 1 { sleepInterruptible(0.4) }
				if remaining.isEmpty { break pageLoop }
			}
			pages += 1
			if pageIDs == lastPageIDs && pageIndex > 0 { stagnant += 1 } else { stagnant = 0 }
			lastPageIDs = pageIDs
			appLog("select page \(pageIndex): cells=\(cells.count) new=\(newOnPage) clicked=\(clicked) remaining=\(remaining.count) stagnant=\(stagnant)")
			if stagnant >= 2 { break pageLoop }
			_ = AXUIElementPerformAction(grid, "AXScrollDownByPage" as CFString)
			sleepInterruptible(0.4)
		}

		try checkAbort()
		sleepInterruptible(0.3)
		return SelectionOutcome(clicked: clickedIdentifiers, missing: Array(remaining), seriesCells: seriesCells, selectedCount: selectedCountValue)
	}

	/// Open the series view from its series cell in the library.
	public func openSeries(cellASIN asin: String) throws {
		let identifier = "Cell(asin:\(asin))"
		try checkAbort()
		guard let grid = findGrid() else { throw DriverError.libraryGridNotFound }
		guard let cell = findCellAcrossPages(grid, identifier: identifier),
			var position = pointAttr(cell, kAXPositionAttribute),
			var size = sizeAttr(cell, kAXSizeAttribute),
			let gridPosition = pointAttr(grid, kAXPositionAttribute),
			let windowRect = appWindowRect() else {
			throw DriverError.seriesViewNotOpened(identifier)
		}
		let visibleTop = visibleContentTop(grid: grid, gridPosition: gridPosition)
		let exclusionTop = floatingExclusionTop(windowRect: windowRect)
		let initialCenter = CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2)
		if !safeClickPoint(initialCenter, visibleTop: visibleTop, exclusionTop: exclusionTop) {
			switch scrollCellIntoSafeArea(grid: grid, cellIdentifier: identifier) {
			case .ready:
				guard let moved = findCell(grid, identifier),
					let movedPosition = pointAttr(moved, kAXPositionAttribute),
					let movedSize = sizeAttr(moved, kAXSizeAttribute) else {
					throw DriverError.seriesViewNotOpened(identifier)
				}
				_ = moved
				position = movedPosition
				size = movedSize
			case let .failed(reason):
				throw DriverError.general("Could not scroll the series cell into view: \(reason)")
			}
		}
		appLog("open series \(identifier)")
		plainClick(CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2))
		Thread.sleep(forTimeInterval: 1.2)
		guard inSeriesView() else {
			writeTree("series-open-failure.txt")
			if readerOpen() {
				key(53, flags: [])
				Thread.sleep(forTimeInterval: 0.8)
				throw DriverError.readerOpened
			}
			throw DriverError.seriesViewNotOpened(identifier)
		}
	}

	/// Return from a series view to the library.
	public func backFromSeries() throws {
		try checkAbort()
		if selectionBar() != nil {
			pressCancelButton()
			Thread.sleep(forTimeInterval: 0.4)
			if selectionBar() != nil {
				key(53, flags: [])
				Thread.sleep(forTimeInterval: 0.4)
			}
		}
		if inSeriesView() {
			if let back = findElement(appElement, maxDepth: 10, predicate: { self.stringAttr($0, kAXIdentifierAttribute) == "OutOfBookNavigationBar.BackButton" }) {
				_ = press(back)
			} else {
				key(53, flags: [])
			}
			Thread.sleep(forTimeInterval: 1.0)
		}
		guard !inSeriesView() else {
			writeTree("series-back-failure.txt")
			throw DriverError.stillInSeriesView
		}
	}
}
