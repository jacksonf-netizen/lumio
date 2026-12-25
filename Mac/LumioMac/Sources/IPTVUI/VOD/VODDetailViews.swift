import SwiftUI
import IPTVCore

/// Movie page: artwork, details, Play / Resume, favorite, watched.
struct MovieDetailView: View {
    let state: AppState
    let item: VODItem
    @State private var movie: Movie?
    @State private var details: MovieDetails?
    @State private var progress: WatchProgress?
    @State private var isFavorite = false
    @State private var askResume = false
    @State private var loadError: String?

    var body: some View {
        DetailScaffold(room: state.room, title: item.displayName, backdrop: details?.backdropURL ?? item.posterURL, poster: details?.posterURL ?? item.posterURL) {
            VStack(alignment: .leading, spacing: 12) {
                Text(item.displayName).font(.system(size: 36, weight: .bold)).tracking(-0.6)
                metaLine
                if let progress, progress.canResume {
                    RoomProgress(value: progress.positionSeconds / max(progress.durationSeconds ?? 1, progress.positionSeconds))
                        .frame(maxWidth: 360)
                }
                HStack(spacing: 10) {
                    Button { play() } label: {
                        Label(resumeLabel, systemImage: "play.fill")
                    }
                    .buttonStyle(.room)
                    .keyboardShortcut(.return, modifiers: [])
                    if canResume {
                        Button("Start Over") { start(at: nil) }.buttonStyle(.roomQuiet)
                    }
                    Button { toggleFavorite() } label: {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                    }
                    .buttonStyle(.roomQuiet)
                    .named(isFavorite ? "Remove from Favorites" : "Add to Favorites")
                    Button { toggleWatched() } label: {
                        Image(systemName: progress?.isWatched == true ? "checkmark.circle.fill" : "checkmark.circle")
                    }
                    .buttonStyle(.roomQuiet)
                    .named(progress?.isWatched == true ? "Mark as Unwatched" : "Mark as Watched")
                }
                if let plot = details?.plot ?? movie?.plot {
                    Text(plot).font(.body).foregroundStyle(.secondary).frame(maxWidth: 640, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let director = details?.director { LabeledLine(label: "Director", value: director) }
                    if let cast = details?.cast { LabeledLine(label: "Cast", value: cast) }
                }
                if let loadError {
                    ProblemLabel(loadError)
                }
            }
        }
        .navigationTitle(item.displayName)
        .confirmationDialog("Resume watching?", isPresented: $askResume) {
            Button("Resume from \(VODScrubber.format(progress?.positionSeconds ?? 0))") { start(at: progress?.positionSeconds) }
            Button("Start from the Beginning") { start(at: nil) }
        }
        .task { await load() }
        .onChange(of: state.vodProgressVersion) { Task { await loadProgress() } }
    }

    private var canResume: Bool { progress?.canResume ?? false }

    private var resumeLabel: String { canResume ? "Resume" : "Play" }

    @ViewBuilder
    private var metaLine: some View {
        let duration = details?.durationSeconds ?? movie?.durationSeconds
        HStack(spacing: 10) {
            if let year = item.year { Text(String(year)) }
            if let duration { Text("\(duration / 3600 > 0 ? "\(duration / 3600) h " : "")\(duration / 60 % 60) min") }
            if let genre = details?.genre { Text(genre).lineLimit(1) }
            if let rating = details?.rating ?? item.rating { Label(String(format: "%.1f", rating), systemImage: "star.fill") }
            Text(state.live.providerName(item.providerID))
                .padding(.horizontal, 6).padding(.vertical, 1)
                .background(.quaternary, in: Capsule())
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func load() async {
        movie = try? await state.vod.movie(providerID: item.providerID, streamID: item.itemID)
        isFavorite = (try? await state.library.isFavorite(kind: .movie, providerID: item.providerID, itemID: String(item.itemID))) ?? false
        await loadProgress()
        // Details come from the provider; show what we have meanwhile and cache the result.
        do {
            details = try await state.environment.fetchMovieDetails(providerID: item.providerID, streamID: item.itemID)
        } catch {
            loadError = "Couldn't load full details: \(CredentialRedactor.redact((error as? LocalizedError)?.errorDescription ?? String(describing: error)))"
        }
    }

    private func loadProgress() async {
        progress = try? await state.vod.progress(kind: .movie, providerID: item.providerID, itemID: String(item.itemID))
    }

    private func play() {
        if canResume { askResume = true } else { start(at: nil) }
    }

    private func start(at position: Double?) {
        guard let playable = try? state.environment.items.movieItem(providerID: item.providerID, streamID: item.itemID, startPosition: position)
        else { return }
        state.playVOD(playable, kind: .movie, providerID: item.providerID, itemID: String(item.itemID))
    }

    private func toggleFavorite() {
        isFavorite.toggle()
        let on = isFavorite
        Task { try? await state.library.setFavorite(on, kind: .movie, providerID: item.providerID, itemID: String(item.itemID)) }
    }

    private func toggleWatched() {
        let watched = !(progress?.isWatched ?? false)
        Task {
            try? await state.library.setWatched(watched, kind: .movie, providerID: item.providerID, itemID: String(item.itemID))
            await loadProgress()
        }
    }
}

/// Series page: seasons and episodes with progress, Play next / Resume.
struct SeriesDetailView: View {
    let state: AppState
    let item: VODItem
    @State private var series: Series?
    @State private var seasons: [Season] = []
    @State private var episodes: [Episode] = []
    @State private var progress: [String: WatchProgress] = [:]
    @State private var season = 1
    @State private var next: (Episode, WatchProgress?)?
    @State private var isFavorite = false
    @State private var loading = true
    @State private var loadError: String?
    @State private var resumeTarget: Episode?

    var body: some View {
        DetailScaffold(room: state.room, title: item.displayName, backdrop: item.posterURL, poster: series?.coverURL ?? item.posterURL) {
            VStack(alignment: .leading, spacing: 12) {
                Text(item.displayName).font(.system(size: 36, weight: .bold)).tracking(-0.6)
                HStack(spacing: 10) {
                    if let year = item.year { Text(String(year)) }
                    Text("\(seasons.count) season\(seasons.count == 1 ? "" : "s")")
                    if let rating = item.rating { Label(String(format: "%.1f", rating), systemImage: "star.fill") }
                    Text(state.live.providerName(item.providerID))
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    if let next {
                        Button { play(next.0, resumeFrom: next.1) } label: {
                            Label(nextLabel(next), systemImage: "play.fill")
                        }
                        .buttonStyle(.room)
                    }
                    Button { toggleFavorite() } label: { Image(systemName: isFavorite ? "star.fill" : "star") }
                        .buttonStyle(.roomQuiet)
                        .named(isFavorite ? "Remove from Favorites" : "Add to Favorites")
                }
                if let plot = series?.plot {
                    Text(plot).foregroundStyle(.secondary).frame(maxWidth: 640, alignment: .leading)
                }
                if let loadError { ProblemLabel(loadError) }
            }
        } below: {
            VStack(alignment: .leading, spacing: 12) {
                if seasons.count > 1 {
                    Picker("Season", selection: $season) {
                        ForEach(seasons, id: \.seasonNumber) { season in
                            Text(season.name ?? "Season \(season.seasonNumber)").tag(season.seasonNumber)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 600)
                }
                if loading && episodes.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                }
                ForEach(episodes.filter { $0.seasonNumber == season }, id: \.episodeID) { episode in
                    EpisodeRow(episode: episode, progress: progress[episode.episodeID],
                               play: { play(episode, resumeFrom: progress[episode.episodeID]) },
                               toggleWatched: { toggleWatched(episode) })
                }
            }
        }
        .navigationTitle(item.displayName)
        .confirmationDialog("Resume watching?", isPresented: Binding(get: { resumeTarget != nil }, set: { if !$0 { resumeTarget = nil } })) {
            if let episode = resumeTarget {
                Button("Resume from \(VODScrubber.format(progress[episode.episodeID]?.positionSeconds ?? 0))") {
                    start(episode, at: progress[episode.episodeID]?.positionSeconds)
                }
                Button("Start from the Beginning") { start(episode, at: nil) }
            }
        }
        .task { await load() }
        .onChange(of: state.vodProgressVersion) { Task { await loadProgress() } }
    }

    private func nextLabel(_ next: (Episode, WatchProgress?)) -> String {
        let code = "S\(next.0.seasonNumber) E\(next.0.episodeNumber)"
        if next.1?.canResume == true { return "Resume \(code)" }
        return "Play \(code)"
    }

    private func load() async {
        series = try? await state.vod.series(providerID: item.providerID, seriesID: item.itemID)
        isFavorite = (try? await state.library.isFavorite(kind: .series, providerID: item.providerID, itemID: String(item.itemID))) ?? false
        await loadCached()
        do {
            try await state.environment.refreshSeriesDetails(providerID: item.providerID, seriesID: item.itemID)
            await loadCached()
        } catch {
            loadError = "Couldn't refresh episodes: \(CredentialRedactor.redact((error as? LocalizedError)?.errorDescription ?? String(describing: error)))"
        }
        loading = false
    }

    private func loadCached() async {
        seasons = (try? await state.vod.seasons(providerID: item.providerID, seriesID: item.itemID)) ?? []
        episodes = (try? await state.vod.episodes(providerID: item.providerID, seriesID: item.itemID)) ?? []
        series = (try? await state.vod.series(providerID: item.providerID, seriesID: item.itemID)) ?? series
        await loadProgress()
        if !seasons.contains(where: { $0.seasonNumber == season }), let first = seasons.first {
            season = next?.0.seasonNumber ?? first.seasonNumber
        }
    }

    private func loadProgress() async {
        progress = (try? await state.vod.episodeProgress(providerID: item.providerID, seriesID: item.itemID)) ?? [:]
        next = try? await state.vod.nextEpisode(providerID: item.providerID, seriesID: item.itemID)
    }

    private func play(_ episode: Episode, resumeFrom progress: WatchProgress?) {
        if progress?.canResume == true {
            resumeTarget = episode
        } else {
            start(episode, at: nil)
        }
    }

    private func start(_ episode: Episode, at position: Double?) {
        guard let playable = try? state.environment.items.episodeItem(providerID: item.providerID, episodeID: episode.episodeID,
                                                                       startPosition: position)
        else { return }
        state.playVOD(playable, kind: .episode, providerID: item.providerID, itemID: episode.episodeID)
    }

    private func toggleWatched(_ episode: Episode) {
        let watched = !(progress[episode.episodeID]?.isWatched ?? false)
        Task {
            try? await state.library.setWatched(watched, kind: .episode, providerID: item.providerID, itemID: episode.episodeID)
            await loadProgress()
        }
    }

    private func toggleFavorite() {
        isFavorite.toggle()
        let on = isFavorite
        Task { try? await state.library.setFavorite(on, kind: .series, providerID: item.providerID, itemID: String(item.itemID)) }
    }
}

private struct EpisodeRow: View {
    let episode: Episode
    let progress: WatchProgress?
    let play: () -> Void
    let toggleWatched: () -> Void
    @State private var hovering = false

    var body: some View {
        // A button, so the keyboard and VoiceOver can play an episode too.
        Button(action: play) { row }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Play")
            .contextMenu {
                Button("Play", action: play)
                Button(watchedLabel, action: toggleWatched)
            }
            .accessibilityAction(named: watchedLabel, toggleWatched)
    }

    private var watchedLabel: String { progress?.isWatched == true ? "Mark as Unwatched" : "Mark as Watched" }

    private var row: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.5))
                RemoteImage(url: episode.imageURL, maxPixelSize: 320, contentMode: .fill, placeholder: "play.rectangle")
                if hovering { Image(systemName: "play.circle.fill").font(.largeTitle).foregroundStyle(.white) }
            }
            .frame(width: 170, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .bottom) {
                if let progress, progress.positionSeconds > 0, let duration = progress.durationSeconds, duration > 0 {
                    GeometryReader { geometry in
                        VStack {
                            Spacer()
                            Rectangle().fill(progress.isWatched ? Color.green : Color.white)
                                .frame(width: geometry.size.width * (progress.isWatched ? 1 : min(1, progress.positionSeconds / duration)), height: 4)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("\(episode.episodeNumber). \(episode.title)").font(.headline).lineLimit(1)
                    if progress?.isWatched == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Watched") }
                }
                HStack(spacing: 8) {
                    if let duration = episode.durationSeconds { Text("\(duration / 60) min") }
                    if let date = episode.airDate { Text(date) }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let plot = episode.plot { Text(plot).font(.callout).foregroundStyle(.secondary).lineLimit(3) }
            }
            Spacer()
        }
        .padding(8)
        .background(hovering ? Color.primary.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }
}

/// Backdrop + poster + content layout shared by detail pages.
struct DetailScaffold<Content: View, Below: View>: View {
    let room: Room
    let title: String
    let backdrop: URL?
    let poster: URL?
    @ViewBuilder let content: Content
    @ViewBuilder let below: Below

    init(room: Room, title: String, backdrop: URL?, poster: URL?, @ViewBuilder content: () -> Content, @ViewBuilder below: () -> Below = { EmptyView() }) {
        self.room = room
        self.title = title
        self.backdrop = backdrop
        self.poster = poster
        self.content = content()
        self.below = below()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(alignment: .bottom, spacing: 28) {
                    ZStack {
                        PosterPlaceholder(title: title)
                        RemoteImage(url: poster, maxPixelSize: 600, contentMode: .fill, placeholder: nil)
                    }
                    .frame(width: 200, height: 300)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .background(RoomGlow(room: room))
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
                .padding(.top, 16)
                // The picture runs up behind the toolbar, and down into the room.
                .background(alignment: .bottom) {
                    RemoteImage(url: backdrop, maxPixelSize: 1200, contentMode: .fill, placeholder: nil)
                        .frame(height: 480)
                        .frame(maxWidth: .infinity)
                        .clipped()
                        .blur(radius: 24)
                        .opacity(0.5)
                        .mask(LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                below.padding(.horizontal, 24)
            }
            .padding(.bottom, 24)
        }
        .fadesUnderToolbar()
    }
}

private struct LabeledLine: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
            Text(value).lineLimit(3)
        }
        .font(.callout)
        .frame(maxWidth: 640, alignment: .leading)
    }
}
