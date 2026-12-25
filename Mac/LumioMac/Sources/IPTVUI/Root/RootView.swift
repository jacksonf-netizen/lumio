import SwiftUI
import IPTVCore

public enum SidebarItem: String, CaseIterable, Identifiable, Hashable, Sendable {
    case recents, liveTV, movies, series, favorites, search, settings

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .recents: "Recents"
        case .liveTV: "Live TV"
        case .movies: "Movies"
        case .series: "Series"
        case .favorites: "Favorites"
        case .search: "Search"
        case .settings: "Settings"
        }
    }

    /// Pages that show a live preview of the selected channel.
    static let withPreview: Set<SidebarItem> = [.recents, .liveTV, .favorites]

    var systemImage: String {
        switch self {
        case .recents: "clock"
        case .liveTV: "tv"
        case .movies: "film"
        case .series: "rectangle.stack"
        case .favorites: "star"
        case .search: "magnifyingglass"
        case .settings: "gearshape"
        }
    }
}

/// Main window: sidebar + detail, with the player as a full-window overlay.
public struct RootView: View {
    @Bindable private var state: AppState
    @State private var windowSize = CGSize(width: 1280, height: 800)
    @State private var columns = NavigationSplitViewVisibility.automatic
    /// Seconds from process start to the main window's first appearance (launch performance).
    nonisolated(unsafe) public static var firstAppearance: Double?
    nonisolated public static var secondsSinceLaunch: Double { Date().timeIntervalSince(ProcessInfo.processInfo.launchDate) }

    public init(state: AppState) {
        self.state = state
    }

    public var body: some View {
        #if DEBUG
        window.highContrastIfTesting()
        #else
        window
        #endif
    }

    private var window: some View {
        ZStack {
            RoomBackground(room: state.room)
                .background {
                    GeometryReader { geometry in
                        Color.clear.onChange(of: geometry.size, initial: true) { windowSize = geometry.size }
                    }
                    .ignoresSafeArea()
                }
            NavigationSplitView(columnVisibility: $columns) {
                Sidebar(state: state)
                    .background(RoomBackground(room: state.room, windowSize: windowSize))
                    .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 270)
            } detail: {
                detail(for: state.section)
                    .toolbarBackground(.hidden, for: .windowToolbar)
            }
            // The split view can end up wider than the window (its columns don't always shrink with
            // it). Report the window's size here so the player on top is sized to the window, not
            // to the split view.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)

            if state.isPlayerPresented {
                PlayerScreen(state: state)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .zIndex(1)
            }
            // Multiview takes over the window like the player, from a playing stream.
            if state.isMultiviewPresented {
                MultiviewScreen(model: state.multiview, state: state)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: state.isPlayerPresented)
        .animation(.easeInOut(duration: 0.2), value: state.isMultiviewPresented)
        .onAppear {
            if RootView.firstAppearance == nil {
                RootView.firstAppearance = RootView.secondsSinceLaunch
                if ProcessInfo.processInfo.environment["IPTV_TRACE_LAUNCH"] != nil {
                    print(String(format: "LAUNCH %6.0f ms  RootView appeared", (RootView.firstAppearance ?? 0) * 1000)); fflush(stdout)
                }
                Log.app.info("First window content after \(RootView.firstAppearance ?? 0, format: .fixed(precision: 3)) s")
            }
        }
        // Edit → Find… uses the sidebar's search box, so it opens the sidebar.
        .onChange(of: state.findRequests) { if columns == .detailOnly { columns = .all } }
        .onChange(of: state.section) { old, new in
            // The search box is in view on every page; only on Search should it hold a search.
            if old == .search { state.searchText = "" }
            // Leaving the pages with a live preview stops it so it doesn't hold a connection.
            if SidebarItem.withPreview.contains(old) && !SidebarItem.withPreview.contains(new) {
                Task { await state.hub.stopPreview() }
            }
        }
    }

    @ViewBuilder
    private func detail(for item: SidebarItem) -> some View {
        if item != .settings, state.providers.loaded, state.providers.providers.isEmpty {
            NoProvidersView { state.section = .settings }
                .lights(state.room, by: nil)
        } else {
            switch item {
            case .recents:
                GuideView(state: state, scope: .recents)
            case .liveTV:
                LiveTVView(model: state.live, state: state)
            case .favorites:
                FavoritesView(state: state)
            case .settings:
                SettingsView(state: state)
                    .lights(state.room, by: nil)
            case .movies:
                VODHomeView(state: state, kind: .movie)
            case .series:
                VODHomeView(state: state, kind: .series)
            case .search:
                SearchView(state: state, hasField: columns == .detailOnly)
            }
        }
    }
}

/// Favorites: channels as a reorderable guide, plus favorite movies and series.
struct FavoritesView: View {
    enum Tab: String, CaseIterable {
        case channels = "Channels", movies = "Movies", series = "Series"
    }

    let state: AppState
    @State private var tab: Tab = .channels
    /// Guide until the user picks List; remembered after that.
    @AppStorage("favoritesLayout") private var layout: ChannelLayout = .guide
    @State private var movies: [VODItem] = []
    @State private var series: [VODItem] = []
    @State private var path: [VODRoute] = []

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                switch tab {
                case .channels:
                    switch layout {
                    case .guide: GuideView(state: state, scope: .favorites)
                    case .list: FavoriteChannelList(state: state)
                    }
                case .movies:
                    posters(movies, kind: "Movies", icon: "film")
                case .series:
                    posters(series, kind: "Series", icon: "play.rectangle.on.rectangle")
                }
            }
            .navigationTitle("Favorites")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $tab) {
                        ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                if tab == .channels {
                    ToolbarItem(placement: .primaryAction) {
                        ChannelLayoutPicker(layout: $layout)
                    }
                }
            }
            .navigationDestination(for: VODRoute.self) { route in
                switch route {
                case .movie(let item): MovieDetailView(state: state, item: item)
                case .series(let item): SeriesDetailView(state: state, item: item)
                case .category: EmptyView()
                }
            }
        }
        .lights(state.room, by: RoomSubject(path.last), active: tab != .channels)
        .task { await load() }
        .onChange(of: path.isEmpty) { _, empty in if empty { Task { await load() } } }
    }

    @ViewBuilder
    private func posters(_ items: [VODItem], kind: String, icon: String) -> some View {
        if items.isEmpty {
            EmptyState("No Favorite \(kind)", systemImage: icon,
                       message: "Use the star on a \(kind == "Movies" ? "movie" : "series") page to add it here.")
        } else {
            PosterGrid(items: items, state: state) { item in
                path.append(item.kind == .movie ? .movie(item) : .series(item))
            }
        }
    }

    private func load() async {
        movies = (try? await state.vod.favorites(.movie)) ?? []
        series = (try? await state.vod.favorites(.series)) ?? []
    }
}

/// Small activity row at the bottom of the sidebar while providers refresh in the background, and
/// what changed once a refresh the user asked for is done.
struct SyncActivityIndicator: View {
    let model: ProvidersViewModel

    var body: some View {
        if model.isSyncing {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.syncTitle).font(.caption.weight(.medium))
                    if let detail = model.syncDetail {
                        Text(detail).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .help("Updating channels, movies and the guide in the background. Everything stays usable.")
            .transition(.opacity)
        } else if let notice = model.notice {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: notice.summary.failed ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(notice.summary.failed ? .orange : .green)
                VStack(alignment: .leading, spacing: 1) {
                    Text(notice.title).font(.caption.weight(.medium)).lineLimit(1)
                    Text(notice.summary.text).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .accessibilityElement(children: .combine)
            .transition(.opacity)
        }
    }
}

struct NoProvidersView: View {
    let openSettings: () -> Void

    var body: some View {
        EmptyState("No Providers", systemImage: "antenna.radiowaves.left.and.right",
                   message: "Lumio doesn't include any channels. Add the Xtream Codes login (server address, username and password) from your own IPTV provider to get started.") {
            Button("Add Provider…", action: openSettings)
                .buttonStyle(.room)
        }
    }
}
