#if DEBUG
import AppKit
import SwiftUI
import IPTVCore
import IPTVPlayback

/// Development-only end-to-end check of the real app against the stream harness. Launch with:
///
///   "…/Lumio.app/Contents/MacOS/Lumio" -databaseName smoke -smokeTest http://127.0.0.1:8098
///
/// Prints `SMOKE` lines and saves window snapshots, then quits. Uses a separate database.
@MainActor
public enum SmokeTest {
    public static func runIfRequested(state: AppState) {
        if UserDefaults.standard.integer(forKey: "soakMinutes") > 0, let base = UserDefaults.standard.string(forKey: "smokeTest"),
           let url = URL(string: base) {
            Task { @MainActor in
                await soak(state: state, harness: url, minutes: UserDefaults.standard.integer(forKey: "soakMinutes"),
                           tiles: UserDefaults.standard.integer(forKey: "soakTiles"))
                exit(0)
            }
            return
        }
        if let base = UserDefaults.standard.string(forKey: "layoutTest"), let url = URL(string: base) {
            Task { @MainActor in
                await layout(state: state, harness: url)
                exit(0)
            }
            return
        }
        // `-playProbe URL -probeChannel N -probeSeconds S`: play one harness channel full screen and
        // log buffering, frame drops and decoding every two seconds.
        if let base = UserDefaults.standard.string(forKey: "playProbe"), let url = URL(string: base) {
            Task { @MainActor in
                await playProbe(state: state, harness: url)
                exit(0)
            }
            return
        }
        // `-guideClipTest YES` (with IPTV_DEV_SEED=1): scroll the guide and check nothing it draws
        // shows outside its own area.
        if UserDefaults.standard.bool(forKey: "guideClipTest") {
            Task { @MainActor in
                await guideClip(state: state)
                exit(0)
            }
            return
        }
        // `-menuTest YES`: only the menu bar's part of the smoke test (a few seconds, no harness).
        if UserDefaults.standard.bool(forKey: "menuTest") {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                NSApp.activate(ignoringOtherApps: true)
                await menus(state: state, t: { "menus" })
                exit(0)
            }
            return
        }
        if UserDefaults.standard.bool(forKey: "perfTest") {
            Task { @MainActor in
                await perf(state: state)
                exit(0)
            }
            return
        }
        // `-openSection settings` (any sidebar section): open on that section.
        if let section = UserDefaults.standard.string(forKey: "openSection").flatMap(SidebarItem.init(rawValue:)) {
            state.section = section
        }
        // `-snapshotAfter SECONDS`: saves the whole window, toolbar included, as smoke-window.png.
        let delay = UserDefaults.standard.double(forKey: "snapshotAfter")
        if delay > 0 {
            Task { @MainActor in
                // `-windowWidth W -windowHeight H`, and `-selectRow N`: the size to take it at, and the
                // Live TV channel to have selected.
                let width = UserDefaults.standard.double(forKey: "windowWidth"), height = UserDefaults.standard.double(forKey: "windowHeight")
                if width > 0, height > 0 {
                    NSApp.windows.first { $0.isVisible && $0.frame.width > 400 }?.setContentSize(NSSize(width: width, height: height))
                }
                try? await Task.sleep(for: .seconds(delay / 2))
                let row = UserDefaults.standard.integer(forKey: "selectRow")
                if row > 0, state.live.channels.indices.contains(row - 1) { state.live.selectedChannelID = state.live.channels[row - 1].id }
                // `-guideOverlay YES`: play that channel, with the guide over it.
                if UserDefaults.standard.bool(forKey: "guideOverlay") {
                    state.live.watchSelected()
                    state.showGuideOverlay = true
                }
                // `-scrollTo N`: scroll the page down that far first.
                let scroll = UserDefaults.standard.double(forKey: "scrollTo")
                if scroll > 0, let content = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 })?.contentView {
                    @MainActor func scrollViews(in view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews) }
                    let tallest = scrollViews(in: content).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
                    tallest?.contentView.scroll(to: NSPoint(x: 0, y: scroll))
                }
                try? await Task.sleep(for: .seconds(delay / 2))
                snapshot("window", includingToolbar: true)
                // As the window server draws it (materials included); an app may capture its
                // own windows without screen-recording permission.
                if let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 }),
                   let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .bestResolution]) {
                    save(NSBitmapImageRep(cgImage: image), to: FileManager.default.temporaryDirectory.appendingPathComponent("smoke-screen.png"))
                    // `-visit "630,520 channel:3 star:3 find:golden settings"`: then click there in the
                    // window (from its top left), pick that row of the channel list (lists ignore
                    // clicks while another app is in front), star that channel, search, or open that
                    // section, with a picture after each (smoke-visit-1…).
                    for (index, step) in (UserDefaults.standard.string(forKey: "visit") ?? "").split(separator: " ").enumerated() {
                        if let section = SidebarItem(rawValue: String(step)) {
                            state.section = section
                        } else if let text = step.wholeMatch(of: /find:(.*)/)?.1 {
                            state.searchText = String(text)
                        } else if let row = step.wholeMatch(of: /channel:(\d+)/).flatMap({ Int($0.1) }) {
                            pick(row: row, in: window)
                        } else if let row = step.wholeMatch(of: /star:(\d+)/).flatMap({ Int($0.1) }), state.live.channels.indices.contains(row) {
                            state.live.toggleFavorite(state.live.channels[row])
                        } else {
                            click(step, in: window)
                        }
                        try? await Task.sleep(for: .seconds(2.5))
                        guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .nominalResolution]) else { continue }
                        save(NSBitmapImageRep(cgImage: image), to: FileManager.default.temporaryDirectory.appendingPathComponent("smoke-visit-\(index + 1).png"))
                    }
                    log("visit done")
                }
            }
        }
        // `-harness URL`: add the harness as a provider and sync it, then leave the app for manual use.
        if let base = UserDefaults.standard.string(forKey: "harness"), let url = URL(string: base) {
            Task { @MainActor in
                let service = state.environment.providers
                if let provider = try? await service.addProvider(
                    name: "Harness", serverURL: url.absoluteString, credentials: ProviderCredentials(username: "test", password: "test")) {
                    await state.environment.sync.refresh(provider.id)
                }
            }
            return
        }
        guard let base = UserDefaults.standard.string(forKey: "smokeTest"), let url = URL(string: base) else { return }
        Task { @MainActor in
            await run(state: state, harness: url)
            exit(0)
        }
    }

    private static func playProbe(state: AppState, harness: URL) async {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        let service = state.environment.providers
        var provider = (try? service.repository.all())?.first { $0.serverURL.port == harness.port }
        if provider == nil {
            provider = try? await service.addProvider(name: "Harness", serverURL: harness.absoluteString,
                                                      credentials: ProviderCredentials(username: "test", password: "test"))
        }
        guard let provider else { return log("FAIL could not add provider") }
        await state.environment.sync.refresh(provider.id, parts: [.account, .live])
        _ = try? state.environment.logicalChannels.rebuild()
        let streamID = UserDefaults.standard.integer(forKey: "probeChannel")
        let seconds = max(10, UserDefaults.standard.integer(forKey: "probeSeconds"))
        guard let channel = ((try? await state.liveCatalog.allChannels()) ?? []).first(where: { $0.streamID == streamID })
        else { return log("FAIL no channel \(streamID)") }
        let started = Date()
        state.watch(channel, in: [channel])
        var stalls = 0
        var last = state.hub.main.phase
        for _ in 0..<(seconds * 4) {
            try? await Task.sleep(for: .milliseconds(500))
            let phase = state.hub.main.phase
            if phase != last, phase != .playing, last == .playing { stalls += 1 }
            last = phase
            let elapsed = Date().timeIntervalSince(started)
            guard Int(elapsed * 2) % 4 == 0, let m = state.hub.main.metrics else { continue }
            log(String(format: "%5.1fs %@ phase=%@ buffer=%.1fs drops=%d fps=%.1f %@ %dx%d hw=%@ kbps=%.0f",
                       elapsed, channel.name, "\(phase)", m.bufferSeconds ?? -1, m.droppedFrames ?? -1, m.fps ?? -1,
                       m.videoCodec ?? "-", m.width ?? 0, m.height ?? 0, m.hardwareDecoder ?? "-", m.bitrateKbps ?? -1))
        }
        log("probe done: \(channel.name) stalls=\(stalls) drops=\(state.hub.main.metrics?.droppedFrames ?? -1)")
        state.closePlayer()
        try? await Task.sleep(for: .seconds(1))
    }

    /// Does something to the window and returns the longest time the main player's picture stood still in
    /// the five seconds after it.
    private static func longestFreeze(after change: () -> Void) async -> Double {
        guard let mpv = activeState?.hub.main.engine as? MPVEngine else { return .infinity }
        change()
        let started = Date()
        var last = mpv.debugProperty("time-pos"), movedAt = started, longest = 0.0
        while Date().timeIntervalSince(started) < 5 {
            try? await Task.sleep(for: .milliseconds(40))
            let position = mpv.debugProperty("time-pos")
            if position != last { (last, movedAt) = (position, Date()) }
            longest = max(longest, Date().timeIntervalSince(movedAt))
        }
        return longest
    }

    private static func guideClip(state: AppState) async {
        // The guide grid alone, on a plain red background: after scrolling, nothing but red may
        // show above or below it.
        let channels = (try? await state.liveCatalog.allChannels()) ?? []
        guard channels.count > 50 else { return log("FAIL needs IPTV_DEV_SEED=1 (got \(channels.count) channels)") }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.red.cgColor
        window.contentView = root
        let container = GuideContainerView(frame: NSRect(x: 0, y: 150, width: 900, height: 400))
        root.addSubview(container)
        container.layoutSubtreeIfNeeded()
        container.grid.channels = channels
        window.orderFront(nil)
        try? await Task.sleep(for: .milliseconds(300))
        func strayPixels() -> Int {
            guard let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) else { return -1 }
            root.cacheDisplay(in: root.bounds, to: rep)
            let scale = CGFloat(rep.pixelsWide) / root.bounds.width
            guard let background = rep.colorAt(x: 2, y: 2) else { return -1 }
            var stray = 0
            for y in Array(stride(from: 100, to: 149, by: 4)) + Array(stride(from: 551, to: 650, by: 4)) {
                for x in stride(from: 10, to: 890, by: 20) {
                    guard let color = rep.colorAt(x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale)) else { continue }
                    if color != background { stray += 1 }
                }
            }
            return stray
        }
        let clip = container.scrollView.contentView
        for y in [0.0, 1003.0, 2021.0, 3517.0] {
            clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: y))
            container.scrollView.reflectScrolledClipView(clip)
            container.grid.display()
            try? await Task.sleep(for: .milliseconds(300))
            let stray = strayPixels()
            log("\(stray == 0 ? "" : "FAIL ")guide scrolled to \(Int(y)): \(stray) pixels drawn outside the guide")
        }
        if let rep = root.bitmapImageRepForCachingDisplay(in: root.bounds) {
            root.cacheDisplay(in: root.bounds, to: rep)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("smoke-12-guide-clip.png")
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
            log("snapshot \(url.path)")
        }
        window.close()
    }

    /// Logos load from the provider; oversized images and local files are refused.
    private static func imageSafety(state: AppState, harness: URL, t: () -> String) async {
        let channels = (try? await state.liveCatalog.allChannels()) ?? []
        guard let logo = channels.compactMap(\.logoURL).first else { return log("\(t()) FAIL no channel logos") }
        let loaded = await ImageCache.shared.image(for: logo, maxPixelSize: 128)
        let started = Date()
        let huge = await ImageCache.shared.image(for: harness.appendingPathComponent("huge.png"))
        let hugeTime = Date().timeIntervalSince(started)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("smoke-logo.png")
        if let data = try? Data(contentsOf: logo) { try? data.write(to: file) }
        let local = await ImageCache.shared.image(for: file)
        let ok = loaded != nil && huge == nil && local == nil
        log("\(t()) \(ok ? "" : "FAIL ")images: logo loaded=\(loaded != nil) 40 MB image refused=\(huge == nil) in \(String(format: "%.2f", hugeTime))s local file refused=\(local == nil)")
    }

    /// The guide overlay and stream info close with the keyboard even while the guide has focus.
    private static func overlaysClose(state: AppState, t: () -> String) async {
        func press(_ key: String, code: UInt16) {
            guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible),
                  let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: key,
                                               charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)
            else { return }
            window.sendEvent(event)
        }
        for (name, key, code) in [("Esc", "\u{1b}", UInt16(53)), ("G", "g", UInt16(5))] {
            state.showGuideOverlay = true
            try? await Task.sleep(for: .seconds(1.2))
            // As after clicking into it: the guide grid has keyboard focus.
            let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible)
            let grid = window?.contentView.flatMap { find(GuideGridView.self, in: $0) }
            if let grid { window?.makeFirstResponder(grid) }
            press(key, code: code)
            try? await Task.sleep(for: .milliseconds(500))
            log("\(t()) \(state.showGuideOverlay ? "FAIL " : "")guide overlay closes with \(name) while focused (grid found: \(grid != nil))")
            state.showGuideOverlay = false
        }
        try? await Task.sleep(for: .milliseconds(500))
        state.showDiagnostics = true
        try? await Task.sleep(for: .milliseconds(400))
        press("\u{1b}", code: 53)
        try? await Task.sleep(for: .milliseconds(400))
        log("\(t()) \(state.showDiagnostics || !state.isPlayerPresented ? "FAIL " : "")stream info closes with Esc and the player stays open")
        state.showDiagnostics = false
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews { if let match = find(type, in: subview) { return match } }
        return nil
    }

    private static func log(_ text: String) {
        print("SMOKE \(text)")
        fflush(stdout)
    }

    private static var activeState: AppState?

    private static func run(state: AppState, harness: URL) async {
        activeState = state
        let started = Date()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        func t() -> String { String(format: "%5.1fs", Date().timeIntervalSince(started)) }
        try? await Task.sleep(for: .seconds(1))
        log("\(t()) \(state.section == .recents ? "" : "FAIL ")opens on \(state.section.rawValue)")
        // The sidebar's search box is the window's first text field; keys are for the page, not for it.
        let typing = NSApp.windows.contains { $0.firstResponder is NSText }
        log("\(t()) \(typing ? "FAIL " : "")search box has the keyboard at launch=\(typing)")

        // 1. Provider
        let service = state.environment.providers
        var provider = (try? service.repository.all())?.first { $0.serverURL.port == harness.port }
        if provider == nil {
            provider = try? await service.addProvider(name: "Harness", serverURL: harness.absoluteString,
                                                      credentials: ProviderCredentials(username: "test", password: "test"))
        }
        guard let provider else { return log("FAIL could not add provider") }
        let report = await state.environment.sync.refresh(provider.id)
        log("\(t()) sync error=\(report.error ?? "none") live=\(report.live.map { "\($0.inserted + $0.unchanged + $0.updated)" } ?? "-") guide=\(report.guide?.programmesStored ?? -1)")
        await state.environment.connections.setLimit((try? service.repository.provider(id: provider.id))?.maxConnections, for: provider.id)

        // 2. Live TV list and preview
        state.section = .liveTV
        state.live.reloadGroups()
        try? await Task.sleep(for: .seconds(1.5))
        log("\(t()) groups=\(state.live.groups.map(\.name)) channels=\(state.live.channels.map(\.name))")
        guard let first = state.live.channels.first else { return log("FAIL no channels") }
        state.live.selectedChannelID = first.id
        _ = await waitFor(8) { state.hub.preview.phase == .playing }
        log("\(t()) preview phase=\(state.hub.preview.phase) engine=\(state.hub.preview.plan?.description ?? "-")")
        try? await Task.sleep(for: .seconds(1))
        snapshot("1-live-tv")

        log("\(t()) \(state.screen.isKeepingOn ? "FAIL " : "")preview keeps the screen on=\(state.screen.isKeepingOn)")

        // 3. Full screen, first-frame time
        let watchStart = Date()
        state.watch(first, in: state.live.channels)
        _ = await waitFor(10) { state.hub.main.phase == .playing }
        log("\(t()) main phase=\(state.hub.main.phase) firstFrame=\(String(format: "%.2f", Date().timeIntervalSince(watchStart)))s preview=\(state.hub.preview.phase)")
        snapshot("2-player-controls") // the controls are still up from opening the player
        try? await Task.sleep(for: .seconds(2))
        state.showDiagnostics = true
        try? await Task.sleep(for: .seconds(1))
        log("\(t()) metrics=\(state.hub.main.metrics.map { "\($0.videoCodec ?? "-") \($0.width ?? 0)x\($0.height ?? 0) hw=\($0.hardwareDecoder ?? "-") drops=\($0.droppedFrames ?? -1)" } ?? "-")")
        snapshot("2-player")
        state.showDiagnostics = false
        log("\(t()) banner badges: \(StreamBadges.labels(state.hub.main.metrics))")
        await overlaysClose(state: state, t: t)

        // Full screen: the video surface should cover the screen and mpv should draw at its size.
        log("\(t()) windowed \(videoGeometry())")
        let playerWindow = NSApp.windows.first { $0.isVisible && $0.frame.width > 400 }
        var freeze = await longestFreeze { playerWindow?.toggleFullScreen(nil) }
        log("\(t()) fullscreen \(videoGeometry())")
        log("\(t()) \(freeze < 1 ? "" : "FAIL ")picture still for \(String(format: "%.2f", freeze))s going to full screen")
        freeze = await longestFreeze { playerWindow?.toggleFullScreen(nil) }
        log("\(t()) restored \(videoGeometry())")
        log("\(t()) \(freeze < 1 ? "" : "FAIL ")picture still for \(String(format: "%.2f", freeze))s leaving full screen")
        // The narrowest window allowed: the player must still fit it exactly.
        if let playerWindow {
            var frame = playerWindow.frame
            frame.size = playerWindow.minSize
            playerWindow.setFrame(frame, display: true)
            try? await Task.sleep(for: .seconds(1))
            log("\(t()) resized \(videoGeometry())")
        }

        // 4. Zapping: rapid down-presses should open only the final channel.
        for _ in 0..<5 {
            state.zap(by: 1)
            try? await Task.sleep(for: .milliseconds(80))
        }
        _ = await waitFor(10) { state.hub.main.phase == .playing }
        let harnessState = await control(harness, "state")
        log("\(t()) after zapping: channel=\(state.currentChannel?.name ?? "-") phase=\(state.hub.main.phase) harness=\(harnessState)")
        state.lastChannel()
        _ = await waitFor(10) { state.hub.main.phase == .playing }
        log("\(t()) last channel: \(state.currentChannel?.name ?? "-")")

        // 5. Stall → reconnect → recover
        _ = await control(harness, "stall")
        let recovering = await waitFor(25) { state.hub.main.phase.isRecovering }
        log("\(t()) stall detected=\(recovering) phase=\(state.hub.main.phase)")
        _ = await control(harness, "normal")
        let recovered = await waitFor(20) { state.hub.main.phase == .playing }
        log("\(t()) recovered=\(recovered) reconnects=\(state.hub.main.reconnectCount)")
        await screenStaysOn(state: state, t: t)

        // 6. Guide
        state.closePlayer()
        try? await Task.sleep(for: .seconds(1))
        UserDefaults.standard.set(ChannelLayout.guide.rawValue, forKey: "liveTVLayout")
        state.section = .liveTV
        try? await Task.sleep(for: .seconds(2.5))
        snapshot("3-guide")
        log("\(t()) \(findGrid(in: NSApp.windows) == nil ? "FAIL " : "")Live TV guide view shows the grid")
        UserDefaults.standard.set(ChannelLayout.list.rawValue, forKey: "liveTVLayout")
        try? await Task.sleep(for: .seconds(1))

        // 7. Multiview: opened from the player, over the whole window; four tiles.
        let sectionBefore = state.section
        func chrome() -> String {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 }) else { return "no window" }
            return "toolbar=\(window.toolbar?.isVisible ?? false) title=\(window.titleVisibility.rawValue) transparent=\(window.titlebarAppearsTransparent) buttons=\(window.standardWindowButton(.closeButton)?.alphaValue ?? -1)"
        }
        let chromeBefore = chrome()
        state.watch(first, in: state.live.channels)
        _ = await waitFor(10) { state.hub.main.phase == .playing }
        state.startMultiview(with: first)
        try? await Task.sleep(for: .seconds(1))
        log("\(t()) \(state.isMultiviewPresented && !state.isPlayerPresented && state.section == sectionBefore ? "" : "FAIL ")multiview opened from the player (section stays \(state.section.rawValue))")
        let others = state.live.channels.filter { $0.id != first.id }
        for (index, channel) in others.prefix(3).enumerated() {
            state.multiview.setChannel(channel, forTile: index + 1)
            try? await Task.sleep(for: .milliseconds(300))
        }
        _ = await waitFor(12) { state.multiview.visibleTiles.filter { $0.channel != nil }.allSatisfy { $0.controller.phase == .playing } }
        let tiles = state.multiview.visibleTiles.map { "\($0.channel?.name ?? "empty"):\($0.controller.phase):\($0.assignedProvider?.rawValue.prefix(6) ?? "-")" }
        log("\(t()) after closing player: \(videoGeometry().components(separatedBy: " video=")[0])")
        log("\(t()) multiview tiles=\(tiles) warning=\(state.multiview.warning ?? "none") harness=\(await control(harness, "state"))")
        try? await Task.sleep(for: .seconds(1))
        snapshot("4-multiview")
        // The channel keys are for the player; it mustn't start behind the tiles.
        state.zap(by: 1)
        state.lastChannel()
        try? await Task.sleep(for: .seconds(1))
        log("\(t()) \(state.hub.main.phase == .idle && !state.isPlayerPresented ? "" : "FAIL ")channel keys in multiview: main=\(state.hub.main.phase)")
        let bufferBefore = state.hub.main.settings.buffer
        try? state.environment.settings.set(BufferPreset.large, for: .bufferPreset)
        state.hub.reloadSettings()
        let tileBuffers = Set(state.multiview.tiles.map(\.controller.settings.buffer))
        log("\(t()) \(tileBuffers == [.large] ? "" : "FAIL ")a changed setting reaches the tiles: \(tileBuffers.map(\.rawValue))")
        try? state.environment.settings.set(bufferBefore, for: .bufferPreset)
        state.hub.reloadSettings()

        // Double-clicking a tile goes back to the full-window player on that channel. Every
        // connection is in use here, so the tiles must close before the player opens its stream.
        let refusedBefore = await refusedCount(harness)
        let switchStart = Date()
        state.watchFromMultiview(first)
        let backToPlayer = await waitFor(10) { state.hub.main.phase == .playing }
        let refused = await refusedCount(harness) - refusedBefore
        let tilesActive = state.multiview.tiles.filter { $0.controller.phase != .idle }.count
        let overlays = !state.isMultiviewPresented && state.isPlayerPresented
        log("\(t()) \(backToPlayer && refused == 0 && tilesActive == 0 && overlays ? "" : "FAIL ")tile → player: multiviewShown=\(state.isMultiviewPresented) playerShown=\(state.isPlayerPresented) main=\(state.hub.main.phase) in \(String(format: "%.2f", Date().timeIntervalSince(switchStart)))s tilesActive=\(tilesActive) refusedByProvider=\(refused) leases=\(await state.environment.connections.totalInUse)")
        state.closePlayer()
        try? await Task.sleep(for: .seconds(1.5))
        let inUse = await state.environment.connections.totalInUse
        log("\(t()) after stopping multiview: leases=\(inUse) harness=\(await control(harness, "state"))")
        log("\(t()) \(chrome() == chromeBefore ? "" : "FAIL ")window as it was before the player: \(chrome()) (before: \(chromeBefore))")

        // Closed right after opening, while the preview is still letting go of its connection.
        if let item = try? state.environment.items.liveItem(providerID: first.providerID, streamID: first.streamID) {
            state.hub.playPreview(item)
            _ = await waitFor(8) { state.hub.preview.phase == .playing }
        }
        state.watch(first)
        try? await Task.sleep(for: .milliseconds(20))
        state.closePlayer()
        try? await Task.sleep(for: .seconds(3))
        log("\(t()) \(state.hub.main.phase == .idle ? "" : "FAIL ")opened and closed at once: main=\(state.hub.main.phase)")

        await imageSafety(state: state, harness: harness, t: t)
        await vod(state: state, providerID: provider.id, t: t)
        await libraryPages(state: state, t: t)
        await watchingReloadsOnlyRecents(state: state, t: t)
        await regions(state: state, t: t)
        sidebarSections(state: state, t: t)
        await refreshAll(state: state, t: t)
        await settingsTabs(state: state, t: t)
        await menus(state: state, t: t)

        // Search and backup
        let searchStart = Date()
        let found = (try? await SearchRepository(database: state.environment.database).search("harness")) ?? SearchResults()
        log("\(t()) search 'harness': channels=\(found.channels.count) programmes=\(found.programmes.count) movies=\(found.movies.count) series=\(found.series.count) in \(Int(Date().timeIntervalSince(searchStart) * 1000)) ms")
        state.section = .search
        try? await Task.sleep(for: .seconds(1))
        snapshot("7-search")
        if let backup = try? await BackupService(database: state.environment.database).export() {
            let text = String(decoding: backup, as: UTF8.self)
            log("\(t()) backup \(backup.count) bytes, contains credentials=\(text.contains("\"password\"") || text.contains("test:test"))")
        }

        await serverLinks(state: state, providerID: provider.id, harness: harness, t: t)
        if let second = UserDefaults.standard.string(forKey: "smokeTestB").flatMap(URL.init(string:)) {
            await twoProviders(state: state, a: harness, b: second, t: t)
        }
        if let moved = UserDefaults.standard.string(forKey: "smokeTestMoved") {
            await panelMove(state: state, providerID: provider.id, to: moved, t: t)
        }
        // Settings → About → Acknowledgements, the short list and the full licence texts.
        snapshot(NoticesSheet(), "12-acknowledgements")
        snapshot(NoticesSheet(showingFullTexts: true), "12-acknowledgements-full")
        log("\(t()) done")
    }

    /// The seller's link in use dies: the next stream must switch to the backup link by itself.
    /// Then every link dies: Settings, the sidebar and Live TV must say so, and clear once one works.
    private static func serverLinks(state: AppState, providerID: ProviderID, harness: URL, t: () -> String) async {
        let service = state.environment.providers
        let dead = URL(string: "http://127.0.0.1:9")!
        guard let provider = try? service.repository.provider(id: providerID),
              let channel = state.live.channels.first else { return log("FAIL server links: no provider or channel") }
        try? await service.updateProvider(provider, servers: "\(dead.absoluteString)\n\(harness.absoluteString)")
        try? service.repository.setActive(dead, for: providerID)
        func active() -> URL? { try? service.repository.provider(id: providerID)?.serverURL }

        let started = Date()
        state.watch(channel, in: state.live.channels)
        let played = await waitFor(30) { state.hub.main.phase == .playing }
        let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
        let notice = state.hub.main.notice ?? "-"
        let links = (try? service.repository.links(for: providerID)) ?? []
        log("\(t()) \(played && active() == harness && links.first?.isDown == true ? "" : "FAIL ")dead link in use: playing=\(played) after \(seconds)s, now on link \(links.firstIndex { $0.url == active() }.map { $0 + 1 } ?? 0), notice=\(notice)")
        state.closePlayer()
        try? await Task.sleep(for: .seconds(1))

        try? await service.updateProvider(provider, servers: "\(dead.absoluteString)\nhttp://127.0.0.1:7")
        let outcome = await state.environment.servers.recheck(providerID)
        let flagged = await waitFor(3) { state.providers.unreachable.contains { $0.id == providerID } }
        log("\(t()) \(outcome == .allDown && flagged ? "" : "FAIL ")all links down: outcome=\(outcome) flagged=\(flagged)")
        state.section = .liveTV
        try? await Task.sleep(for: .seconds(1))
        snapshot("13-live-tv-links-down")
        UserDefaults.standard.set("providers", forKey: "settingsTab")
        state.section = .settings
        try? await Task.sleep(for: .seconds(1))
        snapshot("13-settings-links-down")
        if let current = try? service.repository.provider(id: providerID) {
            snapshot(ProviderEditorSheet(model: state.providers, provider: current), "13-editor-links")
        }

        try? await service.updateProvider(provider, servers: "\(dead.absoluteString)\n\(harness.absoluteString)")
        _ = await state.environment.servers.recheck(providerID)
        let cleared = await waitFor(3) { state.providers.unreachable.isEmpty }
        log("\(t()) \(cleared && active() == harness ? "" : "FAIL ")a link works again: cleared=\(cleared)")

        // The dead address has been down for two days: it's dead, and checks leave it alone.
        if var link = (try? service.repository.links(for: providerID))?.first(where: { $0.url == dead }) {
            link.downSince = Date().addingTimeInterval(-2 * 86_400)
            link.lastCheckedAt = Date()
            let aged = link
            try? await state.environment.database.writer.write { db in try aged.save(db) }
        }
        let markedDead = await waitFor(3) { state.providers.links[providerID]?.first?.isDead == true }
        let checkedAt = (try? service.repository.links(for: providerID))?.first?.lastCheckedAt
        _ = await state.environment.servers.recheck(providerID)
        let skipped = (try? service.repository.links(for: providerID))?.first?.lastCheckedAt == checkedAt
        log("\(t()) \(markedDead && skipped ? "" : "FAIL ")dead link: shown=\(markedDead) skipped by checks=\(skipped)")
        try? await Task.sleep(for: .seconds(1))
        snapshot("13-settings-dead-link")
        try? await service.updateProvider(provider, servers: harness.absoluteString)
        state.section = .liveTV
        try? await Task.sleep(for: .seconds(1))
    }

    /// The provider moves to another panel (start a harness with --renumber): favorites, recents
    /// and progress should follow the new IDs.
    private static func panelMove(state: AppState, providerID: ProviderID, to url: String, t: () -> String) async {
        let database = state.environment.database
        func rows(_ sql: String) -> [String] {
            (try? database.reader.read { try String.fetchAll($0, sql: sql, arguments: [providerID.rawValue]) }) ?? []
        }
        let channels = (try? state.environment.catalog.channels(providerID: providerID)) ?? []
        for channel in channels.prefix(2) {
            try? await state.library.setFavorite(true, kind: .channel, providerID: providerID, itemID: String(channel.streamID))
        }
        try? await state.library.setFavorite(true, kind: .movie, providerID: providerID, itemID: "900")
        try? await state.library.setFavorite(true, kind: .series, providerID: providerID, itemID: "950")
        try? await state.library.saveProgress(kind: .episode, providerID: providerID, itemID: "951", position: 30, duration: 120)
        let query = "SELECT itemKind || ':' || itemID FROM %@ WHERE providerID = ? ORDER BY itemKind, itemID"
        let before = (favorites: rows(String(format: query, "favorite")), recents: rows(String(format: query, "recentItem")),
                      progress: rows(String(format: query, "watchProgress")))
        log("\(t()) before panel move: favorites=\(before.favorites) recents=\(before.recents) progress=\(before.progress)")

        guard let provider = try? state.environment.providers.repository.provider(id: providerID) else { return }
        try? await state.environment.providers.updateProvider(provider, servers: url)
        let report = await state.environment.sync.refresh(providerID, parts: .catalog)
        let after = (favorites: rows(String(format: query, "favorite")), recents: rows(String(format: query, "recentItem")),
                     progress: rows(String(format: query, "watchProgress")))
        // Every entry moved by the harness's offset (500), none lost.
        func shifted(_ entries: [String]) -> [String] {
            entries.map { entry in
                let parts = entry.split(separator: ":", maxSplits: 1)
                return "\(parts[0]):\((Int(parts[1]) ?? 0) + 500)"
            }.sorted()
        }
        let ok = after.favorites.sorted() == shifted(before.favorites) && after.recents.sorted() == shifted(before.recents)
            && after.progress.sorted() == shifted(before.progress) && !before.favorites.isEmpty
        log("\(t()) \(ok ? "" : "FAIL ")after panel move: favorites=\(after.favorites) recents=\(after.recents) progress=\(after.progress) relinked live=\(report.live?.relinked ?? -1) movies=\(report.movies?.relinked ?? -1) series=\(report.series?.relinked ?? -1)")
        let shown = ((try? await state.liveCatalog.channels(in: ChannelGroup(id: "favorites", name: "Favorites", kind: .favorites))) ?? []).map(\.name)
        let continuing = ((try? await state.vod.recentlyWatched(.series)) ?? []).map(\.itemID)
        let channelFavorites = before.favorites.filter { $0.hasPrefix("channel:") }.count
        log("\(t()) \(shown.count == channelFavorites && !continuing.isEmpty ? "" : "FAIL ")favorites shown after move: \(shown); series recently watched: \(continuing)")
    }

    /// Movies and series: play, progress, Continue Watching, resume, episodes.
    private static func vod(state: AppState, providerID: ProviderID, t: () -> String) async {
        state.section = .movies
        try? await Task.sleep(for: .seconds(1.5))
        let movies = (try? await state.vod.items(.movie)) ?? []
        let series = (try? await state.vod.items(.series)) ?? []
        log("\(t()) VOD: movies=\(movies.map(\.displayName)) series=\(series.map(\.name))")
        snapshot("5-movies")
        guard let movie = movies.first,
              let item = try? state.environment.items.movieItem(providerID: providerID, streamID: movie.itemID) else { return log("FAIL no movie") }
        state.playVOD(item, kind: .movie, providerID: providerID, itemID: String(movie.itemID))
        _ = await waitFor(10) { state.hub.main.phase == .playing }
        state.hub.main.seek(to: 45)
        try? await Task.sleep(for: .seconds(13))
        let position = state.hub.main.metrics?.position ?? -1
        state.closePlayer()
        try? await Task.sleep(for: .seconds(1.5))
        let saved = try? await state.vod.progress(kind: .movie, providerID: providerID, itemID: String(movie.itemID))
        log("\(t()) movie played to \(Int(position))s; saved=\(Int(saved?.positionSeconds ?? -1))s of \(Int(saved?.durationSeconds ?? -1))s")

        // Resume picks up from the saved position.
        if let resume = try? state.environment.items.movieItem(providerID: providerID, streamID: movie.itemID, startPosition: saved?.positionSeconds) {
            state.playVOD(resume, kind: .movie, providerID: providerID, itemID: String(movie.itemID))
            _ = await waitFor(10) { state.hub.main.phase == .playing }
            try? await Task.sleep(for: .seconds(2))
            log("\(t()) resumed at \(Int(state.hub.main.metrics?.position ?? -1))s")
            await dragTimeBar(state: state, t: t)
            state.closePlayer()
            try? await Task.sleep(for: .seconds(1))
        }

        // Series: fetch episodes from the provider, play one.
        if let show = series.first, let provider = try? state.environment.providers.repository.provider(id: providerID),
           let source = try? state.environment.sources.source(for: provider),
           let details = try? await source.fetchSeriesDetails(seriesID: show.itemID) {
            try? state.environment.catalog.replaceSeriesDetails(details, providerID: providerID, seriesID: show.itemID)
            let next = try? await state.vod.nextEpisode(providerID: providerID, seriesID: show.itemID)
            log("\(t()) series \(show.name): \(details.episodes.count) episodes; next=\(next?.0.title ?? "-")")
            if let episode = next?.0, let playable = try? state.environment.items.episodeItem(providerID: providerID, episodeID: episode.episodeID) {
                state.playVOD(playable, kind: .episode, providerID: providerID, itemID: episode.episodeID)
                let ok = await waitFor(10) { state.hub.main.phase == .playing }
                log("\(t()) episode playing=\(ok) title=\(state.hub.main.item?.title ?? "-")")
                state.closePlayer()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        state.section = .series
        try? await Task.sleep(for: .seconds(1.5))
        snapshot("6-series")

        // Recently Watched rows: the movie (resumable) and the series' last episode.
        let recentMovies = (try? await state.vod.recentlyWatched(.movie)) ?? []
        let recentSeries = (try? await state.vod.recentlyWatched(.series)) ?? []
        let ok = recentMovies.first?.canResume == true && !recentSeries.isEmpty
        log("\(t()) \(ok ? "" : "FAIL ")recently watched: movies=\(recentMovies.map { "\($0.title)\($0.canResume ? " (resume)" : "")" }) series=\(recentSeries.map { "\($0.title) \($0.subtitle ?? "")" })")
        state.section = .movies
        try? await Task.sleep(for: .seconds(1.5))
        snapshot("5b-movies-recent")
    }

    /// Region switches (needs the harness started with --region-prefixes).
    private static func regions(state: AppState, t: () -> String) async {
        let found = (try? await state.library.regions()) ?? []
        // Without region names every group lands in "Other Groups", which isn't a region to test.
        guard found.contains(where: { !$0.isOther }) else { return log("\(t()) regions: none (start the harness with --region-prefixes)") }
        log("\(t()) regions: \(found.map { "\($0.code) (\($0.name)): \($0.liveGroups) live groups, seen as \($0.spellings) on \($0.providers)" })")
        let before = ((try? await state.liveCatalog.allChannels()) ?? []).map(\.name)
        let moviesBefore = ((try? await state.vod.items(.movie)) ?? []).count
        try? await state.library.setRegion("US", hidden: true)
        let moviesAfter = ((try? await state.vod.items(.movie)) ?? []).count
        log("\(t()) \(moviesAfter == moviesBefore ? "" : "FAIL ")region switches leave Movies alone: \(moviesBefore) → \(moviesAfter)")
        let groups = ((try? await state.liveCatalog.groups()) ?? []).filter { $0.kind == .category }.map(\.name)
        let after = ((try? await state.liveCatalog.allChannels()) ?? []).map(\.name)
        let ok = !groups.contains { $0.hasPrefix("US") } && after.count < before.count && !after.isEmpty
        log("\(t()) \(ok ? "" : "FAIL ")hid US: groups=\(groups) channels \(before.count) → \(after.count)")
        try? await Task.sleep(for: .seconds(1.5))
        let shown = state.live.groups.filter { $0.kind == .category }.map(\.name)
        log("\(t()) \(shown.contains { $0.hasPrefix("US") } ? "FAIL " : "")Live TV list after hiding US: \(shown)")
        // One group switched back on inside the hidden region, as Settings → Content does.
        if let single = ((try? await state.library.regionCategories()) ?? [:])["US"]?.first(where: { $0.kind == .live }) {
            try? await state.library.setCategory(single, shown: true)
            try? await Task.sleep(for: .seconds(1.5))
            let names = state.live.groups.filter { $0.kind == .category }.map(\.name)
            log("\(t()) \(names.contains(single.name) ? "" : "FAIL ")single group shown in hidden region: \(names)")
        }
        let other = ((try? await state.library.regions()) ?? []).first { $0.isOther }
        log("\(t()) other groups bucket: \(other.map { "\($0.categoryCount) categories, e.g. \($0.examples)" } ?? "none")")
        UserDefaults.standard.set("content", forKey: "settingsTab")
        UserDefaults.standard.set(["US"], forKey: "regionsExpanded")
        state.section = .settings
        try? await Task.sleep(for: .seconds(1.5))
        snapshot("10-settings-regions")
        UserDefaults.standard.removeObject(forKey: "regionsExpanded")
        try? await state.library.setRegion("US", hidden: false)
        UserDefaults.standard.set("providers", forKey: "settingsTab")
        let restored = ((try? await state.liveCatalog.allChannels()) ?? []).count
        log("\(t()) \(restored == before.count ? "" : "FAIL ")showed US again: \(restored) channels")
    }

    /// The screen stays on while the player plays, and may turn off when it's paused.
    private static func screenStaysOn(state: AppState, t: () -> String) async {
        let screen = state.screen, main = state.hub.main
        let grace = screen.grace
        screen.grace = .seconds(1)
        defer { screen.grace = grace }
        let playing = screen.isKeepingOn
        main.pause()
        let graceHeld = screen.isKeepingOn
        let paused = await waitFor(5) { !screen.isKeepingOn }
        main.resume()
        let resumed = await waitFor(5) { screen.isKeepingOn }
        // A pause shorter than the grace period never lets go.
        main.pause()
        try? await Task.sleep(for: .milliseconds(300))
        main.resume()
        try? await Task.sleep(for: .seconds(2))
        let ok = playing && graceHeld && paused && resumed && screen.isKeepingOn
        log("\(t()) \(ok ? "" : "FAIL ")screen kept on: playing=\(playing) let go when paused=\(paused) again when resumed=\(resumed) through a short pause=\(screen.isKeepingOn)")
    }

    /// Refresh All shows that it started at once, and says what it did when it's done.
    private static func refreshAll(state: AppState, t: () -> String) async {
        state.refreshAllProviders()
        try? await Task.sleep(for: .milliseconds(300))
        let started = state.providers.isSyncing
        let step = state.providers.syncDetail ?? state.providers.syncTitle
        for _ in 0..<300 where state.providers.notice == nil { try? await Task.sleep(for: .milliseconds(200)) }
        let notice = state.providers.notice
        log("\(t()) \(started && notice != nil ? "" : "FAIL ")refresh all: showed '\(step)', then '\(notice?.title ?? "nothing")': \(notice?.summary.text ?? "")")
    }

    /// Settings → General → Sidebar: a section switched off leaves the sidebar, the window moves off
    /// it, and it stays off after the setting is read again.
    private static func sidebarSections(state: AppState, t: () -> String) {
        state.section = .movies
        state.setSection(.movies, shown: false)
        state.setSection(.recents, shown: false)
        state.setSection(.settings, shown: false)
        let moved = state.section == .liveTV
        state.loadHiddenSections()
        let kept = state.hiddenSections == [.movies, .recents]
        state.setSection(.movies, shown: true)
        state.setSection(.recents, shown: true)
        let back = state.hiddenSections.isEmpty
        log("\(t()) \(moved && kept && back ? "" : "FAIL ")sidebar sections: moved off=\(moved) kept=\(kept) shown again=\(back)")
    }

    /// The menu bar: no shortcut twice, none of the system's own, the ones every Mac app has are
    /// there, and typing in the search box keeps its keys.
    private static func menus(state: AppState, t: () -> String) async {
        func items(_ menu: NSMenu) -> [NSMenuItem] {
            menu.update()
            return menu.items.flatMap { item in [item] + (item.submenu.map(items) ?? []) }
        }
        func shortcut(_ item: NSMenuItem) -> String {
            let flags = item.keyEquivalentModifierMask
            let isUpper = item.keyEquivalent != item.keyEquivalent.lowercased()
            return (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) || isUpper ? "⇧" : "")
                + (flags.contains(.command) ? "⌘" : "") + item.keyEquivalent.uppercased()
        }
        guard let bar = NSApp.mainMenu else { return log("FAIL \(t()) no menu bar") }
        let keyed = items(bar).filter { !$0.keyEquivalent.isEmpty && !$0.isAlternate && !$0.isHidden }
        let byShortcut = Dictionary(grouping: keyed, by: shortcut)
        let twice = byShortcut.filter { Set($0.value.map(\.title)).count > 1 }.map { "\($0.key): \($0.value.map(\.title))" }
        let taken = keyed.filter { ["⌥⌘D", "⌃⌘D"].contains(shortcut($0)) || (shortcut($0) == "⌥⌘M" && $0.title != "Minimize All") }.map(\.title)
        let missing = ["⌘,", "⌘F", "⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⇧⌘R"].filter { byShortcut[$0] == nil }
        log("\(twice.isEmpty && taken.isEmpty && missing.isEmpty ? "" : "FAIL ")\(t()) menu shortcuts: \(keyed.count), twice=\(twice) the system's=\(taken) missing=\(missing)")
        for menu in bar.items { log("menu \(menu.title): \((menu.submenu?.items ?? []).filter { !$0.isHidden }.map { $0.isSeparatorItem ? "–" : "\($0.title) \(shortcut($0))" })") }

        func press(_ characters: String, code: UInt16, _ flags: NSEvent.ModifierFlags = .command) {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: NSApp.keyWindow?.windowNumber ?? 0, context: nil, characters: characters,
                                               charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { return }
            _ = bar.performKeyEquivalent(with: event)
        }
        let window = { (title: String) in NSApp.windows.first { $0.title == title && $0.isVisible } }
        for (key, code, title) in [("g", UInt16(5), "Guide"), ("p", UInt16(35), "Player")] {
            press(key, code: code, [.command, .option])
            let opened = await waitFor(3) { window(title) != nil }
            window(title)?.close()
            log("\(opened ? "" : "FAIL ")\(t()) ⌥⌘\(key.uppercased()) opens the \(title) window=\(opened)")
        }
        // Typing goes to the app in front, so this part needs Lumio there (someone may be using the Mac).
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true }?.makeKeyAndOrderFront(nil)
        guard await waitFor(5, { NSApp.isActive && NSApp.keyWindow != nil }) else {
            return log("\(t()) skipped ⌘F and typing: another app is in front (active=\(NSApp.isActive) key window=\(NSApp.keyWindow?.title ?? "none"))")
        }
        press(",", code: 43)
        let settings = await waitFor(2) { state.section == .settings }
        press("2", code: 19)
        let live = await waitFor(2) { state.section == .liveTV }
        log("\(settings && live ? "" : "FAIL ")\(t()) ⌘, opens Settings=\(settings) ⌘2 opens Live TV=\(live)")
        // ⌘F and typing, from a page with the sidebar open and closed in turn.
        var lost: [String] = []
        for round in 1...6 {
            if round > 1 { press("2", code: 19); _ = await waitFor(2) { state.section == .liveTV } }
            if round.isMultiple(of: 2) {
                NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
                try? await Task.sleep(for: .seconds(0.8))
            }
            press("f", code: 3)
            let box = await waitFor(3) { state.section == .search && NSApp.keyWindow?.firstResponder is NSTextView }
            // (Nobody types within a tenth of a second of ⌘F.)
            try? await Task.sleep(for: .milliseconds(100))
            (NSApp.keyWindow?.firstResponder as? NSTextView)?.insertText("news", replacementRange: NSRange(location: NSNotFound, length: 0))
            if await waitFor(2, { state.searchText == "news" }) == false { lost.append("round \(round): active=\(NSApp.isActive) key window=\(NSApp.keyWindow?.title ?? "none") section=\(state.section) cursor in a box=\(box) search=\"\(state.searchText)\"") }
        }
        log("\(lost.isEmpty ? "" : "FAIL ")\(t()) ⌘F, then typing, 6 times: lost=\(lost)")
        let changes = state.channelChangeCount
        press("\u{8}", code: 51)
        let cleared = await waitFor(2) { state.searchText.isEmpty }
        let kept = state.channelChangeCount == changes && !state.isPlayerPresented
        log("\(cleared && kept ? "" : "FAIL ")\(t()) ⌘⌫ in the search box: cleared=\(cleared) channel kept=\(kept)")
    }

    /// General and Content, opened from tab names remembered before they were merged.
    private static func settingsTabs(state: AppState, t: () -> String) async {
        for (stored, tab) in [("backup", "general"), ("hidden", "content")] {
            UserDefaults.standard.set(stored, forKey: "settingsTab")
            state.section = .settings
            try? await Task.sleep(for: .seconds(1.5))
            snapshot("14-settings-\(tab)")
        }
        UserDefaults.standard.set("providers", forKey: "settingsTab")
        log("\(t()) settings tabs: general and content saved")
    }

    /// Watching a channel updates Recently Watched wherever it's shown, without reloading the other
    /// lists (slow with a big provider); and the filter field shows the matching channels.
    private static func watchingReloadsOnlyRecents(state: AppState, t: () -> String) async {
        let live = state.live, group = live.selectedGroupID
        let all = (try? await state.liveCatalog.allChannels()) ?? []
        guard let first = all.first, let last = all.last, first.id != last.id else { return log("FAIL watching needs 2 channels") }
        func watch(_ channel: ChannelListItem) async {
            try? await state.library.recordPlayed(providerID: channel.providerID, kind: .channel, itemID: String(channel.streamID))
        }
        try? await state.library.clearRecents([.channel])
        await watch(first)
        state.section = .recents
        let opened = await waitFor(5) { findGrid(in: NSApp.windows)?.channels.map(\.id) == [first.id] }
        live.selectedGroupID = "recents"
        _ = await waitFor(5) { live.channels.map(\.id) == [first.id] }
        try? await Task.sleep(for: .seconds(1)) // earlier changes settle
        let lists = live.libraryVersion
        await watch(last)
        let wanted = [last.id, first.id]
        let page = await waitFor(5) { findGrid(in: NSApp.windows)?.channels.map(\.id) == wanted }
        let list = await waitFor(5) { live.channels.map(\.id) == wanted }
        try? await Task.sleep(for: .seconds(1))
        let quiet = live.libraryVersion == lists
        log("\(t()) \(opened && page && list && quiet ? "" : "FAIL ")watching a channel: recents page=\(opened && page) recents group=\(list) other lists left alone=\(quiet)")

        live.selectedGroupID = "all"
        _ = await waitFor(5) { live.channels.count == all.count }
        live.searchText = last.name.lowercased()
        let found = live.visibleChannels.contains { $0.id == last.id } && live.visibleChannels.allSatisfy { $0.name.localizedCaseInsensitiveContains(last.name) }
        live.searchText = ""
        log("\(t()) \(found && live.visibleChannels == live.channels ? "" : "FAIL ")filter field finds \(last.name)")
        live.selectedGroupID = group
    }

    /// Recents and Favorites pages: newest first, removing, and drag-to-reorder.
    private static func libraryPages(state: AppState, t: () -> String) async {
        let all = (try? await state.liveCatalog.channels(in: ChannelGroup(id: "all", name: "All", kind: .all))) ?? []
        guard all.count >= 3 else { return log("FAIL library pages need 3 channels") }
        let three = Array(all.prefix(3))

        // Recents: watched A, B, C → listed C, B, A.
        try? await state.library.clearRecents([.channel])
        for channel in three {
            try? await state.library.recordPlayed(providerID: channel.providerID, kind: .channel, itemID: String(channel.streamID))
            try? await Task.sleep(for: .milliseconds(50))
        }
        let recents = GuideModel(state: state, scope: .recents)
        recents.reloadChannels()
        _ = await waitFor(5) { recents.loaded && recents.channels.count == 3 }
        let expected = three.reversed().map(\.name)
        log("\(t()) \(recents.channels.map(\.name) == expected ? "" : "FAIL ")recents order=\(recents.channels.map(\.name))")
        state.section = .recents
        try? await Task.sleep(for: .seconds(1.5))
        snapshot("8-recents")
        if let top = recents.channels.first {
            recents.removeFromList(top)
            var gone = false
            for _ in 0..<20 where !gone {
                try? await Task.sleep(for: .milliseconds(250))
                recents.reloadChannels()
                try? await Task.sleep(for: .milliseconds(100))
                gone = !recents.channels.contains { $0.id == top.id }
            }
            log("\(t()) \(gone && recents.channels.count == 2 ? "" : "FAIL ")removed \(top.name) from recents → \(recents.channels.map(\.name))")
        }

        // Favorites: start clean, add three, drag the first to the bottom.
        let favoritesGroup = ChannelGroup(id: "favorites", name: "Favorites", kind: .favorites)
        for channel in (try? await state.liveCatalog.channels(in: favoritesGroup)) ?? [] {
            _ = try? await state.library.toggleFavorite(channel)
        }
        for channel in three { _ = try? await state.library.toggleFavorite(channel) }
        let favorites = GuideModel(state: state, scope: .favorites)
        favorites.reloadChannels()
        _ = await waitFor(5) { favorites.loaded && favorites.channels.count == 3 }
        let before = favorites.channels.map(\.name)
        favorites.moveChannel(from: 0, to: 3)
        try? await Task.sleep(for: .milliseconds(600))
        let saved = ((try? await state.liveCatalog.channels(in: favoritesGroup)) ?? []).map(\.name)
        let wanted = Array(before.dropFirst()) + before.prefix(1)
        log("\(t()) \(saved == wanted ? "" : "FAIL ")favorites reordered \(before) → saved \(saved)")
        // Favorites opens as a guide until the user picks List, which is then remembered.
        UserDefaults.standard.removeObject(forKey: "favoritesLayout")
        state.section = .favorites
        try? await Task.sleep(for: .seconds(1.5))
        log("\(t()) \(findGrid(in: NSApp.windows) == nil ? "FAIL " : "")Favorites opens as a guide")
        snapshot("9-favorites")
        UserDefaults.standard.set(ChannelLayout.list.rawValue, forKey: "favoritesLayout")
        try? await Task.sleep(for: .seconds(1.5))
        let listed = state.favoritesList.channels.map(\.name)
        log("\(t()) \(findGrid(in: NSApp.windows) == nil && listed == wanted ? "" : "FAIL ")Favorites as a list: \(listed)")
        snapshot("9b-favorites-list")
        UserDefaults.standard.removeObject(forKey: "favoritesLayout")
    }

    /// Multiview capacity across providers and cross-provider failover.
    private static func twoProviders(state: AppState, a: URL, b: URL, t: () -> String) async {
        _ = await control(a, "maxconn?n=2")
        _ = await control(b, "maxconn?n=1")
        let service = state.environment.providers
        guard let providerA = (try? service.repository.all())?.first(where: { $0.serverURL.port == a.port }),
              let providerB = try? await service.addProvider(name: "Harness B", serverURL: b.absoluteString,
                                                             credentials: ProviderCredentials(username: "test", password: "test"))
        else { return log("FAIL could not add provider B") }
        await state.environment.sync.refresh(providerA.id, parts: .catalog)
        await state.environment.sync.refresh(providerB.id)
        log("\(t()) limits A=\(await state.environment.connections.limit(for: providerA.id)) B=\(await state.environment.connections.limit(for: providerB.id))")
        state.live.reloadGroups()
        try? await Task.sleep(for: .seconds(1.5))
        let channels = (try? await state.liveCatalog.allChannels()) ?? []
        log("\(t()) merged channels: \(channels.map { "\($0.name)[\($0.sourceProviders.count)]" })")

        // Three tiles over A (2 connections) + B (1 connection).
        state.startMultiview(with: channels.first)
        try? await Task.sleep(for: .seconds(1))
        for (index, channel) in channels.dropFirst().prefix(2).enumerated() {
            state.multiview.setChannel(channel, forTile: index + 1)
            try? await Task.sleep(for: .milliseconds(300))
        }
        _ = await waitFor(15) { state.multiview.visibleTiles.filter { $0.channel != nil }.allSatisfy { $0.controller.phase == .playing } }
        let name = { (id: ProviderID?) in id == providerA.id ? "A" : id == providerB.id ? "B" : "-" }
        let tiles = state.multiview.visibleTiles.filter { $0.channel != nil }.map { "\($0.channel!.name):\($0.controller.phase):\(name($0.assignedProvider))" }
        log("\(t()) 3 tiles over 2 providers: \(tiles) warning=\(state.multiview.warning ?? "none")")
        log("\(t()) harness A=\(await control(a, "state"))")
        log("\(t()) harness B=\(await control(b, "state"))")

        // A fourth channel can't fit: expect a clear warning.
        state.multiview.layout = 4
        if let extra = channels.first {
            state.multiview.setChannel(extra, forTile: 3)
            try? await Task.sleep(for: .seconds(2))
            log("\(t()) 4th tile warning: \(state.multiview.warning ?? "none")")
        }
        state.closeMultiview()
        try? await Task.sleep(for: .seconds(1))

        // Failover: A breaks while playing; the player should switch to B by itself.
        state.section = .liveTV
        guard let channel = channels.first else { return }
        state.watch(channel, in: channels)
        _ = await waitFor(10) { state.hub.main.phase == .playing }
        log("\(t()) playing \(channel.name) on \(name(state.hub.main.plan?.source.providerID))")
        _ = await control(a, "status?code=404")
        _ = await control(a, "drop")
        let traceStart = Date()
        var trace: [String] = []
        var last = ""
        var failedOver = false
        while Date().timeIntervalSince(traceStart) < 30 {
            let main = state.hub.main
            let now = "\(main.phase) \(main.plan.map { "\(name($0.source.providerID))/\($0.format?.rawValue ?? "")/\($0.engine.rawValue)" } ?? "-") [\(main.lastAttemptError?.prefix(60) ?? "")]"
            if now != last {
                trace.append(String(format: "%.1fs %@", Date().timeIntervalSince(traceStart), now))
                last = now
            }
            if main.phase == .playing && main.plan?.source.providerID == providerB.id { failedOver = true; break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        log("\(t()) failover trace: \(trace.joined(separator: " → "))")
        log("\(t()) failover to B=\(failedOver) notice=\(state.hub.main.notice ?? "-") reconnects=\(state.hub.main.reconnectCount)")
        _ = await control(a, "normal")
        state.closePlayer()
        try? await Task.sleep(for: .seconds(1.5))
        log("\(t()) leases after close=\(await state.environment.connections.totalInUse)")

        // Search groups results by provider, in priority order.
        let found = (try? await SearchRepository(database: state.environment.database).search("harness")) ?? SearchResults()
        let order = state.providers.providers.filter(\.isEnabled).map(\.id)
        let groups = found.grouped(by: order)
        let summary = groups.map { "\(state.live.providerName($0.provider)): \($0.results.channels.count) channels, \($0.results.movies.count) movies" }
        log("\(t()) \(groups.map(\.provider) == order ? "" : "FAIL ")search by provider: \(summary)")

        // Two providers spelling the same regions differently should still give one switch each.
        let regions = (try? await state.library.regions()) ?? []
        if regions.contains(where: { !$0.isOther }) {
            let uk = regions.first { $0.code == "UK" }, us = regions.first { $0.code == "US" }
            let merged = Set(uk?.spellings ?? []) == ["UK", "GB"] && Set(us?.spellings ?? []) == ["US", "NA"]
                && uk?.providers.count == 2 && us?.providers.count == 2
            log("\(t()) \(merged ? "" : "FAIL ")regions across providers: \(regions.map { "\($0.code) seen as \($0.spellings) on \($0.providers)" })")
            UserDefaults.standard.set("content", forKey: "settingsTab")
            state.section = .settings
            try? await Task.sleep(for: .seconds(1.5))
            snapshot("11-regions-two-providers")
            UserDefaults.standard.set("providers", forKey: "settingsTab")
        }
    }

    // MARK: Layout

    /// Visits every section at several window sizes (including the minimum) and reports anything
    /// laid out beyond the window's right or bottom edge. Scrolling content is ignored.
    private static func layout(state: AppState, harness: URL) async {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        try? await Task.sleep(for: .seconds(1))
        if let provider = try? await state.environment.providers.addProvider(
            name: "Harness", serverURL: harness.absoluteString, credentials: ProviderCredentials(username: "test", password: "test")) {
            await state.environment.sync.refresh(provider.id)
        }
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 }) else { return log("FAIL no window") }
        state.section = .liveTV
        state.live.reloadGroups()
        try? await Task.sleep(for: .seconds(1.5))
        state.live.selectedChannelID = state.live.channels.first?.id
        var failures = 0
        for size in [window.minSize, CGSize(width: 1100, height: 700), CGSize(width: 1400, height: 860)] {
            var frame = window.frame
            frame.size = size
            window.setFrame(frame, display: true)
            for section in SidebarItem.allCases {
                state.section = section
                try? await Task.sleep(for: .seconds(1.2))
                let (overflow, culprit) = overflow(in: window)
                if overflow > 1 { failures += 1 }
                if section == .liveTV { snapshot("layout-live-\(Int(window.frame.width))") }
                log("layout \(Int(window.frame.width))x\(Int(window.frame.height)) \(section.rawValue): " +
                    (overflow > 1 ? "OVERFLOW \(Int(overflow))pt (\(culprit))" : "ok"))
            }
            // The player with its controls up.
            if let channel = state.live.channels.first {
                state.watch(channel, in: state.live.channels)
                try? await Task.sleep(for: .seconds(2))
                let (overflow, culprit) = overflow(in: window)
                if overflow > 1 { failures += 1 }
                snapshot("layout-player-\(Int(window.frame.width))")
                log("layout \(Int(window.frame.width))x\(Int(window.frame.height)) player: " +
                    (overflow > 1 ? "OVERFLOW \(Int(overflow))pt (\(culprit))" : "ok"))
                state.closePlayer()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        state.section = .liveTV
        log("layout done, \(failures) overflowing")
    }

    private static func overflow(in window: NSWindow) -> (CGFloat, String) {
        guard let content = window.contentView else { return (0, "") }
        let limit = content.bounds
        var worst: (CGFloat, String) = (0, "")
        func visit(_ view: NSView) {
            guard !view.isHidden, view.alphaValue > 0 else { return }
            let frame = view.convert(view.bounds, to: content)
            let excess = max(frame.maxX - limit.maxX, limit.minX - frame.minX)
            if excess > worst.0 { worst = (excess, "\(type(of: view)) \(Int(frame.minX))…\(Int(frame.maxX))") }
            if view is NSClipView { return } // scrolled content may be larger than its viewport
            view.subviews.forEach(visit)
        }
        content.subviews.forEach(visit)
        return worst
    }

    // MARK: Soak

    /// Plays for a long time and logs memory every minute. `tiles` = 0 plays the main player; 2–4
    /// runs multiview.
    private static func soak(state: AppState, harness: URL, minutes: Int, tiles: Int) async {
        guard let provider = try? await state.environment.providers.addProvider(
            name: "Harness", serverURL: harness.absoluteString, credentials: ProviderCredentials(username: "test", password: "test"))
        else { return log("FAIL provider") }
        await state.environment.sync.refresh(provider.id, parts: [.account, .live])
        await state.environment.connections.setLimit(8, for: provider.id)
        let channels = (try? await state.liveCatalog.allChannels()) ?? []
        guard !channels.isEmpty else { return log("FAIL no channels") }
        let start = Date()
        if tiles == 0 {
            state.watch(channels[0], in: channels)
        } else {
            state.multiview.layout = max(2, min(4, tiles))
            state.startMultiview(with: channels[0])
            try? await Task.sleep(for: .seconds(1))
            for index in 1..<state.multiview.layout {
                state.multiview.setChannel(channels[index % channels.count], forTile: index)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        var first: UInt64?
        for minute in 0...minutes {
            if minute > 0 { try? await Task.sleep(for: .seconds(60)) }
            let rss = residentBytes()
            if minute == 2 { first = rss } // baseline after warm-up
            let controllers = tiles == 0 ? [state.hub.main] : state.multiview.visibleTiles.map(\.controller)
            let phases = controllers.map { "\($0.phase)".prefix(12) }.joined(separator: ",")
            let reconnects = controllers.map(\.reconnectCount).reduce(0, +)
            let drops = controllers.compactMap { $0.metrics?.droppedFrames }.reduce(0, +)
            log(String(format: "soak t=%3d min rss=%4d MB growth=%+d MB reconnects=%d drops=%d phases=%@",
                       minute, Int(rss / 1_048_576), first.map { Int((Int64(rss) - Int64($0)) / 1_048_576) } ?? 0,
                       reconnects, drops, phases))
        }
        log(String(format: "soak finished after %.1f h", Date().timeIntervalSince(start) / 3600))
    }

    private static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.resident_size : 0
    }

    // MARK: Performance

    /// Seeds a large synthetic library and measures list loading and guide drawing.
    private static func perf(state: AppState) async {
        if let appeared = RootView.firstAppearance {
            log("launch to first window content: \(String(format: "%.0f", appeared * 1000)) ms")
        }
        let channelCount = UserDefaults.standard.integer(forKey: "perfChannels") > 0 ? UserDefaults.standard.integer(forKey: "perfChannels") : 1500
        let seedStart = Date()
        let providerID = ProviderID.make()
        let start = Calendar.current.date(byAdding: .day, value: -1, to: Calendar.current.startOfDay(for: Date()))!
        do {
            try await state.environment.database.writer.write { db in
                try Provider(id: providerID, name: "Perf", serverURL: URL(string: "http://perf.test")!, maxConnections: 4).insert(db)
                for c in 0..<30 {
                    try Category(providerID: providerID, kind: .live, categoryID: "\(c)", name: "Category \(c)", sortIndex: c).insert(db)
                }
                for n in 0..<channelCount {
                    try Channel(providerID: providerID, streamID: n, number: n + 1, name: "Channel \(n + 1)",
                                epgChannelID: "perf\(n)", categoryID: "\(n % 30)", sortIndex: n).insert(db)
                }
                let statement = try db.makeStatement(sql: "INSERT INTO programme (providerID, epgID, start, stop, title, importedAt) VALUES (?, ?, ?, ?, ?, ?)")
                for n in 0..<channelCount {
                    for slot in 0..<(8 * 48) {
                        let s = start.timeIntervalSince1970 + Double(slot) * 1800
                        try statement.execute(arguments: [providerID.rawValue, "perf\(n)", s, s + 1800, "Programme \(slot) on \(n + 1)", s])
                    }
                }
            }
            try state.environment.logicalChannels.rebuild()
        } catch {
            return log("seed failed: \(error)")
        }
        let programmes = channelCount * 8 * 48
        log("seeded \(channelCount) channels, \(programmes) programmes in \(String(format: "%.1f", Date().timeIntervalSince(seedStart))) s")

        // Live TV: loading the "All Channels" list.
        let listStart = Date()
        let all = (try? await state.liveCatalog.allChannels()) ?? []
        log("All Channels list (\(all.count) rows) loaded in \(String(format: "%.0f", Date().timeIntervalSince(listStart) * 1000)) ms")
        let refs = Array(all.prefix(60).compactMap(\.epg))
        let nnStart = Date()
        _ = try? await state.guide.nowNext(for: refs)
        log("now/next for 60 rows in \(String(format: "%.0f", Date().timeIntervalSince(nnStart) * 1000)) ms")

        // Guide: draw time while scrolling.
        UserDefaults.standard.set(ChannelLayout.guide.rawValue, forKey: "liveTVLayout")
        defer { UserDefaults.standard.set(ChannelLayout.list.rawValue, forKey: "liveTVLayout") }
        state.section = .liveTV
        try? await Task.sleep(for: .seconds(3))
        guard let grid = findGrid(in: NSApp.windows) else { return log("guide grid not found") }
        log("guide rows=\(grid.channels.count)")
        var drawTimes: [Double] = []
        let clip = grid.scrollView!.contentView
        let startOrigin = clip.bounds.origin
        for step in 0..<240 {
            // Diagonal scroll: down through channels and forward through days.
            let origin = NSPoint(x: startOrigin.x + CGFloat(step) * 90, y: CGFloat(step) * 220)
            clip.setBoundsOrigin(origin)
            grid.scrollView!.reflectScrolledClipView(clip)
            if step % 20 == 0 { try? await Task.sleep(for: .milliseconds(120)) } // let block loads land
            let t0 = CACurrentMediaTime()
            grid.display()
            drawTimes.append((CACurrentMediaTime() - t0) * 1000)
        }
        let sorted = drawTimes.sorted()
        log(String(format: "guide draw per frame: median %.2f ms, p95 %.2f ms, max %.2f ms (budget 8.3 ms at 120 Hz)",
                   sorted[sorted.count / 2], sorted[Int(Double(sorted.count) * 0.95)], sorted.last ?? 0))
        log("done")
    }

    private static func findGrid(in windows: [NSWindow]) -> GuideGridView? {
        func search(_ view: NSView) -> GuideGridView? {
            if let grid = view as? GuideGridView { return grid }
            for sub in view.subviews { if let found = search(sub) { return found } }
            return nil
        }
        for window in windows { if let view = window.contentView, let grid = search(view) { return grid } }
        return nil
    }

    private static func waitFor(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return condition()
    }

    /// Streams the harness has refused for being over its connection limit, so far.
    private static func refusedCount(_ base: URL) async -> Int {
        let json = await control(base, "state")
        let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        return object?["refused"] as? Int ?? 0
    }

    private static func control(_ base: URL, _ command: String) async -> String {
        guard let url = URL(string: base.absoluteString + "/control/" + command),
              let (data, _) = try? await URLSession.shared.data(from: url)
        else { return "unreachable" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Saves the key window's SwiftUI/AppKit content (video layers render black in snapshots).
    /// Window, video view and Metal drawable sizes for the visible player, in points / pixels.
    private static func videoGeometry() -> String {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 400 }),
              let content = window.contentView else { return "no window" }
        // The largest visible Metal view is the main player (the preview and tiles are smaller).
        func metalViews(in view: NSView) -> [NSView] {
            (view.layer is CAMetalLayer && !view.isHiddenOrHasHiddenAncestor ? [view] : []) + view.subviews.flatMap(metalViews)
        }
        func find(_ view: NSView) -> NSView? {
            metalViews(in: view).max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
        }
        let screen = window.screen?.frame.size ?? .zero
        var text = "screen=\(Int(screen.width))x\(Int(screen.height)) window=\(Int(window.frame.width))x\(Int(window.frame.height))"
        text += " fullscreen=\(window.styleMask.contains(.fullScreen)) toolbar=\(window.toolbar?.isVisible ?? false) title=\(window.titleVisibility == .visible) chromeTop=\(Int(window.frame.height - window.contentLayoutRect.height))pt items=\(window.toolbar?.items.count ?? -1)"
        if let video = find(content), let layer = video.layer as? CAMetalLayer {
            let frame = video.convert(video.bounds, to: nil)
            text += " video=\(Int(frame.minX)),\(Int(frame.minY)) \(Int(frame.width))x\(Int(frame.height))"
            text += " layer=\(Int(layer.bounds.width))x\(Int(layer.bounds.height))"
            text += " drawable=\(Int(layer.drawableSize.width))x\(Int(layer.drawableSize.height)) scale=\(layer.contentsScale)"
        } else {
            text += " video=none"
        }
        if let mpv = activeState?.hub.main.engine as? MPVEngine {
            let osd = "\(mpv.debugProperty("osd-width") ?? "?")x\(mpv.debugProperty("osd-height") ?? "?")"
            text += " mpv-output=\(osd)"
            if let video = find(content), let layer = video.layer as? CAMetalLayer {
                text += " matches=\(osd == "\(Int(layer.drawableSize.width))x\(Int(layer.drawableSize.height))")"
            }
        }
        return text
    }

    /// A view drawn on its own, at its ideal size (for sheets, which `snapshot(_:)` can't capture).
    private static func snapshot(_ content: some View, _ name: String) {
        let host = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            return log("snapshot \(name) unavailable")
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("smoke-\(name).png")
        save(rep, to: url)
    }

    /// Writes a snapshot to the container's tmp folder. macOS keeps other apps out of the container
    /// once Lumio is certificate-signed, so `-snapshotStdout YES` also prints it as base64
    /// ("SNAPSHOT-PNG name data") for scripts to decode.
    private static func save(_ rep: NSBitmapImageRep, to url: URL) {
        guard let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: url)
        log("snapshot \(url.path)")
        if UserDefaults.standard.bool(forKey: "snapshotStdout") {
            print("SNAPSHOT-PNG \(url.deletingPathExtension().lastPathComponent) \(png.base64EncodedString())")
            fflush(stdout)
        }
    }

    private static func pick(row: Int, in window: NSWindow) {
        func tables(in view: NSView) -> [NSTableView] { ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables) }
        let found = window.contentView.map(tables) ?? []
        guard let table = found.first(where: { !($0 is NSOutlineView) }), row < table.numberOfRows else { return log("no row \(row)") }
        table.selectRowIndexes([row], byExtendingSelection: false)
    }

    /// A click at "x,y" from the window's top left, sent straight to the window.
    /// Drags the movie's time bar from where it is to 40% of the way, with real mouse events.
    /// (Lumio only offers to resume from 30 s on, which the checks after this one look for.)
    private static func dragTimeBar(state: AppState, t: () -> String) async {
        state.hub.main.pause()
        try? await Task.sleep(for: .seconds(1))
        snapshot("5c-movie-controls")
        let duration = state.hub.main.metrics?.duration ?? 0
        guard duration > 0, let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width >= 800 }),
              let content = window.contentView else { return log("FAIL no movie to drag") }
        let before = state.hub.main.position
        // SwiftUI draws the slider without a view of its own, so this goes by where `ControlsBar` puts
        // it: centred, 77 points up, the knob's middle moving over 637 points.
        func place(_ fraction: Double) -> NSPoint {
            NSPoint(x: content.bounds.midX - 320 + 637 * fraction, y: 77)
        }
        let start = before / duration
        let steps: [(NSEvent.EventType, Double)] = [(.leftMouseDown, start), (.leftMouseDragged, 0.8), (.leftMouseDragged, 0.5),
                                                    (.leftMouseDragged, 0.4), (.leftMouseUp, 0.4)]
        for (type, fraction) in steps {
            guard let event = NSEvent.mouseEvent(with: type, location: place(fraction), modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
        try? await Task.sleep(for: .seconds(2))
        let after = state.hub.main.position
        let right = abs(after - duration * 0.4) < duration * 0.05
        log("\(t()) \(right ? "" : "FAIL ")time bar dragged from \(Int(before))s to \(Int(after))s of \(Int(duration))s")
        state.hub.main.resume()
    }

    private static func click(_ point: Substring, in window: NSWindow) {
        let numbers = point.split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 2 else { return log("can't click at \(point)") }
        let place = NSPoint(x: numbers[0], y: window.frame.height - numbers[1])
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }

    private static func snapshot(_ name: String, includingToolbar: Bool = false) {
        let candidates = NSApp.windows.filter { $0.contentView != nil && $0.frame.width > 400 }
        guard let window = candidates.first(where: \.isVisible) ?? candidates.first,
              let content = window.contentView,
              case let view = includingToolbar ? (content.superview ?? content) : content,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            let windows = NSApp.windows.map { "\($0.title)|visible=\($0.isVisible)|\(Int($0.frame.width))x\(Int($0.frame.height))" }
            return log("snapshot \(name) unavailable; windows=\(windows)")
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("smoke-\(name).png")
        save(rep, to: url)
    }
}
#endif
