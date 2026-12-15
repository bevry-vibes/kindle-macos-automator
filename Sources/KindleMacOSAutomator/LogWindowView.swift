import AppKit
import KindleAutomatorCore
import Observation
import SwiftUI

/// Streams the app log file into the log window.
@MainActor @Observable final class LogViewModel {
	var lines: [String] = []
	var autoScroll = true

	@ObservationIgnored private var offset: UInt64 = 0
	@ObservationIgnored private var task: Task<Void, Never>?
	@ObservationIgnored private let maxLines = 5000

	func start() {
		guard task == nil else { return }
		loadAll()
		task = Task { [weak self] in
			while !Task.isCancelled {
				try? await Task.sleep(for: .milliseconds(300))
				self?.readAppended()
			}
		}
	}

	func stop() {
		task?.cancel()
		task = nil
	}

	private func loadAll() {
		let url = AppInfo.logURL
		guard let data = try? Data(contentsOf: url) else {
			lines = []
			offset = 0
			return
		}
		offset = UInt64(data.count)
		lines = Self.splitLines(String(decoding: data, as: UTF8.self))
		trim()
	}

	private func readAppended() {
		let url = AppInfo.logURL
		guard let handle = try? FileHandle(forReadingFrom: url) else { return }
		defer { try? handle.close() }
		guard let size = try? handle.seekToEnd() else { return }
		if size < offset {
			loadAll()
			return
		}
		guard size > offset else { return }
		try? handle.seek(toOffset: offset)
		guard let data = try? handle.readToEnd(), !data.isEmpty else { return }
		offset = size
		let newLines = Self.splitLines(String(decoding: data, as: UTF8.self))
		if !newLines.isEmpty {
			lines.append(contentsOf: newLines)
			trim()
		}
	}

	private func trim() {
		if lines.count > maxLines {
			lines.removeFirst(lines.count - maxLines)
		}
	}

	private static func splitLines(_ text: String) -> [String] {
		text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
	}
}

struct LogWindowView: View {
	@State private var model = LogViewModel()

	var body: some View {
		@Bindable var model = model
		VStack(spacing: 0) {
			HStack(spacing: 10) {
				Text("Log")
					.font(.headline)
				Text(AppInfo.logURL.path)
					.font(.caption)
					.foregroundStyle(.secondary)
					.lineLimit(1)
					.truncationMode(.middle)
					.textSelection(.enabled)
				Spacer()
				Toggle("Auto-scroll", isOn: $model.autoScroll)
					.toggleStyle(.checkbox)
					.font(.caption)
				Button("Reveal in Finder") {
					NSWorkspace.shared.activateFileViewerSelecting([AppInfo.logURL])
				}
				.controlSize(.small)
			}
			.padding(.horizontal, 12)
			.padding(.vertical, 8)
			.background(Color(nsColor: .windowBackgroundColor))
			Divider()
			ScrollViewReader { proxy in
				ScrollView {
					LazyVStack(alignment: .leading, spacing: 1) {
						ForEach(Array(model.lines.enumerated()), id: \.offset) { index, line in
							Text(line)
								.font(.system(size: 11, design: .monospaced))
								.textSelection(.enabled)
								.frame(maxWidth: .infinity, alignment: .leading)
								.id(index)
						}
						Color.clear
							.frame(height: 1)
							.id("bottom")
					}
					.padding(10)
				}
				.onChange(of: model.lines.count) { _, _ in
					if model.autoScroll {
						proxy.scrollTo("bottom", anchor: .bottom)
					}
				}
				.onAppear {
					model.start()
					if model.autoScroll {
						proxy.scrollTo("bottom", anchor: .bottom)
					}
				}
				.onDisappear {
					model.stop()
				}
			}
			.background(Color(nsColor: .textBackgroundColor))
		}
		.frame(minWidth: 640, minHeight: 320)
	}
}
