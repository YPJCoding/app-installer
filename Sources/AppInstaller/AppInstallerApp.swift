import AppKit
import SwiftUI
import Sparkle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let hasVisibleMainWindow = sender.windows.contains { $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized }
        if !hasVisibleMainWindow {
            sender.activate(ignoringOtherApps: true)
            if let miniaturized = sender.windows.first(where: { $0.canBecomeMain && $0.isMiniaturized }) {
                miniaturized.deminiaturize(nil)
                miniaturized.makeKeyAndOrderFront(nil)
            } else {
                openMainWindow?()
            }
        }
        return false
    }
}

@main
struct AppInstallerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )

    var body: some Scene {
        Window("App Installer", id: "main") {
            ContentView()
                .frame(minWidth: 850, minHeight: 620)
                .onAppear {
                    appDelegate.openMainWindow = { [openWindow] in
                        openWindow(id: "main")
                    }
                }
        }
        .windowStyle(.titleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于 App Installer") {
                    AboutPanel.show()
                }
            }
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    updaterController.updater.checkForUpdates()
                }
            }
        }
    }
}
