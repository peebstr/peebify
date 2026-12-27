import SwiftUI

/// A sheet with a close button. Screens inside can also be pushed from Settings.
struct Sheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            content.toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
        }
        .presentationBackground { Style.sheet }
    }
}

struct SettingsView: View {
    @Environment(Library.self) private var library
    @Environment(Soulseek.self) private var soulseek
    @AppStorage(Lyrics.onlineKey) private var onlineLyrics = true
    @AppStorage(ArtistInfo.onlineKey) private var onlineArtists = true
    @State private var showsImporter = false

    var body: some View {
        Sheet {
            Form {
                Section {
                    NavigationLink { ServerView() } label: { row("Server", "server.rack", server) }
                    NavigationLink { SoulseekSettings() } label: { row("Soulseek", "point.3.connected.trianglepath.dotted", account) }
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    NavigationLink { StorageView() } label: { Label("Storage", systemImage: "internaldrive") }
                    Button("Import files", systemImage: "square.and.arrow.down") { showsImporter = true }
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    Toggle("Download on Wi-Fi only", systemImage: "wifi", isOn: Binding {
                        library.downloads.mobileData != .allowed
                    } set: { library.downloads.mobileData = $0 ? .refused : .allowed }).tint(.green)
                } footer: {
                    Text("For downloads from your server. Hotspots count as mobile data.")
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    Toggle("Lyrics from LRCLIB", systemImage: "quote.bubble", isOn: $onlineLyrics).tint(.green)
                } footer: {
                    Text("LRCLIB gets the title, artist, album and length of songs whose lyrics you open or that you download.")
                }
                .listRowBackground(Color.white.opacity(0.08))
                Section {
                    Toggle("Artists from TheAudioDB", systemImage: "person", isOn: $onlineArtists).tint(.green)
                } footer: {
                    Text("TheAudioDB gets the name of an artist when you open their page.")
                }
                .listRowBackground(Color.white.opacity(0.08))
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .musicImporter(isPresented: $showsImporter)
        }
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

    private func row(_ title: String, _ icon: String, _ value: String) -> some View {
        LabeledContent { Text(value) } label: { Label(title, systemImage: icon) }
    }
}

extension View {
    /// In the same corner of every tab.
    func settingsButton() -> some View { modifier(SettingsButton()) }
}

private struct SettingsButton: ViewModifier {
    @State private var isOpen = false

    func body(content: Content) -> some View {
        content
            .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Settings", systemImage: "gearshape") { isOpen = true } } }
            .sheet(isPresented: $isOpen) { SettingsView() }
    }
}

extension View {
    func musicImporter(isPresented: Binding<Bool>) -> some View { modifier(MusicImporter(isPresented: isPresented)) }
}

private struct MusicImporter: ViewModifier {
    @Environment(Library.self) private var library
    @Binding var isPresented: Bool

    func body(content: Content) -> some View {
        content.fileImporter(isPresented: $isPresented, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await library.importFiles(urls) }
            case .failure(let error): library.message = error.localizedDescription
            }
        }
    }
}
