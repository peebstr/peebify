import SwiftUI

struct LyricsView: View {
    private enum Phase { case loading, found(Lyrics), missing(String), offer(LRCLIB.Offer, Track) }

    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Binding var stale: String?
    let lookups: Int
    @State private var phase = Phase.loading
    @State private var active: Int?
    @State private var accepted = 0
    @AppStorage(Romanizer.key) private var romanizes = true
    @State private var readings: [Lyrics.Line?] = []
    @State private var lastTouch = Date.distantPast

    var body: some View {
        Group {
            switch phase {
            case .loading: ProgressView()
            case .missing(let reason): Text(reason).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center)
            case .offer(let offer, let track): question(offer, track)
            case .found(let lyrics) where lyrics.lines.isEmpty: Text("Instrumental").foregroundStyle(.white.opacity(0.65))
            case .found(let lyrics): list(lyrics)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(lookups) \(accepted) \(player.current?.id ?? "")") { await load() }
        .task(id: shown) { await follow() }
    }

    private var shown: Lyrics? { if case .found(let lyrics) = phase { lyrics } else { nil } }

    private func question(_ offer: LRCLIB.Offer, _ track: Track) -> some View {
        VStack(spacing: 12) {
            Text("Lyrics exist for a \(Track.clock(offer.duration)) version. Yours is \(Track.clock(track.duration)).")
            Text("The lines may come at the wrong time.").font(.mono(.footnote)).foregroundStyle(.white.opacity(0.65))
            Button {
                do {
                    try offer.lyrics.save(for: track)
                    accepted += 1
                } catch { phase = .missing("Couldn't save the lyrics. \(error.localizedDescription)") }
            } label: { Text("Use anyway").font(.mono(.subheadline, .bold)).frame(minHeight: 44).contentShape(.rect) }
                .buttonStyle(.plain).foregroundStyle(Style.accent)
        }
        .multilineTextAlignment(.center)
    }

    private func list(_ lyrics: Lyrics) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: lyrics.isSynced ? 18 : 6) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { position, line in
                        if let time = line.time {
                            Button { lastTouch = .distantPast; player.seek(to: time) } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Group {
                                        if line.isBreak { BreakDots(line: line, isActive: position == active) } else { SungText(line: line, isActive: position == active) }
                                    }
                                    .font(.mono(.title2, .bold))
                                    reading(position, .body)
                                }
                                    .opacity(position == active ? 1 : 0.35)
                                    // 18 points beside 22. Scaled, since another font size would wrap the lines anew.
                                    .scaleEffect(position == active ? 1 : 18 / 22, anchor: .leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(.rect)
                            }
                            .accessibilityAddTraits(position == active ? .isSelected : [])
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.text.isEmpty ? " " : line.text).font(.mono(.body))
                                reading(position, .footnote)
                            }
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

    @ViewBuilder private func reading(_ position: Int, _ style: Font.TextStyle) -> some View {
        if romanizes, readings.indices.contains(position), let line = readings[position] {
            SungText(line: line, isActive: position == active).font(.mono(style)).opacity(0.75).accessibilityHidden(true)
        }
    }

    private func load() async {
        phase = .loading
        active = nil
        lastTouch = .distantPast
        guard let track = player.current else { return }
        let again = stale == track.id
        stale = nil
        do {
            let lyrics = try await Lyrics.find(track, file: library.localFile(track), server: library.server, again: again)
            if let lyrics { await show(lyrics) }
            if let better = await Lyrics.timed(lyrics, for: track) { await show(better) } else if lyrics == nil {
                let offer = await Lyrics.ofAnotherLength(track)
                if !Task.isCancelled { phase = offer.map { .offer($0, track) } ?? .missing("No lyrics found.") }
            }
        } catch {
            if !Task.isCancelled { phase = .missing("Couldn't load lyrics. \(error.localizedDescription)") }
        }
    }

    private func show(_ lyrics: Lyrics) async {
        let (shown, sung) = lyrics.withBreaks().readings
        let found = await Romanizer.lines(sung)
        guard !Task.isCancelled else { return }
        readings = found
        withAnimation(.easeInOut(duration: 0.25)) { phase = .found(shown) }
    }

    private func follow() async {
        guard let shown, shown.isSynced else { return }
        while !Task.isCancelled {
            let now = shown.index(at: player.time + 0.15)
            if now != active { active = now }
            await SungText.pause(.milliseconds(150))
        }
    }
}

private struct BreakDots: View {
    @Environment(Player.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let line: Lyrics.Line
    let isActive: Bool
    private let softness = 0.5

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isActive)) { _ in
            LinearGradient(colors: [.white, .white.opacity(isActive ? 0.3 : 1)], startPoint: UnitPoint(x: filled, y: 0.5), endPoint: UnitPoint(x: filled + softness, y: 0.5))
                .mask { HStack(spacing: 7) { ForEach(0..<3, id: \.self) { _ in Circle().frame(width: 7).scaleEffect(breath) } } }
                .frame(width: 37, height: 26, alignment: .leading)
        }
        .accessibilityElement()
        .accessibilityLabel("Instrumental break")
    }

    private var breath: Double { isActive && !reduceMotion ? 1 + 0.1 * sin(player.time * .pi / 2) : 1 }

    private var filled: Double {
        guard isActive, let start = line.time, let end = line.end else { return 0 }
        return min(max((player.time - start) / (end - start), 0), 1) * (1 + softness) - softness
    }
}

private struct SungText: View {
    @Environment(Player.self) private var player
    let line: Lyrics.Line
    let isActive: Bool
    @State private var light: [Double] = []

    var body: some View {
        // Fades by hand, because iOS drops detailed kanji for a moment when it animates the text.
        text.contentTransition(.identity).task(id: isActive) {
            guard isActive, let words = line.words else { return light = [] }
            light = words.map { _ in 1 }
            while !Task.isCancelled {
                let time = player.time + 0.05, now = zip(words, light).map { $0.time <= time ? min(1, $1 + 0.11) : max(0.35, $1 - 0.11) }
                if now != light { light = now }
                await Self.pause(.milliseconds(33))
            }
        }
    }

    private var text: Text {
        guard isActive, let words = line.words, light.count == words.count else { return Text(line.text.isEmpty ? "♪" : line.text) }
        return Text(zip(words, light).reduce(into: AttributedString()) { result, word in
            var part = AttributedString(word.0.text)
            part.foregroundColor = .white.opacity(word.1)
            result += part
        })
    }

    static func pause(_ time: Duration) async {
        // Playback keeps the app running with the screen off.
        try? await Task.sleep(for: UIApplication.shared.applicationState == .background ? .seconds(2) : time)
    }
}
