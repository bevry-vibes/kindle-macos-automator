import AppKit
import Foundation
import KindleAutomatorCore

/// Speaks text with the say-voice script that ships inside the app bundle.
///
/// say-voice is a Swift Package dependency. Apple lets only Apple-signed
/// processes use Siri voices, so the app runs the say-voice script through the
/// system Swift interpreter instead of calling AVSpeechSynthesizer in process.
public final class Speaker: @unchecked Sendable {
	public static let shared = Speaker()

	private let queue = DispatchQueue(label: "com.bevry.kindle-macos-automator.speech")

	private init() {}

	/// The bundled say-voice script. The build script generates it from the say-voice package.
	public func scriptURL() -> URL? {
		if let override = ProcessInfo.processInfo.environment["KINDLE_AUTOMATOR_SAY_VOICE_SCRIPT"],
			FileManager.default.fileExists(atPath: override) {
			return URL(fileURLWithPath: override)
		}
		if let url = Bundle.main.url(forResource: "say-voice", withExtension: "swift") {
			return url
		}
		if let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() {
			let candidate = executable
				.deletingLastPathComponent()
				.deletingLastPathComponent()
				.appendingPathComponent("Resources/say-voice.swift")
			if FileManager.default.fileExists(atPath: candidate.path) {
				return candidate
			}
		}
		return nil
	}

	/// Speak and block until the speech ends. Calls are serialized.
	public func speak(_ message: String) {
		queue.sync {
			self.play(message)
		}
	}

	/// Play a system sound without blocking. Does nothing when the sound is absent.
	public func playSound(_ name: String) {
		DispatchQueue.main.async {
			NSSound(named: NSSound.Name(name))?.play()
		}
	}

	private func play(_ message: String) {
		guard let scriptURL = scriptURL() else {
			appLog("speech: say-voice.swift is missing from the app resources")
			return
		}
		let process = Process()
		process.executableURL = URL(fileURLWithPath: "/usr/bin/swift")
		process.arguments = [scriptURL.path, "--rate", "0.6", message]
		let pipe = Pipe()
		process.standardOutput = pipe
		process.standardError = pipe
		do {
			try process.run()
			process.waitUntilExit()
			if process.terminationStatus != 0 {
				let data = pipe.fileHandleForReading.readDataToEndOfFile()
				let output = String(decoding: data, as: UTF8.self).prefix(200)
				appLog("speech: say-voice exited with status \(process.terminationStatus): \(output)")
			}
		} catch {
			appLog("speech: could not run say-voice: \(error.localizedDescription)")
		}
	}
}

/// Spoken safety announcements. The intro blocks before any automation touches Kindle.
public enum Announcer {
	public static func commence(_ task: String) {
		Speaker.shared.playSound("Glass")
		Speaker.shared.speak("Starting \(task). Do not use the machine. Press Escape to stop.")
	}

	public static func finish(_ message: String) {
		Speaker.shared.playSound("Ping")
		Speaker.shared.speak(message)
	}
}
