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

/// Menu bar: Playback.
public struct PlaybackCommands: Commands {
    let state: AppState

    public init(state: AppState) {
        self.state = state
    }

    public var body: some Commands {
        CommandMenu("Playback") {
            Button("Channel Up") { state.zap(by: -1) }
                .keyboardShortcut(.upArrow, modifiers: .command)
                .disabled(state.isMultiviewPresented)
            Button("Channel Down") { state.zap(by: 1) }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .disabled(state.isMultiviewPresented)
            Button("Last Channel") { state.lastChannel() }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(state.isMultiviewPresented)
            Divider()
            Button("Play / Pause") { state.togglePause() }
            .keyboardShortcut("p", modifiers: .command)
            Button("Mute") { state.heardPlayer.isMuted.toggle() }
                .keyboardShortcut("m", modifiers: [.command, .shift])
            Divider()
            Button(state.showDiagnostics ? "Hide Diagnostics" : "Show Diagnostics") { state.showDiagnostics.toggle() }
                .keyboardShortcut("d", modifiers: [.command, .option])
            Button(state.isMultiviewPresented ? "Exit Multiview" : "Multiview") {
                if state.isMultiviewPresented { state.exitMultiview() } else { state.startMultiview(with: state.currentChannel) }
            }
            .keyboardShortcut("m", modifiers: [.command, .option])
            // Multiview starts from a playing channel.
            .disabled(!state.isMultiviewPresented && (state.currentChannel == nil || !(state.isPlayerPresented || state.playerWindowOpen)))
            Button("Close Player") { state.closePlayer() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
                .disabled(!state.isPlayerPresented)
        }
    }
}
