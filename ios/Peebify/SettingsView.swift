import SwiftUI

struct Sheet<Content: View>: View {
    var hasChanges = false
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            // Song lists have none, and sheets opened from them would take that over.
            content.listSectionSpacing(.default).toolbar { ToolbarItem(placement: .cancellationAction) { CloseButton(hasChanges: hasChanges) } }
        }
        .interactiveDismissDisabled(hasChanges)
        .toasts()
        .presentationBackground(.black)
    }
}

private struct CloseButton: View {
    @Environment(\.dismiss) private var dismiss
    @State private var asks = false
    let hasChanges: Bool

    var body: some View {
        Button("Close", systemImage: "xmark") { if hasChanges { asks = true } else { dismiss() } }
            .confirmationDialog("Discard your changes?", isPresented: $asks, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { dismiss() }
            }
    }
}

struct SettingsView: View {
    @Environment(Library.self) private var library
    @Environment(Soulseek.self) private var soulseek
    @Environment(Router.self) private var router
    @State private var hasPaxsenix = Paxsenix.key != nil
    @State private var hasFanart = Fanart.key != nil
    @AppStorage(Lyrics.onlineKey) private var onlineLyrics = true
    @AppStorage(ArtistInfo.onlineKey) private var onlineArtists = true
    @AppStorage(Player.showsHigherKey) private var showsHigher = false
    @AppStorage(Player.savesOnMobileDataKey) private var savesOnMobileData = false
    @AppStorage(Osu.libraryKey) private var osuLibrary: Int?
    @State private var showsImporter = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Sheet {
            Form {
                Section {
                    NavigationLink { ServerView().blackPage() } label: { row("Server", "server.rack", server) }
                    NavigationLink { SoulseekSettings().blackPage() } label: { row("Soulseek", "point.3.connected.trianglepath.dotted", account) }
                    if library.server != nil { NavigationLink { OsuView().blackPage() } label: { row("osu! maps", "circle.circle", osuLibrary == nil ? "Off" : "On") } }
                } header: { header("Accounts") }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    NavigationLink { StorageView().blackPage() } label: { label("Storage and export", "internaldrive") }
                    Button { showsImporter = true } label: { label("Import files", "square.and.arrow.down") }
                } header: { header("Music on this iPhone") }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    Toggle(isOn: Binding {
                        library.downloads.mobileData != .allowed
                    } set: { library.downloads.mobileData = $0 ? .refused : .allowed }) { label("Download on Wi-Fi only", "wifi") }.tint(.green)
                    Toggle(isOn: $savesOnMobileData) { label("Load whole songs on mobile data", "arrow.down.to.line") }.tint(.green)
                } header: { header("Mobile data") } footer: {
                    Text("Whole songs let you jump around in them, but songs you skip use more data. On Wi-Fi they always load whole. Hotspots count as mobile data.")
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    Toggle(isOn: $onlineLyrics) { label("Look up lyrics online", "quote.bubble") }.tint(.green)
                    if onlineLyrics { key(Paxsenix.service, $hasPaxsenix) }
                    Toggle(isOn: $onlineArtists) { label("Look up artists online", "person") }.tint(.green)
                    if onlineArtists { key(Fanart.service, $hasFanart) }
                } header: { header("Online lookups") } footer: {
                    Text("LRCLIB gets the title, artist, album and length of songs whose lyrics you open or that you download. With a Paxsenix key, Apple gets the title and artist, and Paxsenix gets the song's Apple Music id.\n\nYour server is asked about artists first. If it has no photo or biography, fanart.tv gets the artist's MusicBrainz id if you added a key, and TheAudioDB gets the id or the name.")
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    Toggle(isOn: $showsHigher) { label("Show all rate changes", "waveform") }.tint(.green)
                } header: { header("Player") } footer: {
                    Text("Tap the quality in the player to see when a song plays at a lower sample rate than its own. This shows higher rates too, which lose nothing.")
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    LabeledContent { Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") } label: { label("Version", "info.circle") }
                    SwiftUI.Link(destination: URL(string: "https://github.com/peebstr/peebify/issues/new/choose")!) { label("Report a bug", "ladybug") }
                } header: { header("About") }
                .listRowBackground(Color.white.opacity(0.08))
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .musicImporter(isPresented: $showsImporter)
        }
        .onChange(of: router.opened) { dismiss() }
    }

    private var server: String { library.server == nil ? "Not connected" : library.isOnline ? "Online" : "Offline" }

    private var account: String {
        if soulseek.account == nil { return "Not signed in" }
        return switch soulseek.status {
        case .online: "Online"
        case .connecting: "Connecting…"
        default: "Offline"
        }
    }

    private func header(_ title: String) -> some View { Text(title).font(.mono(.footnote, .bold)) }

    private func key(_ service: KeyService, _ hasKey: Binding<Bool>) -> some View {
        NavigationLink { KeyView(service: service, hasKey: hasKey).blackPage() } label: { row("\(service.name) key", "key", hasKey.wrappedValue ? "Saved" : "None") }
    }

    private func row(_ title: String, _ icon: String, _ value: String) -> some View {
        LabeledContent { Text(value) } label: { label(title, icon) }
    }

    /// Set on each label, because a form gives the ones in its rows a style of its own.
    private func label(_ title: String, _ icon: String) -> some View { Label(title, systemImage: icon).labelStyle(RoomyLabelStyle()) }
}

extension View {
    /// For pages opened inside a sheet, which iOS makes grey.
    func blackPage() -> some View { containerBackground(.black, for: .navigation) }

    /// Goes before a page's own toolbar, or iOS puts the settings button left of the others.
    func tabRoot(_ name: String) -> some View {
        navigationTitle(name).navigationBarTitleDisplayMode(.inline).toolbar(removing: .title).modifier(SettingsButton())
    }
}

private struct SettingsButton: ViewModifier {
    @State private var isOpen = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                ToolbarItem(placement: .topBarTrailing) { Button("Settings", systemImage: "gearshape") { isOpen = true } }
            }
            .sheet(isPresented: $isOpen) { SettingsView() }
    }
}

extension View {
    func musicImporter(isPresented: Binding<Bool>) -> some View { modifier(MusicImporter(isPresented: isPresented)) }
}

private struct MusicImporter: ViewModifier {
    @Environment(Library.self) private var library
    @State private var export: URL?
    @State private var asks = false
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $isPresented, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls):
                if urls.count == 1, Export.isIn(urls[0]) { (export, asks) = (urls[0], true) } else { Task { await library.importFiles(urls) } }
            case .failure(let error): library.notice = Notice("Couldn't import", error)
            }
        }
        .alert("Import this export?", isPresented: $asks, presenting: export) { folder in
            Button("Import") { Task { await library.restore(from: folder) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Adds the songs, playlists, history, play counts, favorites and corrections in \"\($0.lastPathComponent)\". Nothing you have now is removed.") }
    }
}
