import AVFoundation
import Combine
import MediaPlayer
import Observation
import SwiftUI

@MainActor @Observable
final class Player {
    enum Repeat: String, Codable { case off, all, one }

    private struct SavedQueue: Codable, Sendable { let queue, ordered: [Track] }
    private struct Place: Codable { let id: String; let index: Int; let time: Double; let isShuffled: Bool; let repeats: Repeat }

    private(set) var queue: [Track] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var isShuffled = false
    private(set) var repeats = Repeat.off
    private(set) var output = ""
    private(set) var outputRate = 0
    static let showsHigherKey = "showsHigherRates"
    /// A stream broke off, and the player is trying to pick it up again.
    private(set) var isReconnecting = false
    var failure: String?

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
    @ObservationIgnored private var itemObserver: AnyCancellable?
    @ObservationIgnored private weak var lastItem: AVPlayerItem?
    @ObservationIgnored private var recovery: Task<Void, Never>?
    @ObservationIgnored private var recoveries = 0
    @ObservationIgnored private var stall: Task<Void, Never>?

    init(library: Library) {
        self.library = library
        restore()
        // The player lives as long as the app, so the observer is never removed.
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
            .sink { [weak self] _ in self?.readOutput() }.store(in: &observers)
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
    }

    /// Without a start, it begins with the first song that can play.
    func play(_ tracks: [Track], at start: Int? = nil, shuffled: Bool = false, bySiri: Bool = false) {
        guard !tracks.isEmpty, start.map(tracks.indices.contains) ?? true else { return }
        let new = shuffled ? tracks.shuffled() : tracks
        guard let first = (shuffled ? nil : start) ?? new.firstIndex(where: library.isPlayable), library.isPlayable(new[first]) else {
            let problem = "Nothing here is on this iPhone, and the server is offline."
            // Siri says it. Without a song there's no player to show it.
            if bySiri { failure = problem } else { library.say(problem, isProblem: true) }
            return
        }
        (queue, ordered, isShuffled) = (new, tracks, shuffled)
        // Undo would put songs from the old queue into this one.
        library.toast = nil
        load(first)
        saveQueue()
        if !bySiri, #available(iOS 27.0, *) { donatePlay(new[first], shuffled: shuffled) }
    }

    func toggle() {
        if isPlaying { av.pause() } else { resume() }
    }

    func resume() {
        guard current != nil else { return }
        guard let item = av.currentItem, item.status != .failed, !isReconnecting else { return load(index, at: target ?? heard.last) }
        activateSession()
        av.play()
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
        guard let item = av.currentItem else { return }
        seeks += 1
        let seek = seeks
        item.seek(to: CMTime(seconds: goal, preferredTimescale: 1000), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                // A newer seek or song has its own target.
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

    /// There was no queue to add them to.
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

    /// Plays it now and goes on with the queue after it.
    func playNow(_ track: Track) {
        guard current != nil else { return play([track]) }
        insert([track], at: index + 1)
        jump(to: index + 1)
    }

    private func insert(_ tracks: [Track], at position: Int) {
        queue.insert(contentsOf: tracks, at: position)
        if isShuffled { ordered += tracks } else { ordered = queue }
        queueChanged()
    }

    /// Takes upcoming songs out, and offers them back.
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

    /// After songs were deleted. The one playing keeps going.
    func drop(_ ids: Set<String>) { remove(at: IndexSet(queue.indices.filter { ids.contains(queue[$0].id) })) }

    /// Offsets count from the track after the current one.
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
        let (saved, last) = (SavedQueue(queue: queue, ordered: ordered), saving)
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
        (queue, ordered, index) = (saved.queue, saved.ordered, position)
        (isShuffled, repeats, target) = (place.isShuffled, place.repeats, place.time)
    }

    private func tick() {
        guard let current, isPlaying, target == nil else { return }
        let step = time - heard.last
        heard.last = time
        if heard.seconds > 5 { recoveries = 0 }
        // Seeking doesn't count as listening.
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
        index = position
        seeks += 1
        target = start
        failure = nil
        upcoming = nil
        av.removeAllItems()
        guard let item = item(for: queue[position]) else { return failed(nil) }
        activateSession()
        if let start { item.seek(to: CMTime(seconds: start, preferredTimescale: 1000), completionHandler: nil) }
        av.insert(item, after: nil)
        started(item)
        av.play()
    }

    private func started(_ item: AVPlayerItem) {
        lastItem = item
        heard = (0, target ?? 0, .now, false)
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
        if let file = library.localFile(track) {
            return AVPlayerItem(asset: AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]))
        }
        // Precise timing reads the whole song before it plays. On a slow stream, iOS gives up after 9 seconds and kills the playback service.
        // shortcut: seeking in some streamed FLACs lands off the time it shows, fix when songs are kept on the phone while they stream.
        return library.server.map { AVPlayerItem(url: $0.stream(track)) }
    }

    private func prepareNext() {
        // Already playing, but itemChanged has not run yet.
        if let upcoming, upcoming.item === av.currentItem { return }
        let next = repeats == .one ? index : following(wrapping: repeats == .all)
        // The same song keeps what it has already loaded.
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
        av.pause()
        av.removeAllItems()
        seeks += 1
        // Play starts the last song again.
        target = 0
        publishState()
    }

    private func statusChanged() {
        isPlaying = av.timeControlStatus != .paused
        isBuffering = av.timeControlStatus == .waitingToPlayAtSpecifiedRate
        publishState()
        stall?.cancel()
        guard isBuffering, let current, library.localFile(current) == nil else { return }
        // A stream over a dead connection can wait forever without an error.
        stall = Task {
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled, recoveries < 3 { failed(nil) }
        }
    }

    private func stopRecovering() {
        recovery?.cancel()
        recovery = nil
        isReconnecting = false
    }

    /// Loads a broken stream again from where it stopped, once the server answers.
    private func recover() {
        let position = index
        recoveries += 1
        isReconnecting = true
        recovery?.cancel()
        recovery = Task {
            // iOS suspends the app soon after the sound stops.
            let extra = UIApplication.shared.beginBackgroundTask()
            defer { UIApplication.shared.endBackgroundTask(extra) }
            for pause in [1, 2, 4, 8, 12, 20] {
                try? await Task.sleep(for: .seconds(pause))
                guard !Task.isCancelled else { return }
                await library.checkServer()
                guard !Task.isCancelled else { return }
                if library.isOnline { return load(position, at: target ?? heard.last) }
            }
            isReconnecting = false
            failure = "The connection was lost. Press play to try again."
        }
    }

    private func failed(_ error: Error?) {
        guard !isReconnecting else { return }
        av.pause()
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
        guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.ended.rawValue,
              let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
              AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume) else { return }
        resume()
    }

    private func connectRemote() {
        let center = MPRemoteCommandCenter.shared()
        func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor (Player) -> Void) {
            command.addTarget { [weak self] _ in
                Task { @MainActor in if let self { action(self) } }
                return .success
            }
        }
        on(center.playCommand) { $0.resume() }
        on(center.pauseCommand) { $0.av.pause() }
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
