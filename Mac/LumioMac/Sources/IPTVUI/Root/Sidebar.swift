import IPTVCore
import SwiftUI

/// The main window's sidebar: search, a tile for each section, the favorite channels, and Settings at
/// the foot.
struct Sidebar: View {
    @Bindable var state: AppState
    @Environment(\.controlActiveState) private var activeState

    private static let tiles: [SidebarItem] = [.recents, .liveTV, .movies, .series]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if state.isShown(.search) {
                SearchField(state: state)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach(Self.tiles.filter(state.isShown)) { item in
                    SidebarTile(item: item, isSelected: state.section == item, light: state.room.light) { state.section = item }
                }
            }
            if state.isShown(.favorites) {
                SidebarFavorites(state: state, model: state.favoritesList)
                    .padding(.top, 8)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        // Background refreshes show at the foot of the sidebar, like Mail's activity. (In the toolbar
        // it took the space Settings needs for its tabs.)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                SyncActivityIndicator(model: state.providers)
                    .animation(.easeInOut(duration: 0.2), value: state.providers.isSyncing)
                    .animation(.easeInOut(duration: 0.2), value: state.providers.notice)
                settingsButton
            }
        }
        // As the system's own sidebars do when another window is in front.
        .opacity(activeState == .inactive ? 0.6 : 1)
    }

    private var settingsButton: some View {
        let selected = state.section == .settings
        return Button { state.section = .settings } label: {
            HStack(spacing: 7) {
                Image(systemName: SidebarItem.settings.systemImage)
                Text(SidebarItem.settings.title)
                Spacer(minLength: 0)
                if !state.providers.unreachable.isEmpty {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .help("A provider's server links are all down")
                        .accessibilityLabel("Problem with a provider")
                }
            }
            .fontWeight(selected ? .semibold : .regular)
        }
        .buttonStyle(SidebarRowStyle(isSelected: selected))
        .padding(10)
    }
}

/// A section as a big square button, lit in the room's color while it's open.
private struct SidebarTile: View {
    let item: SidebarItem
    let isSelected: Bool
    let light: RoomLight
    let open: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: item.systemImage)
                    .symbolVariant(.fill)
                    .font(.system(size: 18))
                Spacer(minLength: 0)
                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 74)
            .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                // White text reads well on the block in every room (RoomLightTests).
                if isSelected { shape.fill(Color(light.block)) } else { shape.fill(.primary.opacity(hovering ? 0.15 : 0.09)) }
            }
            .outlined(RoundedRectangle(cornerRadius: 14, style: .continuous), selected: isSelected)
            .contentShape([.interaction, .focusEffect], RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.6), value: light)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A full-width sidebar button that only shows its shape when it's open or pointed at.
private struct SidebarRowStyle: ButtonStyle {
    var isSelected = false
    var inset: CGFloat = 6
    var height: CGFloat? = 32

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, style: self)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        let style: SidebarRowStyle
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, style.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: style.height)
                .background(.primary.opacity(configuration.isPressed ? 0.16 : (style.isSelected ? 0.12 : (hovering ? 0.07 : 0))),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
                .overlay {
                    if style.isSelected {
                        Color.clear.outlined(RoundedRectangle(cornerRadius: 8, style: .continuous), selected: true)
                    }
                }
                .accessibilityAddTraits(style.isSelected ? .isSelected : [])
        }
    }
}

// MARK: - Favorites

/// The favorite channels with what's on; one click watches. The heading opens the Favorites page,
/// which also has the movies and series, and where they're put in order.
private struct SidebarFavorites: View {
    let state: AppState
    let model: LiveTVModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { state.section = .favorites } label: {
                HStack(spacing: 4) {
                    Text(SidebarItem.favorites.title).font(.system(size: 14, weight: .bold))
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                }
            }
            .buttonStyle(SidebarRowStyle(isSelected: state.section == .favorites, height: 28))
            .help("Show all favorites")

            if model.channels.isEmpty {
                if !model.isLoading {
                    Text("Channels you star appear here.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                }
            } else {
                ScrollView {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        LazyVStack(spacing: 2) {
                            ForEach(model.channels) { channel in
                                FavoriteRow(channel: channel, nowNext: channel.epg.flatMap { model.nowNext[$0] }, time: context.date) {
                                    state.watch(channel, in: model.channels)
                                }
                                .contextMenu {
                                    Button("Watch") { state.watch(channel, in: model.channels) }
                                    Button("Remove from Favorites") { model.toggleFavorite(channel) }
                                }
                                .onChange(of: context.date, initial: true) { model.needNowNext(for: channel.epg) }
                            }
                        }
                        .padding(.bottom, 14)
                    }
                }
                .scrollIndicators(.never)
                // A long list fades out above Settings instead of being cut off.
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 18)
                    }
                }
            }
        }
        .onAppear { model.startIfNeeded() }
    }
}

private struct FavoriteRow: View {
    let channel: ChannelListItem
    let nowNext: NowNext?
    let time: Date
    let watch: () -> Void

    var body: some View {
        let programme = nowNext?.now?.title
        Button(action: watch) {
            HStack(spacing: 10) {
                ChannelLogo(name: channel.name, url: channel.logoURL)
                    .frame(width: 46, height: 34)
                VStack(alignment: .leading, spacing: 5) {
                    // The logo says which channel it is, so there's room for the programme. Without
                    // a logo or a guide, it's the channel's name.
                    Text(channel.logoURL == nil ? channel.name : programme ?? channel.name)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    if let progress = nowNext?.progress(at: time) {
                        RoomProgress(value: progress).accessibilityHidden(true)
                    }
                }
            }
        }
        .buttonStyle(SidebarRowStyle(inset: 4, height: 42))
        .help(programme.map { "\(channel.name): \($0)" } ?? channel.name)
        .accessibilityLabel(programme.map { "\(channel.name), \($0)" } ?? channel.name)
        .accessibilityHint("Watch")
    }
}

// MARK: - Search

/// The search box. Typing in it opens the Search page, which lists what it finds.
struct SearchField: View {
    @Bindable var state: AppState
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: SidebarItem.search.systemImage).foregroundStyle(.secondary)
            TextField("Search", text: $state.searchText)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { state.section = .search }
            if !state.searchText.isEmpty {
                Button { state.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .named("Clear Search")
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 34)
        .background(.primary.opacity(state.section == .search ? 0.14 : 0.09), in: Capsule())
        .outlined(Capsule())
        .overlay(Capsule().strokeBorder(.primary.opacity(focused ? 0.45 : 0), lineWidth: 1.5))
        .contentShape(Capsule())
        .onTapGesture { focused = true }
        .animation(.easeOut(duration: 0.15), value: focused)
        .onChange(of: state.findRequests) {
            // Once the sidebar is there: a box that isn't on screen can't be typed in.
            DispatchQueue.main.async { focused = true }
        }
        .onChange(of: state.searchText) { _, text in
            if !text.isEmpty { state.section = .search }
        }
    }
}
