import Foundation

enum NativeHiddenMeetValidation {
    static func run() throws {
        var passed: [String] = []
        func check(_ condition: Bool, _ name: String) throws {
            guard condition else { throw ProbeError.message("Hidden AX: \(name)") }
            passed.append(name)
        }
        var activation = NativeChromeAccessibilityActivation()
        try check(activation.requestIfNeeded(pid: 42, now: 0), "request full mode even when documents are already readable")
        try check(activation.warming(pid: 42, now: 2), "do not retain a document during Chrome debounce")
        try check(!activation.requestIfNeeded(pid: 42, now: 2), "polling does not restart Chrome debounce")
        try check(!activation.warming(pid: 42, now: 3), "resume real reads after warmup")
        try check(!activation.requestIfNeeded(pid: 42, now: 600), "readable documents do not trigger repeated global activation")
        try check(activation.requestIfNeeded(pid: 42, now: 600, missingDocuments: true), "retry missing tree after cooldown")
        try check(!activation.requestIfNeeded(pid: 42, now: 602, missingDocuments: true), "missing-tree retry also respects cooldown")
        activation.retain([])
        try check(activation.requestIfNeeded(pid: 42, now: 604), "Chrome restart gets a fresh activation")
        var terminal = MeetControlEvidence(); terminal.home = true; terminal.hostEnded = true
        for invalid in 0..<4 {
            let state = HiddenMeetEvidence.state(tabValid: invalid != 0, documentValid: invalid != 1,
                sameDocument: invalid != 2, complete: invalid != 3, controls: terminal)
            try check(state == "unavailable", "invalid/stale/incomplete evidence cannot infer exit: \(invalid)")
        }
        try check(HiddenMeetEvidence.state(tabValid: true, documentValid: true, sameDocument: true,
            complete: true, controls: terminal) == "left", "current terminal controls observable without authority")
        var joined = MeetControlEvidence(); joined.hangup = true; joined.microphone = true; joined.camera = true
        try check(HiddenMeetEvidence.state(tabValid: true, documentValid: true, sameDocument: true,
            complete: true, controls: joined) == "joined", "hidden active controls remain joined")
        var preparing = MeetControlEvidence(); preparing.join = true
        try check(HiddenMeetEvidence.state(tabValid: true, documentValid: true, sameDocument: true,
            complete: true, controls: preparing) == "preparing", "reload/prejoin is not exit")
        let encoded = try JSONEncoder().encode(HiddenDocumentReport())
        let keys = (try JSONSerialization.jsonObject(with: encoded) as! [String: Any]).keys
        try check(!keys.contains("address") && !keys.contains("tabID") && !keys.contains("title"), "document identity and page text absent from serialization")
        // The production stop policy never receives HiddenDocumentReport.
        var policy = NativeMeetStopPolicy()
        var sample = NativeMeetVisualSample(trusted: true)
        sample.tabs = [.init(id: 1, selected: true, state: "joined")]
        _ = policy.update(sample, sessionID: "test", eligible: true, now: 0)
        sample.tabs = [.init(id: 1, selected: false)]
        for now in [2.0, 10, 30] {
            try check(!policy.update(sample, sessionID: "test", eligible: true, now: now), "production still preserves hidden uncertainty: \(now)")
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: ["count": passed.count, "passed": passed,
            "controlsRecording": false, "realChromeTest": false], options: [.prettyPrinted]), as: UTF8.self))
    }
}
