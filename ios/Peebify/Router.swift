import SwiftUI

@MainActor @Observable
final class Router {
    enum Place: Hashable { case home, library, soulseek, search }

    var place = Place.home
    var home = NavigationPath()
    var library = NavigationPath()
    var search = NavigationPath()
    private(set) var opened = 0
    @ObservationIgnored fileprivate var shown: AnyHashable?

    static func key(_ value: some Hashable) -> AnyHashable {
        if let album = value as? Album { return ["album", album.id] }
        if let genre = value as? Genre { return ["genre", genre.name] }
        return value
    }

    func open(_ value: some Hashable) {
        opened += 1
        if place != .soulseek, Self.key(value) == shown { return }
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

enum Shelf: Hashable { case playlists, favorites, history, newest }

private struct Leaving: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    let isGone: Bool

    func body(content: Content) -> some View { content.onChange(of: isGone) { if isGone { dismiss() } } }
}

private struct Shown: ViewModifier {
    @Environment(Router.self) private var router
    let key: AnyHashable

    func body(content: Content) -> some View {
        content.onAppear { router.shown = key }.onDisappear { if router.shown == key { router.shown = nil } }
    }
}

extension View {
    func leaves(when isGone: Bool) -> some View { modifier(Leaving(isGone: isGone)) }

    func libraryDestinations() -> some View {
        navigationDestination(for: Album.self) { AlbumView(shown: $0).modifier(Shown(key: Router.key($0))) }
            .navigationDestination(for: Mix.self) { MixView(mix: $0).modifier(Shown(key: $0)) }
            .navigationDestination(for: UUID.self) { PlaylistView(id: $0).modifier(Shown(key: $0)) }
            .navigationDestination(for: String.self) { ArtistView(name: $0).modifier(Shown(key: Router.key($0))) }
            .navigationDestination(for: Genre.self) { GenreView(genre: $0).modifier(Shown(key: Router.key($0))) }
            .navigationDestination(for: Shelf.self) { shelf in
                switch shelf {
                case .playlists: PlaylistList().pageTitle("Playlists")
                case .favorites: FavoritesView().modifier(Shown(key: shelf))
                case .newest: NewestView()
                case .history: HistoryList().pageTitle("History")
                }
            }
    }
}
