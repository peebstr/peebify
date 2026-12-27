import SwiftUI

struct Filter: Codable, Equatable {
    enum Quality: String, Codable, CaseIterable { case any = "Any", lossless = "Lossless", hiRes = "Hi-res", lossy = "Lossy" }
    enum Place: String, Codable, CaseIterable { case any = "Anywhere", phone = "On this iPhone", server = "Only on the server" }
    enum Added: String, Codable, CaseIterable { case any = "Any time", week = "Last week", month = "Last month", year = "Last year" }

    var quality = Quality.any
    var place = Place.any
    var added = Added.any
    var genres: Set<String> = []

    var isOn: Bool { self != Filter() }

    var summary: String {
        var parts = genres.sorted()
        if added != .any { parts.insert(added.rawValue, at: 0) }
        if place != .any { parts.insert(place.rawValue, at: 0) }
        if quality != .any { parts.insert(quality.rawValue, at: 0) }
        return parts.joined(separator: " · ")
    }

    func matches(_ track: Track, isLocal: Bool, now: Date = .now) -> Bool {
        let isRightQuality = switch quality {
        case .any: true
        case .lossless: track.bitDepth > 0
        case .hiRes: track.isHiRes
        case .lossy: track.bitDepth == 0
        }
        guard isRightQuality, place == .any || isLocal == (place == .phone) else { return false }
        guard genres.isEmpty || !genres.isDisjoint(with: track.genres ?? []) else { return false }
        let days: Double? = switch added {
        case .any: nil
        case .week: 7
        case .month: 30
        case .year: 365
        }
        guard let days else { return true }
        return track.created.map { now.timeIntervalSince($0) <= days * 86400 } ?? false
    }
}

struct FilterView: View {
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var library = library
        let genres = Set(library.genres.map(\.name)).union(library.filter.genres)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        NavigationStack {
            Form {
                Section {
                    choice("Quality", $library.filter.quality)
                    choice("Where", $library.filter.place)
                    choice("Added", $library.filter.added)
                } footer: { Text("Hi-res is 24-bit or above 48 kHz.") }
                .listRowBackground(Color.white.opacity(0.08))
                Section("Genre") {
                    if genres.isEmpty { Text("Your songs have no genres.").foregroundStyle(.secondary) }
                    ForEach(genres, id: \.self) { genre in
                        let isOn = library.filter.genres.contains(genre)
                        Button {
                            if isOn { library.filter.genres.remove(genre) } else { library.filter.genres.insert(genre) }
                        } label: {
                            HStack {
                                Text(genre)
                                Spacer()
                                if isOn { Image(systemName: "checkmark").foregroundStyle(.blue) }
                            }
                        }
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
                .listRowBackground(Color.white.opacity(0.08))
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Filters")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Clear") { library.filter = Filter() }.tint(.blue).disabled(!library.filter.isOn)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground { Style.sheet }
    }

    /// A menu picker always shows its value in the system font.
    private func choice<Value: RawRepresentable<String> & CaseIterable & Hashable>(_ title: String, _ value: Binding<Value>) -> some View {
        LabeledContent(title) {
            Menu {
                Picker(title, selection: value) { ForEach(Array(Value.allCases), id: \.self) { Text($0.rawValue) } }
            } label: {
                HStack(spacing: 6) {
                    Text(value.wrappedValue.rawValue)
                    Image(systemName: "chevron.up.chevron.down").font(.mono(.caption2))
                }
                .font(.mono(.body)).foregroundStyle(.secondary).contentShape(.rect)
            }
        }
    }
}
