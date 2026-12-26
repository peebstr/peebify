import AVKit
import SwiftUI

struct MiniPlayer: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    let open: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    Cover(id: player.current?.coverID, points: 60).frame(width: 32, height: 32).clipShape(.rect(cornerRadius: 6))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(player.current?.title ?? "").font(.mono(.subheadline, .medium))
                        Text(player.current.map(library.asPlayed)?.quality ?? "").font(.mono(.caption2)).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .accessibilityHint("Opens the player")
            Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") { player.toggle() }
                .frame(width: 36, height: 36)
            Button("Next", systemImage: "forward.fill") { player.next() }.frame(width: 36, height: 36)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
    }
}

struct PlayerView: View {
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var showsQueue = false
    @State private var showsBitRate = false
    @State private var showsLyrics = false
    @State private var isAdding = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Close", systemImage: "chevron.down") { dismiss() }.frame(width: 44, height: 44)
                Spacer()
                Text(player.current?.album ?? "").font(.mono(.footnote, .bold)).lineLimit(1)
                Spacer()
                Button("Queue", systemImage: "list.bullet") { showsQueue = true }.frame(width: 44, height: 44)
            }
            if showsLyrics {
                LyricsView().padding(.horizontal, 12).padding(.bottom, 12).transition(.opacity)
            } else {
                Spacer(minLength: 12)
                Cover(id: player.current?.coverID, points: 400)
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 14))
                    .padding(.horizontal, 12)
                    .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
                    .scaleEffect(player.isPlaying ? 1 : 0.9)
                    .animation(.spring(duration: 0.4), value: player.isPlaying)
                    .onTapGesture { toggleLyrics() }
                Spacer(minLength: 20)
            }
            controls
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background { backdrop }
        .sheet(isPresented: $showsQueue) {
            QueueView().presentationDetents([.medium, .large]).presentationBackground { Style.sheet }
        }
    }

    private func toggleLyrics() { withAnimation(.easeInOut(duration: 0.25)) { showsLyrics.toggle() } }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(player.current?.title ?? "").font(.mono(.title2, .bold))
                    Text(player.current?.artist ?? "").font(.mono(.title3)).foregroundStyle(.white.opacity(0.65))
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let track = player.current {
                    let isFavorite = library.favorites.contains(track.id)
                    Button("Add to playlist", systemImage: "text.badge.plus") { isAdding = true }
                        .font(.mono(.title2))
                        .frame(width: 44, height: 44)
                        .opacity(0.45)
                        .sheet(isPresented: $isAdding) { PlaylistPicker(tracks: [track]).labelStyle(.automatic) }
                    Button("Favorite", systemImage: isFavorite ? "heart.fill" : "heart") { library.toggleFavorite(track) }
                        .font(.mono(.title2))
                        .frame(width: 44, height: 44)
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
                Button("Shuffle", systemImage: "shuffle") { player.toggleShuffle() }
                    .opacity(player.isShuffled ? 1 : 0.45)
                    .accessibilityValue(player.isShuffled ? "On" : "Off")
                Spacer()
                Button("Lyrics", systemImage: "quote.bubble") { toggleLyrics() }
                    .opacity(showsLyrics ? 1 : 0.45)
                    .accessibilityValue(showsLyrics ? "On" : "Off")
                Spacer()
                RoutePicker().frame(width: 44, height: 44).accessibilityLabel("Audio output")
                Spacer()
                Button("Repeat", systemImage: player.repeats == .one ? "repeat.1" : "repeat") { player.cycleRepeat() }
                    .opacity(player.repeats == .off ? 0.45 : 1)
                    .accessibilityValue(player.repeats == .off ? "Off" : player.repeats == .one ? "One" : "All")
            }
            .font(.mono(.title3))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frosted(.rect(cornerRadius: 32))
    }

    private func isResampled(_ track: Track) -> Bool {
        track.sampleRate > 0 && player.outputRate > 0 && Track.kHz(player.outputRate) != Track.kHz(track.sampleRate)
    }

    private var quality: some View {
        VStack(spacing: 5) {
            if let failure = player.failure {
                Text(failure).foregroundStyle(.red).multilineTextAlignment(.center)
            } else if let track = player.current.map(library.asPlayed) {
                Button { showsBitRate.toggle() } label: {
                    Text(track.quality + (showsBitRate && track.bitRate > 0 ? " · \(track.bitRate) kbps" : ""))
                        .font(.mono(.footnote, .bold))
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        .overlay(Capsule().strokeBorder(.white.opacity(0.3)))
                }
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
        HStack {
            Button("Previous", systemImage: "backward.fill") { player.previous() }.font(.mono(.title)).frame(maxWidth: .infinity)
            Button { player.toggle() } label: {
                ZStack {
                    Circle().fill(.white)
                    if player.isBuffering {
                        ProgressView().tint(.black)
                    } else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.mono(.title)).foregroundStyle(.black).contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 72, height: 72)
            }
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
            Button("Next", systemImage: "forward.fill") { player.next() }.font(.mono(.title)).frame(maxWidth: .infinity)
        }
    }

    private var backdrop: some View {
        Cover(id: player.current?.coverID, points: 60)
            .scaledToFill()
            .blur(radius: 70, opaque: true)
            .opacity(player.current?.coverID == nil ? 0 : 0.4)
            .mask(LinearGradient(stops: [
                .init(color: .clear, location: 0.05), .init(color: .white, location: 0.35),
                .init(color: .white, location: 0.55), .init(color: .clear, location: 0.85),
            ], startPoint: .top, endPoint: .bottom))
            .background(.black)
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.6), value: player.current?.coverID)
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
                    Text(Self.clock(fraction * duration))
                    Spacer()
                    Text(Self.clock(duration))
                }
                .font(.mono(.caption))
                .foregroundStyle(.white.opacity(0.65))
            }
            .accessibilityElement()
            .accessibilityIdentifier("seek")
            .accessibilityLabel("Position")
            .accessibilityValue("\(Self.clock(fraction * duration)) of \(Self.clock(duration))")
            .accessibilityAdjustableAction { player.seek(to: player.time + ($0 == .increment ? 15 : -15)) }
        }
        .sensoryFeedback(.selection, trigger: drag == nil)
    }

    static func clock(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

private struct QueueView: View {
    enum Page: String, CaseIterable { case queue = "Queue", history = "History" }

    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var page = Page.queue

    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .queue: queue
                case .history: history
                }
            }
            .buttonStyle(.plain)
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Show", selection: $page) {
                        ForEach(Page.allCases, id: \.self) { Text($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 200)
                }
                if page == .queue { ToolbarItem(placement: .topBarTrailing) { EditButton() } }
            }
        }
    }

    private var queue: some View {
        List {
            if let current = player.current {
                Section("Playing") { TrackRow(track: current, showsCover: true) }.listRowBackground(Color.clear)
            }
            let start = player.index + 1
            Section("Up next") {
                ForEach(Array(player.queue.enumerated().dropFirst(start)), id: \.offset) { position, track in
                    Button { player.jump(to: position) } label: { TrackRow(track: track, showsCover: true) }
                }
                .onDelete { player.remove(at: IndexSet($0.map { $0 + start })) }
                .onMove { player.moveUpcoming(from: $0, to: $1) }
            }
            .listRowBackground(Color.clear)
        }
    }

    private static func name(of day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        return Calendar.current.isDateInYesterday(day) ? "Yesterday" : day.formatted(date: .abbreviated, time: .omitted)
    }

    @ViewBuilder private var history: some View {
        if library.history.isEmpty {
            ContentUnavailableView("Nothing played yet", systemImage: "clock", description: Text("Songs show up here once you've heard half of them."))
        } else {
            let days = Dictionary(grouping: library.history) { Calendar.current.startOfDay(for: $0.start) }.sorted { $0.key > $1.key }
            List {
                ForEach(days, id: \.key) { day, plays in
                    Section {
                        ForEach(plays, id: \.start) { play in
                            Button {
                                player.playNext([play.track])
                                player.jump(to: player.index + 1)
                            } label: { TrackRow(track: play.track, showsCover: true) }
                            .disabled(!library.isPlayable(play.track))
                        }
                    } header: { Text(Self.name(of: day)) }
                }
                .listRowBackground(Color.clear)
            }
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
