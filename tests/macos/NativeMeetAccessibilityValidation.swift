import Foundation

enum NativeMeetAccessibilityValidation {
    static func run() throws {
        var passed: [String] = []
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw ProbeError.message("Native Meet test failed: " + name) }; passed.append(name)
        }
        func evidence(_ labels: [String]) -> MeetControlEvidence {
            var e = MeetControlEvidence(); labels.forEach { e.observe(button: $0) }; return e
        }
        let prejoin = evidence(["Participar agora", "Desativar microfone", "Ativar câmera"])
        let joined = evidence(["Sair da chamada", "Desativar microfone", "Ativar câmera"])
        let muted = evidence(["Sair da chamada", "Ativar microfone", "Ativar câmera"])
        let left = evidence(["Voltar para a sala", "Voltar à tela inicial", "Enviar feedback"])
        try check(prejoin.state == "preparing", "prejoin with active microphone is not joined")
        try check(joined.state == "joined", "in-call control combination")
        try check(muted.state == "joined", "muted microphone remains in call")
        try check(left.state == "left", "actual Portuguese exit page")
        try check(evidence(["Voltar para a sala"]).state == "unknown", "single ambiguous control does not prove exit")
        try check(evidence(["Sair da chamada"]).state == "unknown", "hangup alone is insufficient")
        try check(evidence(["Cancel", "Waiting for host"]).state == "unknown", "lobby remains uncertain")
        try check(evidence(["Leave call (⌘ + w)", "Turn off microphone", "Turn on camera"]).state == "joined", "English controls with shortcuts")
        try check(evidence(["Quitter l’appel", "Désactiver le micro", "Activer la caméra"]).state == "joined", "French accents and apostrophe")
        try check(evidence(["Salir de la llamada", "Desactivar micrófono", "Activar cámara"]).state == "joined", "Spanish controls")
        try check(NativeMeetAccessibility.isMeetDocument("https://meet.google.com/abc-defg-hij?authuser=0"), "Meet origin and meeting path")
        for path in ["/abc-defg-hij", "/meet/abc-defg-hij"] {
            for suffix in ["", "/", "?authuser=1", "/?authuser=0#fragment"] {
                let address = "https://meet.google.com" + path + suffix
                try check(NativeMeetAccessibility.isMeetDocument(address) &&
                          NativeMeetAccessibility.roomCode(address) == "abc-defg-hij", "Meet route " + path + suffix)
            }
        }
        for path in ["/", "/home", "/meet/", "/lookup/abc-defg-hij", "/meet/meet/abc-defg-hij",
                     "/meet//abc-defg-hij", "/meet/abc-defg-hij/extra", "/meet/abc-defg-hij//",
                     "/meet/abc-defg-hi1", "/meet%2Fabc-defg-hij", "/?next=/meet/abc-defg-hij"] {
            try check(!NativeMeetAccessibility.isMeetDocument("https://meet.google.com" + path), "reject path " + path)
        }
        for url in ["https://meet.google.com.evil.example/abc-defg-hij", "https://evil.example/abc-defg-hij",
                    "http://meet.google.com/abc-defg-hij", "https://meet.google.com:8443/meet/abc-defg-hij",
                    "https://meet.google.com@evil.example/meet/abc-defg-hij", "http://meet.google.com/meet/abc-defg-hij"] {
            try check(!NativeMeetAccessibility.isMeetDocument(url), "reject document " + url)
        }
        var sample = NativeMeetVisualSample(trusted: true, controls: [prejoin])
        var p = NativeMeetVisualPolicy()
        try check(p.update(sample, now: 0) == "confirming", "requires stable preparation")
        _ = p.update(sample, now: 2)
        try check(p.update(sample, now: 4) == "preparing", "stable preparation")
        sample.controls = [joined]
        try check(p.update(sample, now: 6) == "confirming", "requires stable participation")
        _ = p.update(sample, now: 8)
        try check(p.update(sample, now: 10) == "joined", "stable participation")
        sample.controls = [muted]
        try check(p.update(sample, now: 12) == "joined", "mute does not reset participation")
        sample.controls = []
        try check(p.update(sample, now: 14) == "not-visible", "background tab is not an exit")
        sample.controls = [left]; sample.complete = false
        try check(p.update(sample, now: 16) == "unknown", "truncated scan cannot prove exit")
        sample.complete = true; sample.trusted = false
        try check(p.update(sample, now: 18) == "permission-required", "permission revoked is not exit")
        sample.trusted = true; sample.controls = [left, joined]
        try check(sample.rawState == "joined", "another visible joined meeting dominates exit")
        sample.controls = [left]
        _ = p.update(sample, now: 20); _ = p.update(sample, now: 22)
        try check(p.update(sample, now: 24) == "left", "stable exit")
        sample.controls = [joined]
        _ = p.update(sample, now: 26); _ = p.update(sample, now: 28)
        try check(p.update(sample, now: 40) == "confirming", "sampling gap does not confirm participation")
        var ended = evidence(["Voltar à tela inicial"])
        ended.observe(statusHeading: "Seu organizador encerrou a reunião para todos")
        try check(ended.state == "left", "host-ended page with home action")
        var endedBySelf = evidence(["Voltar à tela inicial"])
        endedBySelf.observe(statusHeading: "Você encerrou a reunião para todos")
        try check(endedBySelf.state == "left", "organizer ended own meeting")
        var loneHeading = MeetControlEvidence(); loneHeading.observe(statusHeading: "Seu organizador encerrou a reunião para todos")
        try check(loneHeading.state == "unknown", "heading alone insufficient")
        try check(evidence(["Voltar à tela inicial"]).state == "unknown", "home alone insufficient")
        ended.join = true
        try check(ended.state == "preparing", "preparation overrides stale terminal heading")
        ended.hangup = true; ended.microphone = true; ended.camera = true
        try check(ended.state == "joined", "active call overrides stale terminal heading")
        var unrelated = evidence(["Voltar à tela inicial"]); unrelated.observe(statusHeading: "Sua reunião está segura")
        try check(unrelated.state == "unknown", "unrelated heading not terminal")
        var tree = ChromeTraversal<Int>()
        try check(tree.append([0], depth: 0, scope: nil), "window queued")
        var visited = [Int]()
        while let (id, depth, scope) = tree.next() {
            visited.append(id)
            let role = id == 1 ? "AXMenu" : "AXGroup"
            if ChromeTraversal<Int>.leaf(role) { continue }
            let children = id == 0 ? [1,2,2,0] : id == 1 ? Array(5000...10000) : id == 2 ? Array(3...2100) : [0]
            guard tree.append(children, depth: depth+1, scope: scope) else { throw ProbeError.message("unexpected scan overflow") }
        }
        try check(visited == Array(0...2100), "skip menu, avoid cycles and reach document beyond old 1600 limit")
        try check(!tree.append(Array(2101...5000), depth: 1, scope: nil), "oversized scan still reports incomplete")
        let encoded = String(decoding: try JSONEncoder().encode(sample), as: UTF8.self)
        try check(!encoded.contains("Sair") && !encoded.contains("google.com") && !encoded.contains("abc-defg"), "serialization contains no labels or URLs")
        print(try LibraryDatabase.encode(["count": passed.count, "passed": passed, "controlsRecording": false, "requiresRealAXValidation": true]))
    }
}
