import SwiftUI

enum Fanart {
    struct Refused: LocalizedError { var errorDescription: String? { "fanart.tv doesn't accept this key." } }

    struct Reply: Decodable {
        struct Picture: Decodable { let url: String, likes: String? }
        let artistthumb: [Picture]?

        var best: URL? { artistthumb?.max { Int($0.likes ?? "") ?? 0 < Int($1.likes ?? "") ?? 0 }.flatMap { URL(string: $0.url) } }
    }

    static let home = URL(string: "https://fanart.tv")!
    static var key: String? { Keychain.load(String.self, "fanart") }

    /// In a header, because addresses end up in logs and errors.
    static func request(_ id: String, key: String, header: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://webservice.fanart.tv/v3.2/music")!.appending(path: id), timeoutInterval: 15)
        request.setValue(key, forHTTPHeaderField: header)
        return request
    }

    static func artist(_ id: String, key: String) async throws -> Reply? {
        // It has personal keys and project keys, and doesn't tell which one this is.
        for header in ["client-key", "api-key"] {
            let (data, response) = try await URLSession.shared.data(for: request(id, key: key, header: header))
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200: return try JSONDecoder().decode(Reply.self, from: data)
            case 404: return nil
            case 401, 403: continue
            default: throw URLError(.badServerResponse)
            }
        }
        throw Refused()
    }

    static func photo(_ id: String, key: String) async throws -> Data? {
        guard let url = try await artist(id, key: key)?.best else { return nil }
        return try await Online.data(URLRequest(url: url, timeoutInterval: 15))
    }

    static func add(_ key: String) async throws {
        // Any artist will do.
        _ = try await artist("f4a31f0a-51dd-4fa7-986d-3095c40c5ed9", key: key)
        try Keychain.save(key, "fanart")
    }
}

struct FanartView: View {
    @State private var hasKey = Fanart.key != nil
    @State private var key = ""
    @State private var problem: String?
    @State private var isChecking = false

    var body: some View {
        Form {
            Section {
                if hasKey {
                    LabeledContent("Key", value: "Saved")
                    Button("Remove key", role: .destructive) {
                        Keychain.forget("fanart")
                        hasKey = false
                    }
                } else {
                    SecureField("Key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit(add)
                    Button(isChecking ? "Checking…" : "Add key", action: add).disabled(isChecking || key.isBlank).tint(.blue)
                }
            } footer: {
                if let problem { Text(problem).foregroundStyle(.red) } else {
                    Text("Optional. Adds artist photos from fanart.tv, which gets this key and the artist's MusicBrainz id when your server has no photo. You can get a key on their website. It's kept in this iPhone's keychain.")
                }
            }
            .listRowBackground(Color.white.opacity(0.08))
            Section { SwiftUI.Link("Open fanart.tv", destination: Fanart.home).tint(.blue) }.listRowBackground(Color.white.opacity(0.08))
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("fanart.tv")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func add() {
        guard !isChecking, !key.isBlank else { return }
        (isChecking, problem) = (true, nil)
        Task {
            defer { isChecking = false }
            do {
                try await Fanart.add(key.trimmingCharacters(in: .whitespacesAndNewlines))
                (hasKey, key) = (true, "")
            } catch { problem = error.localizedDescription }
        }
    }
}
