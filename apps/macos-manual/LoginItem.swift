import ServiceManagement
import SwiftUI

// The system owns the actual login item. Remember only whether the initial
// default has been applied so a removal in System Settings is respected.
@MainActor
final class LoginItem: ObservableObject {
    typealias Status = SMAppService.Status
    @Published private(set) var status: Status = .notFound
    @Published private(set) var message: String?
    private let defaults: UserDefaults
    private let read: () -> Status
    private let change: (Bool) throws -> Void
    private let handled = "TranscriballLoginDefaultHandled"
    private(set) var active = false

    init(defaults: UserDefaults = .standard,
         read: @escaping () -> Status = { SMAppService.mainApp.status },
         change: @escaping (Bool) throws -> Void = { enabled in
             if enabled { try SMAppService.mainApp.register() }
             else { try SMAppService.mainApp.unregister() }
         }) {
        self.defaults = defaults
        self.read = read
        self.change = change
    }

    static func installed(_ url: URL, embedded: Bool) -> Bool {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        let personal = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        return embedded && (parent == "/Applications" || parent == personal)
    }

    func start(installed: Bool) {
        guard installed, !active else { return }
        active = true
        refresh()
        guard !defaults.bool(forKey: handled) else { return }
        defaults.set(true, forKey: handled)
        if status == .notRegistered { setEnabled(true) }
    }

    func refresh() {
        guard active else { return }
        let current = read()
        if status != current { message = nil }
        status = current
    }

    func setEnabled(_ enabled: Bool) {
        guard active else { return }
        refresh()
        guard (enabled && status == .notRegistered) || (!enabled && status == .enabled) else { return }
        message = nil
        do {
            try change(enabled)
            refresh()
        } catch {
            refresh()
            if (status == .enabled) != enabled && status != .requiresApproval {
                message = "Não foi possível alterar a abertura ao iniciar sessão."
            }
        }
    }
}

struct LoginPreferences: View {
    @ObservedObject var item: LoginItem

    var body: some View {
        Section(L("Inicialização")) {
            Toggle(L("Abrir o Transcriball ao iniciar sessão"),
                   isOn: Binding(get: { item.status == .enabled }, set: item.setEnabled))
                .disabled(item.status != .enabled && item.status != .notRegistered)
            if !item.active {
                Text(L("Instale o app em Aplicativos para usar esta opção.")).font(.caption)
            } else if item.status == .requiresApproval {
                Text(L("Autorize o Transcriball nos itens de início de sessão do macOS.")).font(.caption)
            } else if item.status == .notFound {
                Text(L("O macOS não encontrou o item de início de sessão.")).font(.caption)
            }
            if let message = item.message { Text(L(message)).font(.caption).foregroundStyle(.red) }
            if item.active && (item.status == .requiresApproval || item.status == .notFound || item.message != nil) {
                Button(L("Abrir itens de início de sessão…")) { SMAppService.openSystemSettingsLoginItems() }
            }
        }
        .onAppear { item.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            item.refresh()
        }
    }
}
