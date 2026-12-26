import SwiftUI

struct StorageView: View {
    @Environment(Library.self) private var library
    @Environment(Soulseek.self) private var soulseek
    @Environment(\.dismiss) private var dismiss
    @State private var usage: Storage.Usage?

    var body: some View {
        NavigationStack {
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
                        ForEach(usage.songs) { song in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(song.track.title)
                                    Text(song.track.artist).font(.mono(.footnote)).foregroundStyle(.secondary)
                                }
                                .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(size(song.size)).font(.mono(.footnote)).foregroundStyle(.secondary)
                            }
                            .swipeActions(allowsFullSwipe: false) {
                                Button("Delete", systemImage: "trash", role: .destructive) { delete(song) }.tint(.red)
                            }
                        }
                    } header: { Text("Largest first") } footer: {
                        Text("Swipe left on a song to delete it from this iPhone. Songs on your server stay there.")
                    }
                    .listRowBackground(Color.white.opacity(0.08))
                }
            }
            .scrollContentBackground(.hidden)
            .overlay { if usage == nil { ProgressView() } }
            .navigationTitle("Storage")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .task { await measure() }
        }
        .presentationBackground { Style.sheet }
    }

    private func size(_ bytes: Int) -> String { bytes.formatted(.byteCount(style: .file)) }

    private func measure() async {
        usage = await Storage.usage(library.tracks.compactMap { track in library.localFile(track).map { (track, $0) } })
    }

    private func delete(_ song: Storage.Usage.Song) {
        library.deleteFromPhone(song.track)
        usage?.songs.removeAll { $0.id == song.id }
        Task {
            await library.rescan()
            soulseek.checkFiles()
            await soulseek.updateShares()
            await measure()
        }
    }
}
