import SwiftUI

extension Font {
    enum Face: String { case regular = "JetBrainsMono-Regular", medium = "JetBrainsMono-Medium", bold = "JetBrainsMono-Bold" }

    static func mono(_ style: TextStyle, _ face: Face = .regular) -> Font {
        let size: CGFloat = switch style {
        case .largeTitle: 30
        case .title: 25
        case .title2: 19
        case .title3: 16
        case .subheadline: 14
        case .footnote: 13
        case .caption, .caption2: 12
        default: 15
        }
        return .custom(face.rawValue, size: size, relativeTo: style)
    }
}

extension View {
    func frosted(_ shape: some Shape, interactive: Bool = false) -> some View {
        glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
    }
}

extension View {
    /// A list on the black background, with rows that look like the rest of the app.
    func songList() -> some View { listStyle(.plain).scrollContentBackground(.hidden).listSectionSpacing(0).environment(\.defaultMinListHeaderHeight, 0) }

    func plainRow() -> some View { listRowBackground(Color.clear).listRowSeparator(.hidden).listRowInsets(.init(top: 7, leading: 16, bottom: 7, trailing: 16)) }
}

/// An icon you can tap anywhere in its 44 points. A frame around a plain button doesn't make it any bigger to the finger.
struct IconButtonStyle: ButtonStyle {
    var maxWidth: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, maxWidth: maxWidth, minHeight: 44)
            .contentShape(.rect)
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

extension ButtonStyle where Self == IconButtonStyle {
    static var icon: Self { .init() }
    static var wideIcon: Self { .init(maxWidth: .infinity) }
}

enum Style {
    /// The song that's playing, and things that are on.
    static let accent = Color(red: 0.77, green: 0.71, blue: 1)
    /// For thin icons, which look darker than text.
    static let brightAccent = Color(red: 0.84, green: 0.76, blue: 1)

    static var sheet: some View { Rectangle().fill(.ultraThinMaterial).overlay(.black.opacity(0.6)) }

    @MainActor static func apply() {
        func font(_ face: Font.Face, _ size: CGFloat) -> UIFont { UIFont(name: face.rawValue, size: size) ?? .systemFont(ofSize: size) }
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: font(.bold, 30)]
        UINavigationBar.appearance().titleTextAttributes = [.font: font(.bold, 15)]
        let tabs = UITabBarAppearance()
        tabs.configureWithTransparentBackground()
        for state in [tabs.stackedLayoutAppearance.normal, tabs.stackedLayoutAppearance.selected] {
            state.titleTextAttributes = [.font: font(.medium, 10)]
        }
        UITabBar.appearance().standardAppearance = tabs
        UITabBar.appearance().scrollEdgeAppearance = tabs
        UISegmentedControl.appearance().setTitleTextAttributes([.font: font(.medium, 13)], for: .normal)
        UITextField.appearance(whenContainedInInstancesOf: [UISearchBar.self]).defaultTextAttributes = [
            .font: font(.regular, 15), .foregroundColor: UIColor.label,
        ]
    }
}
