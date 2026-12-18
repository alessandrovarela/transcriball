import SwiftUI
import AppKit

struct PreferencesData: Codable, Equatable {
    var language = "en"
    var audioRetention = AudioRetentionPolicy.deleteAfterTranscription
    var autoMeet = true
    var autoExport = true
    var exportFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Transcriball/Exports").path
    var silenceEnabled = true
    var silenceMinutes = 5
    var responseSeconds = 60
    var silenceDB = -50.0

    init() {}
    enum CodingKeys: String, CodingKey {
        case language, audioRetention, autoMeet, autoExport, exportFolder, silenceEnabled, silenceMinutes, responseSeconds, silenceDB
    }
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? language
        audioRetention = try c.decodeIfPresent(AudioRetentionPolicy.self, forKey: .audioRetention) ?? audioRetention
        // Keep the user's automation choice. Older detector-specific fields
        // are ignored, including on installations that had automatic start off.
        autoMeet = try c.decodeIfPresent(Bool.self, forKey: .autoMeet) ?? autoMeet
        autoExport = try c.decodeIfPresent(Bool.self, forKey: .autoExport) ?? autoExport
        exportFolder = try c.decodeIfPresent(String.self, forKey: .exportFolder) ?? exportFolder
        silenceEnabled = try c.decodeIfPresent(Bool.self, forKey: .silenceEnabled) ?? silenceEnabled
        silenceMinutes = try c.decodeIfPresent(Int.self, forKey: .silenceMinutes) ?? silenceMinutes
        responseSeconds = try c.decodeIfPresent(Int.self, forKey: .responseSeconds) ?? responseSeconds
        silenceDB = try c.decodeIfPresent(Double.self, forKey: .silenceDB) ?? silenceDB
    }

    static func load() throws -> PreferencesData {
        guard let value = try SessionStore.database?.rows("SELECT json FROM preferences WHERE id=1").first?.first else {
            return PreferencesData()
        }
        var result = try JSONDecoder().decode(PreferencesData.self, from: Data(value.utf8))
        result.exportFolder = BrandMigration.exportFolder(result.exportFolder)
        try result.validate(); return result
    }
    func validate() throws {
        guard ["pt", "en", "fr", "es"].contains(language), (1...60).contains(silenceMinutes),
              (15...300).contains(responseSeconds), (-65 ... -30).contains(silenceDB), exportFolder.hasPrefix("/") else {
            throw ProbeError.message("Preferências inválidas.")
        }
    }
    func save() throws {
        try validate()
        let json = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
        try SessionStore.database?.execute("INSERT INTO preferences VALUES (1,?) ON CONFLICT(id) DO UPDATE SET json=excluded.json", [json])
    }
}

enum Localization {
    private static let lock = NSLock()
    private static var language = "en"
    private static var dictionary: [String: String] = [:]
    static var locale: Locale {
        lock.lock(); defer { lock.unlock() }
        return Locale(identifier: ["en": "en_US", "pt": "pt_BR", "fr": "fr_FR", "es": "es_ES"][language] ?? "en_US")
    }
    static func configure(_ value: String) {
        lock.lock(); defer { lock.unlock() }
        language = value
        if let url = Bundle.main.url(forResource: value, withExtension: "json", subdirectory: "Languages"),
           let data = try? Data(contentsOf: url), let strings = try? JSONDecoder().decode([String: String].self, from: data) {
            dictionary = strings
        } else { dictionary = [:] }
    }
    static func text(_ key: String) -> String {
        lock.lock(); defer { lock.unlock() }
        return dictionary[key] ?? key
    }
}
func L(_ key: String, _ arguments: CVarArg...) -> String {
    let value = Localization.text(key)
    return arguments.isEmpty ? value : String(format: value, arguments: arguments)
}

struct PreferencesView: View {
    @ObservedObject var model: ManualModel
    var body: some View {
        Form {
            Section(L("Idioma da interface")) {
                Picker(L("Idioma"), selection: $model.preferences.language) {
                    Text("Português").tag("pt"); Text("English").tag("en")
                    Text("Français").tag("fr"); Text("Español").tag("es")
                }
                Text(L("A transcrição detecta o idioma automaticamente. Esta escolha altera apenas a interface.")).font(.caption)
            }
            LoginPreferences(item: model.loginItem)
            Section("Google Meet") {
                Toggle(L("Gravar reuniões do Google Meet automaticamente"), isOn: $model.preferences.autoMeet)
                Text(L(model.meetStatus)).font(.caption)
                if model.preferences.autoMeet {
                    Text(L("Mantenha o app aberto. Ao entrar no Meet pelo Chrome, a gravação começa e termina ao sair da última reunião.")).font(.caption)
                    Text(L("Se você parar manualmente, esta participação não reinicia sozinha. Uma gravação manual não é encerrada pelo Meet.")).font(.caption)
                    Button(L("Autorizar leitura dos controles do Meet…")) { NativeMeetAccessibility.requestPermission() }
                    Text(L("A Acessibilidade concede acesso amplo à interface do Mac. O detector consulta apenas controles das páginas do Meet no Chrome, sem clicar nem salvar conteúdo.")).font(.caption)
                    DisclosureGroup(L("Diagnóstico de detecção nativa")) {
                        Text(L(model.nativeObservationStatus)).font(.caption)
                        Text(L("Os diagnósticos locais registram o estado da detecção, sem áudio nem transcrições.")).font(.caption)
                        Button(L("Abrir diagnósticos")) { NSWorkspace.shared.open(NativeMeetingObserver.root) }
                    }
                }
            }
            Section(L("Exportação automática")) {
                Toggle(L("Exportar TXT e JSON ao concluir a transcrição"), isOn: $model.preferences.autoExport)
                Text(model.preferences.exportFolder).font(.caption).textSelection(.enabled)
                HStack {
                    Button(L("Escolher pasta…")) {
                        let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
                        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url { model.preferences.exportFolder = url.path }
                    }
                    Button(L("Abrir pasta")) { model.openExportFolder() }
                }
                Text(L("Cada sessão ganha uma pasta própria. A retenção do áudio é configurada separadamente.")).font(.caption)
            }.disabled(model.hasSession)
            Section(L("Gravações de áudio")) {
                Picker(L("Após concluir a transcrição"), selection: $model.preferences.audioRetention) {
                    Text(L("Excluir áudio (padrão)")).tag(AudioRetentionPolicy.deleteAfterTranscription)
                    Text(L("Manter sempre")).tag(AudioRetentionPolicy.keep)
                }
                if model.preferences.audioRetention == .keep {
                    Text(L("Manter áudio consome espaço: cerca de 1,38 GB por hora com duas fontes a 48 kHz.")).font(.caption).foregroundStyle(.orange)
                } else {
                    Text(L("A transcrição permanece salva. Sem o áudio, não será possível ouvir ou transcrever novamente.")).font(.caption)
                }
                Text(L("Aplica-se somente a novas sessões. Áudio com transcrição pendente ou erro é preservado para recuperação.")).font(.caption)
            }.disabled(model.hasSession)
            Section(L("Parada por silêncio")) {
                Toggle(L("Parar após silêncio prolongado"), isOn: $model.preferences.silenceEnabled)
                Stepper(L("Avisar após %d minutos", model.preferences.silenceMinutes), value: $model.preferences.silenceMinutes, in: 1...60)
                Stepper(L("Tempo para responder: %d segundos", model.preferences.responseSeconds), value: $model.preferences.responseSeconds, in: 15...300, step: 15)
                Picker(L("Limiar de silêncio"), selection: $model.preferences.silenceDB) {
                    Text(L("Conservador (−60 dBFS)")).tag(-60.0)
                    Text(L("Padrão (−50 dBFS)")).tag(-50.0)
                    Text(L("Ambiente ruidoso (−40 dBFS)")).tag(-40.0)
                }
                Text(L("Conta silêncio em todas as fontes habilitadas. Se o áudio voltar, o aviso é cancelado. Ruído pode impedir a parada; fala muito baixa pode ser confundida com silêncio.")).font(.caption)
            }.disabled(model.hasSession)
            UpdatePreferences(model: model, updates: model.updates)
            Section(L("Biblioteca")) {
                Text(SessionStore.libraryRoot.path).font(.caption).textSelection(.enabled)
                Button(L("Abrir biblioteca")) { NSWorkspace.shared.open(SessionStore.libraryRoot) }
                Text(L("Transcrições preservadas. Cópias de processamento são removidas após a conclusão segura.")).font(.caption)
            }
            if model.hasSession { Text(L("Preferências de gravação e exportação podem ser alteradas após encerrar a sessão.")).font(.caption) }
            if !model.preferenceError.isEmpty { Text(L(model.preferenceError)).foregroundStyle(.red) }
        }.formStyle(.grouped).padding(12).frame(width: 560, height: 680)
    }
}

// Input is the maximum recent RMS across enabled sources. Missing samples never
// count as silence; every reset cancels the deadline, including manual pauses.
struct SilenceWatch {
    var quietSince: Double?
    var deadline: Double?
    mutating func reset() { quietSince = nil; deadline = nil }
    mutating func update(now: Double, levels: [AudioLevel], expected: Int, preferences: PreferencesData) -> Bool {
        guard preferences.silenceEnabled, expected > 0, levels.count == expected,
              levels.allSatisfy({ $0.receiving }),
              levels.allSatisfy({ $0.rmsDB < preferences.silenceDB }) else { reset(); return false }
        quietSince = quietSince ?? now
        if deadline == nil, now - quietSince! >= Double(preferences.silenceMinutes*60) {
            deadline = now + Double(preferences.responseSeconds)
        }
        return deadline.map { now >= $0 } ?? false
    }
}

struct SilencePrompt: View {
    @ObservedObject var model: ManualModel
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L("Continuar gravando?")).font(.title2.bold())
            Text(L("Nenhuma atividade de áudio foi detectada. A gravação será encerrada em %d segundos.", model.silenceCountdown))
            HStack {
                Button(L("Parar e salvar")) { model.stop() }
                Spacer()
                Button(L("Continuar gravando")) { model.continueRecording() }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 430)
    }
}
