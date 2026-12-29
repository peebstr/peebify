import AVFoundation
import Combine
import MediaPlayer
import Observation
import SwiftUI

/// iOS suspends the app soon after the sound stops, and closes it if it holds on to extra time for too long.
@MainActor
private final class ExtraTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() { id = UIApplication.shared.beginBackgroundTask { [weak self] in MainActor.assumeIsolated { self?.end() } } }

    func end() {
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

@MainActor @Observable
final class Player {
    enum Repeat: String, Codable { case off, all, one }

    private struct SavedQueue: Codable, Sendable { let queue, ordered: [Track]; let source: Subject?; let added: Set<String>? }
    private struct Place: Codable { let id: String; let index: Int; let time: Double; let isShuffled: Bool; let repeats: Repeat }

    private(set) var queue: [Track] = []
    private(set) var source: Subject?
    private var added: Set<String> = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var isShuffled = false
    private(set) var repeats = Repeat.off
    private(set) var output = ""
    private(set) var outputRate = 0
    static let showsHigherKey = "showsHigherRates"
    private(set) var isReconnecting = false
    private(set) var isFetching = false
    var failure: String?

    var isOn: Bool { isPlaying || isReconnecting || isFetching }
    var isWaiting: Bool { isBuffering || isReconnecting || isFetching }

    var isPlayingAdded: Bool { current.map { added.contains($0.id) } ?? false }

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }

    @ObservationIgnored private let av = AVQueuePlayer()
    @ObservationIgnored private let library: Library
    @ObservationIgnored private var upcoming: (item: AVPlayerItem, index: Int, id: String)?
    @ObservationIgnored private var ordered: [Track] = []
    @ObservationIgnored private var observers: Set<AnyCancellable> = []
    /// Where a seek or a restored song is heading. It counts as the current time until the audio gets there.
    @ObservationIgnored private var target: Double?
    @ObservationIgnored private var seeks = 0
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var heard = (seconds: 0.0, last: 0.0, since: Date.now, isReported: false)
    @ObservationIgnored private var startedAt = 0.0
    @ObservationIgnored private var itemObserver: AnyCancellable?
    @ObservationIgnored private weak var lastItem: AVPlayerItem?
    @ObservationIgnored private var recovery: Task<Void, Never>?
    @ObservationIgnored private var recoveries = 0
    @ObservationIgnored var retries = [1, 2, 4, 8, 12, 20]
    @ObservationIgnored private var fetching: Task<Void, Never>?
    static let savesOnMobileDataKey = "savesStreamsOnMobileData"
    @ObservationIgnored private var arriving: [String: ArrivingSong] = [:]
    @ObservationIgnored private var inOrder: Task<Void, Error>?
    @ObservationIgnored private var stall: Task<Void, Never>?

    init(library: Library) {
        self.library = library
        restore()
        _ = av.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 1), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        av.publisher(for: \.currentItem).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.itemChanged() }.store(in: &observers)
        av.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.statusChanged() }.store(in: &observers)
        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.interrupted($0) }.store(in: &observers)
        center.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self else { return }
                readOutput()
                // iOS only pauses what already plays, and this would start on the speaker.
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue, isReconnecting || isFetching { pause() }
            }.store(in: &observers)
        // A DAC changes its rate a moment after it's asked to.
        AVAudioSession.sharedInstance().publisher(for: \.sampleRate).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.readOutput() }.store(in: &observers)
        center.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, note.object as? AVPlayerItem === av.currentItem else { return }
                failed(note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)
            }.store(in: &observers)
        center.publisher(for: AVPlayerItem.didPlayToEndTimeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, upcoming == nil, note.object as? AVPlayerItem === lastItem else { return }
                ended()
            }.store(in: &observers)
        connectRemote()
        readOutput()
        publishTrack()
    }

    func play(_ tracks: [Track], at start: Int? = nil, shuffled: Bool = false, from source: Subject? = nil, bySiri: Bool = false) {
        guard !tracks.isEmpty, start.map(tracks.indices.contains) ?? true else { return }
        let new = shuffled ? tracks.shuffled() : tracks
        guard let first = (shuffled ? nil : start) ?? new.firstIndex(where: library.isPlayable), library.isPlayable(new[first]) else {
            let problem = "Nothing here is on this iPhone, and the server is offline."
            if bySiri { failure = problem } else { library.say(problem, isProblem: true) }
            return
        }
        (queue, ordered, isShuffled, self.source, added) = (new, tracks, shuffled, source, [])
        library.toast = nil
        load(first)
        saveQueue()
        if !bySiri, #available(iOS 27.0, *) { donatePlay(new[first], shuffled: shuffled) }
    }

    func toggle() {
        if isOn { pause() } else { resume() }
    }

    func pause() {
        if isReconnecting || isFetching {
            waitForPlay(at: target ?? heard.last)
            failure = nil
        }
        av.pause()
        publishState()
        if let song = current.flatMap({ arriving[$0.id] }), song.isArriving {
            Task {
                let extra = ExtraTime()
                try? await song.finished()
                extra.end()
            }
        }
    }

    func resume() {
        guard current != nil else { return }
        guard let item = av.currentItem, item.status != .failed, !isReconnecting else { return load(index, at: target ?? heard.last) }
        activateSession()
        av.play()
    }

    private func waitForPlay(at seconds: Double) {
        stopRecovering()
        target = seconds
        seeks += 1
        upcoming = nil
        av.removeAllItems()
    }

    func next() {
        if let index = following(wrapping: repeats != .off) { load(index) } else { ended() }
    }

    func previous() {
        if time > 3 || index == 0 { seek(to: 0) } else { load(index - 1) }
    }

    func jump(to index: Int) {
        if queue.indices.contains(index) { load(index) }
    }

    var time: Double {
        if let target { return target }
        let seconds = av.currentTime().seconds
        return seconds.isFinite ? max(0, seconds) : 0
    }

    var duration: Double {
        let seconds = av.currentItem?.duration.seconds ?? .nan
        return seconds.isFinite && seconds > 0 ? seconds : current?.duration ?? 0
    }

    func seek(to seconds: Double) {
        guard current != nil else { return }
        let goal = min(max(0, seconds), duration)
        target = goal
        publishState()
        if isReconnecting || isFetching { return }
        guard let item = av.currentItem else { return }
        if isStreaming, let current, Self.jumpsInexactly(current), goal >= 1 {
            if isPlaying { load(index, at: goal) } else { waitForPlay(at: goal) }
            return
        }
        seeks += 1
        let seek = seeks
        item.seek(to: CMTime(seconds: goal, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self, seek == self.seeks, item.status == .readyToPlay else { return }
                self.target = nil
                self.publishState()
            }
        }
    }

    func toggleShuffle() {
        guard let current else { return }
        isShuffled.toggle()
        if isShuffled {
            var rest = queue
            rest.remove(at: index)
            queue = [current] + rest.shuffled()
            index = 0
        } else {
            queue = ordered
            index = queue.firstIndex(of: current) ?? 0
        }
        queueChanged()
    }

    func cycleRepeat() {
        repeats = switch repeats { case .off: .all; case .all: .one; case .one: .off }
        savePlace()
        prepareNext()
    }

    private func start(_ tracks: [Track]) {
        play(tracks)
        if current != nil { library.say("Playing now") }
    }

    func playNext(_ tracks: [Track]) {
        guard current != nil else { return start(tracks) }
        insert(tracks, at: index + 1)
        library.say(tracks.count == 1 ? "Plays next" : "\(tracks.count) songs play next")
    }

    func playLast(_ tracks: [Track]) {
        guard current != nil else { return start(tracks) }
        insert(tracks, at: queue.count)
        library.say(tracks.count == 1 ? "Added to queue" : "\(tracks.count) songs added to queue")
    }

    func playNow(_ track: Track) {
        guard current != nil else { return play([track]) }
        insert([track], at: index + 1)
        jump(to: index + 1)
    }

    private func insert(_ tracks: [Track], at position: Int) {
        added.formUnion(Set(tracks.map(\.id)).subtracting(queue.map(\.id)))
        queue.insert(contentsOf: tracks, at: position)
        if isShuffled { ordered += tracks } else { ordered = queue }
        queueChanged()
    }

    func dequeue(_ positions: IndexSet) {
        let removed = positions.filter { queue.indices.contains($0) && $0 != index }.map { ($0, queue[$0]) }
        withAnimation { remove(at: positions) }
        library.say(removed.count == 1 ? "Removed from queue" : "Removed \(removed.count) songs from queue") { [weak self] in
            guard let self else { return }
            var whole = queue
            for (position, track) in removed { whole.insert(track, at: min(max(position, index + 1), whole.count)) }
            withAnimation { self.queue = whole }
            // shortcut: while shuffled they go to the end of the unshuffled order, keep their old places if anyone notices.
            if isShuffled { ordered += removed.map(\.1) } else { ordered = queue }
            queueChanged()
        }
    }

    func remove(at positions: IndexSet) {
        for position in positions.sorted(by: >) where position != index && queue.indices.contains(position) {
            let track = queue.remove(at: position)
            if position < index { index -= 1 }
            if isShuffled, let old = ordered.firstIndex(of: track) { ordered.remove(at: old) }
        }
        if !isShuffled { ordered = queue }
        queueChanged()
    }

    func drop(_ ids: Set<String>) { remove(at: IndexSet(queue.indices.filter { ids.contains(queue[$0].id) })) }

    func moveUpcoming(from source: IndexSet, to target: Int) {
        var rest = Array(queue[(index + 1)...])
        let moved = source.map { rest[$0] }
        let destination = target - source.count(in: 0..<target)
        for offset in source.sorted(by: >) { rest.remove(at: offset) }
        rest.insert(contentsOf: moved, at: destination)
        queue.replaceSubrange((index + 1)..., with: rest)
        if !isShuffled { ordered = queue }
        queueChanged()
    }

    func moveToTop(_ position: Int) {
        guard position > index + 1, queue.indices.contains(position) else { return }
        withAnimation { moveUpcoming(from: [position - index - 1], to: 0) }
        library.say("Plays next")
    }

    private func queueChanged() {
        saveQueue()
        prepareNext()
    }

    private func saveQueue() {
        let (saved, last) = (SavedQueue(queue: queue, ordered: ordered, source: source, added: added), saving)
        saving = Task {
            await last?.value
            do { try await Self.write(saved) } catch { failure = "Couldn't save the queue: \(error.localizedDescription)" }
        }
        savePlace()
    }

    @concurrent private static func write(_ saved: SavedQueue) async throws {
        try JSONEncoder().encode(saved).write(to: Storage.queue, options: .atomic)
    }

    private func savePlace() {
        guard let current else { return }
        UserDefaults.standard.save(Place(id: current.id, index: index, time: time, isShuffled: isShuffled, repeats: repeats), for: "place")
    }

    private func restore() {
        guard let data = try? Data(contentsOf: Storage.queue), let saved = try? JSONDecoder().decode(SavedQueue.self, from: data),
              let place = UserDefaults.standard.value(Place.self, for: "place") else { return }
        // The queue and the place are saved separately, so they can disagree.
        let isSame = saved.queue.indices.contains(place.index) && saved.queue[place.index].id == place.id
        guard let position = isSame ? place.index : saved.queue.firstIndex(where: { $0.id == place.id }) else { return }
        (queue, ordered, index, source, added) = (saved.queue, saved.ordered, position, saved.source, saved.added ?? [])
        (isShuffled, repeats, target) = (place.isShuffled, place.repeats, place.time)
    }

    private func tick() {
        guard let current, isPlaying, target == nil else { return }
        let step = time - heard.last
        heard.last = time
        if time - startedAt > 5 { recoveries = 0 }
        if step > 0, step < 2 { heard.seconds += step }
        if Int(time) % 10 == 0 { savePlace() }
        guard !heard.isReported, heard.seconds >= Self.countsAsPlayed(duration) else { return }
        heard.isReported = true
        library.played(current, since: heard.since)
    }

    /// Last.fm's rule: half the song, or four minutes.
    nonisolated static func countsAsPlayed(_ duration: Double) -> Double { duration > 0 ? min(duration / 2, 240) : 240 }

    private func load(_ position: Int, at start: Double? = nil) {
        stopRecovering()
        if start == nil { recoveries = 0 }
        index = position
        seeks += 1
        target = start
        failure = nil
        upcoming = nil
        av.removeAllItems()
        if let start, needsWholeFile(at: start), let server = library.server { return fetch(queue[position], from: server) }
        guard let item = item(for: queue[position]) else { return failed(nil) }
        activateSession()
        if let start { item.seek(to: CMTime(seconds: start, preferredTimescale: 1000), completionHandler: nil) }
        av.insert(item, after: nil)
        started(item)
        av.play()
    }

    /// iOS guesses where to jump to in these when it streams them, and ignores a FLAC's seek table. The sound can be a minute off the time it shows.
    nonisolated static func jumpsInexactly(_ track: Track) -> Bool { ["FLAC", "OPUS", "OGG", "MP3"].contains(track.format) }

    private func needsWholeFile(at seconds: Double) -> Bool {
        guard seconds >= 1, let current, Self.jumpsInexactly(current), arriving[current.id]?.isDone != true else { return false }
        return library.localFile(current) == nil && library.server != nil
    }

    private func fetch(_ track: Track, from server: Server) {
        isFetching = true
        // iOS lets an app in the background start its sound right after a press, but not once the song is here.
        activateSession()
        let song = arriving[track.id] ?? ArrivingSong(track, from: server)
        arriving[track.id] = song
        song.startOrResume()
        let extra = ExtraTime()
        fetching = Task {
            defer { extra.end() }
            do {
                guard await arrives(song) else {
                    isFetching = false
                    return failed(nil)
                }
                try await song.finished()
                guard !Task.isCancelled else { return }
                load(index, at: target)
            } catch {
                guard !Task.isCancelled else { return }
                isFetching = false
                failed(error)
            }
        }
    }

    private var isStreaming: Bool { (av.currentItem?.asset as? AVURLAsset)?.url.isFileURL == false }

    private var savesStreams: Bool {
        guard !library.downloads.isOnMobileData || UserDefaults.standard.bool(forKey: Self.savesOnMobileDataKey) else { return false }
        let free = try? URL.temporaryDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        return free ?? 0 > 1_000_000_000
    }

    /// A 192 kHz song may need the whole connection for itself.
    private func downloadInOrder() {
        let next = upcoming?.id
        for (id, song) in arriving where id != current?.id && id != next {
            song.cancel()
            arriving[id] = nil
        }
        let song = current.flatMap { arriving[$0.id] }
        song?.startOrResume()
        inOrder?.cancel()
        inOrder = Task {
            try await song?.finished()
            if !Task.isCancelled, let next { arriving[next]?.startOrResume() }
        }
    }

    private func started(_ item: AVPlayerItem) {
        lastItem = item
        startedAt = target ?? 0
        // Only the same song is ever loaded partway in, and it counts as one play.
        heard = target != nil && heard.seconds > 0 ? (heard.seconds, startedAt, heard.since, heard.isReported) : (0, startedAt, .now, false)
        itemObserver = item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self, weak item] status in
            guard let self, let item, item === av.currentItem else { return }
            if status == .readyToPlay { target = nil }
            if status == .failed { failed(item.error) } else { publishState() }
        }
        if let rate = current.map(library.asPlayed)?.sampleRate, rate > 0 {
            try? AVAudioSession.sharedInstance().setPreferredSampleRate(Double(rate))
        }
        readOutput()
        publishTrack()
        prepareNext()
    }

    private func item(for track: Track) -> AVPlayerItem? {
        if let file = library.localFile(track) ?? arriving[track.id].flatMap({ $0.isDone ? $0.file : nil }) {
            return AVPlayerItem(asset: AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
        }
        if let song = arriving[track.id] {
            if track.id == current?.id { song.startOrResume() }
            return song.item()
        }
        if Self.jumpsInexactly(track), savesStreams, let server = library.server {
            let song = ArrivingSong(track, from: server)
            arriving[track.id] = song
            return song.item()
        }
        // Precise timing reads the whole song before it plays. On a slow stream, iOS gives up after 9 seconds and kills the playback service.
        return library.server.map {
            // iOS refuses "audio/x-flac" and "audio/mp4a-latm", as gonic calls them.
            let type = ["FLAC": "audio/flac", "M4A": "audio/mp4"][track.format]
            return AVPlayerItem(asset: AVURLAsset(url: $0.stream(track), options: type.map { [AVURLAssetOverrideMIMETypeKey: $0] }))
        }
    }

    private func prepareNext() {
        defer { downloadInOrder() }
        if let upcoming, upcoming.item === av.currentItem { return }
        let next = repeats == .one ? index : following(wrapping: repeats == .all)
        if let upcoming, let next, upcoming.id == queue[next].id { return self.upcoming = (upcoming.item, next, upcoming.id) }
        if let upcoming { av.remove(upcoming.item) }
        upcoming = nil
        guard av.currentItem != nil, let next, let item = item(for: queue[next]) else { return }
        av.insert(item, after: nil)
        upcoming = (item, next, queue[next].id)
    }

    private func following(wrapping: Bool) -> Int? {
        let after = Array(queue.indices.dropFirst(index + 1))
        return (wrapping ? after + Array(queue.indices.prefix(index + 1)) : after).first { library.isPlayable(queue[$0]) }
    }

    private func itemChanged() {
        guard let upcoming, upcoming.item === av.currentItem else { return }
        index = upcoming.index
        self.upcoming = nil
        seeks += 1
        target = nil
        started(upcoming.item)
    }

    /// The queue is over. An empty AVQueuePlayer says it's waiting, which looks like a stalled stream, so stop it.
    private func ended() {
        stopRecovering()
        av.pause()
        av.removeAllItems()
        seeks += 1
        target = 0
        heard = (0, 0, .now, false)
        publishState()
    }

    private func statusChanged() {
        isPlaying = av.timeControlStatus != .paused
        isBuffering = av.timeControlStatus == .waitingToPlayAtSpecifiedRate
        publishState()
        stall?.cancel()
        guard isBuffering, let current, library.localFile(current) == nil else { return }
        stall = Task {
            if let song = arriving[current.id] {
                // It reconnects by itself, but iOS suspends the app if nothing plays.
                let extra = ExtraTime()
                defer { extra.end() }
                if await arrives(song) { try? await Task.sleep(for: .seconds(3)) }
            } else {
                // A stream over a dead connection can wait forever without an error, but a slow one only needs time.
                var (seen, quiet) = (bufferedEnd, 0)
                while !Task.isCancelled, quiet < 10 {
                    try? await Task.sleep(for: .seconds(1))
                    quiet = bufferedEnd > seen ? 0 : quiet + 1
                    seen = max(seen, bufferedEnd)
                }
            }
            if !Task.isCancelled, recoveries < 3 { failed(nil) }
        }
    }

    /// False if nothing comes, because the server can't be used.
    private func arrives(_ song: ArrivingSong) async -> Bool {
        while !Task.isCancelled, song.isArriving {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, song.isArriving, song.silence > .seconds(10) else { continue }
            await library.checkServer()
            if !library.isOnline { return Task.isCancelled }
            song.startOrResume()
        }
        return true
    }

    private var bufferedEnd: Double { av.currentItem?.loadedTimeRanges.map { $0.timeRangeValue.end.seconds }.max() ?? 0 }

    private func stopRecovering() {
        recovery?.cancel()
        recovery = nil
        isReconnecting = false
        fetching?.cancel()
        fetching = nil
        isFetching = false
    }

    private func recover() {
        let position = index
        recoveries += 1
        isReconnecting = true
        if library.isClogged { failure = library.trouble }
        recovery?.cancel()
        recovery = Task {
            let extra = ExtraTime()
            defer { extra.end() }
            let hasTried = arriving[queue[position].id]?.hasGivenUp == true
            for (attempt, pause) in (hasTried ? [1] : retries).enumerated() {
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled else { return }
                await library.checkServer()
                guard !Task.isCancelled else { return }
                if library.isOnline { return load(position, at: target ?? heard.last) }
                if library.isClogged || attempt >= 2 { failure = library.trouble }
            }
            failure = library.trouble
            // Longer, and music could start when nobody expects it.
            let end = ContinuousClock.now + .seconds(30 * 60)
            var waited = 0
            while ContinuousClock.now < end {
                try? await Task.sleep(for: .seconds(1))
                waited += 1
                if waited % 15 == 0, !Task.isCancelled { await library.checkServer() }
                guard !Task.isCancelled else { return }
                if library.isOnline { return load(position, at: target ?? heard.last) }
                failure = library.trouble
            }
            isReconnecting = false
        }
    }

    private func failed(_ error: Error?) {
        guard !isReconnecting else { return }
        av.pause()
        if isStreaming, let current, arriving[current.id]?.isDone == true { return load(index, at: target ?? heard.last) }
        if let current, library.localFile(current) == nil, library.server != nil, !Track.isImported(current.id), recoveries < 3 { return recover() }
        failure = error?.localizedDescription ?? "This track isn't on this iPhone, and no server is set up."
        Task { await library.checkServer() }
    }

    private func activateSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            try session.setActive(true)
        } catch { failure = error.localizedDescription }
    }

    private func readOutput() {
        let session = AVAudioSession.sharedInstance()
        output = session.currentRoute.outputs.first?.portName ?? ""
        outputRate = Int(session.sampleRate)
    }

    private func interrupted(_ note: Notification) {
        let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
        if type == AVAudioSession.InterruptionType.began.rawValue, isReconnecting || isFetching { pause() }
        guard type == AVAudioSession.InterruptionType.ended.rawValue,
              let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
              AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) else { return }
        resume()
    }

    private func connectRemote() {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> Void) {
            command.addTarget { [weak self] _ in
                // iOS may freeze the app again as soon as this returns, so it can't be left for later.
                if Thread.isMainThread { MainActor.assumeIsolated { if let self { action(self) } } }
                else { DispatchQueue.main.sync { if let self { action(self) } } }
                return .success
            }
        }
        on(center.playCommand) { $0.resume() }
        on(center.pauseCommand) { $0.pause() }
        on(center.togglePlayPauseCommand) { $0.toggle() }
        on(center.nextTrackCommand) { $0.next() }
        on(center.previousTrackCommand) { $0.previous() }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor in self?.seek(to: position) }
            return .success
        }
    }

    private func publishTrack() {
        guard let track = current else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPMediaItemPropertyAlbumTitle: track.album,
        ]
        publishState()
        Task {
            guard let image = await Artwork.image(track.coverID, points: 400, server: library.server), track == current else { return }
            MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyArtwork] = Self.artwork(image)
        }
    }

    /// The system calls the closure off the main thread.
    nonisolated private static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    private func publishState() {
        savePlace()
        // Every assignment is sent to the system, so change it once.
        guard var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = time
        info[MPNowPlayingInfoPropertyPlaybackRate] = av.timeControlStatus == .playing ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
