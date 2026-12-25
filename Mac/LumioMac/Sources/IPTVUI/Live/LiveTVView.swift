import SwiftUI
import IPTVCore

/// How a page shows its channels: a list with a preview, or the guide's timeline.
enum ChannelLayout: String {
    case list, guide
}

/// The List / Guide switch at the top of Live TV and Favorites.
struct ChannelLayoutPicker: View {
    @Binding var layout: ChannelLayout

    var body: some View {
        Picker("View", selection: $layout) {
            Text("List").tag(ChannelLayout.list)
            Text("Guide").tag(ChannelLayout.guide)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .help("Show channels as a list with a preview, or as a guide of what's on later")
    }
}

/// Live TV: the channels of a group beside a big live picture, or the group's guide. Double-click or
/// Return plays full screen.
struct LiveTVView: View {
    @Bindable var model: LiveTVModel
    let state: AppState
    @State private var sheet: ManagementSheet?
    @AppStorage("liveTVLayout") private var layout: ChannelLayout = .list

    var body: some View {
        VStack(spacing: 0) {
            UnreachableBanner(state: state)
            columns
        }
        .navigationTitle("Live TV")
        .toolbar {
            ToolbarItem(placement: .principal) {
                ChannelLayoutPicker(layout: $layout)
            }
            ToolbarItemGroup {
                ProviderFilterPicker(filter: $model.filter, providers: state.providers.providers)
                Toggle(isOn: $model.showHidden) {
                    Label("Show Hidden", systemImage: model.showHidden ? "eye" : "eye.slash")
                }
                .help("Show hidden channels and groups so you can unhide them")
                Toggle(isOn: $model.previewEnabled) {
                    Label("Preview", systemImage: model.previewEnabled ? "play.rectangle.fill" : "play.rectangle")
                }
                .help("Play the selected channel in the preview pane")
            }
        }
        .sheet(item: $sheet) { sheet in
            ManagementSheetView(sheet: sheet, model: model)
        }
    }
}

extension LiveTVView {
    @ViewBuilder
    private var columns: some View {
        switch layout {
        case .list: ChannelStage(model: model, state: state, sheet: $sheet, picksGroup: true)
        case .guide: GuideView(state: state, scope: .liveTV, groupSheet: $sheet)
        }
    }
}

/// The channel list beside the stage. The columns share the width, so the page always fits the
/// window. (HSplitView kept its column widths when the window got narrower and spilled past both
/// edges.)
private struct ChannelStage: View {
    let model: LiveTVModel
    let state: AppState
    @Binding var sheet: ManagementSheet?
    let picksGroup: Bool

    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 0) {
                ChannelList(model: model, sheet: $sheet, picksGroup: picksGroup)
                    .frame(width: min(340, max(250, geometry.size.width * 0.32)))
                    .zIndex(1) // over the glow, which spills past the stage
                Stage(model: model, state: state)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .lights(state.room, by: RoomSubject(model.selectedChannel))
    }
}

struct ProviderFilterPicker: View {
    @Binding var filter: ProviderFilter
    let providers: [Provider]

    var body: some View {
        Picker("Providers", selection: $filter) {
            Text("All Providers").tag(ProviderFilter.all)
            if !providers.isEmpty { Divider() }
            ForEach(providers.filter(\.isEnabled)) { provider in
                Text(provider.name).tag(ProviderFilter.only(provider.id))
            }
        }
        .pickerStyle(.menu)
        .fixedSize()
        .help("Show all providers merged, or just one")
    }
}

/// Favorite channels as a list beside the stage (Favorites → Channels → List).
struct FavoriteChannelList: View {
    let state: AppState
    @State private var sheet: ManagementSheet?

    var body: some View {
        let model = state.favoritesList
        ChannelStage(model: model, state: state, sheet: $sheet, picksGroup: false)
        .onAppear { model.startIfNeeded() }
        .sheet(item: $sheet) { sheet in
            ManagementSheetView(sheet: sheet, model: model)
        }
    }
}

// MARK: - Groups

/// The group being shown, as the page's heading. Opens the list of groups, where they can also be
/// reordered, renamed and hidden.
struct GroupPickerButton: View {
    let model: LiveTVModel
    @Binding var sheet: ManagementSheet?
    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                Text(model.selectedGroup?.name ?? "Channels")
                    .font(.title2.weight(.bold))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose a group of channels")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            GroupList(model: model, sheet: $sheet)
                .frame(width: 280, height: 460)
        }
        // Picking a group, or something that opens a sheet, is the end of it.
        .onChange(of: model.selectedGroupID) { isOpen = false }
        .onChange(of: sheet == nil) { _, none in if !none { isOpen = false } }
    }
}

private struct GroupList: View {
    @Bindable var model: LiveTVModel
    @Binding var sheet: ManagementSheet?

    var body: some View {
        List(selection: $model.selectedGroupID) {
            ForEach(model.groups) { group in
                Label(group.name, systemImage: icon(for: group))
                    .foregroundStyle(group.isHidden ? .secondary : .primary)
                    .tag(group.id)
                    .contextMenu { menu(for: group) }
            }
            .onMove { source, destination in
                model.moveGroups(fromOffsets: source, toOffset: destination)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom) {
            Button {
                sheet = .newGroup(adding: nil)
            } label: {
                Label("New Group", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func icon(for group: ChannelGroup) -> String {
        switch group.kind {
        case .favorites: "star.fill"
        case .recents: "clock"
        case .all: "square.grid.3x3"
        case .custom: "folder"
        case .category: group.isHidden ? "eye.slash" : "list.bullet"
        }
    }

    @ViewBuilder
    private func menu(for group: ChannelGroup) -> some View {
        if group.kind == .category || group.kind == .custom {
            Button("Rename…") { sheet = .renameGroup(group) }
        }
        if group.kind == .category {
            Button(group.isHidden ? "Unhide Group" : "Hide Group") { model.setHidden(!group.isHidden, group: group) }
        }
        if group.kind == .custom {
            Button("Delete Group…", role: .destructive) { model.deleteGroup(group) }
        }
    }
}

// MARK: - Channels

private struct ChannelList: View {
    @Bindable var model: LiveTVModel
    @Binding var sheet: ManagementSheet?
    let picksGroup: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if picksGroup {
                GroupPickerButton(model: model, sheet: $sheet)
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Filter channels", text: $model.searchText)
                    .textFieldStyle(.plain)
                if !model.searchText.isEmpty {
                    Button { model.searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .named("Clear Filter")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.primary.opacity(0.08), in: Capsule())
            .outlined(Capsule())
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            if model.isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.visibleChannels.isEmpty {
                EmptyState(emptyTitle, systemImage: emptyIcon, message: emptyMessage)
            } else {
                ChannelTableView(
                    channels: model.visibleChannels,
                    nowNext: model.nowNext,
                    selection: $model.selectedChannelID,
                    allowsReordering: model.searchText.isEmpty,
                    onActivate: { model.watch($0) },
                    onRowVisible: { model.needNowNext(for: $0.epg) },
                    onMove: { model.move(fromOffsets: $0, toOffset: $1) },
                    makeMenu: { channel in ChannelMenuBuilder.menu(for: channel, model: model) { sheet = $0 } })
            }
        }
    }

    private var emptyTitle: String {
        if !model.searchText.isEmpty { return "No Matches" }
        switch model.selectedGroup?.kind {
        case .favorites: return "No Favorites Yet"
        case .recents: return "Nothing Watched Yet"
        default: return "No Channels"
        }
    }

    private var emptyIcon: String {
        if !model.searchText.isEmpty { return "magnifyingglass" }
        switch model.selectedGroup?.kind {
        case .favorites: return "star"
        case .recents: return "clock"
        default: return "tv"
        }
    }

    private var emptyMessage: String? {
        if !model.searchText.isEmpty { return "No channel in this group matches “\(model.searchText)”." }
        switch model.selectedGroup?.kind {
        case .favorites: return "Right-click a channel and choose Add to Favorites."
        case .recents: return "Channels you watch will appear here."
        default: return nil
        }
    }
}

struct ChannelRow: View {
    let channel: ChannelListItem
    let nowNext: NowNext?

    var body: some View {
        HStack(spacing: 10) {
            Text(channel.number.map(String.init) ?? "")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            ChannelLogo(name: channel.name, url: channel.logoURL, maxPixelSize: 96)
                .frame(width: 50, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(channel.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(channel.isHidden ? .secondary : .primary)
                    if channel.isFavorite {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(Color.favorite)
                            .accessibilityLabel("Favorite")
                    }
                    if channel.sourceProviders.count > 1 {
                        Text("×\(channel.sourceProviders.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .help("Available from \(channel.sourceProviders.count) providers")
                    }
                    if channel.isHidden {
                        Image(systemName: "eye.slash").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Hidden")
                    }
                }
                if let now = nowNext?.now {
                    Text(now.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    RoomProgress(value: nowNext?.progress() ?? 0)
                        .frame(maxWidth: 160)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Stage

/// The selected channel: its picture as big as fits, lighting the room, with what's on under it.
private struct Stage: View {
    let model: LiveTVModel
    let state: AppState

    var body: some View {
        GeometryReader { geometry in
            let width = max(0, geometry.size.width - 52)
            // The words under the picture keep their room, however wide and low the window is.
            let height = max(130, min(width * 9 / 16, geometry.size.height - 270))
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    picture
                        .frame(width: min(width, height * 16 / 9), height: min(width * 9 / 16, height))
                        .background(RoomGlow(room: state.room))
                    if let channel = model.selectedChannel {
                        // Every half minute, so the time left counts down and the next programme
                        // takes over when this one ends.
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            ChannelDetails(channel: channel, nowNext: channel.epg.flatMap { model.nowNext[$0] }, time: context.date, model: model)
                        }
                        .padding(.top, 24)
                    }
                }
                .frame(width: width, alignment: .leading)
                .padding(EdgeInsets(top: 14, leading: 22, bottom: 20, trailing: 30))
            }
            .scrollClipDisabled()
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
        }
    }

    private var picture: some View {
        PlayerView(controller: state.hub.preview, compact: true)
            .overlay {
                if !model.previewEnabled || state.hub.preview.item == nil {
                    VStack(spacing: 8) {
                        Image(systemName: model.previewEnabled ? "play.tv" : "play.slash")
                            .font(.system(size: 30, weight: .light))
                        Text(model.previewEnabled ? "Select a channel to preview it" : "Preview is off")
                            .font(.callout)
                    }
                    .foregroundStyle(.white.opacity(0.6))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .onTapGesture(count: 2) { model.watchSelected() }
    }
}

/// What's on now, what's left of it, and what's on later.
private struct ChannelDetails: View {
    let channel: ChannelListItem
    let nowNext: NowNext?
    let time: Date
    let model: LiveTVModel
    @State private var later: [Programme] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(nowNext?.now?.title ?? channel.name)
                .font(.system(size: 34, weight: .bold))
                .tracking(-0.5)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
            Text(subtitle)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.top, 4)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 22) {
                    actions
                    timing.frame(minWidth: 180)
                }
                VStack(alignment: .leading, spacing: 16) {
                    actions
                    timing
                }
            }
            .padding(.top, 18)
            if let summary = nowNext?.now?.summary {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .frame(maxWidth: 620, alignment: .leading)
                    .padding(.top, 18)
            }
            if !later.isEmpty {
                HStack(alignment: .top, spacing: 20) {
                    ForEach(later, id: \.start) { LaterProgramme(programme: $0) }
                }
                .padding(.top, 26)
            }
        }
        .onAppear { model.needNowNext(for: channel.epg) }
        .onChange(of: time) { model.needNowNext(for: channel.epg) }
        .task(id: LaterKey(epg: channel.epg, next: nowNext?.next?.start)) { await loadLater() }
    }

    private struct LaterKey: Equatable {
        let epg: EPGRef?
        let next: Date?
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Button("Watch") { model.watch(channel) }
                .buttonStyle(.room)
                .keyboardShortcut(.return, modifiers: [])
            Button { model.toggleFavorite(channel) } label: {
                Label(channel.isFavorite ? "Favorite" : "Add to Favorites", systemImage: channel.isFavorite ? "star.fill" : "star")
            }
            .buttonStyle(.roomQuiet)
            .help(channel.isFavorite ? "Remove from Favorites" : "Add to Favorites")
        }
        .fixedSize()
    }

    @ViewBuilder
    private var timing: some View {
        if let now = nowNext?.now {
            VStack(spacing: 7) {
                RoomProgress(value: nowNext?.progress(at: time) ?? 0)
                HStack {
                    Text("\(max(1, Int((now.stop.timeIntervalSince(time) / 60).rounded(.up)))) min left")
                    Spacer(minLength: 8)
                    Text("Ends \(now.stop.formatted(date: .omitted, time: .shortened))")
                }
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
        } else {
            Text(channel.epg == nil ? "No guide for this channel. Right-click it to match one." : "The guide has nothing on right now.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The episode and channel, or the providers when the channel's name is already the heading.
    private var subtitle: String {
        guard let now = nowNext?.now else {
            return "From " + channel.sourceProviders.map(model.providerName).formatted(.list(type: .and))
        }
        guard let episode = now.subtitle ?? now.episodeNumber else { return "On \(channel.name)" }
        return "\(episode), on \(channel.name)"
    }

    /// The next three programmes.
    private func loadLater() async {
        guard let ref = channel.epg else {
            later = []
            return
        }
        let now = Date()
        let found = (try? await model.guide.programmes(for: [ref], in: DateInterval(start: now, duration: 12 * 3600)))?[ref] ?? []
        guard !Task.isCancelled else { return }
        later = Array(found.filter { $0.start > now }.prefix(3))
    }
}

private struct LaterProgramme: View {
    let programme: Programme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Rectangle().fill(.primary.opacity(0.25)).frame(height: 1).padding(.bottom, 8)
            Text(programme.start.formatted(date: .omitted, time: .shortened))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            Text(programme.title)
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
