import Foundation
import AVFoundation

enum NativeMeetStopValidation {
    static func run() throws {
        var passed: [String] = []
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw ProbeError.message("Native stop: " + name) }; passed.append(name)
        }
        func sample(_ states: [(Int, String?)], closed: Set<Int> = [], complete: Bool = true) -> NativeMeetVisualSample {
            var s = NativeMeetVisualSample(trusted: true); s.complete = complete
            s.tabs = states.map { NativeMeetTab(id: $0.0, selected: $0.1 != nil, state: $0.1) }; s.closedTabIDs = closed; return s
        }
        var p = NativeMeetStopPolicy()
        let joined = sample([(1,"joined")]), left = sample([(1,"left")])
        try check(!p.update(left, sessionID: "s", eligible: true, now: 0), "exit without observed participation cannot stop")
        _ = p.update(joined, sessionID: "s", eligible: true, now: 2)
        for t in stride(from: 4.0, through: 20, by: 2) {
            try check(!p.update(sample([(1,nil)]), sessionID: "s", eligible: true, now: t), "hidden/muted call remains recorded at \(t)")
        }
        _ = p.update(left, sessionID: "s", eligible: true, now: 22)
        _ = p.update(left, sessionID: "s", eligible: true, now: 24)
        try check(!p.update(sample([(1,"unknown")]), sessionID: "s", eligible: true, now: 26), "reconnection cancels exit countdown")
        _ = p.update(joined, sessionID: "s", eligible: true, now: 28)
        for t in [30.0,32,34,36] { try check(!p.update(left, sessionID: "s", eligible: true, now: t), "wait full exit grace \(t)") }
        try check(p.update(left, sessionID: "s", eligible: true, now: 38), "confirmed exit requests stop")
        try check(!p.update(left, sessionID: "s", eligible: true, now: 40), "only one stop per session")
        p = NativeMeetStopPolicy()
        _ = p.update(sample([(1,"joined"),(2,"joined")]), sessionID: "s", eligible: true, now: 0)
        for t in [2.0,4,6,8,10,12] { try check(!p.update(sample([(2,"joined")], closed: [1]), sessionID: "s", eligible: true, now: t), "second window keeps capture \(t)") }
        for t in [14.0,16,18,20] { _ = p.update(sample([], closed: [2]), sessionID: "s", eligible: true, now: t) }
        try check(p.update(sample([]), sessionID: "s", eligible: true, now: 22), "all tracked windows closed")
        p = NativeMeetStopPolicy()
        _ = p.update(joined, sessionID: "s", eligible: true, now: 0)
        for t in [2.0,4,6,8,10] { try check(!p.update(sample([]), sessionID: "s", eligible: true, now: t), "missing inventory is not closure \(t)") }
        _ = p.update(left, sessionID: "s", eligible: true, now: 12)
        _ = p.update(sample([], complete: false), sessionID: "s", eligible: true, now: 14)
        try check(!p.update(left, sessionID: "s", eligible: true, now: 20), "scan error restarts confirmation")
        try check(!p.update(left, sessionID: "s", eligible: true, now: 40, wall: 80) && p.status == "revalidate", "sleep requires fresh participation without forgetting hidden owners")
        _ = p.update(joined, sessionID: "s", eligible: true, now: 42)
        try check(!p.update(left, sessionID: "new", eligible: true, now: 44) && p.trackedCount == 0, "session replacement cannot inherit exit")
        _ = p.update(joined, sessionID: "manual", eligible: false, now: 46)
        try check(!p.update(left, sessionID: "manual", eligible: false, now: 48) && p.trackedCount == 0, "manual or disabled sessions never armed")
        p = NativeMeetStopPolicy()
        _ = p.update(joined, sessionID: "s", eligible: true, now: 0)
        var reconnect = sample([], closed: [1]); var lobby = MeetControlEvidence(); lobby.join = true; reconnect.controls = [lobby]
        for t in [2.0,4,6,8,10,12] { try check(!p.update(reconnect, sessionID: "s", eligible: true, now: t), "replacement tab reconnect/lobby blocks exit \(t)") }
        p = NativeMeetStopPolicy()
        _ = p.update(joined, sessionID: "s", eligible: true, now: 0)
        var unassociated = left; var active = MeetControlEvidence(); active.hangup = true; active.microphone = true; active.camera = true
        unassociated.controls = [active]
        for t in [2.0,4,6,8,10,12] { try check(!p.update(unassociated, sessionID: "s", eligible: true, now: t), "unassociated active window vetoes stop \(t)") }
        for labels in [["Voltar para a sala", "Voltar à tela inicial"], ["Rejoin", "Return to home screen"], ["Rejoindre à nouveau", "Retour à l’accueil"], ["Volver a unirse", "Volver a la pantalla de inicio"]] {
            var e = MeetControlEvidence(); labels.forEach { e.observe(button: $0) }
            p = NativeMeetStopPolicy(); _ = p.update(joined, sessionID: "s", eligible: true, now: 0)
            for t in [2.0,4,6,8] { _ = p.update(sample([(1,e.state)]), sessionID: "s", eligible: true, now: t) }
            try check(p.update(sample([(1,e.state)]), sessionID: "s", eligible: true, now: 10), "localized exit pattern: " + labels[0])
        }
        passed += try NativeDepartureValidation.run()
        passed += try NativeExitReadGapValidation.run()
        print(try LibraryDatabase.encode(["passed": passed, "count": passed.count, "startsRecording": false]))
    }
}
