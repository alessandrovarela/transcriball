import Foundation

// Deterministic policy probe. Does not launch Chrome, capture audio, suspend
// the machine or change network interfaces. Findings are not hardware acceptance.
enum NativeResilienceValidation {
    static func run() throws {
        var passed: [String] = []
        var findings: [String: Bool] = [:]
        func check(_ ok: Bool, _ label: String) throws {
            guard ok else { throw ProbeError.message("Native resilience: " + label) }
            passed.append(label)
        }
        let generation = UUID()
        func sample(_ state: String, generation: UUID) -> NativeMeetVisualSample {
            var s = NativeMeetVisualSample(trusted: true)
            s.tabs = [.init(id: 1, selected: true, state: state, documentGeneration: generation, roomIdentity: "test-room")]
            return s
        }
        let joined = sample("joined", generation: generation)
        let left = sample("left", generation: generation)
        var start = NativeMeetStartPolicy()
        _ = start.update(joined, now: 0, wall: 1000, enabled: true, occupied: false)
        try check(start.update(joined, now: 2, wall: 1002, enabled: true, occupied: false) == [1], "initial native participation starts")
        start.suppress(persist: true)
        for t in [6.0, 8, 10] {
            try check(start.update(joined, now: t, wall: 1000+t, enabled: true, occupied: false) == nil,
                      "manual stop remains suppressed in same process \(t)")
        }
        // Reconstruct policy with the persisted room decision and a fresh AX generation.
        var relaunched = NativeMeetStartPolicy(suppressedRooms: start.suppressedRooms)
        let afterRelaunch = sample("joined", generation: UUID())
        _ = relaunched.update(afterRelaunch, now: 0, wall: 2000, enabled: true, occupied: false)
        findings["manualStopSuppressionLostOnPolicyRecreation"] =
            relaunched.update(afterRelaunch, now: 2, wall: 2002, enabled: true, occupied: false) != nil

        try check(findings["manualStopSuppressionLostOnPolicyRecreation"] == false, "restored manual stop survives policy recreation")

        // systemUptime can advance less than wall time across a suspension.
        for t in [12.0, 14, 16, 18] {
            try check(start.update(joined, now: t, wall: 1060+t, enabled: true, occupied: false) == nil,
                      "wall-clock sleep does not rearm consumed participation \(t)")
        }
        var pending = NativeMeetStartPolicy()
        _ = pending.update(joined, now: 0, wall: 1000, enabled: true, occupied: false)
        _ = pending.update(joined, now: 1, wall: 1001, enabled: true, occupied: false)
        try check(pending.update(joined, now: 4, wall: 1064, enabled: true, occupied: false) == nil, "wake restarts pending entry confirmation")
        try check(pending.update(joined, now: 5, wall: 1065, enabled: true, occupied: false) == nil, "wake cannot reuse pre-sleep entry timer")
        try check(pending.update(joined, now: 6, wall: 1066, enabled: true, occupied: false) == [1], "fresh post-wake participation can start")

        var stop = NativeMeetStopPolicy()
        _ = stop.update(joined, sessionID: "s", eligible: true, now: 0)
        _ = stop.update(left, sessionID: "s", eligible: true, now: 2)
        // Mirrors NativeMeetingObserver's wall-gap reset, without sleeping.
        stop.invalidateEvidence()
        for t in [4.0, 6, 8, 10, 12, 14] {
            try check(!stop.update(left, sessionID: "s", eligible: true, now: t), "wake terminal alone cannot reuse prior ownership \(t)")
        }
        findings["meetingEndedDuringSleepRequiresRevalidationOrFallback"] = stop.status == "revalidate"
        _ = stop.update(joined, sessionID: "s", eligible: true, now: 16)
        for t in [18.0, 20, 22, 24] {
            try check(!stop.update(left, sessionID: "s", eligible: true, now: t), "fresh wake departure waits full grace \(t)")
        }
        try check(stop.update(left, sessionID: "s", eligible: true, now: 26), "fresh participation after wake permits native stop")

        // Model uncertain reconnect controls for two minutes. No network changes.
        stop = NativeMeetStopPolicy()
        _ = stop.update(joined, sessionID: "network", eligible: true, now: 0)
        for t in stride(from: 2.0, through: 120, by: 2) {
            let state = t < 60 ? "unknown" : "preparing"
            try check(!stop.update(sample(state, generation: generation), sessionID: "network", eligible: true, now: t),
                      "uncertain network transition never proves departure \(t)")
        }
        let replacement = UUID()
        _ = stop.update(sample("joined", generation: replacement), sessionID: "network", eligible: true, now: 122)
        for t in [124.0, 126, 128, 130] {
            try check(!stop.update(sample("left", generation: replacement), sessionID: "network", eligible: true, now: t),
                      "reconnected document waits full exit grace \(t)")
        }
        try check(stop.update(sample("left", generation: replacement), sessionID: "network", eligible: true, now: 132),
                  "reconnected document can finish normally")
        let result: [String: Any] = ["count": passed.count, "passed": passed, "findings": findings,
            "realAppRestartTest": false, "realSleepTest": false, "realNetworkLossTest": false,
            "captureTest": false, "status": findings.values.contains(true) ? "findings-require-follow-up" : "policy-checks-passed"]
        print(String(decoding: try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
    }
}
