import SwiftUI
import AVFoundation
import AppKit
import Darwin
import UniformTypeIdentifiers

@MainActor
final class ManualModel: ObservableObject {
    @Published var title = ""
    private var loadedTitle: String?
    @Published var systemEnabled = true
    @Published var microphoneEnabled = true
    @Published var recording = false
    @Published var paused = false
    @Published var busy = false
    @Published var preparing = false
    @Published var elapsed: Double = 0
    @Published var message = "Pronto para gravar"
    @Published var transcript = ""
    @Published var history: [SessionSummary] = []
    @Published var selected: String?
    @Published var pending = 0
    @Published var levels: [String: AudioLevel] = [:]
    @Published var waveforms: [String: [Double]] = [:]
    @Published var libraryReady = false
    @Published var preferenceError = ""
    @Published var exportMessage = ""
    @Published var cleanupMessage = ""
    @Published var audioRemoved = false
    @Published var exporting = false
    @Published var silenceCountdown = 0
    @Published var meetStatus = "Meet: aguardando entrada na reunião"
    private var nativeObserver: NativeMeetingObserver?
    private var automaticSession = false
    private var nativeStartPolicy = NativeMeetStartPolicy(requireRoomIdentity: true)
    private var nativeSuppressionStore: NativeMeetSuppressionStore?
    private var nativeSuppressionReady = false
    private var meetPrompt: NSPanel?
    private var fallback = NativeMeetFallback()
    private var startReason: String?
    private var failedAutomaticStart = false
    private var nativeParticipation: Set<Int> = []
    private var preparationID: UUID?
    private var permissionRequest: MicrophonePermissionRequest?
    @Published var nativeObservationStatus = "Observação nativa desativada"
    @Published var preferences = PreferencesData() {
        didSet {
            Localization.configure(preferences.language)
            if preferences.autoMeet != oldValue.autoMeet { configureMeet() }
            do { try preferences.save(); preferenceError = "" }
            catch { preferenceError = error.localizedDescription }
        }
    }
    private var silence = SilenceWatch()
    private var lastLevelsAt = 0.0
    private var warningPanel: NSPanel?
    private var systemMonitor: SystemAudioMonitor?
    @Published private(set) var systemWarning = false
    @Published private(set) var checkingSystemTap = false
    private var audioPanel: NSPanel?
    static let audioWarningText = "O Mac parou de enviar áudio do sistema. Tentando recuperar a captura. Confira a saída de áudio e as permissões."
    private let exports = DispatchQueue(label: "transcriball.exports", qos: .utility)
    private var exportAgain = false
    var session: ManualSession?
    private var devices: CaptureDevices?
    private var teardownTask: Task<Void, Never>?
    private var timer: Timer?
    private var started: Date?
    private var pausedAt: Date?
    private var pauseSeconds = 0.0
    private var activeDirectory: URL?
    private var activity: NSObjectProtocol?

    init() {
        Localization.configure("en")
        do {
            try SessionStore.prepare(migrate: !CommandLine.arguments.contains("--library-root"))
            preferences = try PreferencesData.load(); Localization.configure(preferences.language)
            try preferences.save()
            try SessionStore.recoverInterrupted(); libraryReady = true; refresh(); retryExports()
            if !CommandLine.arguments.contains("--library-root") && !CommandLine.arguments.contains("--session-root") {
                loginItem.start(installed: LoginItem.installed(Bundle.main.bundleURL,
                    embedded: Bundle.main.object(forInfoDictionaryKey: "TranscriballEmbeddedRuntime") as? Bool == true))
                do {
                    let store = try NativeMeetSuppressionStore(root: SessionStore.libraryRoot)
                    nativeSuppressionStore = store
                    nativeStartPolicy = NativeMeetStartPolicy(suppressedRooms: store.rooms, requireRoomIdentity: true)
                    nativeSuppressionReady = true
                } catch { preferenceError = "Native automatic start unavailable: " + error.localizedDescription }
                let identityKey = nativeSuppressionStore?.identityKey
                nativeObserver = NativeMeetingObserver(root: NativeMeetingObserver.root, roomIdentity: { address in
                    identityKey.flatMap { NativeMeetSuppressionStore.identity(address, key: $0) }
                }, context: { [weak self] in
                    self?.meetContext() ?? NativeObservationContext()
                }, participation: { [weak self] sample, uptime, wall in
                    self?.checkNativeStart(sample, uptime: uptime, wall: wall)
                    return [self?.nativeStartPolicy.nextCheck(after: uptime), self?.fallback.deadline]
                        .compactMap { $0 }.filter { $0 > uptime }.min()
                }, invalidateStart: { [weak self] in
                    self?.nativeStartPolicy.invalidateEvidence()
                    self?.resetMeetPrompt()
                }, requestStop: { [weak self] id, sampledAt in
                    guard let self, self.preferences.autoMeet,
                          self.automaticSession, self.recording || self.paused,
                          self.activeDirectory?.lastPathComponent == id,
                          ProcessInfo.processInfo.systemUptime - sampledAt <= 3 else { return }
                    self.stop(cause: "native-meet-left")
                }) { [weak self] text in
                    guard let self, self.nativeObservationStatus != text else { return }
                    self.nativeObservationStatus = text
                }
                configureMeet()
            }
            // Isolated UI review only: never records and never uses the real library.
            if CommandLine.arguments.contains("--library-root"), let i = CommandLine.arguments.firstIndex(of: "--ui-language"),
               CommandLine.arguments.count > i+1, ["pt","en","fr","es"].contains(CommandLine.arguments[i+1]) {
                preferences.language = CommandLine.arguments[i+1]
                if CommandLine.arguments.contains("--ui-recording-preview") {
                    recording = true; message = "Prévia visual · sem captura"
                }
            }
        } catch { message = error.localizedDescription }
    }
    let updates = AppUpdates()
    let loginItem = LoginItem()
    @Published private var savingExport = false
    var updateSafe: Bool { libraryReady && !hasSession && !exporting && !savingExport && session == nil && teardownTask == nil }
    var hasSession: Bool { recording || paused || busy || preparing }
    var directory: URL? {
        guard let selected else { return nil }
        return history.first { $0.id == selected }?.directory ?? (activeDirectory?.lastPathComponent == selected ? activeDirectory : nil)
    }
    func refresh() {
        do {
            history = try SessionStore.summaries()
            audioRemoved = false
            if let selected, let db = SessionStore.database {
                audioRemoved = !(try db.rows("SELECT status FROM cleanup WHERE session_id=? AND kind='audio' AND status='done'", [selected])).isEmpty
            }
        }
        catch { message = error.localizedDescription; libraryReady = false }
    }
    func show(_ id: String?) {
        guard !hasSession else { return }
        selected = id
        refresh()
        guard let item = history.first(where: { $0.id == id }) else { transcript = ""; return }
        do { transcript = try SessionStore.snapshot(item.directory).text }
        catch { message = error.localizedDescription; return }
        title = item.title
        loadedTitle = title
        message = item.data["message"] as? String ?? item.status
        elapsed = item.data["recordedSeconds"] as? Double ?? 0
    }
    var canSaveTitle: Bool {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return !hasSession && directory != nil && !name.isEmpty && name != loadedTitle
    }
    func saveTitle() {
        guard canSaveTitle, let directory else { return }
        do {
            try SessionStore.rename(directory, title: title)
            refresh()
            if let item = history.first(where: { $0.id == selected }) { title = item.title; loadedTitle = title }
            message = "Título salvo"
        } catch { refresh(); message = error.localizedDescription }
    }
    nonisolated private func changed(_ state: [String: Any], _ text: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.transcript = text; self.pending = state["pendingChunks"] as? Int ?? 0
            if !self.preparing && self.teardownTask == nil { self.message = state["message"] as? String ?? "" }
            let status = state["state"] as? String
            if ["completed", "needsTranscription"].contains(status ?? "") {
                self.busy = false; self.session = nil; self.endActivity()
                self.nativeObserver?.sessionChanged()
                if status == "completed" { self.retryExports() }
            }
            self.refresh()
        }
    }
    private func prepareDevices(_ tracks: [Track], attempt: UUID) async throws {
        message = "Preparando dispositivos de áudio…"
        var reports: [[String: Any]] = []
        let diagnosticURL = activeDirectory?.appendingPathComponent("capture-startup.json")
        try await CaptureStartup().run(tracks: tracks,
            valid: { self.preparationID == attempt },
            confirm: {
                if self.automaticSession {
                    if !self.confirmsAutomaticParticipation() {
                        _ = await self.nativeObserver?.recheck()
                    }
                    guard self.preparationID == attempt, self.confirmsAutomaticParticipation() else {
                        throw ProbeError.message("A reunião não está mais confirmada. Tentativa cancelada.")
                    }
                }
            },
            frames: { self.session?.captureFrameCounts ?? [] },
            assigned: { self.devices = $0 },
            expired: { [weak self] owner in
                DispatchQueue.main.async {
                    guard let self, self.preparationID == attempt, self.devices === owner else { return }
                    if let diagnosticURL {
                        try? SessionStore.write(["schema": 1, "status": "waiting-for-teardown", "stages": owner.cancellation.trace], to: diagnosticURL)
                    }
                    self.message = "O macOS demorou para iniciar o áudio. Aguardando liberar os dispositivos para recuperar a captura…"
                }
            },
            retrying: { self.message = "Tentando iniciar o áudio novamente…" },
            retryAllowed: { self.session?.captureHasIssue == false },
            report: { index, owner, outcome in
                reports.append(["attempt": index + 1, "outcome": outcome, "stages": owner.cancellation.trace])
                if let diagnosticURL {
                    try? SessionStore.write(["schema": 1, "attempts": reports], to: diagnosticURL)
                }
            })
    }

    private func endActivity() { if let activity { ProcessInfo.processInfo.endActivity(activity) }; activity = nil }
    private func resetMeters() {
        levels = [:]; waveforms = [:]
        systemMonitor = nil; checkingSystemTap = false
        systemWarning = false; audioPanel?.close(); audioPanel = nil
    }
    private func updateAudioNotice() {
        guard let monitor = systemMonitor, systemWarning != monitor.warning else { return }
        systemWarning = monitor.warning
        audioPanel?.close(); audioPanel = nil
        guard systemWarning else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 135),
                            styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Transcriball"; panel.level = .floating; panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: Label(L(Self.audioWarningText), systemImage: "exclamationmark.triangle")
            .padding().frame(width: 430, height: 135))
        panel.center(); panel.orderFrontRegardless(); audioPanel = panel
    }
    private func checkSystemSignal(_ level: AudioLevel, now: Double) {
        guard let owner = devices, let session else { return }
        if systemMonitor == nil {
            systemMonitor = SystemAudioMonitor(owner: owner, outputActive: {
                NativeMeetingHypothesis.signals(NativeAudioSampler.sample(), ownPID: getpid()).contains {
                    $0.provider == "chrome" && $0.output
                }
            }, event: { [weak session] in session?.recordSystemEvent($0) })
        }
        systemMonitor?.receive(level, now: now)
        let recovering = systemMonitor?.recovering == true
        if checkingSystemTap != recovering { checkingSystemTap = recovering }
        updateAudioNotice()
    }
    func continueRecording() {
        silence.reset(); silenceCountdown = 0; warningPanel?.close(); warningPanel = nil
    }
    private func checkSilence() {
        guard recording else { continueRecording(); return }
        let now = ProcessInfo.processInfo.systemUptime
        let current = now-lastLevelsAt <= 1 ? Array(levels.values) : []
        let shouldStop = silence.update(now: now, levels: current,
            expected: (systemEnabled ? 1 : 0) + (microphoneEnabled ? 1 : 0), preferences: preferences)
        if shouldStop { stop(cause: "silence"); return }
        guard let deadline = silence.deadline else {
            silenceCountdown = 0; warningPanel?.close(); warningPanel = nil; return
        }
        silenceCountdown = max(0, Int(ceil(deadline-now)))
        if warningPanel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 478, height: 200),
                                styleMask: [.titled], backing: .buffered, defer: false)
            panel.title = L("Continuar gravando?"); panel.level = .floating
            panel.isReleasedWhenClosed = false
            panel.contentView = NSHostingView(rootView: SilencePrompt(model: self))
            panel.center(); panel.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
            warningPanel = panel
        }
    }
    func retryExports(useCurrentFolder: Bool = false) {
        guard let db = SessionStore.database else { return }
        if useCurrentFolder {
            do { try db.execute("UPDATE exports SET destination=?,status='pending',error=NULL WHERE status='failed'", [preferences.exportFolder]) }
            catch { exportMessage = error.localizedDescription; return }
        }
        if exporting { exportAgain = true; return }
        exporting = true
        exports.async { [weak self] in
            var failure = ""
            do {
                _ = try AutomaticExport.runPending(db: db, library: SessionStore.libraryRoot)
                if let row = try db.rows("SELECT error FROM exports WHERE status='failed' LIMIT 1").first { failure = row[0] }
            } catch { failure = error.localizedDescription }
            let result = failure
            let cleanup = AudioRetention.clean(db: db, library: SessionStore.libraryRoot)
            DispatchQueue.main.async {
                guard let self else { return }
                self.exporting = false; self.exportMessage = result
                self.cleanupMessage = cleanup.errors.first ?? ""; self.refresh()
                if self.exportAgain { self.exportAgain = false; self.retryExports() }
            }
        }
    }
    nonisolated private func receivedLevels(_ values: [String: AudioLevel], sessionID: String) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.recording, self.activeDirectory?.lastPathComponent == sessionID else { return }
            self.levels = values
            self.lastLevelsAt = ProcessInfo.processInfo.systemUptime
            if let system = values["system"] { self.checkSystemSignal(system, now: self.lastLevelsAt) }
            for (source, value) in values {
                self.waveforms[source] = Array(((self.waveforms[source] ?? []) + [value.level]).suffix(24))
            }
        }
    }
    private func saveNativeSuppression() -> Bool {
        guard nativeSuppressionReady, let store = nativeSuppressionStore else { return false }
        do { try store.save(nativeStartPolicy.suppressedRooms); return true }
        catch {
            nativeSuppressionReady = false
            preferenceError = "Native automatic start unavailable: " + error.localizedDescription
            return false
        }
    }
    private func suppressNativeStart(persist: Bool = false) {
        nativeStartPolicy.suppress(persist: persist)
        _ = saveNativeSuppression()
    }
    private func resetMeetPrompt() {
        fallback.invalidate()
        meetPrompt?.close()
        meetPrompt = nil
    }

    private func refreshMeetPrompt() {
        guard fallback.showing else {
            meetPrompt?.close()
            meetPrompt = nil
            return
        }
        guard meetPrompt == nil else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 410, height: 154),
                            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "Transcriball"
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: MeetRecordingPrompt { [weak self, weak panel] record in
            guard let self, let panel, self.meetPrompt === panel else { return }
            self.fallback.dismiss()
            self.refreshMeetPrompt()
            guard record, !self.hasSession, self.preferences.autoMeet else { return }
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) }?.makeKeyAndOrderFront(nil)
            Task { await self.start() }
        })
        panel.center()
        panel.orderFrontRegardless()
        meetPrompt = panel
    }

    private func checkNativeStart(_ sample: NativeMeetVisualSample, uptime: Double, wall: Double) {
        // Reject callbacks delayed on main (permission dialogs, sleep, overloaded UI).
        guard ProcessInfo.processInfo.systemUptime - uptime <= 3,
              abs(Date().timeIntervalSince1970 - wall) <= 3 else { return }
        guard preferences.autoMeet else { return }
        let enabled = libraryReady && nativeSuppressionReady
        let candidate = nativeStartPolicy.update(sample, now: uptime, wall: wall, enabled: enabled, occupied: hasSession)
        if automaticSession && (recording || paused) { nativeParticipation.formUnion(nativeStartPolicy.joinedIDs) }
        meetStatus = !nativeSuppressionReady ? "Meet: início automático indisponível; gravação manual disponível" :
                !sample.trusted ? "Detecção nativa: falta autorizar Acessibilidade" :
                sample.complete ? "Meet: detecção nativa ativa" : "Leitura do Chrome incompleta. Tentando novamente…"
        let saved = saveNativeSuppression()
        if sample.rawState == "left" { failedAutomaticStart = false }
        let reason = nativeStartPolicy.startReason(sample)
        startReason = !saved ? "suppression-unavailable" : failedAutomaticStart && reason == "already-handled" ? "startup-failed" : reason
        let blocked = reason == "manual-stop" || (reason == "already-handled" && !failedAutomaticStart)
        fallback.update(sample, now: uptime, allowed: !hasSession && !blocked && (candidate == nil || !saved))
        refreshMeetPrompt()
        guard saved, let candidate, enabled, !hasSession else { return }
        Task { [weak self] in await self?.start(participation: candidate) }
    }
    private func confirmsAutomaticParticipation() -> Bool {
        preferences.autoMeet && nativeSuppressionReady && nativeStartPolicy.confirms(nativeParticipation,
            now: ProcessInfo.processInfo.systemUptime, wall: Date().timeIntervalSince1970, allowReentry: paused)
    }

    private func configureMeet() {
        guard let nativeObserver else { return }
        if !preferences.autoMeet {
            meetStatus = "Meet: início automático desativado"
            nativeObserver.setEnabled(false)
            return
        }
        meetStatus = "Meet: aguardando entrada na reunião"
        nativeObserver.setEnabled(true)
    }

    private func meetContext() -> NativeObservationContext {
        NativeObservationContext(
            sessionID: hasSession ? activeDirectory?.lastPathComponent : nil,
            sessionState: recording ? "recording" : paused ? "paused" : preparing ? "preparing" : busy ? "finishing" : "idle",
            silencePrompt: silenceCountdown > 0, observedAt: Date().timeIntervalSince1970,
            automaticSession: automaticSession, nativeStartStatus: nativeStartPolicy.status,
            startReason: startReason, fallbackStatus: fallback.status)
    }

    func start(participation: Set<Int> = []) async {
        guard !updates.relaunching && libraryReady && !hasSession else { return }
        resetMeetPrompt()
        failedAutomaticStart = false
        guard systemEnabled || microphoneEnabled else {
            message = "Selecione uma fonte de áudio para gravar."
            if !participation.isEmpty { failedAutomaticStart = true; nativeObserver?.sessionChanged() }
            return
        }
        let automatic = !participation.isEmpty
        nativeParticipation = participation
        if automatic {
            guard confirmsAutomaticParticipation() else {
                failedAutomaticStart = true
                nativeObserver?.sessionChanged()
                return
            }
        } else {
            suppressNativeStart()
        }
        preparing = true
        let attempt = UUID(); preparationID = attempt
        defer {
            if preparationID == attempt {
                preparing = false; preparationID = nil; permissionRequest = nil
                if automatic && !recording {
                    failedAutomaticStart = true
                    nativeObserver?.sessionChanged()
                }
            }
        }
        guard ManualWorker.available else {
            message = ManualWorker.embedded ? ManualWorker.repair : "Ambiente local do Parakeet não encontrado neste projeto."; return
        }
        if microphoneEnabled {
            message = "Aguardando autorização do microfone no macOS…"
            let request = MicrophonePermissionRequest(); permissionRequest = request
            let result = await request.request()
            guard preparationID == attempt else { return }
            permissionRequest = nil
            if result == .timedOut {
                message = "O macOS não respondeu à autorização do microfone. Nenhuma gravação foi iniciada. Autorize o Transcriball e tente novamente."; return
            }
            if result != .granted {
                message = "Autorize o microfone em Ajustes do Sistema → Privacidade e Segurança, ou desmarque Microfone."; return
            }
        }
        guard preparationID == attempt else { return }
        if automatic {
            // Re-read on return from the system prompt; an event may still be coalescing.
            guard await nativeObserver?.recheck() == true, preparationID == attempt else { return }
            guard confirmsAutomaticParticipation() else { message = "A reunião não está mais confirmada. Nenhuma gravação foi iniciada."; return }
        }
        let directory = SessionStore.root.appendingPathComponent(UUID().uuidString)
        do {
            try StorageBudget.require(StorageBudget.available(at: SessionStore.root), minimum: StorageBudget.startBytes)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var tracks: [Track] = []
            if systemEnabled { tracks.append(try Track("system", directory: directory)) }
            if microphoneEnabled { tracks.append(try Track("microphone", directory: directory)) }
            let createdAt = Date(), timeZone = TimeZone.current
            let chosen = SessionNaming.newTitle(entered: title,
                selectedTitle: selected == nil ? nil : loadedTitle,
                automatic: automatic, createdAt: createdAt, timeZone: timeZone)
            let session = try ManualSession(directory: directory, title: chosen.text, tracks: tracks,
                onChange: { [weak self] in self?.changed($0, $1) },
                onFatal: { [weak self] error in DispatchQueue.main.async { self?.stop(reason: error) } },
                onLevels: { [weak self] values in self?.receivedLevels(values, sessionID: directory.lastPathComponent) },
                exportFolder: preferences.autoExport ? preferences.exportFolder : nil,
                audioRetention: preferences.audioRetention, origin: automatic ? "google-meet" : "manual", startTrigger: automatic ? "native" : "manual",
                createdAt: createdAt, recordingTimeZone: timeZone, titleKind: chosen.kind)
            title = chosen.text
            loadedTitle = title
            self.session = session; activeDirectory = directory; selected = directory.lastPathComponent
            automaticSession = automatic
            transcript = ""; elapsed = 0; pending = 0
            resetMeters()
            continueRecording(); lastLevelsAt = 0
            session.prepareCapture()
            try await prepareDevices(tracks, attempt: attempt)
            recording = true; paused = false; started = Date(); pausedAt = nil; pauseSeconds = 0
            nativeObserver?.sessionChanged()
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Gravação local em andamento")
            session.start()
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let started = self.started else { return }
                    self.elapsed = Date().timeIntervalSince(started) - self.pauseSeconds - (self.pausedAt.map { Date().timeIntervalSince($0) } ?? 0)
                    self.checkSilence()
                }
            }
            if let timer { RunLoop.main.add(timer, forMode: .common) }
            refresh()
        } catch {
            guard preparationID == attempt else { return } // Stop/cancel owns cleanup.
            stop(reason: error is CancellationError ? "Preparação cancelada. Áudio já recebido será preservado." : error.localizedDescription,
                 cause: "capture-start-failed")
            if session == nil { preparing = false; message = error.localizedDescription }
            refresh()
        }
    }
    func togglePause() {
        guard let session, !preparing, !busy, recording || paused else { return }
        if recording {
            let old = devices
            old?.cancel()
            recording = false; paused = true; busy = true; pausedAt = Date()
            nativeObserver?.sessionChanged()
            endActivity(); resetMeters(); continueRecording()
            teardownTask = Task {
                await old?.stop()
                // Stop may have superseded this pause while HAL was returning.
                guard self.paused else { return }
                self.devices = nil; self.teardownTask = nil; self.busy = false
                do { try session.pause() } catch { self.stop(reason: error.localizedDescription) }
            }
        } else {
            let attempt = UUID(); preparationID = attempt; preparing = true
            Task {
                if self.automaticSession {
                    _ = await self.nativeObserver?.recheck()
                    guard self.preparationID == attempt else { return }
                    guard self.confirmsAutomaticParticipation() else {
                        self.preparationID = nil; self.preparing = false
                        self.message = "A reunião não está mais confirmada. Tentativa cancelada."
                        return
                    }
                }
                do {
                    try await self.prepareDevices(session.tracks, attempt: attempt)
                    guard self.preparationID == attempt else { return }
                    try session.resume()
                    self.pauseSeconds += self.pausedAt.map { Date().timeIntervalSince($0) } ?? 0; self.pausedAt = nil
                    self.recording = true; self.paused = false; self.preparing = false; self.preparationID = nil
                    self.nativeObserver?.sessionChanged()
                    self.continueRecording(); self.lastLevelsAt = 0
                    self.activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Gravação local em andamento")
                } catch {
                    guard self.preparationID == attempt else { return }
                    self.stop(reason: error.localizedDescription, cause: "capture-resume-failed")
                }
            }
        }
    }
    func stop(reason: String? = nil, cause: String? = nil) {
        guard let session, recording || paused || preparing else { return }
        preparationID = nil; permissionRequest?.cancel(); permissionRequest = nil
        failedAutomaticStart = automaticSession && cause == "capture-start-failed"
        automaticSession = false
        suppressNativeStart(persist: (cause == nil && reason == nil) || cause == "capture-start-cancelled")
        let old = devices
        old?.cancel() // Reject late callbacks immediately, without calling HAL on main.
        timer?.invalidate(); timer = nil
        recording = false; paused = false; preparing = false; busy = true
        nativeObserver?.sessionChanged()
        message = reason ?? "Encerrando dispositivos de áudio…"
        resetMeters(); continueRecording()
        teardownTask = Task {
            await old?.stop() // Serial with setup/start; never close files underneath a producer.
            self.devices = nil; self.teardownTask = nil
            session.start(realtime: false) // Idempotent, also finalizes partial startup.
            session.finish(reason: reason, cause: cause); self.refresh()
        }
    }
    func cancelPreparation() {
        guard preparing else { return }
        if session != nil {
            stop(reason: "Preparação cancelada. Áudio já recebido será preservado.", cause: "capture-start-cancelled")
        } else {
            preparationID = nil; permissionRequest?.cancel(); permissionRequest = nil; preparing = false
            suppressNativeStart(persist: true)
            message = "Preparação cancelada. Nenhuma gravação foi iniciada."
        }
    }
    func retry() {
        guard !updates.relaunching, !hasSession, let directory else { return }
        busy = true; activeDirectory = directory
        do { session = try ManualSession.retry(directory: directory, onChange: { [weak self] in self?.changed($0, $1) }) }
        catch { busy = false; message = error.localizedDescription; refresh() }
    }
    func shutdown() async {
        nativeObserver?.setEnabled(false)
        if preparing { cancelPreparation() }
        else if recording || paused { stop(cause: "app-shutdown") }
        await teardownTask?.value
        session?.cancelInference(); endActivity()
    }
    func export(_ ext: String) {
        guard !updates.relaunching, !savingExport, let directory else { return }
        savingExport = true
        let panel = NSSavePanel(); panel.nameFieldStringValue = L("Transcrição") + "." + ext
        panel.allowedContentTypes = [ext == "txt" ? .plainText : .json]
        panel.begin { response in
            Task { @MainActor in
                defer { self.savingExport = false }
                guard response == .OK, let url = panel.url else { return }
                do {
                    let saved = try SessionStore.snapshot(directory)
                    let data = ext == "txt" ? Data(saved.text.utf8) : try JSONSerialization.data(withJSONObject: saved.transcript, options: [.prettyPrinted, .sortedKeys])
                    try data.write(to: url, options: .atomic)
                }
                catch { self.message = L("Não foi possível exportar: %@", error.localizedDescription) }
            }
        }
    }
    func openExportFolder() {
        do {
            let folder = URL(fileURLWithPath: preferences.exportFolder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        } catch { preferenceError = error.localizedDescription }
    }
}

@MainActor
final class ManualDelegate: NSObject, NSApplicationDelegate {
    weak var model: ManualModel?
    // SwiftUI can leave an empty top-level Help menu after its command is removed.
    // Identify the system menu without assuming the macOS display language.
    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.async {
            guard let menu = NSApp.mainMenu, let help = NSApp.helpMenu else { return }
            menu.items.first { $0.submenu === help }?.isHidden = true
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if model.updates.relaunching && !model.updateSafe { return .terminateCancel }
        Task { await model.shutdown(); sender.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { sender.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil) }; return true
    }
}

struct ManualView: View {
    @ObservedObject var model: ManualModel
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 10) {
                Text(L("Sessões")).font(.headline)
                List(selection: Binding(get: { model.selected }, set: { model.show($0) })) {
                    ForEach(model.history) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.sidebarTitle).lineLimit(2)
                            Text(item.localCreated).font(.caption).foregroundStyle(.secondary)
                            Text(L(item.status)).font(.caption).foregroundStyle(.secondary)
                        }.tag(item.id)
                    }
                }.disabled(model.hasSession)
                Button(L("Nova sessão")) { model.selected = nil; model.title = ""; model.transcript = ""; model.elapsed = 0; model.message = "Pronto para gravar" }
                    .disabled(model.hasSession)
            }.padding(12).frame(minWidth: 175, idealWidth: 190, maxWidth: 240)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    PulsoWordmark()
                    Spacer()
                    Button { openSettings() } label: { Image(systemName: "gearshape") }
                        .help(L("Preferências"))
                    if model.recording { Circle().fill(.red).frame(width: 8, height: 8) }
                    Text(SessionStore.clock(model.elapsed)).monospacedDigit().foregroundStyle(.secondary)
                }
                HStack {
                    TextField(L("Nome da sessão (opcional)"), text: $model.title)
                        .textFieldStyle(.roundedBorder).disabled(model.hasSession)
                        .onSubmit { model.saveTitle() }
                    if model.selected != nil && !model.hasSession {
                        Button(L("Salvar título")) { model.saveTitle() }.disabled(!model.canSaveTitle)
                    }
                }
                HStack {
                    Toggle(L("Sistema"), isOn: $model.systemEnabled)
                    Toggle(L("Microfone"), isOn: $model.microphoneEnabled)
                }.disabled(model.hasSession)
                HStack(spacing: 12) {
                    AudioMeterView(name: "Sistema", enabled: model.systemEnabled, recording: model.recording,
                                   paused: model.paused, level: model.levels["system"] ?? AudioLevel(),
                                   samples: model.waveforms["system"] ?? [])
                    AudioMeterView(name: "Microfone", enabled: model.microphoneEnabled, recording: model.recording,
                                   paused: model.paused, level: model.levels["microphone"] ?? AudioLevel(),
                                   samples: model.waveforms["microphone"] ?? [])
                }
                HStack {
                    Button(L(model.preparing ? "Preparando…" : "Iniciar gravação")) { Task { await model.start() } }
                        .disabled(!model.libraryReady || model.hasSession || (!model.systemEnabled && !model.microphoneEnabled))
                        .keyboardShortcut("r", modifiers: [.command])
                    if model.preparing {
                        Button(L("Cancelar preparação")) { model.cancelPreparation() }
                    }
                    if model.recording || model.paused {
                        Button(L(model.paused ? "Retomar" : "Pausar")) { model.togglePause() }.disabled(model.preparing || model.busy)
                        Button(L("Parar")) { model.stop() }.keyboardShortcut(".", modifiers: [.command])
                    }
                    if model.busy { ProgressView().controlSize(.small) }
                }
                Text(L(model.meetStatus)).font(.caption).foregroundStyle(.secondary)
                if model.systemWarning {
                    Label(L(ManualModel.audioWarningText), systemImage: "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(.orange)
                } else if model.checkingSystemTap && model.levels["system"]?.stalled == true {
                    Text(L("Verificando o som do sistema…")).font(.caption)
                }
                Text(L(model.message)).font(.callout).foregroundStyle(.secondary).lineLimit(3)
                if !model.exportMessage.isEmpty {
                    HStack {
                        Text(L("Exportação pendente: %@", L(model.exportMessage))).font(.caption).foregroundStyle(.orange).lineLimit(2)
                        Button(L("Tentar novamente")) { model.retryExports(useCurrentFolder: true) }.disabled(model.exporting)
                    }
                }
                if !model.cleanupMessage.isEmpty {
                    HStack {
                        Text(L("Limpeza pendente: %@", L(model.cleanupMessage))).font(.caption).foregroundStyle(.orange).lineLimit(2)
                        Button(L("Tentar novamente")) { model.retryExports() }.disabled(model.exporting)
                    }
                }
                if model.pending > 1 { Text(L("%d trechos aguardando transcrição · áudio salvo", model.pending)).font(.caption) }
                TranscriptView(text: model.transcript.isEmpty ? L("A transcrição aparecerá aqui. As prévias podem mudar.") : model.transcript,
                               active: model.hasSession)
                    .id(model.selected ?? "new")
                HStack {
                    Button(L("Exportar TXT")) { model.export("txt") }.disabled(model.transcript.isEmpty)
                    Button(L("JSON")) { model.export("json") }.disabled(model.transcript.isEmpty)
                    if let directory = model.directory { Button(L("Arquivos")) { NSWorkspace.shared.open(directory) } }
                    Spacer()
                    if !model.hasSession, let selected = model.history.first(where: { $0.id == model.selected }), selected.state != "completed" {
                        Button(L("Reprocessar pendências")) { model.retry() }
                    }
                }
                Text(model.selected != nil && model.audioRemoved ? L("Áudio excluído · transcrição preservada") :
                     model.selected != nil ? L("Transcrição salva neste Mac · retenção definida por sessão") :
                     L(model.preferences.audioRetention == .keep ? "Nova sessão: manter áudio sempre" : "Nova sessão: excluir áudio após concluir a transcrição"))
                    .font(.caption).foregroundStyle(.secondary)
                Label {
                    Text(L("Transcrição local · Seus dados permanecem neste Mac."))
                } icon: {
                    Image(systemName: "lock.fill")
                }
                .font(.caption).foregroundStyle(.secondary)
                .help(L("Exportações e backups em pastas sincronizadas podem criar cópias fora deste Mac."))
                .accessibilityHint(Text(L("Exportações e backups em pastas sincronizadas podem criar cópias fora deste Mac.")))
            }.padding(18).frame(minWidth: 480, minHeight: 460)
        }.frame(minWidth: 700, minHeight: 500)
            .onAppear {
                if CommandLine.arguments.contains("--library-root") && CommandLine.arguments.contains("--show-preferences") { openSettings() }
            }
    }
}

struct AudioMeterView: View {
    @Environment(\.colorScheme) private var appearance
    let name: String
    let enabled: Bool
    let recording: Bool
    let paused: Bool
    let level: AudioLevel
    let samples: [Double]
    private var active: Bool { enabled && recording }
    private var status: String {
        if !enabled { return "Desativado" }
        if paused { return "Pausado" }
        if !recording { return "Inativo" }
        if level.stalled { return "Sem receber áudio" }
        if !level.receiving { return "Aguardando áudio…" }
        return level.level > 0 ? "Recebendo áudio" : "Silêncio"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L(name)).font(.caption.bold())
                Spacer()
                Text(L(status)).font(.caption2).foregroundStyle(active && level.stalled ? .orange : .secondary)
            }
            GeometryReader { geometry in
                let values = Array(repeating: 0.0, count: max(0, 24-samples.count)) + samples.suffix(24)
                HStack(alignment: .center, spacing: 3) {
                    ForEach(0..<24, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(active && values[index] > 0 ? Pulso.tint(appearance) : Color.secondary.opacity(0.25))
                            .frame(width: max(1, (geometry.size.width-69)/24),
                                   height: max(2, active ? values[index]*28 : 2))
                    }
                }.frame(height: 30)
            }.frame(height: 30)
        }
        .padding(10).frame(maxWidth: .infinity)
        .background(Color(nsColor: .controlBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .ignore).accessibilityLabel("\(L(name)): \(L(status))")
        .help(L("Nível do áudio recebido nesta fonte. Silêncio não significa falha; sem receber áudio indica ausência de amostras por pelo menos 5 segundos. Não identifica pessoas."))
    }
}

@MainActor
struct ManualApp: App {
    @NSApplicationDelegateAdaptor(ManualDelegate.self) var delegate
    @StateObject private var model = ManualModel()
    var body: some Scene {
        WindowGroup("Transcriball", id: "main") {
            ManualView(model: model).id(model.preferences.language).onAppear { delegate.model = model; model.updates.start(model) }
        }.defaultSize(width: 820, height: 660)
        .commands {
            CommandGroup(after: .appInfo) { CheckForUpdates(model: model, updates: model.updates) }
            CommandGroup(replacing: .help) { }
        }
        Settings { PreferencesView(model: model) }
        MenuBarExtra {
            ManualMenu(model: model)
        } label: {
            if model.recording {
                Image(nsImage: RecordingSymbol.image).renderingMode(.original).accessibilityLabel(L("Gravando"))
            } else if model.paused {
                Image(systemName: "pause.circle").accessibilityLabel(L("Gravação pausada"))
            } else {
                Image(nsImage: Pulso.symbol).renderingMode(.template).accessibilityLabel("Transcriball")
            }
        }
    }
}

struct ManualMenu: View {
    @ObservedObject var model: ManualModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Text(model.recording ? L("Gravando · %@", SessionStore.clock(model.elapsed)) : L(model.paused ? "Gravação pausada" : "Transcriball"))
        if model.systemWarning { Text(L(ManualModel.audioWarningText)) }
        Button(L("Abrir Transcriball")) { openWindow(id: "main"); NSApp.activate(ignoringOtherApps: true) }
        if model.recording || model.paused {
            Button(L(model.paused ? "Retomar" : "Pausar")) { model.togglePause() }.disabled(model.preparing || model.busy)
            Button(L("Parar e salvar")) { model.stop() }
        } else {
            Button(L("Iniciar gravação")) { Task { await model.start() } }.disabled(!model.libraryReady || model.hasSession)
            if model.preparing { Button(L("Cancelar preparação")) { model.cancelPreparation() } }
        }
        Divider()
        Button(L("Preferências…")) { openSettings(); NSApp.activate(ignoringOtherApps: true) }
        Button(L("Sair")) { NSApp.terminate(nil) }
    }
}

enum RecordingSymbol {
    static var image: NSImage {
        let image = NSImage(size: NSSize(width: 42, height: 18), flipped: false) { _ in
            NSColor.systemRed.setFill()
            NSBezierPath(ovalIn: NSRect(x: 1, y: 4, width: 10, height: 10)).fill()
            ("REC" as NSString).draw(at: NSPoint(x: 14, y: 2), withAttributes: [
                .font: NSFont.boldSystemFont(ofSize: 11), .foregroundColor: NSColor.systemRed])
            return true
        }
        image.isTemplate = false
        return image
    }
}

#if !TRANSCRIBALL_TESTS
@main
struct ManualLauncher {
    @MainActor static func main() {
        signal(SIGPIPE, SIG_IGN)
        ManualApp.main()
    }
}
#endif

private struct MeetRecordingPrompt: View {
    let action: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L("Reunião do Google Meet detectada"), systemImage: "video.fill").font(.headline)
            Text(L("A gravação não começou. Se iniciar manualmente, pare a gravação ao sair."))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("Dispensar")) { action(false) }
                Button(L("Iniciar gravação")) { action(true) }.buttonStyle(.borderedProminent)
            }
        }.padding(18).frame(width: 410)
    }
}
