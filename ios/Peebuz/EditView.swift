import SwiftUI

/// Changes how an imported song shows up in Peebuz. The file keeps its own tags.
struct EditView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    let track: Track
    @State private var edit: Edit
    @State private var number: String
    @State private var disc: String
    @State private var cover: Data?
    @State private var matches: [MusicBrainz.Match]?
    @State private var isBusy = false
    @FocusState private var isTyping: Bool
    @State private var problem: String?

    init(track: Track) {
        self.track = track
        _edit = State(initialValue: Edit(track))
        _number = State(initialValue: track.number > 0 ? "\(track.number)" : "")
        _disc = State(initialValue: "\(track.disc)")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Spacer()
                        Group {
                            if let cover, let image = UIImage(data: cover) { Image(uiImage: image).resizable().scaledToFill() }
                            else { Cover(id: edit.coverID, points: 140) }
                        }
                        .frame(width: 140, height: 140).clipShape(.rect(cornerRadius: 12))
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
                Section {
                    field("Title", $edit.title)
                    field("Artist", $edit.artist)
                    field("Album", $edit.album)
                    field("Album artist", $edit.albumArtist)
                    field("Track", $number).keyboardType(.numberPad)
                    field("Disc", $disc).keyboardType(.numberPad)
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    Button(isBusy ? "Looking…" : "Find on MusicBrainz") { Task { await find() } }
                        .disabled(isBusy || edit.title.isEmpty).tint(.blue)
                    if let problem { Text(problem).font(.mono(.footnote)).foregroundStyle(.red) }
                    if let matches, matches.isEmpty { Text("No matches. Correct the title or artist and try again.").font(.mono(.footnote)).foregroundStyle(.secondary) }
                    ForEach((matches ?? []).prefix(15)) { match in
                        Button { Task { await use(match) } } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(match.title)
                                Text([match.artist, match.album, match.year].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.mono(.footnote)).foregroundStyle(.secondary)
                            }
                            .lineLimit(2)
                        }
                    }
                } footer: {
                    Text("Sends the title and artist to MusicBrainz. Changes stay in Peebuz, and the file keeps its own tags.")
                }
                .listRowBackground(Color.white.opacity(0.08))
                if library.isEdited(track) {
                    Section {
                        Button("Go back to the file's own details", role: .destructive) {
                            library.edit(track, nil)
                            dismiss()
                        }
                    }
                    .listRowBackground(Color.white.opacity(0.08))
                }
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle("Edit details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).tint(.blue).disabled(edit.title.isEmpty || isBusy) }
            }
        }
        .presentationBackground { Style.sheet }
    }

    private func field(_ name: String, _ text: Binding<String>) -> some View {
        LabeledContent(name) { TextField(name, text: text).multilineTextAlignment(.trailing).autocorrectionDisabled().focused($isTyping) }
    }

    private func find() async {
        isTyping = false
        isBusy = true
        defer { isBusy = false }
        problem = nil
        do { matches = try await MusicBrainz.find(title: edit.title, artist: edit.artist, duration: track.duration) }
        catch { problem = error.localizedDescription }
    }

    private func use(_ match: MusicBrainz.Match) async {
        (edit.title, edit.artist, edit.album, edit.albumArtist) = (match.title, match.artist, match.album, match.albumArtist)
        number = match.number > 0 ? "\(match.number)" : ""
        disc = "\(match.disc)"
        isBusy = true
        defer { isBusy = false }
        if let found = await MusicBrainz.cover(match.release), UIImage(data: found) != nil { cover = found }
    }

    private func save() {
        edit.number = Int(number) ?? 0
        edit.disc = Int(disc) ?? 1
        library.edit(track, edit, cover: cover)
        dismiss()
    }
}
