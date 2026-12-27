import SwiftUI

struct HomeView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @AppStorage("section") private var section = LibraryView.Section.albums
    @AppStorage("order") private var order = Order.title

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.home) {
            Group {
                if library.tracks.isEmpty { EmptyLibrary() } else { content }
            }
            .libraryDestinations()
            .tabRoot("Home")
        }
    }

    static func greeting(at date: Date, in calendar: Calendar = .current) -> String {
        switch calendar.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
    }

    private func header(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.mono(.title2, .bold))
            Image(systemName: "chevron.right").font(.mono(.footnote, .bold)).foregroundStyle(.secondary)
        }
        .padding(.horizontal).frame(minHeight: 44).contentShape(.rect)
    }

    private var content: some View {
        let recent = library.recentAlbums()
        return ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    TimelineView(.everyMinute) { Text(Self.greeting(at: $0.date)).font(.mono(.largeTitle, .bold)) }
                    OfflineLine()
                }
                .padding(.horizontal)
                Button { player.play(library.tracks, shuffled: true) } label: {
                    Label("Shuffle everything", systemImage: "shuffle").font(.mono(.headline, .bold))
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .frosted(.rect(cornerRadius: 16), interactive: true)
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        NavigationLink(value: Shelf.history) { header("Recently played") }
                            .buttonStyle(.plain).accessibilityHint("Opens your history")
                        AlbumRow(albums: recent)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Mixes").font(.mono(.title2, .bold))
                    MixGrid()
                }
                .padding(.horizontal)
                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        (section, order) = (.albums, .newest)
                        router.library = NavigationPath()
                        router.place = .library
                    } label: { header("Recently added") }
                        .buttonStyle(.plain).accessibilityHint("Opens your newest albums")
                    AlbumRow(albums: Array(library.newestAlbums.prefix(20)))
                }
            }
            .padding(.bottom)
        }
        .refreshable { await library.refresh(force: true) }
    }
}

private struct AlbumRow: View {
    let albums: [Album]

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(albums) { AlbumCell(album: $0, showsQuality: false).frame(width: 150).fixedSize(horizontal: false, vertical: true) }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, 16, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
    }
}

struct OfflineLine: View {
    @Environment(Library.self) private var library

    var body: some View {
        if library.server != nil, !library.isOnline, !library.isSyncing {
            Label("Server offline. Music on this iPhone still plays.", systemImage: "wifi.slash")
                .font(.mono(.footnote)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct EmptyLibrary: View {
    @Environment(Library.self) private var library
    @State private var showsServer = false
    @State private var showsImporter = false

    var body: some View {
        Group {
            if library.server == nil {
                Blank(title: "No music yet", icon: "music.note", text: "Connect to your server, or add files from this iPhone.") {
                    Button("Connect to server") { showsServer = true }.buttonStyle(.borderedProminent).tint(.blue)
                    Button("Import files") { showsImporter = true }.tint(.blue)
                }
            } else if library.isSyncing || !library.hasSynced {
                VStack(spacing: 14) {
                    ProgressView().controlSize(.large)
                    Text("Loading your library…").font(.mono(.title3, .bold))
                    Text("The first time can take a while.").font(.mono(.footnote)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Blank(
                    title: library.isOnline ? "Your server has no songs" : "Can't reach your server", icon: library.isOnline ? "music.note" : "wifi.slash",
                    text: library.isOnline ? "Add some there, or add files from this iPhone." : "Check that it's on, and your VPN if you use one."
                ) {
                    Button("Try again") { Task { await library.refresh(force: true) } }.buttonStyle(.borderedProminent).tint(.blue)
                    Button("Import files") { showsImporter = true }.tint(.blue)
                }
            }
        }
        .sheet(isPresented: $showsServer) { Sheet { ServerView() } }
        .musicImporter(isPresented: $showsImporter)
    }
}
