import SwiftUI

struct KeyService {
    struct Refused: LocalizedError {
        let name: String
        var errorDescription: String? { "\(name) doesn't accept this key." }
    }

    let name, slot: String
    let home: URL
    var warning: String?
    let about: String
    let check: @Sendable (String) async throws -> Void

    var key: String? { Keychain.load(String.self, slot) }

    func add(_ key: String) async throws {
        try await check(key)
        try Keychain.save(key, slot)
    }
}

struct KeyView: View {
    let service: KeyService
    @State private var hasKey: Bool
    @State private var key = ""
    @State private var problem: String?
    @State private var isChecking = false

    init(service: KeyService) {
        self.service = service
        _hasKey = State(initialValue: service.key != nil)
    }

    var body: some View {
        Form {
            Section {
                if hasKey {
                    LabeledContent("Key", value: "Saved")
                    Button("Remove key", role: .destructive) {
                        Keychain.forget(service.slot)
                        hasKey = false
                    }
                } else {
                    SecureField("Key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit(add)
                    Button(isChecking ? "Checking…" : "Add key", action: add).disabled(isChecking || key.isBlank).tint(.blue)
                }
            } footer: {
                if let problem { Text(problem).foregroundStyle(.red) } else {
                    VStack(alignment: .leading, spacing: 8) {
                        if let warning = service.warning { Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        Text(service.about)
                    }
                }
            }
            .listRowBackground(Color.white.opacity(0.08))
            Section { SwiftUI.Link("Open \(service.name)", destination: service.home).tint(.blue) }.listRowBackground(Color.white.opacity(0.08))
        }
        .scrollContentBackground(.hidden)
        .navigationTitle(service.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func add() {
        guard !isChecking, !key.isBlank else { return }
        (isChecking, problem) = (true, nil)
        Task {
            defer { isChecking = false }
            do {
                try await service.add(key.trimmingCharacters(in: .whitespacesAndNewlines))
                (hasKey, key) = (true, "")
            } catch { problem = error.localizedDescription }
        }
    }
}
