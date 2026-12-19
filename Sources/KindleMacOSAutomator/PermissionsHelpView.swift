import KindleAutomatorCore
import SwiftUI

/// A persistent help window that lists the permission steps and updates live.
///
/// It has no action buttons. Request Permissions opens it beside System Settings
/// and it closes itself when every permission is granted.
struct PermissionsHelpView: View {
	@Environment(AppModel.self) private var model

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 14) {
				Text("Permission steps")
					.font(.title3.weight(.semibold))
				Text("Kindle macOS Automator needs three permissions. macOS 27.3 approves System & App Protection Override per target app. It does not show a prompt for this app and does not fill the Choose Apps list. This window updates as you grant each permission.")
					.font(.callout)
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)

				PermissionCard(
					title: "1. Files & Folders",
					granted: model.libraryAccess == "granted",
					steps: [
						"Open System Settings > Privacy & Security > Files & Folders.",
						"Select or add Kindle macOS Automator.",
						"Turn on access to the Kindle container, or click Add Folder and choose \(LibraryStore.defaultDatabaseURL.deletingLastPathComponent().path).",
					]
				)

				PermissionCard(
					title: "2. System & App Protection Override for Kindle for Mac",
					granted: model.permissions.accessibilityGranted,
					steps: [
						"Open System Settings > Privacy & Security > System & App Protection Override.",
						"Click + and choose Kindle macOS Automator.app (under Recently Requested).",
						"Click Choose Apps. Do not click Override System Protections.",
						"In the Choose Apps sheet, click + and choose Kindle (Amazon Kindle.app).",
						"Set access to At Any Time, then click Done. Ask First shows a temporary Allow Until Tomorrow prompt that can lapse when Kindle or the screen locks.",
					]
				)

				PermissionCard(
					title: "3. Input Monitoring",
					granted: model.permissions.inputMonitoringGranted,
					steps: [
						"Open System Settings > Privacy & Security > Input Monitoring.",
						"Click + and choose Kindle macOS Automator.app.",
						"Turn on Kindle macOS Automator. The Escape key uses this permission to stop an action.",
					]
				)

				Text("This window closes when all three permissions are on.")
					.font(.caption)
					.foregroundStyle(.secondary)
			}
			.padding(18)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.background(Color(nsColor: .windowBackgroundColor))
		.frame(minWidth: 460, minHeight: 480)
		.onAppear {
			if model.permissionsComplete {
				WindowCoordinator.shared.closePermissionsHelpWindow()
			}
		}
		.onChange(of: model.permissionsComplete) { _, complete in
			if complete {
				WindowCoordinator.shared.closePermissionsHelpWindow()
			}
		}
	}
}

private struct PermissionCard: View {
	let title: String
	let granted: Bool
	let steps: [String]

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			HStack(spacing: 6) {
				Image(systemName: granted ? "checkmark.circle.fill" : "circle")
					.foregroundStyle(granted ? Color.green : Color.secondary)
				Text(title)
					.font(.headline)
				Spacer()
				Text(granted ? "Granted" : "Needed")
					.font(.caption.weight(.semibold))
					.foregroundStyle(granted ? Color.green : Color.orange)
			}
			if !granted {
				ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
					Text("\(index + 1). \(step)")
						.font(.callout)
						.textSelection(.enabled)
						.fixedSize(horizontal: false, vertical: true)
				}
			}
		}
		.padding(12)
		.frame(maxWidth: .infinity, alignment: .leading)
		.background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
		.overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.10), lineWidth: 1))
	}
}
