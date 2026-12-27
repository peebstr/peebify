import SwiftUI

/// Everything about one song, and the things you rarely do with it.
struct SongInfo: View {
    private enum Check { case none, running(String), done(Inspector.Verdict), failed(String) }

    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var check = Check.none
    @State private var checking: Task<Void, Never>?
    @State private var asksForMobileData = false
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
                if played.bitDepth > 0, file != nil || library.server != nil {
                    Section { quality(of: track, file) } footer: { Text(note(track, file)) }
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
        // Closing the sheet stops the download and deletes the file.
        .onDisappear { checking?.cancel() }
        .sheet(isPresented: $isEditing) { EditView(track: track) }
    }

    @ViewBuilder private func row(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty { LabeledContent(title, value: value) }
    }

    @ViewBuilder private func quality(of track: Track, _ file: URL?) -> some View {
        switch check {
        case .running(let text):
            HStack(spacing: 12) {
                ProgressView()
                Text(text).foregroundStyle(.secondary)
            }
        case .done(let verdict):
            Label(verdict.text, systemImage: verdict.isSuspect ? "exclamationmark.triangle" : verdict == .fine ? "checkmark.circle" : "questionmark.circle")
                .foregroundStyle(verdict.isSuspect ? .orange : verdict == .fine ? .green : .secondary)
        case .none, .failed:
            if case .failed(let problem) = check { Label(problem, systemImage: "questionmark.circle").foregroundStyle(.secondary) }
            Button("Check quality", systemImage: "waveform") {
                if file == nil, library.downloads.isOnMobileData, library.downloads.mobileData == .ask { asksForMobileData = true } else { start(track, file) }
            }
            .disabled(file == nil && (!library.isOnline || library.downloads.isOnMobileData && library.downloads.mobileData == .refused))
            .confirmationDialog("Use mobile data for this check?", isPresented: $asksForMobileData, titleVisibility: .visible) {
                Button("Download \(size(of: track))") { start(track, file) }
            }
        }
    }

    private func note(_ track: Track, _ file: URL?) -> String {
        let hint = "Looks at the sound for signs that the file was made from an MP3 or a lower quality. It's a hint and can be wrong."
        if file != nil { return hint }
        if !library.isOnline { return "This song is on your server, which can't be reached right now." }
        if library.downloads.isOnMobileData, library.downloads.mobileData == .refused { return "This song is on your server. Checking it downloads the file, which waits for Wi-Fi. You can change that in Settings." }
        return hint + " This song is on your server, so checking it downloads \(size(of: track)). The file is deleted afterwards."
    }

    /// The server's size isn't saved, but this comes close.
    private func size(of track: Track) -> String {
        "about " + Int(track.duration * Double(track.bitRate) * 125).formatted(.byteCount(style: .file))
    }

    private func start(_ track: Track, _ local: URL?) {
        let server = library.server
        // Also right after the question above. Otherwise the rule in Settings holds, even if the network changes on the way.
        let onMobileData = library.downloads.mobileData == .allowed || library.downloads.isOnMobileData
        check = .running(local == nil ? "Downloading…" : "Checking…")
        checking = Task {
            var temporary: URL?
            defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
            do {
                if local == nil, let server { temporary = try await Downloads.temporaryFile(track, from: server, onMobileData: onMobileData) }
            } catch { return check = .failed(error.localizedDescription) }
            guard let file = local ?? temporary else { return check = .none }
            check = .running("Checking…")
            do { check = .done(try await Inspector.check(file)) } catch { check = .failed("iOS can't read this file well enough to check it.") }
        }
    }
}
