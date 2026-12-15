// swift-tools-version: 6.4
import PackageDescription

let package = Package(
	name: "KindleMacOSAutomator",
	platforms: [.macOS(.v27)],
	products: [
		.library(name: "KindleAutomatorCore", targets: ["KindleAutomatorCore"]),
		.library(name: "KindleAutomatorEngine", targets: ["KindleAutomatorEngine"]),
		.executable(name: "kindle-macos-automator", targets: ["KindleMacOSAutomator"]),
	],
	dependencies: [
		.package(url: "https://github.com/bevry-vibes/macos-tcc", from: "0.1.2"),
		.package(url: "https://github.com/bevry-vibes/say-voice", revision: "8db07ca76ed657b6c8ad672d7d8843ccd10a61b5"),
	],
	targets: [
		.target(
			name: "KindleAutomatorCore",
			linkerSettings: [
				.linkedLibrary("sqlite3"),
			]
		),
		.target(
			name: "KindleAutomatorEngine",
			dependencies: [
				"KindleAutomatorCore",
				.product(name: "MacosTCC", package: "macos-tcc"),
				.product(name: "SayVoiceCore", package: "say-voice"),
			],
			linkerSettings: [
				.linkedFramework("AppKit"),
				.linkedFramework("ApplicationServices"),
				.linkedFramework("CoreGraphics"),
				.linkedFramework("ImageIO"),
				.linkedFramework("ScreenCaptureKit"),
				.linkedFramework("UniformTypeIdentifiers"),
			]
		),
		.executableTarget(
			name: "KindleMacOSAutomator",
			dependencies: [
				"KindleAutomatorCore",
				"KindleAutomatorEngine",
				.product(name: "MacosTCC", package: "macos-tcc"),
			]
		),
		.testTarget(
			name: "KindleAutomatorCoreTests",
			dependencies: ["KindleAutomatorCore"]
		),
	],
	swiftLanguageModes: [.v5]
)
