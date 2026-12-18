import SwiftUI
import Sparkle

struct UpdatePolicy {
    let channel: String
    init?(info: [String: Any]) {
        guard info["TranscriballEmbeddedRuntime"] as? Bool == true,
              let revision = info["TranscriballModelRevision"] as? String,
              revision.range(of: "^[a-f0-9]{40}$", options: .regularExpression) != nil,
              let feed = info["SUFeedURL"] as? String, let url = URL(string: feed),
              Self.secure(url), url.pathExtension == "xml",
              let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32,
              ["SURequireSignedFeed", "SURequireFeedBundleIdentifier", "SUVerifyUpdateBeforeExtraction"]
                .allSatisfy({ info[$0] as? Bool == true }) else { return nil }
        channel = "parakeet-" + revision
    }

    private static func secure(_ url: URL) -> Bool {
        url.scheme == "https" && !(url.host ?? "").isEmpty && url.user == nil &&
            url.password == nil && url.fragment == nil && url.query == nil
    }

    func accepts(channel: String?, type: String, file: URL?) -> Bool {
        guard let file else { return false }
        return channel == self.channel && type == "application" &&
            Self.secure(file) && file.pathExtension == "zip"
    }
}

@MainActor
final class AppUpdates: NSObject, ObservableObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    private let policy = UpdatePolicy(info: Bundle.main.infoDictionary ?? [:])
    private weak var model: ManualModel?
    private var availability: NSKeyValueObservation?
    @Published private(set) var enabled = false
    @Published private(set) var canCheck = false
    @Published private(set) var automatic = false
    private(set) var relaunching = false

    func start(_ model: ManualModel) {
        guard controller == nil, policy != nil, model.libraryReady,
              !CommandLine.arguments.contains("--library-root"),
              !CommandLine.arguments.contains("--session-root") else { return }
        self.model = model
        let driver = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        controller = driver
        do {
            try driver.updater.start()
            enabled = true
            automatic = driver.updater.automaticallyChecksForUpdates
            availability = driver.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in
                    self?.canCheck = self?.controller?.updater.canCheckForUpdates == true
                }
            }
        } catch { enabled = false }
    }

    func setAutomatic(_ value: Bool) {
        guard enabled, let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates = value
        automatic = updater.automaticallyChecksForUpdates
    }

    func check() {
        guard enabled, canCheck, ready else { return }
        controller?.checkForUpdates(nil)
    }

    private var ready: Bool { !relaunching && model?.updateSafe == true }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        guard let policy else { return [] }
        return [policy.channel]
    }

    func updater(_ updater: SPUUpdater, mayPerform check: SPUUpdateCheck) throws {
        guard ready else { throw ProbeError.message(L("Aguarde o fim da sessão e da exportação.")) }
    }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        guard ready, policy?.accepts(channel: item.channel, type: item.installationType, file: item.fileURL) == true else {
            throw ProbeError.message(L("Atualização indisponível para esta instalação."))
        }
    }

    // A meeting can start after the update dialog opens. Refuse relaunch then,
    // even if the user had already consented to installing the update.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { ready }
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { relaunching = true }
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) { relaunching = false }
}

struct CheckForUpdates: View {
    @ObservedObject var model: ManualModel
    @ObservedObject var updates: AppUpdates
    var body: some View {
        Button(L("Buscar atualizações…")) { updates.check() }
            .disabled(!model.updateSafe || !updates.enabled || !updates.canCheck)
    }
}

struct UpdatePreferences: View {
    @ObservedObject var model: ManualModel
    @ObservedObject var updates: AppUpdates
    var body: some View {
        Section(L("Atualizações")) {
            if updates.enabled {
                Toggle(L("Buscar atualizações automaticamente"),
                       isOn: Binding(get: { updates.automatic }, set: updates.setAutomatic))
                Text(L("Você confirma a instalação de cada atualização.")).font(.caption)
                CheckForUpdates(model: model, updates: updates)
                if !model.updateSafe {
                    Text(L("Aguarde o fim da sessão e da exportação.")).font(.caption)
                }
            } else {
                Text(L("Esta versão usa o instalador completo para atualizações.")).font(.caption)
            }
        }
    }
}
