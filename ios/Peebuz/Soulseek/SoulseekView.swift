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
    private static let batch = 150
    @State private var showsSettings = false
    @State private var showsMessages = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if soulseek.account == nil, soulseek.downloads.isEmpty { signedOut } else { content }
            }
            .navigationTitle("Soulseek")
            .navigationDestination(for: Place.self) { place in
                if case .inside(let catalog, let folder) = place { FolderView(catalog: catalog, folder: folder) } else { CatalogView(place: place) }
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("Messages", systemImage: soulseek.unread > 0 ? "envelope.badge" : "envelope") { showsMessages = true }
                    Button("Soulseek settings", systemImage: "gearshape") { showsSettings = true }
                }
            }
            .sheet(isPresented: $showsSettings) { SoulseekSettings() }
            .sheet(isPresented: $showsMessages) { SoulseekMessages() }
        }
        .environment(\.places, $path)
    }

    private var signedOut: some View {
        ContentUnavailableView {
            Label("Not signed in", systemImage: "point.3.connected.trianglepath.dotted")
        } description: {
            Text("Search other people's music and share your own.")
        } actions: {
            Button("Sign in") { showsSettings = true }.buttonStyle(.borderedProminent).tint(.blue)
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
                    Label(problem, systemImage: "wifi.slash").font(.mono(.footnote)).foregroundStyle(.secondary)
                }
                switch page {
                case .search: results
                case .downloads: downloads
                }
            }
            .padding()
        }
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: "Song, album or artist")
        .autocorrectionDisabled()
        .onSubmit(of: .search) {
            page = .search
            hasSearched = true
            shown = Self.batch
            Task { [text] in await soulseek.search(text) }
        }
    }

    @ViewBuilder private var results: some View {
        if hasSearched {
            HStack {
                Text("Results").font(.mono(.title2, .bold))
                Text("\(soulseek.finds.count)").foregroundStyle(.secondary)
                Spacer()
                if soulseek.isSearching { ProgressView() }
            }
            if soulseek.finds.isEmpty, !soulseek.isSearching, soulseek.status == .online {
                Text("Nothing found. Soulseek's server ignores searches for some artists without saying so.")
                    .font(.mono(.footnote)).foregroundStyle(.secondary)
            }
            ForEach(soulseek.finds.prefix(shown)) { FindRow(find: $0) }
            if soulseek.finds.count > shown {
                ProgressView().frame(maxWidth: .infinity).id(shown).onAppear { shown += Self.batch }
            }
        }
    }

    @ViewBuilder private var downloads: some View {
        if soulseek.downloads.isEmpty {
            Text("Nothing downloaded yet.").foregroundStyle(.secondary)
        }
        ForEach(soulseek.downloads) { FindRow(find: $0.find, isInDownloads: true) }
        if soulseek.downloads.contains(where: { $0.state == .done }) {
            Button("Clear finished") { soulseek.clearFinished() }.foregroundStyle(.blue)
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
                ContentUnavailableView {
                    Label("Couldn't open this", systemImage: "folder.badge.questionmark")
                } description: {
                    Text(problem)
                } actions: {
                    Button("Try again") { self.problem = nil }.buttonStyle(.borderedProminent).tint(.blue)
                }
            } else {
                ProgressView("Asking \(target.user)…").task {
                    do { catalog = try await soulseek.browse(target.user, folder: target.path) } catch { problem = error.localizedDescription }
                }
            }
        }
        .navigationTitle(target.path.isEmpty ? target.user : Catalog.name(target.path))
        .navigationBarTitleDisplayMode(.inline)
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
                ForEach(files) { FindRow(find: $0) }
            }
            .padding()
        }
        .overlay {
            if folders.isEmpty, files.isEmpty { ContentUnavailableView("Nothing to play here", systemImage: "folder") }
        }
        .navigationTitle(folder.isEmpty ? catalog.user : Catalog.name(folder))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct FindRow: View {
    @Environment(Soulseek.self) private var soulseek
    @Environment(Library.self) private var library
    @Environment(\.places) @Binding private var places
    let find: Find
    var isInDownloads = false

    private var download: Soulseek.Download? { soulseek.downloads.first { $0.id == find.id } }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(find.name).lineLimit(2)
                Text(find.folder).font(.mono(.footnote)).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    Badge(text: find.quality)
                    if find.isVinyl { Badge(text: "Vinyl") }
                    Text(find.size.formatted(.byteCount(style: .file)))
                    Text(note).foregroundStyle(isFailed ? .red : .secondary)
                }
                .font(.mono(.caption2)).foregroundStyle(.secondary).lineLimit(1)
                if let verdict = download?.verdict {
                    Label(verdict.text, systemImage: verdict.isSuspect ? "exclamationmark.triangle" : "waveform")
                        .font(.mono(.caption2)).foregroundStyle(verdict.isSuspect ? .orange : .secondary)
                } else if download == nil, let owned = library.owned(find) {
                    Label(find.isBetter(than: owned) ? "You have \(owned.badge)" : "In your library", systemImage: "square.stack")
                        .font(.mono(.caption2)).foregroundStyle(find.isBetter(than: owned) ? .green : .secondary)
                }
            }
            Spacer(minLength: 0)
            button.labelStyle(.iconOnly).frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .contentShape(.rect)
        .contextMenu {
            Button("Open this folder", systemImage: "folder") { places.append(.folder(user: find.user, path: find.folderPath)) }
            Button("All files from \(find.user)", systemImage: "person") { places.append(.everything(user: find.user)) }
            if isInDownloads, let download {
                Button("Remove from list", systemImage: "xmark", role: .destructive) { soulseek.cancel(download) }
            }
        }
    }

    private var isFailed: Bool { if case .failed = download?.state { true } else { false } }

    private var note: String {
        switch download?.state {
        case nil: find.hasSlot ? "Ready" : find.queued > 0 ? "\(find.queued) waiting" : ""
        case .waiting(let place): place.map { "Number \($0) in line" } ?? "Asking…"
        case .running: "Downloading"
        case .done: "In your library"
        case .failed(let reason): reason
        }
    }

    @ViewBuilder private var button: some View {
        switch download?.state {
        case nil: Button("Download", systemImage: "arrow.down.circle") { soulseek.download(find) }.font(.mono(.title2)).foregroundStyle(.blue)
        case .failed: Button("Try again", systemImage: "arrow.clockwise.circle") { soulseek.download(find) }.font(.mono(.title2)).foregroundStyle(.blue)
        case .waiting: ProgressView()
        case .running:
            Gauge(value: Double(download?.received ?? 0), in: 0...Double(max(find.size, 1))) {}
                .gaugeStyle(.accessoryCircularCapacity).scaleEffect(0.5).accessibilityLabel("Downloading")
        case .done: Image(systemName: "checkmark").accessibilityLabel("Downloaded")
        }
    }
}

private struct SoulseekSettings: View {
    @Environment(Soulseek.self) private var soulseek
    @Environment(\.dismiss) private var dismiss
    @State private var user = ""
    @State private var password = ""

    var body: some View {
        @Bindable var soulseek = soulseek
        NavigationStack {
            Form {
                Section {
                    if soulseek.status == .online {
                        LabeledContent("Signed in as", value: soulseek.account?.user ?? "")
                    } else {
                        TextField("Username", text: $user).textContentType(.username)
                        SecureField("Password", text: $password).textContentType(.password)
                        Button(soulseek.status == .connecting ? "Connecting…" : "Sign in") {
                            soulseek.signIn(.init(user: user.trimmingCharacters(in: .whitespaces), password: password))
                        }
                        .disabled(user.isEmpty || password.isEmpty || soulseek.status == .connecting)
                        .tint(.blue)
                    }
                    if soulseek.account != nil {
                        Button("Sign out", role: .destructive) { soulseek.signOut(); password = "" }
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
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Soulseek")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .onAppear { user = soulseek.account?.user ?? "" }
        }
        .presentationBackground { Style.sheet }
    }

    private var footer: some View {
        switch soulseek.status {
        case .online: Text("Online")
        case .failed(let reason): Text(reason).foregroundStyle(.red)
        default: Text("A new name creates an account. Soulseek sends the password unencrypted, so don't reuse one.")
        }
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
                    ContentUnavailableView("No messages", systemImage: "envelope", description: Text("Users who refuse a download often say why here."))
                }
            }
            .navigationTitle("Messages")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .onAppear { soulseek.unread = 0 }
            .onDisappear { soulseek.unread = 0 }
        }
        .presentationBackground { Style.sheet }
    }
}
