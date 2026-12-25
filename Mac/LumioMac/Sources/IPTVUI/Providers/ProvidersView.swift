import SwiftUI
import IPTVCore

/// Provider management: add, edit, remove, enable/disable, reorder priority, refresh, and status.
struct ProvidersView: View {
    let model: ProvidersViewModel
    @State private var editor: EditorTarget?
    @State private var pendingRemoval: Provider?

    enum EditorTarget: Identifiable {
        case add
        case edit(Provider)

        var id: String {
            switch self {
            case .add: "add"
            case .edit(let provider): provider.id.rawValue
            }
        }
    }

    /// Says what it's doing: "Refreshing…" while anything refreshes, then "Refreshed" for a moment.
    private var refreshAllButton: some View {
        Button { model.refreshAll() } label: {
            HStack(spacing: 5) {
                if model.isSyncing {
                    ProgressView().controlSize(.mini)
                    Text("Refreshing…")
                } else if let notice = model.notice, !notice.summary.failed {
                    Image(systemName: "checkmark")
                    Text("Refreshed")
                } else {
                    Image(systemName: "arrow.clockwise")
                    Text("Refresh All")
                }
            }
        }
        // Not disabled while it works: greyed out, "Refreshing…" was hard to see.
        .allowsHitTesting(!model.isSyncing)
        .disabled(!model.providers.contains(where: \.isEnabled))
        .help("Gets the current channels, channel names, movies, series and guide from your providers (⇧⌘R)")
    }

    var body: some View {
        Form {
            Section {
                if model.providers.isEmpty {
                    Text("No providers yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(model.providers) { provider in
                        ProviderRow(
                            provider: provider,
                            links: model.links[provider.id] ?? [],
                            status: model.status[provider.id],
                            syncStep: model.syncing[provider.id],
                            result: model.results[provider.id],
                            setEnabled: { enabled in Task { await model.setEnabled(enabled, for: provider) } },
                            refresh: { model.refresh(provider) },
                            edit: { editor = .edit(provider) },
                            remove: { pendingRemoval = provider })
                    }
                    .onMove { source, destination in
                        model.move(fromOffsets: source, toOffset: destination)
                    }
                }
            } header: {
                HStack {
                    Text("Providers")
                    Spacer()
                    if !model.providers.isEmpty {
                        refreshAllButton
                    }
                    Button("Add Provider…", systemImage: "plus") { editor = .add }
                        .labelStyle(.titleAndIcon)
                }
            } footer: {
                Text("Drag to set priority. Higher providers are preferred when a channel is available from more than one. Passwords are stored in your Keychain.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editor) { target in
            switch target {
            case .add: ProviderEditorSheet(model: model, provider: nil)
            case .edit(let provider): ProviderEditorSheet(model: model, provider: provider)
            }
        }
        .confirmationDialog(
            "Remove \(pendingRemoval?.name ?? "provider")?",
            isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
            presenting: pendingRemoval
        ) { provider in
            Button("Remove", role: .destructive) {
                Task { await model.remove(provider) }
            }
        } message: { _ in
            Text("Its channels, guide data, favorites and watch history will be deleted from this Mac. The saved password is removed from your Keychain.")
        }
        .alert("Something went wrong",
               isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

private struct ProviderRow: View {
    let provider: Provider
    let links: [ServerLink]
    let status: ProviderStatus?
    let syncStep: String?
    let result: RefreshResult?
    let setEnabled: @MainActor @Sendable (Bool) -> Void
    let refresh: () -> Void
    let edit: () -> Void
    let remove: () -> Void

    private var allDownMessage: String {
        if links.allSatisfy(\.isDead) {
            return links.count == 1
                ? "The server has been down for over a day. Lumio tries it once a day. If your seller sent a new link, add it with Edit."
                : "All \(links.count) server links have been down for over a day. Lumio tries them once a day. If your seller sent new links, add them with Edit."
        }
        return links.count == 1
            ? "The server doesn't answer. Lumio checks again every 5 minutes. If your seller sent a new link, add it with Edit."
            : "None of the \(links.count) server links answer. Lumio checks again every 5 minutes. If your seller sent new links, add them with Edit."
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.tertiary)
                .padding(.top, 3)
                .help("Drag to reorder")
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(provider.name)
                        .font(.headline)
                        .foregroundStyle(provider.isEnabled ? .primary : .secondary)
                    accountBadge
                }
                ServerLinkList(links: links, active: provider.serverURL)
                details
                if provider.isEnabled, links.allDown {
                    ProblemLabel(allDownMessage, systemImage: "exclamationmark.octagon.fill", color: .red)
                }
                if let syncStep {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(syncStep)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else if let error = provider.lastError, !links.allDown {
                    // (With every link down, the message above already says why.)
                    ProblemLabel(error)
                        .lineLimit(3)
                        .textSelection(.enabled)
                }
                // What the last refresh did. (A failed one is explained above.)
                if syncStep == nil, let result, !result.summary.failed {
                    let time = result.time.formatted(date: .omitted, time: .shortened)
                    Label {
                        Text("Refreshed at \(time): \(result.summary.text)")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    .font(.caption)
                }
            }
            Spacer()
            Toggle("Enabled", isOn: Binding(get: { provider.isEnabled }, set: { setEnabled($0) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .help(provider.isEnabled ? "Disable this provider" : "Enable this provider")
            Button(action: refresh) {
                // The arrow keeps its place, so the buttons beside it don't move.
                Image(systemName: "arrow.clockwise")
                    .opacity(syncStep == nil ? 1 : 0)
                    .overlay { if syncStep != nil { ProgressView().controlSize(.mini) } }
            }
                .buttonStyle(.borderless)
                .disabled(syncStep != nil || !provider.isEnabled)
                .named("Refresh Now")
            Button(action: edit) { Image(systemName: "pencil") }
                .buttonStyle(.borderless)
                .named("Edit…")
            Button(role: .destructive, action: remove) { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .named("Remove…")
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Refresh Now", action: refresh)
            Button("Edit…", action: edit)
            Divider()
            Button("Remove…", role: .destructive, action: remove)
        }
    }

    @ViewBuilder
    private var accountBadge: some View {
        if let expiry = provider.expiresAt, expiry < Date() {
            badge("Expired", color: .red)
        } else if let status = provider.accountStatus, status.lowercased() != "active" {
            badge(status, color: .orange)
        } else if provider.accountStatus != nil {
            badge("Active", color: .green)
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            // The words in the text color: green on pale green can't be read.
            .background(color.opacity(0.28), in: Capsule())
    }

    private var details: some View {
        let parts: [String] = [
            provider.expiresAt.map { "Expires \($0.formatted(date: .abbreviated, time: .omitted))" },
            connectionsText,
            status.map { [Self.count($0.counts.channels, "channel", "channels"), Self.count($0.counts.movies, "movie", "movies"),
                          Self.count($0.counts.series, "series", "series"), Self.count($0.counts.programmes, "guide entry", "guide entries")].joined(separator: " · ") },
            provider.lastRefreshAt.map { "Updated \($0.formatted(.relative(presentation: .named)))" },
        ].compactMap { $0 }
        return Text(parts.joined(separator: "  ·  "))
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private static func count(_ number: Int, _ one: String, _ many: String) -> String {
        "\(number.formatted()) \(number == 1 ? one : many)"
    }

    private var connectionsText: String? {
        let limit = provider.maxConnections ?? status?.usage?.limit
        guard let limit else { return nil }
        let inUse = status?.usage?.inUse ?? 0
        var text = "Connections \(inUse)/\(limit) in this app"
        if let active = provider.activeConnections { text += " (provider reported \(active) active)" }
        return text
    }
}

struct ProviderEditorSheet: View {
    let model: ProvidersViewModel
    let provider: Provider?
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var servers = ""
    /// Set when a pasted link carried the login and it filled the fields.
    @State private var foundLogin = false
    @State private var username = ""
    @State private var password = ""
    @State private var offsetMinutes = 0
    @State private var userAgent = ""
    @State private var error: String?
    @State private var saving = false

    private var isNew: Bool { provider == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "Add Xtream Codes Provider" : "Edit \(provider!.name)")
                .font(.title2.weight(.semibold))

            Form {
                TextField("Name", text: $name, prompt: Text("e.g. Main"))
                LabeledContent {
                    VStack(alignment: .leading, spacing: 4) {
                        TextEditor(text: $servers)
                            .font(.callout.monospaced())
                            .multilineTextAlignment(.leading)
                            .frame(height: 76)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(alignment: .topLeading) {
                                if servers.isEmpty {
                                    Text("http://example.com:8080")
                                        .font(.callout.monospaced())
                                        .foregroundStyle(.tertiary)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .allowsHitTesting(false)
                                }
                            }
                            .accessibilityLabel("Server links")
                        Text(foundLogin
                             ? "Username and password filled in from the links."
                             : "One per line, preferred first. Paste every link your seller sent: when one stops working, Lumio moves to the next.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Server links")
                }
                .onChange(of: servers) { fillLogin() }
                TextField("Username", text: $username)
                    .textContentType(.username)
                SecureField("Password", text: $password, prompt: isNew ? nil : Text("Unchanged"))
                    .textContentType(.password)
                if !isNew {
                    Stepper("Guide time offset: \(offsetMinutes >= 0 ? "+" : "")\(offsetMinutes) min",
                            value: $offsetMinutes, in: -720...720, step: 15)
                    TextField("User-Agent override", text: $userAgent, prompt: Text("Use the global setting"))
                }
            }
            .formStyle(.grouped)
            .autocorrectionDisabled()

            if isNew {
                Text("Enter the Xtream Codes details your IPTV provider gave you. Lumio doesn't provide any content or logins itself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            }

            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") { Task { await save() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving || servers.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                               || username.isEmpty || (isNew && password.isEmpty))
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            guard let provider else { return }
            name = provider.name
            servers = model.serversText(for: provider)
            username = model.savedUsername(for: provider)
            offsetMinutes = provider.epgTimeOffsetMinutes
            userAgent = provider.userAgentOverride ?? ""
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        let message: String?
        if var provider {
            provider.epgTimeOffsetMinutes = offsetMinutes
            let ua = userAgent.trimmingCharacters(in: .whitespaces)
            provider.userAgentOverride = ua.isEmpty ? nil : ua
            message = await model.save(provider, name: name, servers: servers, username: username, password: password)
        } else {
            message = await model.add(name: name, servers: servers, username: username, password: password)
        }
        if let message { error = message } else { dismiss() }
    }

    /// M3U links carry the login: use it when the fields are still empty.
    private func fillLogin() {
        guard let login = (try? ServerURL.parseList(servers))?.credentials else { return }
        guard username.isEmpty || username == login.username, password.isEmpty || password == login.password else { return }
        if username.isEmpty { username = login.username }
        if password.isEmpty { password = login.password }
        foundLogin = true
    }
}

/// A provider's server links with what the last check found. One healthy link shows as before:
/// just its address.
private struct ServerLinkList: View {
    let links: [ServerLink]
    let active: URL

    var body: some View {
        if links.count <= 1, links.first?.isDown != true {
            Text((links.first?.url ?? active).absoluteString)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 2) {
                ForEach(links, id: \.url) { link in
                    GridRow {
                        Text("\(link.position + 1)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(link.url.absoluteString)
                            .font(.caption)
                            .foregroundStyle(link.url == active ? .primary : .secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        state(of: link)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func state(of link: ServerLink) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(link.isDown ? Color.red : (link.url == active ? Color.green : Color.secondary.opacity(0.5)))
                .frame(width: 6, height: 6)
            if link.isDown {
                Text("Down")
            } else if link.url == active {
                Text("In use")
            } else {
                Text("Standby")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .help(link.isDead
              ? "Down for over a day, so Lumio no longer checks it. Refresh tries it again; Edit removes it."
              : link.lastFailure ?? link.lastCheckedAt.map { "Answered at \(Self.format($0))" } ?? "Not checked yet")
    }

    private static func format(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}

#Preview {
    ProvidersView(model: ProvidersViewModel(environment: .preview()))
        .frame(width: 700, height: 400)
}
