import Foundation
import Darwin

final class ManualWorker: @unchecked Sendable {
    // The installer marks its own bundle. A missing file must never cause the
    // packaged app to look for executable code next to /Applications.
    static let embedded = Bundle.main.object(forInfoDictionaryKey: "TranscriballEmbeddedRuntime") as? Bool == true
    static var root: URL {
        if embedded { return Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Runtime") }
        if let i = CommandLine.arguments.firstIndex(of: "--project-root"), CommandLine.arguments.count > i + 1 {
            return URL(fileURLWithPath: CommandLine.arguments[i+1])
        }
        return Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
    }
    static var interpreter: URL { root.appendingPathComponent(embedded ? "python/bin/python3.13" : ".venv/bin/python") }
    static var script: URL { root.appendingPathComponent(embedded ? "worker/inference_worker.py" : "engine/inference_worker.py") }
    static var modelRoot: URL { root.appendingPathComponent("models") }
    static let sharedModels = URL(fileURLWithPath: "/Library/Application Support/Transcriball/Models", isDirectory: true)
    static var modelDirectory: URL? {
        if !embedded { return modelRoot.appendingPathComponent("parakeet") }
        guard let revision = Bundle.main.object(forInfoDictionaryKey: "TranscriballModelRevision") as? String,
              revision.range(of: "^[0-9a-f]{40}$", options: .regularExpression) != nil else { return nil }
        return sharedModels.appendingPathComponent("parakeet").appendingPathComponent(revision)
    }
    static let repair = "Modelo Parakeet ausente ou inválido. Execute o instalador completo do Transcriball."
    static var available: Bool {
        FileManager.default.isExecutableFile(atPath: interpreter.path) &&
        FileManager.default.fileExists(atPath: script.path) &&
        FileManager.default.fileExists(atPath: modelRoot.appendingPathComponent("manifest.json").path) &&
        modelDirectory.map { directory in ["model.safetensors", "config.json", "tokenizer.model", "vocab.txt", "README.md"].allSatisfy { FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0).path) } } == true
    }
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false
    func cancel() {
        lock.lock(); defer { lock.unlock() }
        cancelled = true
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
    func run(directory: URL, next: () throws -> [String: Any]?, receive: ([String: Any]) throws -> Void) throws {
        let child = Process(), input = Pipe(), output = Pipe()
        let log = directory.appendingPathComponent("worker-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let errors = try FileHandle(forWritingTo: log)
        child.executableURL = Self.interpreter
        let options = ["-I", "-B"]
        child.arguments = options + ["-u", Self.script.path, "--audio-root", directory.path]
        if Self.embedded { child.arguments?.append(contentsOf: ["--models-directory", Self.sharedModels.path]) }
        child.environment = [
            "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
            "TMPDIR": NSTemporaryDirectory(), "PATH": "/usr/bin:/bin",
            "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1",
            "TOKENIZERS_PARALLELISM": "false", "TRANSFORMERS_OFFLINE": "1"
        ]
        child.currentDirectoryURL = Self.root
        child.standardInput = input; child.standardOutput = output; child.standardError = errors
        lock.lock()
        if cancelled { lock.unlock(); try? errors.close(); throw ProbeError.message("Transcrição cancelada; áudio preservado") }
        do { try child.run(); process = child; lock.unlock() }
        catch { lock.unlock(); try? errors.close(); throw error }
        defer {
            lock.lock(); process = nil; lock.unlock()
            try? input.fileHandleForWriting.close()
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            child.waitUntilExit(); try? output.fileHandleForReading.close(); try? errors.close()
        }
        var pending = Data()
        func read() throws -> [String: Any] {
            let timeout = DispatchWorkItem { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
            DispatchQueue.global().asyncAfter(deadline: .now()+120, execute: timeout)
            defer { timeout.cancel() }
            while !pending.contains(10) {
                let data = output.fileHandleForReading.availableData
                guard !data.isEmpty else { throw ProbeError.message("Motor interrompido. Áudio salvo; reprocessar recupera o texto pendente.") }
                pending.append(data)
                guard pending.count <= 2_000_000 else { throw ProbeError.message("Resposta do motor acima do limite") }
            }
            let end = pending.firstIndex(of: 10)!, line = pending.prefix(upTo: end)
            pending.removeSubrange(...end)
            guard let value = try JSONSerialization.jsonObject(with: line) as? [String: Any], value["protocol"] as? Int == 1 else {
                throw ProbeError.message("Resposta inválida do motor")
            }
            if value["code"] as? String == "invalid-model" { throw ProbeError.message(L(Self.repair)) }
            if value["type"] as? String == "error" { throw ProbeError.message(value["message"] as? String ?? "Falha de transcrição") }
            return value
        }
        func send(_ value: [String: Any]) throws {
            var bytes = try JSONSerialization.data(withJSONObject: value); bytes.append(10)
            try input.fileHandleForWriting.write(contentsOf: bytes)
        }
        let ready = try read()
        guard ready["type"] as? String == "ready", ready["mode"] as? String == "gain-finalize-safe300" else {
            throw ProbeError.message("Motor incompatível com esta versão")
        }
        while let request = try next() {
            try send(request); let result = try read()
            guard result["type"] as? String == "result", result["id"] as? String == request["id"] as? String,
                  result["source"] as? String == request["source"] as? String else { throw ProbeError.message("Resposta fora de sequência") }
            try receive(result)
        }
        try send(["protocol": 1, "type": "shutdown"])
        guard try read()["type"] as? String == "bye" else { throw ProbeError.message("Motor não confirmou encerramento") }
    }
}
