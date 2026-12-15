import AppKit
import ApplicationServices
import Foundation
import KindleAutomatorCore

/// Developer diagnostics that explore the Kindle Accessibility tree over the control socket.
///
/// These commands exist for development and troubleshooting. They never change the queue.
@MainActor enum DebugAX {
	static func root() -> AXUIElement? {
		guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: AppInfo.kindleBundleIdentifier).first else { return nil }
		return AXUIElementCreateApplication(app.processIdentifier)
	}

	static func attr(_ element: AXUIElement, _ name: String) -> String {
		var value: CFTypeRef?
		guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return "" }
		if let string = value as? String { return string }
		if let number = value as? NSNumber { return number.stringValue }
		if CFGetTypeID(value) == AXValueGetTypeID() {
			let axValue = value as! AXValue
			switch AXValueGetType(axValue) {
			case .cgPoint:
				var point = CGPoint.zero
				if AXValueGetValue(axValue, .cgPoint, &point) { return "\(Int(point.x)),\(Int(point.y))" }
			case .cgSize:
				var size = CGSize.zero
				if AXValueGetValue(axValue, .cgSize, &size) { return "\(Int(size.width))x\(Int(size.height))" }
			default:
				break
			}
		}
		return ""
	}

	static func actions(_ element: AXUIElement) -> String {
		var names: CFArray?
		guard AXUIElementCopyActionNames(element, &names) == .success, let list = names as? [String] else { return "" }
		return list.joined(separator: ",")
	}

	static func children(_ element: AXUIElement) -> [AXUIElement] {
		var value: CFTypeRef?
		guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success, let list = value as? [AXUIElement] else { return [] }
		return list
	}

	static func find(_ element: AXUIElement, depth: Int = 0, maxDepth: Int = 16, where predicate: (AXUIElement) -> Bool, into results: inout [AXUIElement]) {
		if depth > maxDepth { return }
		if predicate(element) { results.append(element) }
		for child in children(element) {
			find(child, depth: depth + 1, maxDepth: maxDepth, where: predicate, into: &results)
		}
	}

	static func dumpTree(name: String) -> String? {
		guard let root = root() else { return nil }
		AppInfo.ensureSupportDirectories()
		let url = AppInfo.diagnosticsDirectory.appendingPathComponent(name)
		var lines: [String] = []
		func walk(_ element: AXUIElement, _ depth: Int) {
			if depth > 16 { return }
			let indent = String(repeating: "  ", count: depth)
			let line = indent + "\(attr(element, kAXRoleAttribute)) sub=\(attr(element, kAXSubroleAttribute)) title=\(attr(element, kAXTitleAttribute)) desc=\(attr(element, kAXDescriptionAttribute)) id=\(attr(element, kAXIdentifierAttribute)) value=\(attr(element, kAXValueAttribute).prefix(80)) pos=\(attr(element, kAXPositionAttribute)) size=\(attr(element, kAXSizeAttribute)) actions=\(actions(element))"
			lines.append(line.replacingOccurrences(of: "\n", with: " "))
			for child in children(element) { walk(child, depth + 1) }
		}
		walk(root, 0)
		try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
		return url.path
	}

	static func press(identifier: String?, label: String?, index: Int = 0) -> Bool {
		guard let root = root() else { return false }
		var candidates: [AXUIElement] = []
		find(root, where: { element in
			if let identifier, !identifier.isEmpty { return attr(element, kAXIdentifierAttribute) == identifier }
			if let label, !label.isEmpty {
				return attr(element, kAXTitleAttribute) == label || attr(element, kAXDescriptionAttribute) == label
			}
			return false
		}, into: &candidates)
		let pressable = candidates.filter { candidate in
			var actions: CFArray?
			guard AXUIElementCopyActionNames(candidate, &actions) == .success, let names = actions as? [String] else { return false }
			return names.contains(kAXPressAction as String)
		}
		guard index < pressable.count else { return false }
		return AXUIElementPerformAction(pressable[index], kAXPressAction as CFString) == .success
	}

	static func setTextField(_ value: String) -> Bool {
		guard let root = root() else { return false }
		var fields: [AXUIElement] = []
		find(root, where: { attr($0, kAXRoleAttribute) == "AXTextField" }, into: &fields)
		guard let field = fields.first else { return false }
		_ = AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
		return AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, value as CFString) == .success
	}

	static func act(label: String?, identifier: String?, action: String, index: Int = 0) -> Bool {
		guard let root = root() else { return false }
		var candidates: [AXUIElement] = []
		find(root, where: { element in
			if let identifier, !identifier.isEmpty { return attr(element, kAXIdentifierAttribute) == identifier }
			if let label, !label.isEmpty {
				return attr(element, kAXTitleAttribute) == label || attr(element, kAXDescriptionAttribute) == label
			}
			return false
		}, into: &candidates)
		let capable = candidates.filter { actions($0).split(separator: ",").map(String.init).contains(action) }
		guard index < capable.count else { return false }
		return AXUIElementPerformAction(capable[index], action as CFString) == .success
	}

	static func perform(asin: String, action: String) -> Bool {
		guard let root = root() else { return false }
		var cells: [AXUIElement] = []
		find(root, where: { attr($0, kAXIdentifierAttribute) == "Cell(asin:\(asin))" }, into: &cells)
		guard let cell = cells.first else { return false }
		return AXUIElementPerformAction(cell, action as CFString) == .success
	}
}
