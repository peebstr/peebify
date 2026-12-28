import SwiftUI

struct LyricsView: View {
    private enum Phase { case loading, found(Lyrics), missing(String) }

    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    /// The song to look up again instead of showing what's saved.
    @Binding var stale: String?
    /// Goes up with every new request.
    let lookups: Int
    @State private var phase = Phase.loading
    @State private var active: Int?
    @State private var lastTouch = Date.distantPast

    var body: some View {
        Group {
            switch phase {
            case .loading: ProgressView()
            case .missing(let reason): Text(reason).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center)
            case .found(let lyrics) where lyrics.lines.isEmpty: Text("Instrumental").foregroundStyle(.white.opacity(0.65))
            case .found(let lyrics): list(lyrics)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(lookups) \(player.current?.id ?? "")") { await follow() }
    }

    private func list(_ lyrics: Lyrics) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: lyrics.isSynced ? 18 : 6) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { position, line in
                        if let time = line.time {
                            Button { lastTouch = .distantPast; player.seek(to: time) } label: {
                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(.mono(.title2, .bold))
                                    .opacity(position == active ? 1 : 0.35)
                                    // 18 points beside 22. Scaled, since another font size would wrap the lines anew.
                                    .scaleEffect(position == active ? 1 : 18 / 22, anchor: .leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .accessibilityAddTraits(position == active ? .isSelected : [])
                        } else {
                            Text(line.text.isEmpty ? " " : line.text).font(.mono(.body))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 40)
                .animation(.easeInOut(duration: 0.35), value: active)
            }
            .scrollIndicators(.hidden)
            .onScrollPhaseChange { _, phase in if phase == .interacting { lastTouch = .now } }
            .onChange(of: active, initial: true) {
                guard let active, Date.now.timeIntervalSince(lastTouch) > 4 else { return }
                withAnimation(.easeInOut(duration: 0.35)) { scroll.scrollTo(active, anchor: .center) }
            }
        }
        .mask(LinearGradient(stops: [
            .init(color: .clear, location: 0), .init(color: .white, location: 0.1),
            .init(color: .white, location: 0.9), .init(color: .clear, location: 1),
        ], startPoint: .top, endPoint: .bottom))
    }

    private func follow() async {
        phase = .loading
        active = nil
        lastTouch = .distantPast
        guard let track = player.current else { return }
        let again = stale == track.id
        stale = nil
        do {
            guard let lyrics = try await Lyrics.find(track, file: library.localFile(track), server: library.server, again: again) else {
                if !Task.isCancelled { phase = .missing("No lyrics found.") }
                return
            }
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) { phase = .found(lyrics) }
            while lyrics.isSynced, !Task.isCancelled {
                let now = lyrics.index(at: player.time + 0.15)
                if now != active { active = now }
                // Playback keeps the app running with the screen off.
                try await Task.sleep(for: .milliseconds(UIApplication.shared.applicationState == .background ? 2000 : 150))
            }
        } catch {
            if !Task.isCancelled { phase = .missing("Couldn't load lyrics. \(error.localizedDescription)") }
        }
    }
}
