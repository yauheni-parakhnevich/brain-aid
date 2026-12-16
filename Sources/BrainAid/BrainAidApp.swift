import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationWillTerminate(_ notification: Notification) {
        model?.shutdown()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Reaches the hosting NSWindow once the view is in it, to make it float
/// above the call app — including a full-screen call (`fullScreenAuxiliary`)
/// and on every Space. `.onAppear` + `NSApp.windows` is unreliable because the
/// window may not exist yet.
struct FloatingWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async {
            guard let w = v.window else { return }
            w.level = .floating
            w.collectionBehavior.formUnion([.canJoinAllSpaces, .fullScreenAuxiliary])
            w.hidesOnDeactivate = false
        }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@main
struct BrainAidApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        // Single window: a WindowGroup would let ⌘N open a second, unwired one.
        Window("Brain Aid", id: "main") {
            ContentView(model: model)
                .background(FloatingWindow())
                .onAppear {
                    delegate.model = model
                    model.start()
                }
        }
        .defaultSize(width: 900, height: 450)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Show Suggestion Journal") { model.showJournal() }
            }
        }
    }
}
