import SwiftUI

private enum Place: Hashable {
    case folder(user: String, path: String)
    case everything(user: String)
    case inside(Catalog, String)
}

private extension EnvironmentValues {
    @Entry var places: Binding<[Place]> = .constant([])
}

struct SoulseekView: View {
    private enum Page: String, CaseIterable { case search = "Search", downloads = "Downloads" }

    @Environment(Soulseek.self) private var soulseek
    @State private var page = Page.search
    @State private var path: [Place] = []
    @State private var text = ""
    @State private var hasSearched = false
    @State private var shown = Self.batch
    private static let batch = 40
    @State private var showsSignIn = false
    @State private var showsMessages = false
    @FocusState private var isTyping: Bool

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if soulseek.account == nil, soulseek.downloads.isEmpty { signedOut } else { content }
            }
            .navigationDestination(for: Place.self) { place in
                if case .inside(let catalog, let folder) = place { FolderView(catalog: catalog, folder: folder).pageTitle(folder.isEmpty ? catalog.user : Catalog.name(folder)) } else { CatalogView(place: place) }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Messages", systemImage: soulseek.unread > 0 ? "envelope.badge" : "envelope") { showsMessages = true }
                }
            }
            .tabRoot("Soulseek")
            .sheet(isPresented: $showsSignIn) { Sheet { SoulseekSettings() } }
            .sheet(isPresented: $showsMessages) { SoulseekMessages() }
        }
        .environment(\.places, $path)
    }

    private var signedOut: some View {
        Blank(title: "Not signed in", icon: "point.3.connected.trianglepath.dotted", text: "Search other people's music and share your own.") {
            Button("Sign in") { showsSignIn = true }.buttonStyle(.borderedProminent).tint(.blue)
        }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Picker("Show", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                if let problem {
                    HStack(alignment: .firstTextBaseline) {
                        Label(problem, systemImage: "wifi.slash").foregroundStyle(.secondary)
                        Spacer()
                        if soulseek.account == nil || soulseek.isRejected {
                            Button("Sign in") { showsSignIn = true }.foregroundStyle(.blue)
                        } else if soulseek.status != .connecting {
                            Button("Reconnect") { soulseek.connect() }.foregroundStyle(.blue)
                        }
                    }
                    .font(.mono(.footnote))
                }
                switch page {
                case .search: results
                case .downloads: downloads
                }
            }
            .animation(.easeInOut(duration: 0.2), value: page)
            .animation(.default, value: soulseek.downloads.map(\.id))
            .padding()
        }
        .scrollDismissesKeyboard(.immediately)
        // Starts when a finger goes down, before it moves.
        .onScrollPhaseChange { if $1 != .idle { soulseek.hold() } }
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Song, album or artist")
        .searchFocused($isTyping)
        .searchSuggestions { if text.isEmpty, hasSearched { recent } }
        .autocorrectionDisabled()
        .onSubmit(of: .search, search)
    }

    private func search() {
        page = .search
        hasSearched = true
        shown = Self.batch
        isTyping = false
        Task { [text] in await soulseek.search(text) }
    }

    private var recent: some View {
        ForEach(soulseek.recent, id: \.self) { words in
            Button { text = words; search() } label: {
                Label(words, systemImage: "clock").lineLimit(1).frame(maxWidth: .infinity, minHeight: 32, alignment: .leading).contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private var filters: some View {
        @Bindable var soulseek = soulseek
        return HStack(spacing: 10) {
            Toggle("Lossless", isOn: $soulseek.wanted.lossless).tint(soulseek.wanted.lossless ? .blue : .gray)
            Toggle("Ready now", isOn: $soulseek.wanted.ready).tint(soulseek.wanted.ready ? .blue : .gray)
        }
        .toggleStyle(.button)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .font(.mono(.footnote, .bold))
    }

    @ViewBuilder private var results: some View {
        if !hasSearched, !soulseek.recent.isEmpty {
            HStack {
                Text("Recent searches").sectionTitle()
                Spacer()
                Button("Clear") { soulseek.forgetSearches() }.buttonStyle(.plain).foregroundStyle(.blue).font(.mono(.footnote))
            }
            recent
        } else if !hasSearched {
            Blank("Search Soulseek", "magnifyingglass", "Find songs and albums other people share.").padding(.top, 60)
        }
        if hasSearched {
            HStack {
                Text("Results").sectionTitle()
                Text(soulseek.finds.count.formatted() + (soulseek.finds.count == Soulseek.mostShown ? "+" : "")).foregroundStyle(.secondary)
                Spacer()
                if soulseek.isSearching { ProgressView() }
            }
            filters
            if soulseek.fresher != nil {
                Button("Show new results", systemImage: "arrow.clockwise") {
                    soulseek.showFresher()
                    shown = Self.batch
                }
                .labelStyle(TappableLabelStyle()).buttonStyle(.plain).foregroundStyle(.blue).font(.mono(.subheadline, .bold))
            }
            if soulseek.finds.isEmpty, !soulseek.isSearching, soulseek.status == .online {
                Blank("Nothing found", "magnifyingglass", soulseek.wanted == .init() ? "Soulseek's server ignores searches for some artists without saying so."
                    : "Turn off a filter to see more.")
                    .padding(.top, 40)
            }
            ForEach(soulseek.groups.prefix(shown)) { GroupCard(group: $0) }
            if soulseek.groups.count > shown {
                ProgressView().frame(maxWidth: .infinity).id(shown).onAppear { shown += Self.batch }
            }
        }
    }

    @ViewBuilder private var downloads: some View {
        if soulseek.downloads.isEmpty {
            Blank("No downloads yet", "arrow.down.circle", "Songs you download from other people show up here.").padding(.top, 60)
        }
        let failed = soulseek.failures.count
        if failed > 1 {
            Button("Try all \(failed) again", systemImage: "arrow.clockwise") { soulseek.retryFailures() }
                .labelStyle(TappableLabelStyle()).buttonStyle(.plain).foregroundStyle(.blue).font(.mono(.subheadline, .bold))
        }
        ForEach(soulseek.downloads) { FindRow(find: $0.find, isInDownloads: true) }
        if soulseek.downloads.contains(where: { $0.state == .done }) {
            Button { soulseek.clearFinished() } label: { Text("Clear finished").frame(minHeight: 44).contentShape(.rect) }.foregroundStyle(.blue)
            Text("Cleared songs stay in your library.").font(.mono(.footnote)).foregroundStyle(.secondary)
        }
    }

    private var problem: String? {
        switch soulseek.status {
        case .online: nil
        case .off: "Offline"
        case .connecting: "Connecting…"
        case .failed(let reason): reason
        }
    }
}

/// Fetches a user's folders, then shows them.
private struct CatalogView: View {
    @Environment(Soulseek.self) private var soulseek
    @Environment(\.places) @Binding private var places
    let place: Place
    @State private var catalog: Catalog?
    @State private var problem: String?

    private var target: (user: String, path: String) {
        switch place {
        case .folder(let user, let path): (user, path)
        case .everything(let user): (user, "")
        case .inside(let catalog, let path): (catalog.user, path)
        }
    }

    var body: some View {
        Group {
            if let catalog {
                FolderView(catalog: catalog, folder: catalog.start)
            } else if let problem {
                Blank(title: "Couldn't open this", icon: "folder.badge.questionmark", text: problem) {
                    Button("Try again") { self.problem = nil }.buttonStyle(.borderedProminent).tint(.blue)
                }
            } else {
                ProgressView("Asking \(target.user)…").task {
                    do { catalog = try await soulseek.browse(target.user, folder: target.path) } catch { problem = error.localizedDescription }
                }
            }
        }
        .pageTitle(target.path.isEmpty ? target.user : Catalog.name(target.path))
        .toolbar {
            if !target.path.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("All files from \(target.user)", systemImage: "person") { places.append(.everything(user: target.user)) }
                }
            }
        }
    }
}

private struct FolderView: View {
    @Environment(Soulseek.self) private var soulseek
    let catalog: Catalog
    let folder: String
    private let files: [Find]

    init(catalog: Catalog, folder: String) {
        self.catalog = catalog
        self.folder = folder
        files = catalog.files(in: folder)
    }

    var body: some View {
        let folders = catalog.folders(in: folder)
        // Many apps leave the quality and length out of folder lists, but send them with search results.
        let known = Dictionary(soulseek.finds.lazy.filter { $0.user == catalog.user && $0.folderPath == files.first?.folderPath }.map { ($0.id, $0) }) { old, _ in old }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(folders, id: \.self) { child in
                    NavigationLink(value: Place.inside(catalog, child)) {
                        HStack(spacing: 12) {
                            Image(systemName: "folder").foregroundStyle(.secondary)
                            Text(Catalog.name(child)).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            if catalog.count(in: child) > 0 {
                                Text("\(catalog.count(in: child))").font(.mono(.footnote)).foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right").font(.mono(.footnote)).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(files) { FindRow(find: known[$0.id] ?? $0) }
            }
            .padding()
        }
        .overlay {
            if folders.isEmpty, files.isEmpty { Blank("Nothing to play here", "folder") }
        }
    }
}

/// The matching files of one folder.
private struct GroupCard: View {
    @Environment(\.places) @Binding private var places
    @State private var showsAll = false
    let group: FindGroup
    private static let few = 4

    var body: some View {
        let best = group.best
        VStack(alignment: .leading, spacing: 12) {
            Button { places.append(.folder(user: best.user, path: best.folderPath)) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(best.folder.isEmpty ? best.user : best.folder).font(.mono(.headline, .bold)).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.mono(.footnote, .bold)).foregroundStyle(.secondary)
                    }
                    Facts {
                        Badge(text: best.quality)
                        if best.isVinyl { Badge(text: "Vinyl") }
                        Availability(find: best)
                    }
                    Text(best.user).font(.mono(.footnote)).foregroundStyle(.secondary).lineLimit(1)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the folder")
            .contextMenu {
                Button("Open this folder", systemImage: "folder") { places.append(.folder(user: best.user, path: best.folderPath)) }
                Button("All files from \(best.user)", systemImage: "person") { places.append(.everything(user: best.user)) }
            }
            Divider()
            ForEach(showsAll ? group.finds[...] : group.finds.prefix(Self.few)) { FindRow(find: $0, usual: best.quality) }
            if !showsAll, group.finds.count > Self.few {
                Button { withAnimation { showsAll = true } } label: {
                    Text("Show all \(group.finds.count)").frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).font(.mono(.footnote, .bold)).foregroundStyle(.blue)
                .padding(.vertical, -8)
            }
        }
        .padding(14)
        .background(.white.opacity(0.07), in: .rect(cornerRadius: 18))
    }
}

/// Whether they can send it now, and how fast they usually are.
private struct Availability: View {
    let find: Find

    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(find.hasSlot ? .green : .orange).frame(width: 7, height: 7)
            Text(find.hasSlot ? "Ready" : find.queued > 0 ? "\(find.queued) waiting" : "Busy")
            if let speed = find.speed, speed > 0 { Text(FindRow.perSecond(speed)).foregroundStyle(.secondary) }
        }
        .font(.mono(.footnote)).lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

/// Matching against the library is slow, so it's kept apart from rows that change while downloading.
private struct OwnedLabel: View {
    @Environment(Library.self) private var library
    let find: Find

    var body: some View {
        if let owned = library.owned(find) {
            let isBetter = find.isBetter(than: owned)
            Label(isBetter ? "You have \(owned.badge)" : "In your library", systemImage: "square.stack")
                .font(.mono(.caption2)).foregroundStyle(isBetter ? .green : .secondary)
        }
    }
}

private struct FindRow: View {
    @Environment(Soulseek.self) private var soulseek
    @Environment(\.places) @Binding private var places
    let find: Find
    /// The quality shown above the row, which needn't be repeated.
    var usual: String?
    var isInDownloads = false
    @State private var confirmsStop = false

    private var download: Soulseek.Download? { soulseek.downloads.first { $0.id == find.id } }

    var body: some View {
        let download = download
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(find.title).lineLimit(2)
                if isInDownloads { Text(find.folder).font(.mono(.footnote)).foregroundStyle(.secondary).lineLimit(1) }
                Facts {
                    if find.quality != usual { Badge(text: find.quality) }
                    Text(size)
                }
                .font(.mono(.footnote)).foregroundStyle(.secondary).lineLimit(1)
                if let download, download.state == .running {
                    TimelineView(.periodic(from: .now, by: 1)) { Text(progress(download, at: $0.date)).font(.mono(.footnote)) }
                } else if let note = note(download) {
                    Text(note).font(.mono(.footnote)).foregroundStyle(isFailed ? .red : .secondary).lineLimit(2)
                }
                if let verdict = download?.verdict {
                    Label(verdict.text, systemImage: verdict.isSuspect ? "exclamationmark.triangle" : "waveform")
                        .font(.mono(.caption2)).foregroundStyle(verdict.isSuspect ? .orange : .secondary)
                } else if download == nil {
                    OwnedLabel(find: find)
                }
            }
            Spacer(minLength: 0)
            button.labelStyle(.iconOnly).buttonStyle(.icon)
                .confirmationDialog("Stop downloading?", isPresented: $confirmsStop, titleVisibility: .visible) {
                    Button("Stop", role: .destructive) { if let download = self.download, download.isActive { soulseek.cancel(download) } }
                } message: { Text("What has arrived so far is deleted.") }
        }
        .buttonStyle(.plain)
        .contentShape(.rect)
        .contextMenu {
            Button("Open this folder", systemImage: "folder") { places.append(.folder(user: find.user, path: find.folderPath)) }
            Button("All files from \(find.user)", systemImage: "person") { places.append(.everything(user: find.user)) }
            if let download, download.isActive {
                Button("Stop download", systemImage: "stop.circle", role: .destructive) { confirmsStop = true }
            } else if isInDownloads, let download {
                Button("Remove from list", systemImage: "xmark", role: .destructive) { soulseek.cancel(download) }
            }
        }
    }

    private var size: String {
        find.size.formatted(.byteCount(style: .file)) + (find.duration > 0 ? " · " + Track.clock(Double(find.duration)) : "")
    }

    private var isFailed: Bool { if case .failed = download?.state { true } else { false } }

    private func note(_ download: Soulseek.Download?) -> String? {
        switch download?.state {
        case nil: nil
        case .waiting(let place): place.map { "Number \($0) in line" } ?? "Asking…"
        case .running: "Downloading"
        case .done: "In your library"
        case .failed(let reason): reason
        }
    }

    static func perSecond(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file)) + "/s" }

    private func progress(_ download: Soulseek.Download, at now: Date) -> String {
        guard let speed = download.meter.speed(at: now) else { return "Starting…" }
        guard speed >= 1 else { return "Stalled" }
        let left = Duration.seconds((Double(find.size) - Double(download.received)) / speed)
        return Self.perSecond(Int(speed)) + " · " + left.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2)) + " left"
    }

    @ViewBuilder private var button: some View {
        switch download?.state {
        case nil: Button("Download", systemImage: "arrow.down.circle") { soulseek.download(find) }.font(.mono(.title2)).foregroundStyle(.blue)
        case .failed: Button("Try again", systemImage: "arrow.clockwise.circle") { soulseek.download(find) }.font(.mono(.title2)).foregroundStyle(.blue)
        case .waiting: Button { confirmsStop = true } label: { ProgressView() }.accessibilityLabel("Waiting").accessibilityHint("Stops the download")
        case .running:
            Button { confirmsStop = true } label: {
                Gauge(value: Double(download?.received ?? 0), in: 0...Double(max(find.size, 1))) {} currentValueLabel: { Image(systemName: "stop.fill") }
                    .gaugeStyle(.accessoryCircularCapacity).scaleEffect(0.5).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Downloading").accessibilityHint("Stops the download")
        case .done: Image(systemName: "checkmark").accessibilityLabel("Downloaded")
        }
    }
}

struct SoulseekSettings: View {
    @Environment(Soulseek.self) private var soulseek
    @State private var user = ""
    @State private var password = ""
    @State private var confirmsSignOut = false
    @FocusState private var isTypingPassword: Bool

    var body: some View {
        @Bindable var soulseek = soulseek
        let isConnecting = soulseek.status == .connecting
        Form {
            Section {
                if let account = soulseek.account, !soulseek.isRejected {
                    LabeledContent(soulseek.status == .online ? "Signed in as" : "Account", value: account.user)
                    if soulseek.status != .online {
                        Button(isConnecting ? "Connecting…" : "Reconnect") { soulseek.connect() }.disabled(isConnecting).tint(.blue)
                    }
                } else {
                    TextField("Username", text: $user).textContentType(.username)
                        .submitLabel(.next).onSubmit { isTypingPassword = true }
                    SecureField("Password", text: $password).textContentType(.password).focused($isTypingPassword)
                        .submitLabel(.go).onSubmit(signIn)
                    Button("Sign in", action: signIn)
                    .disabled(user.isEmpty || password.isEmpty)
                    .tint(.blue)
                }
                if soulseek.account != nil {
                    Button("Sign out", role: .destructive) { confirmsSignOut = true }
                        .confirmationDialog("Sign out of Soulseek?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                            Button("Sign out", role: .destructive) { soulseek.signOut(); password = "" }
                        } message: { Text("Your messages are deleted. Downloaded songs stay in your library.") }
                }
            } footer: { footer }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .listRowBackground(Color.white.opacity(0.08))
            Section {
                Toggle("Share the music on this iPhone", isOn: $soulseek.isSharing).tint(.green)
                if soulseek.isSharing {
                    LabeledContent("Songs shared", value: "\(soulseek.sharedCount)")
                    LabeledContent("Uploading now", value: "\(soulseek.uploads.count(where: \.isRunning))")
                    LabeledContent("Sent since opening", value: "\(soulseek.sentCount)")
                }
            } footer: {
                Text("Anyone on Soulseek can browse and download every song stored on this iPhone while Peebuz is open. This uses mobile data when you're away from Wi-Fi.")
            }
            .listRowBackground(Color.white.opacity(0.08))
            Section {
                NavigationLink("Connection log") { SoulseekLog().blackPage() }
            } footer: {
                Text("Shows why searches or downloads fail. It has no names, addresses or searches in it, and is cleared when Peebuz closes.")
            }
            .listRowBackground(Color.white.opacity(0.08))
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Soulseek")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { user = soulseek.account?.user ?? "" }
    }

    private func signIn() {
        guard !user.isBlank, !password.isEmpty else { return }
        soulseek.signIn(.init(user: user.trimmingCharacters(in: .whitespaces), password: password))
    }

    @ViewBuilder private var footer: some View {
        switch soulseek.status {
        case .online: Text("Online")
        case .failed(let reason): Text(reason).foregroundStyle(.red)
        // The button says so.
        case .connecting: EmptyView()
        default: Text("A new name creates an account. Soulseek sends the password unencrypted, so don't reuse one.")
        }
    }
}

private struct SoulseekLog: View {
    @Environment(Soulseek.self) private var soulseek

    var body: some View {
        let text = soulseek.log.joined(separator: "\n")
        ScrollView {
            Text(text).font(.mono(.caption)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .navigationTitle("Connection log")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ShareLink(item: text) }
    }
}

private struct SoulseekMessages: View {
    @Environment(Soulseek.self) private var soulseek
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(soulseek.messages) { message in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(message.user).font(.mono(.footnote, .bold))
                        Spacer()
                        Text(message.date, format: .dateTime.day().month().hour().minute()).font(.mono(.caption2)).foregroundStyle(.secondary)
                    }
                    Text(message.text)
                }
                .listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay {
                if soulseek.messages.isEmpty {
                    Blank("No messages", "envelope", "Users who refuse a download often say why here.")
                }
            }
            .navigationTitle("Messages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .onAppear { soulseek.unread = 0 }
            .onDisappear { soulseek.unread = 0 }
        }
        .presentationBackground(.black)
    }
}
