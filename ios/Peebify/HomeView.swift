import SwiftUI

struct HomeView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router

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
            Text(title).sectionTitle()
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
                    Text(library.counts).font(.mono(.footnote)).foregroundStyle(.secondary)
                    OfflineLine()
                }
                .padding(.horizontal)
                VStack(alignment: .leading, spacing: 4) {
                    NavigationLink(value: Shelf.playlists) { header("Playlists") }
                        .buttonStyle(.plain).accessibilityHint("Opens all your playlists")
                    PlaylistShelf()
                }
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        NavigationLink(value: Shelf.history) { header("Recently played") }
                            .buttonStyle(.plain).accessibilityHint("Opens your history")
                        AlbumRow(albums: recent)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Mixes").sectionTitle()
                    MixGrid()
                }
                .padding(.horizontal)
                VStack(alignment: .leading, spacing: 4) {
                    NavigationLink(value: Shelf.newest) { header("Recently added") }
                        .buttonStyle(.plain).accessibilityHint("Opens your newest albums")
                    AlbumRow(albums: Array(library.newestAlbums.prefix(20)))
                }
            }
            .padding(.bottom)
        }
        .refreshable { await library.refresh(force: true) }
    }
}

struct NewestView: View {
    @Environment(Library.self) private var library

    var body: some View {
        ScrollView { AlbumGrid(albums: Array(library.newestAlbums.prefix(100))).padding() }.pageTitle("Recently added")
    }
}

private struct AlbumRow: View {
    let albums: [Album]

    var body: some View {
        SideScroller {
            ForEach(albums) { AlbumCell(album: $0, showsQuality: false).frame(width: 150).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

struct SideScroller<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 14) { content }.scrollTargetLayout()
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
            Label(library.isClogged ? library.trouble : "Server offline. Music on this iPhone still plays.", systemImage: "wifi.slash")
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
