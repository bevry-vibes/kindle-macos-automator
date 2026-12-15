import AppKit
import CoreGraphics
import Foundation
import ImageIO
import KindleAutomatorCore
import ScreenCaptureKit
import UniformTypeIdentifiers

/// Screen capture of the Kindle window for failure diagnostics.
///
/// Requires the Screen Recording permission for the app. When the permission
/// is absent, capture returns nil and the caller continues without a picture.
public enum KindleScreenshot {
	public static func windowInfo(for pid: pid_t) -> (CGWindowID, CGRect)? {
		guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
		for info in list {
			guard let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner == pid,
				let number = info[kCGWindowNumber as String] as? CGWindowID,
				let rawBounds = info[kCGWindowBounds as String] as? [String: Any],
				let x = rawBounds["X"] as? CGFloat, let y = rawBounds["Y"] as? CGFloat,
				let width = rawBounds["Width"] as? CGFloat, let height = rawBounds["Height"] as? CGFloat,
				width > 100, height > 100 else { continue }
			return (number, CGRect(x: x, y: y, width: width, height: height))
		}
		return nil
	}

	public static func capture(pid: pid_t, to url: URL) -> URL? {
		guard CGPreflightScreenCaptureAccess() else {
			appLog("screenshot: Screen Recording is not granted to Kindle macOS Automator")
			return nil
		}
		guard let (_, region) = windowInfo(for: pid) else {
			appLog("screenshot: Kindle window not found")
			return nil
		}
		let semaphore = DispatchSemaphore(value: 0)
		var captured: URL?
		Task.detached {
			defer { semaphore.signal() }
			do {
				let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
				guard let display = content.displays.first(where: {
					CGDisplayBounds($0.displayID).contains(CGPoint(x: region.minX, y: region.minY))
				}) else {
					appLog("screenshot: no display contains the Kindle window")
					return
				}
				let bounds = CGDisplayBounds(display.displayID)
				let scale = CGFloat(CGDisplayPixelsWide(display.displayID)) / bounds.width
				let config = SCStreamConfiguration()
				config.sourceRect = CGRect(
					x: region.minX - bounds.minX,
					y: region.minY - bounds.minY,
					width: region.width,
					height: region.height
				)
				config.width = max(1, Int((region.width * scale).rounded()))
				config.height = max(1, Int((region.height * scale).rounded()))
				let filter = SCContentFilter(display: display, excludingWindows: [])
				let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
				guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
				CGImageDestinationAddImage(destination, image, nil)
				if CGImageDestinationFinalize(destination) {
					captured = url
				}
			} catch {
				appLog("screenshot failed: \(error.localizedDescription)")
			}
		}
		semaphore.wait()
		return captured
	}
}
