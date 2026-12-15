import AppKit
import Foundation

let arguments = Array(CommandLine.arguments.dropFirst())
if CLI.shouldRun(arguments) {
	exit(CLI.run(arguments))
}

let application = NSApplication.shared
let delegate = MainActor.assumeIsolated { AppDelegate() }
application.delegate = delegate
application.setActivationPolicy(LaunchOptions.isBackground ? .accessory : .regular)
application.run()
