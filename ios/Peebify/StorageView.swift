import SwiftUI

struct StorageView: View {
    @Environment(Library.self) private var library
    @Environment(Soulseek.self) private var soulseek
    @Environment(Player.self) private var player
    @State private var usage: Storage.Usage?
    @State private var deleting: String?
    @State private var showsImporter = false

    var body: some View {
        List {
            if let usage {
                Section {
                    LabeledContent("Imported and Soulseek", value: size(usage.imported))
                    LabeledContent("Downloaded from server", value: size(usage.downloaded))
                    LabeledContent("Covers", value: size(usage.covers))
                    if usage.unfinished > 0 {
                        LabeledContent("Unfinished downloads", value: size(usage.unfinished))
                        if !soulseek.downloads.contains(where: \.isActive) {
                            Button("Clear unfinished downloads") {
                                Storage.clearIncoming()
                                Task { await measure() }
                            }
                            .tint(.blue)
                        }
                    }
                    LabeledContent("Free on this iPhone", value: size(usage.free))
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    ExportButton()
                    Button(library.importing == nil ? "Import an export" : "Importing…") { showsImporter = true }.tint(.blue)
                        .disabled(library.importing != nil).musicImporter(isPresented: $showsImporter)
                } footer: {
                    Text("Saves a folder with the songs that are only on this iPhone, your playlists, history, play counts, favorites and corrections. It has no passwords or server address. Importing it adds what's missing and removes nothing.")
                }
                .listRowBackground(Color.white.opacity(0.08))
                if !usage.songs.isEmpty {
                    Section {
                        ForEach(usage.songs) { song in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.track.title).foregroundStyle(song.id == player.current?.id ? Style.accent : .white)
                                    if library.duplicates.contains(where: { $0.copy.id == song.id }) {
                                        Text("Duplicate · \(song.track.badge)").font(.mono(.footnote)).foregroundStyle(.orange)
                                    }
                                    Text(song.track.artist).font(.mono(.footnote)).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(size(song.size)).font(.mono(.footnote)).foregroundStyle(.secondary)
                                if song.id == player.current?.id { PlayingIcon() }
                            }
                            .contentShape(.rect)
                            .trackMenu(song.track, removal: Removal(title: "Delete from this iPhone", deletes: true) { deleting = song.id })
                            .swipeActions(allowsFullSwipe: false) {
                                // The destructive role would take the row away before you confirm.
                                Button("Delete", systemImage: "trash") { deleting = song.id }.tint(.red)
                            }
                            .confirmationDialog(
                                "Delete \"\(song.track.title)\" from this iPhone?",
                                isPresented: Binding { deleting == song.id } set: { if !$0 { deleting = nil } }, titleVisibility: .visible
                            ) {
                                Button("Delete", role: .destructive) { delete(song) }
                            } message: {
                                Text(library.importedFile(song.track) == nil ? "You can download it from your server again."
                                    : "This can't be undone. Songs on your server stay there.")
                            }
                        }
                    } header: { Text("Largest first") } footer: {
                        Text("Swipe left on a song, or hold it, to delete it from this iPhone. Songs on your server stay there.")
                    }
                    .listRowBackground(Color.white.opacity(0.08))
                }
            }
        }
        .scrollContentBackground(.hidden)
        .overlay { if usage == nil { ProgressView() } }
        .navigationTitle("Storage and export")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: [library.tracks.count, library.duplicates.count, library.downloads.saved.count]) { await measure() }
    }

    private func size(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file)) }

    private func measure() async {
        let measured = await Storage.usage((library.tracks + library.osu + library.duplicates.map(\.copy)).compactMap { track in library.localFile(track).map { (track, $0) } })
        withAnimation { usage = measured }
    }

    private func delete(_ song: Storage.Usage.Song) {
        library.deleteFromPhone(song.track)
        withAnimation { usage?.songs.removeAll { $0.id == song.id } }
        Task {
            await library.rescan()
            soulseek.checkFiles()
            await soulseek.updateShares()
            await measure()
        }
    }
}
