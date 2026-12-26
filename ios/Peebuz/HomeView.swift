import SwiftUI

struct HomeView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(Router.self) private var router
    @State private var showsSettings = false

    var body: some View {
        @Bindable var router = router
        NavigationStack(path: $router.home) {
            Group {
                if library.tracks.isEmpty { EmptyLibrary() } else { content }
            }
            .navigationTitle("Home")
            .libraryDestinations()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button("Settings", systemImage: "gearshape") { showsSettings = true } }
            }
            .sheet(isPresented: $showsSettings) { SettingsView() }
        }
    }

    private var content: some View {
        let recent = library.recentAlbums()
        return ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                OfflineLine().padding(.horizontal)
                Button { player.play(library.tracks, shuffled: true) } label: {
                    Label("Shuffle everything", systemImage: "shuffle").font(.mono(.headline, .bold))
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .frosted(.rect(cornerRadius: 16), interactive: true)
                }
                .buttonStyle(.plain)
                .padding(.horizontal)
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        NavigationLink(value: Shelf.history) {
                            HStack(spacing: 6) {
                                Text("Recently played").font(.mono(.title2, .bold))
                                Image(systemName: "chevron.right").font(.mono(.footnote, .bold)).foregroundStyle(.secondary)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens your history")
                        .padding(.horizontal)
                        AlbumRow(albums: recent)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("Mixes").font(.mono(.title2, .bold))
                    MixGrid()
                }
                .padding(.horizontal)
                VStack(alignment: .leading, spacing: 12) {
                    Text("Recently added").font(.mono(.title2, .bold)).padding(.horizontal)
                    AlbumRow(albums: Array(library.newestAlbums.prefix(20)))
                }
            }
            .padding(.vertical)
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
        ContentUnavailableView {
            Label("No music yet", systemImage: "music.note")
        } description: {
            Text(library.isSyncing ? "Loading your library…" : "Connect to your server, or add files from this iPhone.")
        } actions: {
            Button("Connect to server") { showsServer = true }.buttonStyle(.borderedProminent).tint(.blue)
            Button("Import files") { showsImporter = true }.tint(.blue)
        }
        .sheet(isPresented: $showsServer) { Sheet { ServerView() } }
        .musicImporter(isPresented: $showsImporter)
    }
}
