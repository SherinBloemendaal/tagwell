import AppKit
import SwiftUI

/// `Tagwell mcp` runs the stdio bridge to the running app (``MCPBridge``) instead of opening a window.
@main
enum Launcher {
    static func main() {
        guard CommandLine.arguments.dropFirst().first == "mcp" else {
            TagwellApp.main()
            return
        }
        Task {
            exit(await MCPBridge.main())
        }
        dispatchMain()
    }
}

struct TagwellApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        Window("Tagwell", id: "main") {
            ContentView(library: appDelegate.library)
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesButton(updater: appDelegate.updater.updater)
            }
            FileCommands(library: appDelegate.library)
            FindCommands(library: appDelegate.library)
            SidebarCommands()
            FolderCommands(library: appDelegate.library)
            TagCommands(library: appDelegate.library)
            ArtistCommands(library: appDelegate.library)
            HelpCommands()
        }

        Settings {
            SettingsView(server: appDelegate.mcpServer)
        }
        .windowResizability(.contentMinSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let library = Library()
    let updater = AppUpdater()
    let mcpServer = MCPServer.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        mcpServer.attach(library)
    }

    func applicationWillTerminate(_ notification: Notification) {
        mcpServer.stop()
    }

    /// Files opened from Finder ("Open With", or dropped on the Dock icon).
    func application(_ application: NSApplication, open urls: [URL]) {
        library.add(urls)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if library.isSaving {
            let alert = NSAlert()
            alert.messageText = "Tagwell is still saving"
            alert.informativeText = "Quit again when saving has finished, or stop the save first."
            alert.runModal()
            return .terminateCancel
        }
        guard library.hasUnsavedChanges else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = "Save your changes before quitting?"
        alert.informativeText = "\(library.unsavedCount) \(library.unsavedCount == 1 ? "file has" : "files have") changes that are not saved yet."
        alert.addButton(withTitle: "Save All")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            // Save with the progress window showing, then quit. When a file fails or the save
            // is stopped, Tagwell stays open and shows what was not saved.
            Task {
                if await library.save(library.files) {
                    NSApp.terminate(nil)
                }
            }
            return .terminateCancel
        case .alertSecondButtonReturn:
            return .terminateNow
        default:
            return .terminateCancel
        }
    }
}
