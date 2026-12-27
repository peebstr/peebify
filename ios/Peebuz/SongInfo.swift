import SwiftUI

/// Everything about one song, and the things you rarely do with it.
struct SongInfo: View {
    private enum Check { case none, running, done(Inspector.Verdict), unreadable }

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var check = Check.none
    @State private var isEditing = false
    @State private var confirmsDelete = false
    let shown: Track

    /// Follows edits made from here.
    private var track: Track { library.tracks.first { $0.id == shown.id } ?? shown }

    var body: some View {
        let track = track
        let played = library.asPlayed(track)
        let file = library.localFile(track)
        Sheet {
            Form {
                Section {
                    VStack(spacing: 6) {
                        Cover(id: track.coverID, points: 140).frame(width: 140, height: 140).clipShape(.rect(cornerRadius: 12)).padding(.bottom, 6)
                        Text(track.title).font(.mono(.title3, .bold))
                        Text(track.artist).font(.mono(.footnote)).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section {
                    row("Album", track.album)
                    row("Year", track.year.map(String.init))
                    row("Length", track.duration > 0 ? Track.clock(track.duration) : nil)
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    row("Format", played.format)
                    row("Bit depth", played.bitDepth > 0 ? "\(played.bitDepth)-bit" : nil)
                    row("Sample rate", played.sampleRate > 0 ? Track.kHz(played.sampleRate) : nil)
                    row("Bit rate", played.bitRate > 0 ? "\(played.bitRate) kbps" : nil)
                    row("Size", file.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }?.formatted(.byteCount(style: .file)))
                    row("Stored on", file == nil ? "Server" : library.importedFile(track) == nil ? "Server and iPhone" : "iPhone")
                }
                .listRowBackground(Color.white.opacity(0.08))
                if let file, played.bitDepth > 0 {
                    Section { quality(of: file) } footer: {
                        Text("Looks at the sound for signs that the file was made from an MP3 or a lower quality. It's a hint and can be wrong.")
                    }
                    .listRowBackground(Color.white.opacity(0.08))
                }
                if let imported = library.importedFile(track) {
                    Section {
                        if track.importedPath != nil { Button("Edit details", systemImage: "pencil") { isEditing = true } }
                        ShareLink("Share file", item: imported)
                    }
                    .listRowBackground(Color.white.opacity(0.08))
                    Section {
                        Button("Delete from this iPhone", systemImage: "trash", role: .destructive) { confirmsDelete = true }
                            .foregroundStyle(.red)
                            .deletion(of: [track], isPresented: $confirmsDelete) { dismiss() }
                    }
                    .listRowBackground(Color.white.opacity(0.08))
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Song info")
            .navigationBarTitleDisplayMode(.inline)
        }
        // The player turns these off for its icons.
        .labelStyle(.automatic)
        .buttonStyle(.automatic)
        .sheet(isPresented: $isEditing) { EditView(track: track) }
    }

    @ViewBuilder private func row(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty { LabeledContent(title, value: value) }
    }

    @ViewBuilder private func quality(of file: URL) -> some View {
        switch check {
        case .none:
            Button("Check quality", systemImage: "waveform") {
                check = .running
                Task { check = (try? await Inspector.check(file)).map(Check.done) ?? .unreadable }
            }
        case .running:
            HStack(spacing: 12) {
                ProgressView()
                Text("Checking…").foregroundStyle(.secondary)
            }
        case .done(let verdict):
            Label(verdict.text, systemImage: verdict.isSuspect ? "exclamationmark.triangle" : verdict == .fine ? "checkmark.circle" : "questionmark.circle")
                .foregroundStyle(verdict.isSuspect ? .orange : verdict == .fine ? .green : .secondary)
        case .unreadable:
            Label("iOS can't read this file well enough to check it.", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}
