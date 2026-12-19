import KindleAutomatorCore
import SwiftUI

/// The main window: toolbar, library table, queue drawer, and status strip.
struct MainWindowView: View {
	@Environment(AppModel.self) private var model

	var body: some View {
		@Bindable var model = model
		VStack(spacing: 0) {
			ToolbarBar()
			Divider()
			if let banner = permissionBanner {
				BannerView(text: banner, tint: .orange, actionTitle: hasMissingPermission ? "Request Permissions" : nil) {
					model.requestPermissions()
				}
				Divider()
			}
			if let error = model.libraryError {
				BannerView(text: error, tint: .red, actionTitle: "Open Files & Folders") {
				AppModel.openFilesAndFoldersSettings()
			}
				Divider()
			}
			BookTableView()
				.frame(maxWidth: .infinity, maxHeight: .infinity)
			Divider()
			QueueDrawer()
			Divider()
			StatusStrip()
		}
		.frame(minWidth: 1040, minHeight: 660)
		.background(Color(nsColor: .windowBackgroundColor))
	}

	private var hasMissingPermission: Bool {
		!model.permissions.accessibilityGranted || !model.permissions.inputMonitoringGranted
	}

	private var permissionBanner: String? {
		var missing: [String] = []
		if !model.permissions.accessibilityGranted { missing.append("System & App Protection Override for Kindle for Mac") }
		if !model.permissions.inputMonitoringGranted { missing.append("Input Monitoring") }
		var parts: [String] = []
		if !missing.isEmpty {
			let verb = missing.count == 1 ? "is" : "are"
			parts.append("\(missing.joined(separator: " and ")) \(verb) required to automate Kindle for Mac.")
		}
		if !model.kindleRunning {
			parts.append("Kindle for Mac is not running.")
		}
		return parts.isEmpty ? nil : parts.joined(separator: " ")
	}
}

// MARK: - toolbar

struct ToolbarBar: View {
	@Environment(AppModel.self) private var model

	var body: some View {
		let counts = model.counts
		ScrollView(.horizontal, showsIndicators: false) {
			HStack(spacing: 6) {
				BarButton(title: counts.downloadButtonTitle, enabled: counts.download > 0, help: "Download the selected cloud-only books") {
					model.enqueueFromSelection(.download)
				}
				BarButton(title: counts.removeDownloadButtonTitle, enabled: counts.removeDownload > 0, help: "Remove the download for the selected downloaded books") {
					model.enqueueFromSelection(.removeDownload)
				}
				CollectionMembershipMenuButton(mode: .add)
				CollectionMembershipMenuButton(mode: .remove)
				CreateCollectionMenuButton()
				RemoveCollectionMenuButton()
				Separator()
				BarButton(title: counts.markReadButtonTitle, enabled: false, help: "Not available yet: planned follow-up") {}
				BarButton(title: counts.markUnreadButtonTitle, enabled: counts.markUnread > 0, help: "Mark the selected read books as unread") {
					model.enqueueFromSelection(.markUnread)
				}
				Separator()
				SelectionMenuButton(mode: .select)
				SelectionMenuButton(mode: .only)
				SelectionMenuButton(mode: .unselect)
				BarButton(title: counts.selectInKindleButtonTitle, enabled: counts.selectInKindle > 0, help: "Select the selected books in the Kindle app") {
					model.enqueueFromSelection(.selectInKindle)
				}
			}
			.padding(.horizontal, 12)
			.padding(.vertical, 8)
		}
		.background(Color(nsColor: .windowBackgroundColor))
	}
}

/// Shared label for the toolbar pull-down menus.
struct MenuLabel: View {
	let text: String

	var body: some View {
		HStack(spacing: 4) {
			Text(text)
				.font(.system(size: 12, weight: .medium))
			Image(systemName: "chevron.down")
				.font(.system(size: 8, weight: .semibold))
		}
		.padding(.horizontal, 10)
		.padding(.vertical, 5)
		.background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.055)))
		.overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.12), lineWidth: 1))
		.contentShape(RoundedRectangle(cornerRadius: 6))
	}
}

/// A Select, Only, or Unselect pull-down menu. Criteria cover state, type, and collection.
struct SelectionMenuButton: View {
	enum Mode {
		case select
		case only
		case unselect
	}

	let mode: Mode
	@Environment(AppModel.self) private var model

	private var title: String {
		switch mode {
		case .select: return "Select"
		case .only: return "Only"
		case .unselect: return "Unselect"
		}
	}

	private var help: String {
		switch mode {
		case .select: return "Add matching books to the selection"
		case .only: return "Select only matching books"
		case .unselect: return "Remove matching books from the selection"
		}
	}

	var body: some View {
		Menu {
			menuContent
		} label: {
			MenuLabel(text: title)
		}
		.menuStyle(.borderlessButton)
		.menuIndicator(.hidden)
		.fixedSize()
		.opacity(model.books.isEmpty ? 0.42 : 1)
		.disabled(model.books.isEmpty)
		.help(help)
		.accessibilityLabel(title)
	}

	@ViewBuilder private var menuContent: some View {
		Button("All") { apply(.all) }
		if mode == .select {
			Button("None") { apply(.none) }
		}
		Divider()
		Button("Read") { apply(.read) }
		Button("Unread") { apply(.unread) }
		Button("Downloaded") { apply(.downloaded) }
		Button("Cloud") { apply(.cloud) }
		Divider()
		Menu("Type") {
			if model.presentTypes.isEmpty {
				Button("No Types") {}.disabled(true)
			} else {
				ForEach(model.presentTypes, id: \.self) { type in
					Button(type.label) { apply(.type(type)) }
				}
			}
		}
		Menu("Collection") {
			if model.collectionNames.isEmpty {
				Button("No Collections") {}.disabled(true)
			} else {
				ForEach(model.collectionNames, id: \.self) { name in
					Button(name) { apply(.collection(name)) }
				}
			}
		}
	}

	private func apply(_ criterion: SelectionCriterion) {
		switch mode {
		case .select: model.select(criterion)
		case .only: model.only(criterion)
		case .unselect: model.unselect(criterion)
		}
	}
}

/// Add to Collection or Remove from Collection pull-down menu, one item per collection.
struct CollectionMembershipMenuButton: View {
	enum Mode {
		case add
		case remove
	}

	let mode: Mode
	@Environment(AppModel.self) private var model

	var body: some View {
		let counts = model.counts
		let collections = model.collectionNames
		let title = mode == .add ? counts.addToCollectionButtonTitle : counts.removeFromCollectionButtonTitle
		let enabled = !collections.isEmpty && (mode == .add ? counts.addToCollection > 0 : counts.removeFromCollection > 0)
		Menu {
			if collections.isEmpty {
				Button("No Collections") {}.disabled(true)
			} else {
				ForEach(collections, id: \.self) { name in
					let applicable = model.selectedBooks.filter { mode == .add ? !$0.collections.contains(name) : $0.collections.contains(name) }.count
					Button("\(name) (\(applicable))") {
						model.enqueueCollectionMembership(mode == .add ? .addToCollection : .removeFromCollection, collection: name)
					}
					.disabled(applicable == 0)
				}
			}
		} label: {
			MenuLabel(text: title)
		}
		.menuStyle(.borderlessButton)
		.menuIndicator(.hidden)
		.fixedSize()
		.opacity(enabled ? 1 : 0.42)
		.disabled(!enabled)
		.help(mode == .add ? "Add the selected books to a collection" : "Remove the selected books from a collection")
		.accessibilityLabel(title)
	}
}

/// Create Collection pull-down: an empty collection or one from the current selection.
struct CreateCollectionMenuButton: View {
	@Environment(AppModel.self) private var model

	var body: some View {
		Menu {
			Button("Create Empty Collection…") {
				promptCreate(fromSelection: false)
			}
			Button("Create from Selection (\(model.selection.count))…") {
				promptCreate(fromSelection: true)
			}
			.disabled(model.selection.isEmpty)
		} label: {
			MenuLabel(text: "Create Collection")
		}
		.menuStyle(.borderlessButton)
		.menuIndicator(.hidden)
		.fixedSize()
		.help("Create a new collection in Kindle for Mac")
		.accessibilityLabel("Create Collection")
	}

	private func promptCreate(fromSelection: Bool) {
		let alert = NSAlert()
		alert.messageText = fromSelection ? "Create Collection from Selection" : "Create Empty Collection"
		alert.informativeText = fromSelection
			? "Kindle creates the collection with the \(model.selection.count) selected books."
			: "Kindle creates a new empty collection."
		alert.addButton(withTitle: "Create")
		alert.addButton(withTitle: "Cancel")
		let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
		field.placeholderString = "Collection name"
		alert.accessoryView = field
		alert.window.initialFirstResponder = field
		NSApp.activate(ignoringOtherApps: true)
		guard alert.runModal() == .alertFirstButtonReturn else { return }
		let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !name.isEmpty else { return }
		if model.collectionNames.contains(name) {
			let warning = NSAlert()
			warning.messageText = "Collection Already Exists"
			warning.informativeText = "A collection named \"\(name)\" already exists. Choose another name."
			warning.runModal()
			return
		}
		_ = model.enqueue(kind: .createCollection, ids: fromSelection ? model.selectedBooks.map(\.id) : [], collection: name)
	}
}

/// Remove Collection pull-down: pick a collection, confirm, then delete it in Kindle.
struct RemoveCollectionMenuButton: View {
	@Environment(AppModel.self) private var model

	var body: some View {
		let collections = model.collectionNames
		Menu {
			if collections.isEmpty {
				Button("No Collections") {}.disabled(true)
			} else {
				ForEach(collections, id: \.self) { name in
					Button(name) { confirmRemove(name) }
				}
			}
		} label: {
			MenuLabel(text: "Remove Collection")
		}
		.menuStyle(.borderlessButton)
		.menuIndicator(.hidden)
		.fixedSize()
		.opacity(collections.isEmpty ? 0.42 : 1)
		.disabled(collections.isEmpty)
		.help("Delete a collection in Kindle for Mac")
		.accessibilityLabel("Remove Collection")
	}

	private func confirmRemove(_ name: String) {
		let alert = NSAlert()
		alert.alertStyle = .warning
		alert.messageText = "Delete Collection \"\(name)\"?"
		alert.informativeText = "This permanently deletes the collection in Kindle for Mac. The books stay in your library."
		alert.addButton(withTitle: "Delete")
		alert.addButton(withTitle: "Cancel")
		NSApp.activate(ignoringOtherApps: true)
		guard alert.runModal() == .alertFirstButtonReturn else { return }
		_ = model.enqueue(kind: .removeCollection, ids: [], collection: name)
	}
}

struct BarButton: View {
	let title: String
	let enabled: Bool
	var help: String? = nil
	let action: () -> Void

	@State private var hovering = false

	var body: some View {
		Button(action: action) {
			Text(title)
				.font(.system(size: 12, weight: .medium))
				.lineLimit(1)
				.padding(.horizontal, 10)
				.padding(.vertical, 5)
				.contentShape(RoundedRectangle(cornerRadius: 6))
		}
		.buttonStyle(.plain)
		.background(
			RoundedRectangle(cornerRadius: 6)
				.fill(hovering && enabled ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.055))
		)
		.overlay(
			RoundedRectangle(cornerRadius: 6)
				.stroke(Color.primary.opacity(0.12), lineWidth: 1)
		)
		.opacity(enabled ? 1 : 0.42)
		.disabled(!enabled)
		.onHover { hovering = $0 }
		.help(help ?? title)
		.accessibilityLabel(title)
	}
}

struct Separator: View {
	var body: some View {
		Rectangle()
			.fill(Color.primary.opacity(0.15))
			.frame(width: 1, height: 18)
			.padding(.horizontal, 3)
	}
}

struct BannerView: View {
	let text: String
	let tint: Color
	let actionTitle: String?
	let action: () -> Void

	var body: some View {
		HStack(spacing: 8) {
			Image(systemName: "exclamationmark.triangle.fill")
				.foregroundStyle(tint)
			Text(text)
				.font(.callout)
				.textSelection(.enabled)
				.fixedSize(horizontal: false, vertical: true)
			Spacer(minLength: 8)
			if let actionTitle {
				Button(actionTitle, action: action)
					.controlSize(.small)
			}
		}
		.padding(.horizontal, 12)
		.padding(.vertical, 6)
		.background(tint.opacity(0.10))
	}
}

// MARK: - table

struct BookTableView: View {
	@Environment(AppModel.self) private var model

	var body: some View {
		@Bindable var model = model
		Table(model.books, selection: $model.selection, sortOrder: $model.sortOrder) {
			TableColumn("ID", value: \.id) { book in
				Text(book.id)
					.font(.system(.caption, design: .monospaced))
					.lineLimit(1)
					.truncationMode(.middle)
					.help(book.id)
			}
			.width(min: 96, ideal: 120, max: 170)

			TableColumn("Title", value: \.title) { book in
				Text(book.title)
					.lineLimit(1)
					.help(book.title)
			}
			.width(min: 200, ideal: 340)

			TableColumn("Author", value: \.author) { book in
				Text(book.author)
					.lineLimit(1)
					.help(book.author)
			}
			.width(min: 120, ideal: 180)

			TableColumn("Series", value: \.seriesText) { book in
				Text(book.seriesText)
					.lineLimit(1)
					.help(book.seriesText)
			}
			.width(min: 100, ideal: 150)

			TableColumn("Downloaded", value: \.downloadStateText) { book in
				DownloadBadge(state: book.downloadState)
			}
			.width(min: 88, ideal: 100, max: 120)

			TableColumn("Type", value: \.typeText) { book in
				Text(book.typeText)
					.foregroundStyle(.secondary)
			}
			.width(min: 70, ideal: 86, max: 110)

			TableColumn("Collections", value: \.collectionsText) { book in
				Text(book.collectionsText)
					.lineLimit(1)
					.help(book.collectionsText)
			}
			.width(min: 140, ideal: 220)
		}
	}

}

struct DownloadBadge: View {
	let state: DownloadState

	var body: some View {
		HStack(spacing: 5) {
			Circle()
				.fill(colour)
				.frame(width: 7, height: 7)
			Text(state.label)
		}
		.help(state.detail)
	}

	private var colour: Color {
		switch state {
		case .downloaded: return .green
		case .cloudOnly: return .gray
		case .downloading: return .orange
		case .unknown: return .red
		}
	}
}

// MARK: - queue drawer

struct QueueDrawer: View {
	@Environment(AppModel.self) private var model

	var body: some View {
		let counts = model.counts
		VStack(spacing: 0) {
			HStack(spacing: 6) {
				Text("Queue")
					.font(.system(size: 12, weight: .semibold))
				if model.isPaused {
					Text("Paused")
						.font(.caption.weight(.semibold))
						.foregroundStyle(.orange)
				}
				Spacer()
				BarButton(title: model.isPaused ? "Resume Queue" : "Pause Queue", enabled: true, help: model.isPaused ? "Continue queued actions" : "Stop starting new queued actions") {
					model.togglePause()
				}
				BarButton(title: "Clear Queue", enabled: !model.queue.isEmpty, help: "Stop the active action and remove every queued action") {
					model.clearAllQueueActions()
				}
				BarButton(title: counts.clearActionsButtonTitle(selectedCount: model.selectedQueueActionCount), enabled: model.selectedQueueActionCount > 0, help: "Remove the checked queued actions") {
					model.clearSelectedQueueActions()
				}
				BarButton(title: "Select All", enabled: !model.queue.isEmpty, help: "Check every queued action") {
					model.selectAllQueueActions()
				}
				BarButton(title: "Select None", enabled: model.selectedQueueActionCount > 0, help: "Uncheck every queued action") {
					model.selectNoneQueueActions()
				}
			}
			.padding(.horizontal, 12)
			.padding(.vertical, 7)
			.background(Color(nsColor: .windowBackgroundColor))
			Divider()
			if model.queue.isEmpty {
				VStack {
					Spacer()
					Text("No queued actions. Select books in the table, then use a toolbar action.")
						.font(.callout)
						.foregroundStyle(.secondary)
					Spacer()
				}
				.frame(maxWidth: .infinity, maxHeight: .infinity)
				.background(Color(nsColor: .controlBackgroundColor))
			} else {
				ScrollView {
					LazyVStack(alignment: .leading, spacing: 0) {
						ForEach(model.queue) { action in
							QueueRow(
								action: action,
								checked: model.selectedQueueActions.contains(action.id),
								onToggle: { model.toggleQueueActionSelection(action.id) }
							)
							Divider()
						}
					}
				}
				.background(Color(nsColor: .controlBackgroundColor))
			}
		}
		.frame(height: 210)
	}
}

struct QueueRow: View {
	let action: QueuedAction
	let checked: Bool
	let onToggle: () -> Void

	var body: some View {
		HStack(alignment: .top, spacing: 8) {
			Button(action: onToggle) {
				Image(systemName: checked ? "checkmark.square.fill" : "square")
					.font(.system(size: 13))
					.foregroundStyle(checked ? Color.accentColor : Color.secondary)
			}
			.buttonStyle(.plain)
			.help(checked ? "Uncheck this action" : "Check this action")
			.accessibilityLabel(checked ? "Uncheck action" : "Check action")

			Image(systemName: statusIcon)
				.foregroundStyle(statusColour)
				.frame(width: 16)

			VStack(alignment: .leading, spacing: 2) {
				Text(action.progressText)
					.font(.system(size: 12, design: .monospaced))
					.textSelection(.enabled)
					.fixedSize(horizontal: false, vertical: true)
					.frame(maxWidth: .infinity, alignment: .leading)
				Text("\(action.kind.title) · \(statusLabel) · \(action.createdAt.formatted(date: .omitted, time: .standard))")
					.font(.caption2)
					.foregroundStyle(.secondary)
			}
		}
		.padding(.horizontal, 12)
		.padding(.vertical, 6)
	}

	private var statusLabel: String {
		switch action.status {
		case .pending: return "Queued"
		case .running: return "Running"
		case .completed: return "Completed"
		case .failed: return "Failed"
		case .cancelled: return "Cancelled"
		}
	}

	private var statusIcon: String {
		switch action.status {
		case .pending: return "clock"
		case .running: return "play.circle.fill"
		case .completed: return "checkmark.circle.fill"
		case .failed: return "xmark.octagon.fill"
		case .cancelled: return "stop.circle.fill"
		}
	}

	private var statusColour: Color {
		switch action.status {
		case .pending: return .secondary
		case .running: return .accentColor
		case .completed: return .green
		case .failed: return .red
		case .cancelled: return .orange
		}
	}
}

// MARK: - status strip

struct StatusStrip: View {
	@Environment(AppModel.self) private var model

	var body: some View {
		@Bindable var model = model
		let counts = model.libraryCounts
		HStack(spacing: 10) {
			Text("\(counts.total) books")
			Text("·")
			Text("\(counts.cloudOnly) cloud only")
			Text("·")
			Text("\(counts.downloading) downloading")
			Text("·")
			Text("\(counts.downloaded) downloaded")
			if model.selection.isEmpty == false {
				Text("·")
				Text("\(model.selection.count) selected")
			}
			Spacer()
			if let lastRefresh = model.lastRefresh {
				Text("Refreshed \(lastRefresh.formatted(date: .omitted, time: .standard))")
			}
			Toggle("Voice", isOn: $model.voiceEnabled)
				.toggleStyle(.checkbox)
				.help("Speak the start and finish of a queue run")
		}
		.font(.caption)
		.foregroundStyle(.secondary)
		.padding(.horizontal, 12)
		.padding(.vertical, 5)
		.background(Color(nsColor: .windowBackgroundColor))
	}
}
