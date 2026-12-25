import AppKit
import SwiftUI
import IPTVCore

/// Standalone guide window.
public struct GuideWindow: View {
    let state: AppState
    @State private var room = Room()

    public init(state: AppState) {
        self.state = state
    }

    public var body: some View {
        GuideView(state: state, room: room)
            .background(RoomBackground(room: room))
            .onDisappear {
                // The guide window's preview shouldn't keep a connection after closing.
                if !SidebarItem.withPreview.contains(state.section) {
                    Task { await state.hub.stopPreview() }
                }
            }
    }
}

/// Standalone player window.
public struct PlayerWindow: View {
    let state: AppState

    public init(state: AppState) {
        self.state = state
    }

    public var body: some View {
        PlayerScreen(state: state, standalone: true)
            .ignoresSafeArea()
            .onAppear {
                state.playerWindowOpen = true
                state.isPlayerPresented = false
            }
            .onDisappear {
                state.playerWindowOpen = false
                let main = state.hub.main
                Task { await main.stop() }
            }
    }
}

/// App menu: Check for Updates…
public struct UpdateCommands: Commands {
    let state: AppState

    public init(state: AppState) {
        self.state = state
    }

    public var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                let updates = state.updates
                Task { await updates.check(userInitiated: true) }
            }
            .disabled(state.updates.isChecking)
        }
    }
}

/// The commands every Mac app has, in the menus and with the shortcuts people know: Settings… (⌘,),
/// Find… (⌘F), the sections and how they're shown in View, and Help.
public struct NavigationCommands: Commands {
    @Bindable var state: AppState
    @AppStorage("liveTVLayout") private var liveTVLayout: ChannelLayout = .list
    @AppStorage("favoritesLayout") private var favoritesLayout: ChannelLayout = .guide
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    private static let sections: [(item: SidebarItem, key: KeyEquivalent)] =
        [(.recents, "1"), (.liveTV, "2"), (.movies, "3"), (.series, "4"), (.favorites, "5")]

    public init(state: AppState) {
        self.state = state
    }

    public var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { inMainWindow { state.go(to: .settings) } }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(after: .textEditing) {
            Button("Find…") { inMainWindow { state.find() } }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!state.isShown(.search))
        }
        CommandGroup(before: .sidebar) {
            ForEach(Self.sections, id: \.item) { section in
                Button(section.item.title) { inMainWindow { state.go(to: section.item) } }
                    .keyboardShortcut(section.key, modifiers: .command)
                    // Switched off in Settings: dimmed, as menus keep their items.
                    .disabled(!state.isShown(section.item))
            }
            // (An inline picker brings its own dividers.)
            Picker("Channels", selection: layout) {
                Text("as List").tag(ChannelLayout.list)
                Text("as Guide").tag(ChannelLayout.guide)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            .disabled(state.section != .liveTV && state.section != .favorites)
            Toggle("Show Hidden Channels", isOn: Bindable(state.live).showHidden)
                .disabled(state.section != .liveTV)
            Button(state.live.previewEnabled ? "Hide Preview" : "Show Preview") { state.live.previewEnabled.toggle() }
                .disabled(state.section != .liveTV)
            Divider()
        }
        // (The system lists these windows by itself, but without the shortcuts given to the scenes.)
        CommandGroup(replacing: .singleWindowList) {
            Button("Guide") { openWindow(id: "guide") }
                .keyboardShortcut("g", modifiers: [.command, .option])
            Button("Player") { openWindow(id: "player") }
                .keyboardShortcut("p", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .help) {
            Button("Lumio Help") {
                if let url = URL(string: "https://github.com/jacksonf-netizen/lumio#readme") { openURL(url) }
            }
            .keyboardShortcut("?", modifiers: .command)
        }
    }

    /// Live TV and Favorites each remember their own.
    private var layout: Binding<ChannelLayout> {
        state.section == .favorites ? $favoritesLayout : $liveTVLayout
    }

    /// Brings the main window forward, or opens it if only the Guide or Player window is left.
    private func inMainWindow(_ action: () -> Void) {
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true && ($0.isVisible || $0.isMiniaturized) }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(id: "main")
        }
        action()
    }
}

/// Menu bar: Playback. Its shortcuts stay clear of the system's own (⌥⌘D hides the Dock and ⌥⌘M
/// minimizes every window, so neither is used here).
public struct PlaybackCommands: Commands {
    let state: AppState

    public init(state: AppState) {
        self.state = state
    }

    public var body: some Commands {
        CommandMenu("Playback") {
            Button(state.heardPlayer.phase == .paused ? "Play" : "Pause") { state.togglePause() }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(state.heardPlayer.item == nil)
            Divider()
            Button("Channel Up") { Self.edit(#selector(NSResponder.moveToBeginningOfDocument)) ?? state.zap(by: -1) }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(state.isMultiviewPresented)
            Button("Channel Down") { Self.edit(#selector(NSResponder.moveToEndOfDocument)) ?? state.zap(by: 1) }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(state.isMultiviewPresented)
            Button("Last Channel") { Self.edit(#selector(NSResponder.deleteToBeginningOfLine)) ?? state.lastChannel() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(state.isMultiviewPresented)
            Divider()
            Button("Volume Up") { state.changeVolume(by: 0.1) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            Button("Volume Down") { state.changeVolume(by: -0.1) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            Button(state.heardPlayer.isMuted ? "Unmute" : "Mute") { state.heardPlayer.isMuted.toggle() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            Button(state.showGuideOverlay ? "Hide Guide" : "Show Guide") { state.showGuideOverlay.toggle() }
                .disabled(!isPlayerOpen || state.hub.main.item?.isLive != true)
            Button(state.showDiagnostics ? "Hide Stream Info" : "Show Stream Info") { state.showDiagnostics.toggle() }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(!isPlayerOpen)
            Button(state.isMultiviewPresented ? "Exit Multiview" : "Multiview") {
                if state.isMultiviewPresented { state.exitMultiview() } else { state.startMultiview(with: state.currentChannel) }
            }
            .keyboardShortcut("m", modifiers: [.command, .control])
            // Multiview starts from a playing channel.
            .disabled(!state.isMultiviewPresented && (state.currentChannel == nil || !isPlayerOpen))
            Divider()
            Button("Close Player") { state.closePlayer() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(!state.isPlayerPresented)
        }
    }

    private var isPlayerOpen: Bool { state.isPlayerPresented || state.playerWindowOpen }

    /// While someone types in a text box, ⌘↑, ⌘↓ and ⌘⌫ do what they do in every text box. (Menus get
    /// a shortcut before the box does, so ⌘⌫ in a search used to change the channel.) Nil when
    /// nothing is being typed in.
    private static func edit(_ command: Selector) -> Void? {
        guard let box = NSApp.keyWindow?.firstResponder as? NSTextView, box.isEditable else { return nil }
        return box.doCommand(by: command)
    }
}
