import AVKit
import SwiftUI

struct MiniPlayer: View {
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @Environment(Player.self) private var player
    let open: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Cover(id: player.current?.coverID, points: 60).frame(width: 32, height: 32).clipShape(.rect(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(player.current?.title ?? "").font(.mono(.subheadline, .medium))
                        Text(player.current?.artist ?? "").font(.mono(.caption2)).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
                .animation(.easeInOut(duration: 0.25), value: player.current?.id)
            }
            .accessibilityIdentifier("mini player")
            .accessibilityHint("Opens the player")
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() }
                .buttonStyle(.icon)
                .contentTransition(.symbolEffect(.replace))
            // Collapsed, there's only room for the title.
            if placement != .inline {
                Button("Next", systemImage: "forward.fill") { player.next() }.buttonStyle(.icon)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        // The system keeps this bar the same height at every text size.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

struct PlayerView: View {
    @Environment(Library.self) private var library
    @Environment(Router.self) private var router
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var showsQueue = false
    @State private var showsBitRate = false
    @State private var showsLyrics = false
    @State private var isAdding = false
    @State private var info: Track?
    @State private var staleLyrics: String?
    @State private var lyricsLookups = 0

    private var album: Album? { player.current.flatMap(library.album) }

    private func openArtist() { if let track = player.current { router.open(track.mainArtist) } }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack {
                    Button("Close", systemImage: "chevron.down") { dismiss() }.buttonStyle(.icon)
                    Spacer()
                    Button { if let album { router.open(album) } } label: {
                        Text(player.current?.album ?? "").font(.mono(.footnote, .bold)).lineLimit(1).frame(minHeight: 44).contentShape(.rect)
                    }
                    .allowsHitTesting(album != nil)
                    .accessibilityHint("Opens the album")
                    Spacer()
                    Menu {
                        Button("Add to playlist", systemImage: "text.badge.plus") { isAdding = true }
                        if let album {
                            Section {
                                Button("Go to album", systemImage: "square.stack") { router.open(album) }
                                Button("Go to artist", systemImage: "person") { openArtist() }
                            }
                        }
                        Button("Look up lyrics again", systemImage: "arrow.clockwise") {
                            staleLyrics = player.current?.id
                            lyricsLookups += 1
                            if !showsLyrics { toggleLyrics() }
                        }
                        Button("Song info", systemImage: "info.circle") { info = player.current }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect).accessibilityLabel("More")
                    }
                    .labelStyle(.titleAndIcon)
                    .accessibilityLabel("More")
                }
                if showsLyrics {
                    LyricsView(stale: $staleLyrics, lookups: lyricsLookups).padding(.horizontal, 12).padding(.bottom, 12).transition(.opacity)
                } else {
                    CoverPager { toggleLyrics() }.padding(.horizontal, -16).padding(.vertical, 12)
                }
            }
            .background { backdrop }
            controls
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(.black)
        .toasts(alignment: .top, inset: 52, isCovered: showsQueue)
        .onChange(of: router.opened) { dismiss() }
        .sheet(isPresented: $showsQueue) {
            QueueView().toasts().presentationDetents([.medium, .large]).presentationBackground(.black)
        }
        .sheet(item: $info) { SongInfo(shown: $0) }
        .sheet(isPresented: $isAdding) { PlaylistPicker(tracks: player.current.map { [$0] } ?? []).labelStyle(.automatic) }
    }

    private func toggleLyrics() { withAnimation(.easeInOut(duration: 0.25)) { showsLyrics.toggle() } }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    SlidingText(text: player.current?.title ?? "").font(.mono(.title2, .bold))
                    Button(action: openArtist, label: {
                        Text(player.current?.artist ?? "").font(.mono(.title3)).foregroundStyle(.white.opacity(0.65))
                            .frame(minWidth: 44, minHeight: 44, alignment: .leading).contentShape(.rect)
                    })
                    // Easier to hit, without moving anything.
                    .padding(.vertical, -11)
                    .allowsHitTesting(album != nil)
                    .accessibilityHint("Opens the artist")
                }
                .lineLimit(1)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.25), value: player.current?.id)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let track = player.current {
                    let isFavorite = library.favorites.contains(track.id)
                    Button("Favorite", systemImage: isFavorite ? "heart.fill" : "heart") { library.toggleFavorite(track) }
                        .font(.mono(.title2))
                        .buttonStyle(.icon)
                        .contentTransition(.symbolEffect(.replace))
                        .opacity(isFavorite ? 1 : 0.45)
                        .accessibilityValue(isFavorite ? "On" : "Off")
                        .sensoryFeedback(.selection, trigger: isFavorite)
                }
            }
            SeekBar().padding(.top, 16)
            quality.padding(.top, 10)
            transport.padding(.vertical, 14)
            HStack {
                Button("Lyrics", systemImage: "quote.bubble") { toggleLyrics() }
                    .buttonStyle(.icon)
                    .opacity(showsLyrics ? 1 : 0.45)
                    .accessibilityValue(showsLyrics ? "On" : "Off")
                Spacer()
                RoutePicker().frame(width: 44, height: 44).accessibilityLabel("Audio output")
                Spacer()
                Button("Queue", systemImage: "list.bullet") { showsQueue = true }.buttonStyle(.icon)
            }
            .font(.mono(.title3))
        }
        // In line with the cover.
        .padding(.horizontal, 12)
        .padding(.top, 8)
        // The cover gives way to large text, not the other way around.
        .fixedSize(horizontal: false, vertical: true)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private func isResampled(_ track: Track) -> Bool {
        track.sampleRate > 0 && player.outputRate > 0 && Track.kHz(player.outputRate) != Track.kHz(track.sampleRate)
    }

    private var quality: some View {
        VStack(spacing: 5) {
            if let failure = player.failure {
                Text(failure).foregroundStyle(.red).multilineTextAlignment(.center)
            } else if player.isReconnecting {
                Text("Reconnecting…").foregroundStyle(.white.opacity(0.65))
            } else if let track = player.current.map(library.asPlayed) {
                Button { withAnimation(.snappy) { showsBitRate.toggle() } } label: {
                    Text(track.quality + (showsBitRate && track.bitRate > 0 ? " · \(track.bitRate) kbps" : ""))
                        .font(.mono(.footnote, .bold)).lineLimit(1).minimumScaleFactor(0.6).contentTransition(.opacity)
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.3)))
                        .frame(minHeight: 44).contentShape(.rect)
                }
                // Easier to hit, without moving anything.
                .padding(.vertical, -8)
                .accessibilityIdentifier("quality")
                .accessibilityHint("Shows or hides the bit rate")
                HStack(spacing: 4) {
                    Image(systemName: library.localFile(track) == nil ? "antenna.radiowaves.left.and.right" : "iphone")
                        .accessibilityLabel(library.localFile(track) == nil ? "Streaming" : "On this iPhone")
                    Text(isResampled(track) ? "Resampled to \(Track.kHz(player.outputRate)) · \(player.output)" : player.output).lineLimit(1)
                }
                .font(.mono(.caption2))
                .foregroundStyle(.white.opacity(0.65))
            }
        }
        .font(.mono(.footnote))
        .frame(maxWidth: .infinity, minHeight: 48)
    }

    private var transport: some View {
        HStack(spacing: 0) {
            mode("Shuffle", "shuffle", isOn: player.isShuffled, value: player.isShuffled ? "On" : "Off") { player.toggleShuffle() }
            Button("Previous", systemImage: "backward.fill") { player.previous() }.font(.mono(.title)).buttonStyle(.wideIcon)
            Button { player.toggle() } label: {
                ZStack {
                    Circle().fill(.white)
                    if player.isBuffering || player.isReconnecting {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.mono(.title)).foregroundStyle(.black).contentTransition(.symbolEffect(.replace))
                    }
                }
                // Most loads are over before the wheel is needed.
                .animation(.easeInOut(duration: 0.2).delay(player.isBuffering || player.isReconnecting ? 0.3 : 0), value: player.isBuffering || player.isReconnecting)
                .frame(width: 72, height: 72)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Button("Next", systemImage: "forward.fill") { player.next() }.font(.mono(.title)).buttonStyle(.wideIcon)
            mode("Repeat", player.repeats == .one ? "repeat.1" : "repeat", isOn: player.repeats != .off,
                 value: player.repeats == .off ? "Off" : player.repeats == .one ? "One" : "All") { player.cycleRepeat() }
        }
    }

    private func mode(_ title: String, _ icon: String, isOn: Bool, value: String, change: @escaping () -> Void) -> some View {
        Button(title, systemImage: icon, action: change)
            .font(.mono(.title3, .bold))
            .buttonStyle(.icon)
            .foregroundStyle(isOn ? Style.brightAccent : .white.opacity(0.45))
            .contentTransition(.symbolEffect(.replace))
            .animation(.easeOut(duration: 0.2), value: value)
            .accessibilityValue(value)
            .sensoryFeedback(.selection, trigger: value)
    }

    /// The cover's colors behind it, fading to black where the controls begin.
    private var backdrop: some View {
        Color.clear
            .overlay {
                Cover(id: player.current?.coverID, points: 60)
                    .scaledToFill()
                    .blur(radius: 70, opaque: true)
                    .opacity(player.current?.coverID == nil ? 0 : 0.4)
            }
            .mask(LinearGradient(stops: [.init(color: .white, location: 0.55), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            .padding(.horizontal, -16)
            .padding(.bottom, -24)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.6), value: player.current?.coverID)
            .allowsHitTesting(false)
    }
}

/// The queue's covers side by side. Swiping to another one plays it.
private struct CoverPager: View {
    @Environment(Player.self) private var player
    @State private var shown: Int?
    let tap: () -> Void

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(player.queue.indices, id: \.self) { position in
                    Cover(id: player.queue.indices.contains(position) ? player.queue[position].coverID : nil, points: 400)
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 14))
                        .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
                        .scaleEffect(player.isPlaying ? 1 : 0.9)
                        .animation(.spring(duration: 0.4), value: player.isPlaying)
                        .onTapGesture(perform: tap)
                        .padding(.horizontal, 28)
                        .containerRelativeFrame([.horizontal, .vertical])
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .scrollPosition(id: $shown)
        .onAppear { shown = player.index }
        .onChange(of: player.index) { _, index in
            guard shown != index else { return }
            // A jump far away would scroll past every cover in between.
            withAnimation(abs((shown ?? index) - index) == 1 ? .snappy : nil) { shown = index }
        }
        .onScrollPhaseChange { old, new in
            guard new == .idle, old == .decelerating || old == .interacting, let shown, shown != player.index else { return }
            player.jump(to: shown)
        }
        .accessibilityHidden(true)
    }
}

private struct SeekBar: View {
    @Environment(Player.self) private var player
    @State private var drag: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: player.isPlaying ? 0.25 : 60)) { _ in
            let duration = max(player.duration, 0.1)
            let fraction = drag ?? min(1, player.time / duration)
            VStack(spacing: 6) {
                GeometryReader { bar in
                    Capsule().fill(.white.opacity(0.22))
                        .overlay(alignment: .leading) { Rectangle().fill(.white).frame(width: bar.size.width * fraction) }
                        .clipShape(.capsule)
                        .frame(height: drag == nil ? 4 : 10)
                        .frame(maxHeight: .infinity)
                        .contentShape(.rect)
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { drag = min(1, max(0, $0.location.x / bar.size.width)) }
                                .onEnded { _ in
                                    if let drag { player.seek(to: drag * duration) }
                                    drag = nil
                                }
                        )
                        .animation(.snappy(duration: 0.15), value: drag == nil)
                }
                .frame(height: 24)
                HStack {
                    Text(Track.clock(fraction * duration))
                    Spacer()
                    Text(Track.clock(duration))
                }
                .font(.mono(.caption))
                .foregroundStyle(.white.opacity(0.65))
            }
            .accessibilityElement()
            .accessibilityIdentifier("seek")
            .accessibilityLabel("Position")
            .accessibilityValue("\(Track.clock(fraction * duration)) of \(Track.clock(duration))")
            .accessibilityAdjustableAction { player.seek(to: player.time + ($0 == .increment ? 15 : -15)) }
        }
        .sensoryFeedback(.selection, trigger: drag == nil)
    }
}

private struct QueueView: View {
    enum Page: String, CaseIterable { case queue = "Queue", history = "History" }

    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var page = Page.queue

    var body: some View {
        NavigationStack {
            ZStack {
                switch page {
                case .queue: queue
                case .history: HistoryList()
                }
            }
            .songList()
            .animation(.easeInOut(duration: 0.2), value: page)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $page) {
                        ForEach(Page.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)
                }
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly) }
                if page == .queue, player.index + 1 < player.queue.count { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
            }
        }
    }

    private var queue: some View {
        List {
            if let current = player.current {
                Section { TrackRow(track: current).trackMenu(current, queued: Queued()).plainRow() } header: { Text("Playing").font(.mono(.footnote, .bold)) }
            }
            let start = player.index + 1
            Section {
                if start >= player.queue.count { Text("Nothing").foregroundStyle(.secondary).plainRow() }
                ForEach(Listed.all(player.queue).dropFirst(start)) { row in
                    let (position, track) = (row.position, row.track)
                    Button { player.jump(to: position) } label: { TrackRow(track: track) }
                        // On the list it would turn off the swipes.
                        .buttonStyle(.row)
                        .trackMenu(track, queued: Queued(toTop: position > start ? { player.moveToTop(position) } : nil), removal: Removal(title: "Remove from queue") { player.dequeue([position]) })
                        .swipeActions(edge: .trailing) {
                            Button("Remove", systemImage: "minus.circle", role: .destructive) { player.dequeue([position]) }.tint(.red)
                        }
                }
                .onDelete { player.dequeue(IndexSet($0.map { $0 + start })) }
                .onMove { player.moveUpcoming(from: $0, to: $1) }
                .plainRow()
            } header: {
                HStack {
                    Text("Up next")
                    Spacer()
                    if start < player.queue.count {
                        Button("Clear") { player.dequeue(IndexSet(start..<player.queue.count)) }
                            .foregroundStyle(.blue).buttonStyle(.plain).frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(.rect)
                            .accessibilityLabel("Clear the queue")
                    }
                }
                .font(.mono(.footnote, .bold))
            }
        }
        // The next song leaves the list when it starts.
        .animation(.default, value: player.index)
        .animation(.default, value: player.isShuffled)
    }
}

/// Songs you've heard, by day.
struct HistoryList: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    private static func name(of day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        return Calendar.current.isDateInYesterday(day) ? "Yesterday" : day.formatted(date: .abbreviated, time: .omitted)
    }

    var body: some View {
        if library.history.isEmpty {
            Blank("Nothing played yet", "clock", "Songs show up here once you've heard half of them.")
        } else {
            let days = Dictionary(grouping: library.history) { Calendar.current.startOfDay(for: $0.start) }.sorted { $0.key > $1.key }
            List {
                ForEach(days, id: \.key) { day, plays in
                    Section {
                        ForEach(plays, id: \.start) { play in
                            Button {
                                player.playNow(play.track)
                            } label: { TrackRow(track: play.track) }
                            .buttonStyle(.row)
                            .disabled(!library.isPlayable(play.track))
                            .trackMenu(play.track)
                        }
                    } header: { Text(Self.name(of: day)).font(.mono(.footnote, .bold)) }
                }
                .plainRow()
            }
            .songList()
        }
    }
}

private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .white
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
