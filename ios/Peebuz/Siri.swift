import AppIntents
import MediaIntents

@MainActor
struct SpokenRequest {
    let library: Library
    let player: Player

    /// An empty request resumes what was playing, or shuffles everything.
    func play(_ words: String, shuffled: Bool = false) async throws {
        await library.wake()
        let tracks = library.tracks(spoken: words)
        guard !tracks.isEmpty else { throw Problem(text: words.isEmpty ? "Your library is empty." : "I couldn't find that in Peebuz.") }
        if words.isEmpty, player.current != nil {
            player.resume()
        } else {
            let start = tracks.firstIndex(where: library.isPlayable) ?? 0
            player.play(tracks, at: start, shuffled: shuffled || tracks.count == library.tracks.count)
        }
        if let failure = player.failure { throw Problem(text: failure) }
    }

    struct Problem: Error, CustomLocalizedStringResourceConvertible {
        let text: String
        var localizedStringResource: LocalizedStringResource { "\(text)" }
    }
}

struct PlayMusicIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play music"
    static let description = IntentDescription("Resumes what was playing, or shuffles your library.")
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    @Dependency private var request: SpokenRequest

    func perform() async throws -> some IntentResult {
        try await request.play("")
        return .result()
    }
}

struct PeebuzShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlayMusicIntent(),
            phrases: [
                "Play \(.applicationName)", "Play music in \(.applicationName)", "Play music from \(.applicationName)",
                "Play music on \(.applicationName)", "Play my music in \(.applicationName)", "Shuffle \(.applicationName)",
            ],
            shortTitle: "Play music", systemImageName: "play.fill"
        )
    }
}

// iOS 27 sends "play" requests through these types, and hands them to Apple Music if an app has none.

@available(iOS 27.0, *)
@AppEntity(schema: .audio.songCollection)
struct SpokenMusic {
    static let defaultQuery = SpokenMusicQuery()

    /// The words Siri heard. Empty means anything.
    let id: String
    var title: String?

    init(words: String) {
        id = words
        title = words.isEmpty ? "Your library" : words
    }

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title ?? "")") }
}

@available(iOS 27.0, *)
struct SpokenMusicQuery: EntityQuery, IntentValueQuery {
    @Dependency private var request: SpokenRequest

    func entities(for identifiers: [String]) async throws -> [SpokenMusic] { identifiers.map(SpokenMusic.init(words:)) }

    func values(for search: AudioSearch) async throws -> [SpokenMusic] {
        switch search.criteria {
        case .unspecified: return [SpokenMusic(words: "")]
        case .searchQuery(let words):
            await request.library.wake()
            guard await !request.library.tracks(spoken: words).isEmpty else { return [] }
            return [SpokenMusic(words: Library.meaningful(words).isEmpty ? "" : words)]
        default: return []
        }
    }
}

@available(iOS 27.0, *)
@UnionValue
enum AudioItem {
    case songCollection(SpokenMusic)
}

@available(iOS 27.0, *)
@AppEnum(schema: .audio.playbackAttributes)
enum PlaybackAttributes: String {
    case shuffle
    case `repeat`

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.shuffle: "Shuffle", .repeat: "Repeat"]
}

@available(iOS 27.0, *)
@AppEnum(schema: .audio.queueInsertionLocation)
enum QueueInsertionLocation: String {
    case next
    case tail

    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.next: "Play Next", .tail: "Play Last"]
}

@available(iOS 27.0, *)
@AppEntity(schema: .audio.warmupAudioQueueResult)
struct WarmupAudioQueueResult: TransientAppEntity {
    init() {}
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "Queue") }
}

@available(iOS 27.0, *)
@AppIntent(schema: .audio.playAudio)
struct PlayAudioIntent: AudioPlaybackIntent {
    // The Shortcuts app already lists PlayMusicIntent.
    static let isAssistantOnly = true
    static let authenticationPolicy = IntentAuthenticationPolicy.alwaysAllowed

    var audioEntity: AudioItem
    var playbackAttributes: Set<PlaybackAttributes>
    var warmupAudioQueueResult: WarmupAudioQueueResult?
    var queueLocation: QueueInsertionLocation?

    @Dependency private var request: SpokenRequest

    @MainActor
    func perform() async throws -> some IntentResult {
        guard case .songCollection(let music) = audioEntity else { return .result() }
        if let queueLocation, request.player.current != nil, !music.id.isEmpty {
            let tracks = request.library.tracks(spoken: music.id)
            if queueLocation == .next { request.player.playNext(tracks) } else { request.player.playLast(tracks) }
        } else {
            try await request.play(music.id, shuffled: playbackAttributes.contains(.shuffle))
        }
        if playbackAttributes.contains(.repeat) { while request.player.repeats != .all { request.player.cycleRepeat() } }
        return .result()
    }
}
