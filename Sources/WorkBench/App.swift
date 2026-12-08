import AppKit
import MarkdownViewerKit
import SwiftUI

@main
struct WorkBenchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store = DocumentStore.shared
    @StateObject private var labels = LabelStore.shared
    @StateObject private var options = ViewOptions.shared
    @StateObject private var savedViews = SavedViewStore.shared
    @StateObject private var workUnits = WorkUnitStore.shared
    @StateObject private var chat = ChatStore.shared
    @StateObject private var chatSettings = ChatSettings.shared
    @StateObject private var apiKeys = APIKeyStore.shared
    @StateObject private var chatDrafts = ChatDraftStore.shared
    @StateObject private var archives = ArchiveStore.shared

    @AppStorage(ChatPanel.visibleKey) private var chatVisible = true

    var body: some Scene {
        Window("work-bench", id: "main") {
            MainView()
                .environmentObject(store)
                .environmentObject(labels)
                .environmentObject(options)
                .environmentObject(savedViews)
                .environmentObject(workUnits)
                .environmentObject(chat)
                .environmentObject(chatSettings)
                .environmentObject(apiKeys)
                .environmentObject(chatDrafts)
                .environmentObject(archives)
                .frame(minWidth: 940, minHeight: 560)
        }
        .defaultSize(width: 1180, height: 800)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            ArchiveCommands()

            CommandGroup(replacing: .newItem) {
                Button("Open…") {
                    store.presentOpenPanel()
                }
                .keyboardShortcut("o", modifiers: .command)
            }

            CommandGroup(replacing: .saveItem) {
                Button("Save") { store.saveSelected() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!store.canSaveSelected)
                Button("Revert to Saved Version") { store.requestRevertSelected() }
                    .disabled(!store.canRevertSelected)
            }

            CommandMenu("Tabs") {
                Button("Next Tab") { store.selectNext() }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Previous Tab") { store.selectPrevious() }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Divider()
                // ⌘R acts on the visible tab. While a terminal is showing, the
                // selected document is hidden behind it, so the command waits
                // rather than reloading content the user cannot see.
                Button("Reload Tab") {
                    store.refreshSelected()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!store.canRefreshSelected)
                // The label reflects what ⌘W will close: the visible
                // terminal or browser takes precedence over its document.
                Button(store.closeSelectedTitle) {
                    store.closeSelected()
                }
                .keyboardShortcut("w", modifiers: .command)
                .disabled(!store.canCloseSelected)
                Button("New Terminal") { store.openTerminalInActiveWorkUnit(workUnits: workUnits) }
                    .keyboardShortcut("t", modifiers: .command)
                Divider()
                Button("Save View…") { promptForNewView() }
                    .disabled(!store.canSaveCurrentView)
                Menu("Open View") {
                    if savedViews.views.isEmpty {
                        Text("No Saved Views")
                    } else {
                        ForEach(savedViews.views) { view in
                            Button(view.name) { store.requestOpen(view) }
                        }
                    }
                }
                .disabled(savedViews.views.isEmpty)
                Divider()
                Button("Restore Previous View") {
                    store.requestRestorePreviousView()
                }
                .disabled(!store.canRestorePreviousView)
            }

            SidebarCommands()

            CommandMenu("View") {
                Picker("Content Width", selection: $options.contentWidth) {
                    ForEach(MarkdownContentWidth.allCases) { width in
                        Text(width.title).tag(width)
                    }
                }
                Divider()
                Button("Increase Text Size") { options.increaseFontSize() }
                    .keyboardShortcut("=", modifiers: .command)
                    .disabled(!options.canIncreaseFontSize)
                Button("Decrease Text Size") { options.decreaseFontSize() }
                    .keyboardShortcut("-", modifiers: .command)
                    .disabled(!options.canDecreaseFontSize)
                Button("Actual Text Size") { options.resetFontSize() }
                    .keyboardShortcut("0", modifiers: .command)
                Divider()
                Toggle("Chat Panel", isOn: $chatVisible)
                    .keyboardShortcut("l", modifiers: [.command, .option])
            }
        }

        Window("Archives", id: ArchivesView.windowID) {
            ArchivesView()
                .environmentObject(archives)
                .environmentObject(workUnits)
                .environmentObject(store)
                .environmentObject(chat)
                .frame(minWidth: 640, minHeight: 420)
        }
        .defaultSize(width: 820, height: 560)

        Settings {
            SettingsView()
                .environmentObject(chatSettings)
                .environmentObject(apiKeys)
        }
    }
}

/// The Window menu's entry to the Archives window.
struct ArchiveCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Button("Archives") { openWindow(id: ArchivesView.windowID) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
        }
    }
}

/// Handles files opened from Finder ("Open With") before the UI is ready, and
/// ensures the app behaves as a regular foreground app when run as a bundle.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Wires the cross-store selection rule (see `SelectionCoordinator`)
    /// for the app's lifetime.
    private var selection: SelectionCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        selection = SelectionCoordinator(store: DocumentStore.shared,
                                         workUnits: WorkUnitStore.shared)

        let fileArguments = CommandLine.arguments
            .dropFirst()
            .filter { !$0.hasPrefix("-") }
            .map { URL(fileURLWithPath: $0) }

        if fileArguments.isEmpty {
            DocumentStore.shared.restoreSession()
        } else {
            DocumentStore.shared.open(urls: fileArguments)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        DocumentStore.shared.open(urls: urls)
    }

    func applicationWillTerminate(_ notification: Notification) {
        DocumentStore.shared.saveSession()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
