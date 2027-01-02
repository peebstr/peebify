import SwiftUI

struct LyricsView: View {
    private enum Phase { case loading, found(Lyrics), missing(String), offer(LRCLIB.Offer, Track) }

    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Binding var stale: String?
    let lookups: Int
    @State private var phase = Phase.loading
    @State private var active: Int?
    @State private var background: Set<Lyrics.Line> = []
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
        let vocals = vocals(lyrics)
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: lyrics.isSynced ? 18 : 6) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { position, line in
                        if let time = line.time {
                            let hosts = position == (active ?? 0) && !vocals.isEmpty
                            if !line.text.isEmpty || line.background == nil || hosts {
                                VStack(spacing: 8) {
                                    if !line.text.isEmpty || line.background == nil {
                                        Button { lastTouch = .distantPast; player.seek(to: time) } label: {
                                            VStack(alignment: .leading, spacing: 4) {
                                                Group {
                                                    if line.isBreak { BreakDots(line: line, isActive: position == active) } else { SungText(line: line, isActive: position == active) }
                                                }
                                                .font(.mono(.title2, .bold))
                                                reading(readings[safe: position] ?? nil, .body, isActive: position == active)
                                            }
                                                .opacity(position == active ? 1 : 0.35)
                                                // 18 points beside 22. Scaled, since another font size would wrap the lines anew.
                                                .scaleEffect(position == active ? 1 : 18 / 22, anchor: .leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .contentShape(.rect)
                                        }
                                        .accessibilityAddTraits(position == active ? .isSelected : [])
                                        .accessibilityValue(line.background.map { "Background vocals: " + $0.map(\.text).joined(separator: ", ") } ?? "")
                                        .id(Self.place(position))
                                    }
                                    if hosts {
                                        // Only holds the space. Vocals drawn in the row itself would start over at every new line.
                                        backgroundVocals(vocals).hidden().anchorPreference(key: VocalsPlace.self, value: .bounds) { $0 }
                                    }
                                }
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.text.isEmpty ? " " : line.text).font(.mono(.body))
                                reading(readings[safe: position] ?? nil, .footnote, isActive: false)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlayPreferenceValue(VocalsPlace.self) { place in
                    if let place {
                        GeometryReader { list in
                            backgroundVocals(vocals).frame(width: list[place].width).offset(y: list[place].minY)
                        }
                        .transition(.opacity)
                    }
                }
                .padding(.vertical, 40)
                .animation(.easeInOut(duration: 0.35), value: active)
                .animation(.easeInOut(duration: 0.35), value: background)
            }
            .scrollIndicators(.hidden)
            .onScrollPhaseChange { _, phase in if phase == .interacting { lastTouch = .now } }
            .onChange(of: active, initial: true) {
                guard let active, Date.now.timeIntervalSince(lastTouch) > 4 else { return }
                withAnimation(.easeInOut(duration: 0.35)) { scroll.scrollTo(Self.place(active), anchor: .center) }
            }
        }
        .mask(LinearGradient(stops: [
            .init(color: .clear, location: 0), .init(color: .white, location: 0.1),
            .init(color: .white, location: 0.9), .init(color: .clear, location: 1),
        ], startPoint: .top, endPoint: .bottom))
    }

    private static func place(_ position: Int) -> String { "line \(position)" }

    private func vocals(_ lyrics: Lyrics) -> [Vocals] {
        lyrics.lines.enumerated().flatMap { position, line in
            (line.background ?? []).enumerated().filter { _, vocals in vocals.words == nil ? position == active : background.contains(vocals) }
                .map { place, vocals in Vocals(id: [position, place], line: vocals, reading: (readings[safe: position] ?? nil)?.background?[safe: place]) }
        }
    }

    private func backgroundVocals(_ vocals: [Vocals]) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(vocals) { vocals in
                Button { lastTouch = .distantPast; player.seek(to: vocals.line.time ?? 0) } label: {
                    VStack(alignment: .trailing, spacing: 2) {
                        SungText(line: vocals.line, isActive: true).font(.mono(.body, .bold))
                        reading(vocals.reading, .footnote, isActive: true)
                    }
                    .multilineTextAlignment(.trailing)
                    .contentShape(.rect)
                }
                .accessibilityLabel("Background vocals: \(vocals.line.text)")
            }
        }
        .padding(.leading, 48)
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    @ViewBuilder private func reading(_ line: Lyrics.Line?, _ style: Font.TextStyle, isActive: Bool) -> some View {
        if romanizes, let line, !line.text.isEmpty {
            SungText(line: line, isActive: isActive).font(.mono(style)).opacity(0.75).accessibilityHidden(true)
        }
    }

    private func load() async {
        phase = .loading
        active = nil
        background = []
        lastTouch = .distantPast
        guard let track = player.current else { return }
        let again = stale == track.id
        stale = nil
        do {
            let lyrics = try await Lyrics.find(track, file: library.localFile(track), server: library.server, again: again)
            if let lyrics { await show(lyrics) }
            if !again, let lyrics, lyrics.mayHideBackground {
                if let split = try? await Lyrics.find(track, file: library.localFile(track), server: library.server, again: true), split.lines != lyrics.lines { await show(split) }
            } else if let better = await Lyrics.timed(lyrics, for: track) { await show(better) } else if lyrics == nil {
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
            let time = player.time + 0.15, now = shown.index(at: time), sung = shown.background(at: time)
            if now != active { active = now }
            if sung != background { background = sung }
            await SungText.pause(.milliseconds(150))
        }
    }
}

private struct Vocals: Identifiable {
    let id: [Int]
    let line: Lyrics.Line
    let reading: Lyrics.Line?
}

private struct VocalsPlace: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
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

private extension Array {
    subscript(safe place: Int) -> Element? { indices.contains(place) ? self[place] : nil }
}
