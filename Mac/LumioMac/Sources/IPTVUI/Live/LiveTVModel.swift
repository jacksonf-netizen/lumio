import AppKit
import Foundation
import GRDB
import Observation
import IPTVCore

/// State for the Live TV browser: groups, channels, selection, now/next and the preview.
@MainActor
@Observable
final class LiveTVModel {
    var filter: ProviderFilter = .all {
        didSet { if filter != oldValue { reloadGroups() } }
    }
    var showHidden = false {
        didSet { if showHidden != oldValue { reloadGroups() } }
    }
    private(set) var groups: [ChannelGroup] = []
    var selectedGroupID: ChannelGroup.ID? = "all" {
        didSet { if selectedGroupID != oldValue { reloadChannels() } }
    }
    private(set) var channels: [ChannelListItem] = [] {
        didSet {
            nameFilter = nil
            updateVisibleChannels()
        }
    }
    /// `channels`, or those matching the filter field. Kept, not worked out when read: views read it
    /// often (for every now/next update, say), and a list can hold tens of thousands of channels.
    private(set) var visibleChannels: [ChannelListItem] = []
    var selectedChannelID: ChannelListItem.ID? {
        didSet { if selectedChannelID != oldValue { selectionChanged() } }
    }
    var searchText = "" {
        didSet { if searchText != oldValue { updateVisibleChannels() } }
    }
    private(set) var isLoading = false
    /// Bumped whenever favorites or the channel lineup change, for pages that list them.
    private(set) var libraryVersion = 0
    /// Bumped whenever Recently Watched changes (every channel watched), for pages that list it.
    private(set) var recentsVersion = 0
    /// Now/next per EPG reference, filled lazily for rows on screen.
    private(set) var nowNext: [EPGRef: NowNext] = [:]
    /// Whether the preview pane plays the selected channel.
    var previewEnabled = true {
        didSet {
            if !previewEnabled { Task { await hub.stopPreview() } } else { selectionChanged() }
        }
    }

    var selectedGroup: ChannelGroup? { groups.first { $0.id == selectedGroupID } }
    var selectedChannel: ChannelListItem? { channels.first { $0.id == selectedChannelID } }

    private func updateVisibleChannels() {
        guard !searchText.trimmingCharacters(in: .whitespaces).isEmpty else {
            visibleChannels = channels
            return
        }
        let filter = nameFilter ?? ChannelNameFilter(channels)
        nameFilter = filter
        visibleChannels = filter.matching(searchText)
    }

    weak var state: AppState?
    @ObservationIgnored let environment: AppEnvironment
    @ObservationIgnored let catalog: LiveCatalog
    @ObservationIgnored let guide: GuideRepository
    @ObservationIgnored let library: LibraryRepository
    @ObservationIgnored let hub: PlayerHub
    /// `channels` made ready to filter, from the first thing typed until the list changes.
    @ObservationIgnored private var nameFilter: ChannelNameFilter?
    @ObservationIgnored private var observation: AnyDatabaseCancellable?
    @ObservationIgnored private var recentsObservation: AnyDatabaseCancellable?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var recentsTask: Task<Void, Never>?
    @ObservationIgnored private var channelTask: Task<Void, Never>?
    @ObservationIgnored private var groupTask: Task<Void, Never>?
    @ObservationIgnored private var pendingNowNext: Set<EPGRef> = []
    @ObservationIgnored private var nowNextTask: Task<Void, Never>?
    @ObservationIgnored private var nowNextLoadedAt: [EPGRef: Date] = [:]

    init(environment: AppEnvironment, catalog: LiveCatalog, guide: GuideRepository, library: LibraryRepository, hub: PlayerHub) {
        self.environment = environment
        self.catalog = catalog
        self.guide = guide
        self.library = library
        self.hub = hub
    }

    @ObservationIgnored private var started = false

    /// For a second copy (Favorites → List), started when first shown.
    func startIfNeeded() {
        guard !started else { return }
        start()
    }

    func start() {
        started = true
        reloadGroups()
        // Reload when anything that affects the lists changes (sync, edits, matching).
        observation = catalog.observeListChanges { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.scheduleReload() }
            }
        }
        // Watching a channel only changes Recently Watched, so only that list reloads.
        recentsObservation = catalog.observeRecentChanges { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.scheduleRecentsReload() }
            }
        }
        // Programme data changes after guide imports: refresh now/next.
        guideObservation = catalog.observeGuideChanges { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.scheduleNowNextReload() }
            }
        }
    }

    @ObservationIgnored private var guideObservation: AnyDatabaseCancellable?
    @ObservationIgnored private var guideTask: Task<Void, Never>?

    /// A guide import arrives in many pieces: once they stop, asks again for the channels seen most
    /// recently. (Without this, channels listed before the first import went on showing no programme.)
    private func scheduleNowNextReload() {
        guideTask?.cancel()
        guideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            let recent = nowNextLoadedAt.sorted { $0.value > $1.value }.prefix(300).map(\.key)
            nowNextLoadedAt.removeAll()
            for ref in recent { needNowNext(for: ref) }
        }
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.libraryVersion += 1
            self?.reloadGroups()
        }
    }

    private func scheduleRecentsReload() {
        recentsTask?.cancel()
        recentsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            recentsVersion += 1
            if selectedGroup?.kind == .recents { reloadChannels() }
        }
    }

    func reloadGroups() {
        let catalog = self.catalog
        let filter = self.filter
        let includeHidden = showHidden
        groupTask?.cancel()
        groupTask = Task {
            guard let loaded = try? await catalog.groups(filter: filter, includeHidden: includeHidden), !Task.isCancelled else { return }
            groups = loaded
            if selectedGroupID == nil || !loaded.contains(where: { $0.id == selectedGroupID }) {
                selectedGroupID = "all"
            }
            reloadChannels()
        }
    }

    func reloadChannels() {
        guard let group = selectedGroup else {
            channels = []
            return
        }
        channelTask?.cancel()
        isLoading = channels.isEmpty
        let catalog = self.catalog
        let filter = self.filter
        let includeHidden = showHidden
        channelTask = Task {
            let loaded = (try? await catalog.channels(in: group, filter: filter, includeHidden: includeHidden)) ?? []
            guard !Task.isCancelled else { return }
            channels = loaded
            isLoading = false
            if let selected = selectedChannelID, !loaded.contains(where: { $0.id == selected }) {
                selectedChannelID = nil
            }
        }
    }

    // MARK: Now / next

    /// Called by rows as they appear; requests are batched.
    func needNowNext(for ref: EPGRef?) {
        guard let ref else { return }
        if let loaded = nowNextLoadedAt[ref], Date().timeIntervalSince(loaded) < 60,
           (nowNext[ref]?.now?.stop ?? .distantFuture) > Date() {
            return
        }
        pendingNowNext.insert(ref)
        guard nowNextTask == nil else { return }
        nowNextTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            await self?.flushNowNext()
        }
    }

    private func flushNowNext() async {
        let refs = Array(pendingNowNext)
        pendingNowNext.removeAll()
        nowNextTask = nil
        guard !refs.isEmpty, let result = try? await guide.nowNext(for: refs) else { return }
        let now = Date()
        for ref in refs {
            nowNext[ref] = result[ref] ?? NowNext(now: nil, next: nil)
            nowNextLoadedAt[ref] = now
        }
    }

    // MARK: Selection and preview

    private func selectionChanged() {
        guard previewEnabled, let channel = selectedChannel,
              state?.isPlayerPresented != true,
              let item = try? environment.items.liveItem(providerID: channel.providerID, streamID: channel.streamID)
        else { return }
        hub.playPreview(item)
    }

    func watchSelected() {
        guard let channel = selectedChannel else { return }
        state?.watch(channel, in: visibleChannels)
    }

    func watch(_ channel: ChannelListItem) {
        selectedChannelID = channel.id
        state?.watch(channel, in: visibleChannels)
    }

    // MARK: Management

    func toggleFavorite(_ channel: ChannelListItem) {
        Task { try? await library.toggleFavorite(channel) }
    }

    func removeRecent(_ channel: ChannelListItem) {
        Task { try? await library.removeRecent(channel) }
    }

    func setHidden(_ hidden: Bool, _ channel: ChannelListItem) {
        Task { try? await library.setHidden(hidden, channel: channel) }
    }

    func rename(_ channel: ChannelListItem, to name: String?) {
        Task { try? await library.rename(channel, to: name) }
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard let group = selectedGroup, searchText.isEmpty else { return }
        var reordered = channels
        reordered.move(fromOffsets: source, toOffset: destination)
        channels = reordered
        Task { try? await library.reorder(reordered, in: group) }
    }

    func moveGroups(fromOffsets source: IndexSet, toOffset destination: Int) {
        var reordered = groups
        reordered.move(fromOffsets: source, toOffset: destination)
        groups = reordered
        Task { try? await library.reorderGroups(reordered) }
    }

    func setHidden(_ hidden: Bool, group: ChannelGroup) {
        Task { try? await library.setHidden(hidden, group: group) }
    }

    func rename(_ group: ChannelGroup, to name: String?) {
        Task { try? await library.rename(group, to: name) }
    }

    /// Asks first: a group the user put together can't be brought back.
    func deleteGroup(_ group: ChannelGroup) {
        let alert = NSAlert()
        alert.messageText = "Delete “\(group.name)”?"
        alert.informativeText = "The channels in it stay in Lumio and in your other groups. You can't undo this."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task { try? await library.deleteGroup(group) }
    }

    func createGroup(named name: String, adding channel: ChannelListItem?) {
        Task {
            guard let group = try? await library.createGroup(named: name) else { return }
            if let channel { try? await library.add(channel, toGroup: group.id) }
        }
    }

    func add(_ channel: ChannelListItem, toGroup id: String) {
        Task { try? await library.add(channel, toGroup: id) }
    }

    func remove(_ channel: ChannelListItem, fromGroup group: ChannelGroup) {
        guard group.kind == .custom else { return }
        Task { try? await library.remove(channel, fromGroup: String(group.id.dropFirst("custom:".count))) }
    }

    func setEngine(_ engine: EngineKind?, format: StreamFormat?, for channel: ChannelListItem) {
        Task { try? await library.setEngine(engine, format: format, for: channel) }
    }

    /// Manual EPG match. Refreshes the matched provider's guide so the programmes get imported.
    func setEPG(_ guideChannel: EPGChannel?, for channel: ChannelListItem) {
        let sync = environment.sync
        Task {
            try? await library.setEPG(guideChannel, for: channel)
            if let provider = guideChannel?.providerID {
                Task.detached(priority: .utility) { await sync.refresh(provider, parts: .guide) }
            }
        }
    }

    /// Unlink a provider's channel from the merged channel, or link it into another one.
    func setLink(_ action: ChannelLinkOverride.Action?, providerID: ProviderID, streamID: Int, target: String? = nil) {
        let store = environment.logicalChannels
        Task.detached {
            let override = action.map { ChannelLinkOverride(providerID: providerID, streamID: streamID, action: $0, targetLogicalChannelID: target) }
            try? store.setOverride(override, providerID: providerID, streamID: streamID)
        }
    }

    func sources(of channel: ChannelListItem) -> [Channel] {
        (try? environment.logicalChannels.sources(of: channel.id)) ?? []
    }

    func providerName(_ id: ProviderID) -> String {
        state?.providers.providers.first { $0.id == id }?.name ?? id.rawValue
    }
}
