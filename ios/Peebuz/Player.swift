import AVFoundation
import Combine
import MediaPlayer
import Observation

@MainActor @Observable
final class Player {
    enum Repeat { case off, all, one }

    private(set) var queue: [Track] = []
    private(set) var index = 0
    private(set) var isPlaying = false
    private(set) var isBuffering = false
    private(set) var isShuffled = false
    private(set) var repeats = Repeat.off
    private(set) var output = ""
    private(set) var outputRate = 0
    var failure: String?

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }

    @ObservationIgnored private let av = AVQueuePlayer()
    @ObservationIgnored private let library: Library
    @ObservationIgnored private var upcoming: (item: AVPlayerItem, index: Int)?
    @ObservationIgnored private var ordered: [Track] = []
    @ObservationIgnored private var observers: Set<AnyCancellable> = []
    @ObservationIgnored private var itemObserver: AnyCancellable?

    init(library: Library) {
        self.library = library
        av.publisher(for: \.currentItem).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.itemChanged() }.store(in: &observers)
        av.publisher(for: \.timeControlStatus).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.statusChanged() }.store(in: &observers)
        let center = NotificationCenter.default
        center.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.interrupted($0) }.store(in: &observers)
        center.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.readOutput() }.store(in: &observers)
        center.publisher(for: AVPlayerItem.failedToPlayToEndTimeNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                guard let self, note.object as? AVPlayerItem === av.currentItem else { return }
                failed(note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)
            }.store(in: &observers)
        connectRemote()
    }

    func play(_ tracks: [Track], at start: Int = 0, shuffled: Bool = false, bySiri: Bool = false) {
        guard tracks.indices.contains(start) else { return }
        ordered = tracks
        isShuffled = shuffled
        queue = shuffled ? tracks.shuffled() : tracks
        guard let first = shuffled ? queue.firstIndex(where: library.isPlayable) : start else {
            failure = "Nothing here is on this iPhone, and the server is offline."
            return
        }
        load(first)
        if !bySiri, #available(iOS 27.0, *) { donatePlay(tracks[start], shuffled: shuffled) }
    }

    func toggle() {
        if isPlaying { av.pause() } else { resume() }
    }

    func resume() {
        guard current != nil else { return }
        guard let item = av.currentItem, item.status != .failed else { return load(index) }
        activateSession()
        av.play()
    }

    func next() {
        if let index = following(wrapping: true) { load(index) }
    }

    func previous() {
        if time > 3 || index == 0 { seek(to: 0) } else { load(index - 1) }
    }

    func jump(to index: Int) {
        if queue.indices.contains(index) { load(index) }
    }

    var time: Double {
        let seconds = av.currentTime().seconds
        return seconds.isFinite ? max(0, seconds) : 0
    }

    var duration: Double {
        let seconds = av.currentItem?.duration.seconds ?? .nan
        return seconds.isFinite && seconds > 0 ? seconds : current?.duration ?? 0
    }

    func seek(to seconds: Double) {
        let target = CMTime(seconds: min(max(0, seconds), duration), preferredTimescale: 1000)
        av.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in self?.publishState() }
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
        prepareNext()
    }

    func cycleRepeat() {
        repeats = switch repeats { case .off: .all; case .all: .one; case .one: .off }
        prepareNext()
    }

    func playNext(_ tracks: [Track]) { insert(tracks, at: index + 1) }
    func playLast(_ tracks: [Track]) { insert(tracks, at: queue.count) }

    private func insert(_ tracks: [Track], at position: Int) {
        guard current != nil else { return play(tracks) }
        queue.insert(contentsOf: tracks, at: position)
        if isShuffled { ordered += tracks } else { ordered = queue }
        prepareNext()
    }

    func remove(at positions: IndexSet) {
        for position in positions.sorted(by: >) where position != index && queue.indices.contains(position) {
            let track = queue.remove(at: position)
            if position < index { index -= 1 }
            if isShuffled, let old = ordered.firstIndex(of: track) { ordered.remove(at: old) }
        }
        if !isShuffled { ordered = queue }
        prepareNext()
    }

    /// Offsets count from the track after the current one.
    func moveUpcoming(from source: IndexSet, to target: Int) {
        var rest = Array(queue[(index + 1)...])
        let moved = source.map { rest[$0] }
        let destination = target - source.count(in: 0..<target)
        for offset in source.sorted(by: >) { rest.remove(at: offset) }
        rest.insert(contentsOf: moved, at: destination)
        queue.replaceSubrange((index + 1)..., with: rest)
        if !isShuffled { ordered = queue }
        prepareNext()
    }

    private func load(_ position: Int) {
        index = position
        failure = nil
        upcoming = nil
        av.removeAllItems()
        guard let item = item(for: queue[position]) else { return failed(nil) }
        activateSession()
        av.insert(item, after: nil)
        started(item)
        av.play()
    }

    private func started(_ item: AVPlayerItem) {
        itemObserver = item.publisher(for: \.status).receive(on: DispatchQueue.main).sink { [weak self, weak item] status in
            guard let self, let item, item === av.currentItem else { return }
            if status == .failed { failed(item.error) } else { publishState() }
        }
        if let rate = current?.sampleRate, rate > 0 {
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
        return library.server.map { AVPlayerItem(url: $0.stream(track)) }
    }

    private func prepareNext() {
        // Already playing, but itemChanged has not run yet.
        if let upcoming, upcoming.item === av.currentItem { return }
        if let upcoming { av.remove(upcoming.item) }
        upcoming = nil
        guard av.currentItem != nil, let next = repeats == .one ? index : following(wrapping: repeats == .all),
              let item = item(for: queue[next]) else { return }
        av.insert(item, after: nil)
        upcoming = (item, next)
    }

    private func following(wrapping: Bool) -> Int? {
        let after = Array(queue.indices.dropFirst(index + 1))
        return (wrapping ? after + Array(queue.indices.prefix(index + 1)) : after).first { library.isPlayable(queue[$0]) }
    }

    private func itemChanged() {
        guard let upcoming, upcoming.item === av.currentItem else { return }
        index = upcoming.index
        self.upcoming = nil
        started(upcoming.item)
    }

    private func statusChanged() {
        isPlaying = av.timeControlStatus != .paused
        isBuffering = av.timeControlStatus == .waitingToPlayAtSpecifiedRate
        publishState()
    }

    private func failed(_ error: Error?) {
        av.pause()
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
        guard MPNowPlayingInfoCenter.default().nowPlayingInfo != nil else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyPlaybackDuration] = duration
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] = time
        MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] = av.timeControlStatus == .playing ? 1 : 0
    }
}
