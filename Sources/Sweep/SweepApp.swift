import AppKit
import SwiftUI
import SweepCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private lazy var window = MainWindow.make(model)

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.center()
        window.setFrameAutosaveName("SweepMain")
        window.makeKeyAndOrderFront(nil)
        // The settings are the only scene, so SwiftUI has just opened them behind this window.
        for other in NSApp.windows where other !== window && other.isVisible { other.close() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// The one window. Our own header takes the place of the title bar.
@MainActor
enum MainWindow {
    nonisolated static let size = CGSize(width: 1080, height: 760)

    static func make(_ model: AppModel, size: CGSize = size) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Sweep"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // An empty toolbar makes the bar 52 points high, with the three window buttons in the middle of it.
        window.toolbar = NSToolbar(identifier: "main")
        window.toolbarStyle = .unified
        window.contentMinSize = CGSize(width: 480, height: 560)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: RootView(model: model))
        host.sizingOptions = []
        window.contentView = host
        window.setContentSize(size)
        return window
    }
}

@main
enum Entry {
    @MainActor
    static func main() {
        Prefs.register()
        guard let work = check(CommandLine.arguments) else { return SweepApp.main() }
        // Checks run in an app without scenes, so nothing ever shows up on the screen.
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            await work()
            exit(0)
        }
        NSApplication.shared.run()
    }

    /// Diagnostic runs without a window: see Probe.swift and the Studio folder.
    @MainActor
    private static func check(_ args: [String]) -> (() async -> Void)? {
        func after(_ flag: String, _ count: Int) -> [String]? {
            args.firstIndex(of: flag).flatMap { args.count > $0 + count ? Array(args[($0 + 1)...]) : nil }
        }
        if let rest = after("--probe", 1) { return { await Probe.run(writingTo: rest[0]) } }
        #if STUDIO
        if let rest = after("--shots", 2) { return { await Shots.run(photos: rest[0], out: rest[1], only: Array(rest[2...])) } }
        if let rest = after("--icon", 1) { return { Emblem.run(rest[0]) } }
        if let rest = after("--clip", 5) { return { DemoPhotos.clip(rest) } }
        if let rest = after("--docs", 1) { return { await Shots.docs(rest[0]) } }
        if let rest = after("--film", 1) { return { await Film.run(rest[0], only: rest.dropFirst().first) } }
        if let rest = after("--check", 1) { return { await Check.run(photos: rest[0]) } }
        if let rest = after("--measure", 2) { return { await Measure.run(photos: rest[0], out: rest[1], only: Array(rest[2...])) } }
        // This variant never opens a window by accident.
        return { print("usage: --shots <photos> <out> [name...]") }
        #else
        return nil
        #endif
    }
}

struct SweepApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private var model: AppModel { delegate.model }

    var body: some Scene {
        Settings { SettingsView(model: model) }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Sweep") {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .credits: NSAttributedString(string: "Open source, MIT license.",
                                                     attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]),
                    ])
                }
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { model.press(.takeBack) }.keyboardShortcut("z").disabled(!model.canTakeBack)
            }
            CommandMenu("Photo") {
                Group {
                    // The keys also work without the menu. They stand here so you can find them.
                    Button("Delete") { here { model.press(.sweep) } }.keyboardShortcut(.leftArrow, modifiers: [])
                    Button("Keep") { here { model.press(.keep) } }.keyboardShortcut(.rightArrow, modifiers: [])
                    Divider()
                    Button(model.current?.kind == .video ? (model.reel.isPlaying ? "Pause" : "Play") : "Show Whole Photo") { here { model.togglePlay() } }.keyboardShortcut(.space, modifiers: [])
                    Button(model.showsInfo ? "Hide Info" : "Show Info") { here { model.toggleInfo() } }.keyboardShortcut("i", modifiers: [])
                }
                .disabled(model.phase != .swiping)
                Button(model.sound ? "Mute" : "Sound On") { model.toggleSound() }.keyboardShortcut("m", modifiers: [])
                Divider()
                Button("Review") { model.openReview() }.keyboardShortcut(.return).disabled(model.phase != .swiping || model.sweptCount == 0)
                Button("Start Over\u{2026}") { startOver() }.keyboardShortcut("r", modifiers: [.command, .shift]).disabled(!model.canStartOver)
            }
        }
    }

    /// Choices that are forgotten do not come back, so it asks first.
    private func startOver() {
        let alert = NSAlert()
        alert.messageText = "Start over?"
        alert.informativeText = "Your choices are cleared. Your photos stay where they are."
        alert.addButton(withTitle: "Start Over").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { model.startOver() }
    }

    /// Only when the cards are in front: an arrow key in the settings must not sweep anything away.
    private func here(_ act: () -> Void) { if model.stage.isInFront { act() } }
}
