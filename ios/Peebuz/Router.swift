import SwiftUI

/// Which tab is open, and how far into it you are.
@MainActor @Observable
final class Router {
    enum Place: Hashable { case home, library, soulseek, search }

    var place = Place.home
    var home = NavigationPath()
    var library = NavigationPath()
    var search = NavigationPath()
    /// Goes up with every page opened here, so the sheets above the tabs know when to close.
    private(set) var opened = 0
    /// The album or artist page you're looking at.
    @ObservationIgnored fileprivate var shown: String?

    static func key(_ value: some Hashable) -> String? { (value as? Album).map { "album " + $0.id } ?? (value as? String).map { "artist " + $0 } }

    /// Opens an album or artist in the current tab. Soulseek has none, so the library takes over.
    func open(_ value: some Hashable) {
        opened += 1
        if place != .soulseek, let key = Self.key(value), key == shown { return }
        switch place {
        case .home: home.append(value)
        case .search: search.append(value)
        case .library: library.append(value)
        case .soulseek:
            place = .library
            library.append(value)
        }
    }
}

enum Shelf: Hashable { case favorites, history, newest }

private struct Leaving: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let isGone: Bool

    func body(content: Content) -> some View { content.onChange(of: isGone) { if isGone { dismiss() } } }
}

private struct Shown: ViewModifier {
    @Environment(Router.self) private var router
    let key: String?

    func body(content: Content) -> some View {
        content.onAppear { router.shown = key }.onDisappear { if router.shown == key { router.shown = nil } }
    }
}

extension View {
    /// Closes the page when what it shows was deleted or renamed.
    func leaves(when isGone: Bool) -> some View { modifier(Leaving(isGone: isGone)) }

    func libraryDestinations() -> some View {
        navigationDestination(for: Album.self) { AlbumView(shown: $0).modifier(Shown(key: Router.key($0))) }
            .navigationDestination(for: Mix.self) { MixView(mix: $0) }
            .navigationDestination(for: UUID.self) { PlaylistView(id: $0) }
            .navigationDestination(for: String.self) { ArtistView(name: $0).modifier(Shown(key: Router.key($0))) }
            .navigationDestination(for: Genre.self) { GenreView(genre: $0) }
            .navigationDestination(for: Shelf.self) { shelf in
                switch shelf {
                case .favorites: FavoritesView()
                case .newest: NewestView()
                case .history: HistoryList().pageTitle("History")
                }
            }
    }
}
