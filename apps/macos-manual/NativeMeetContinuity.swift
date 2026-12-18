import Foundation

struct NativeMeetContinuityResult: Codable, Equatable {
    var state: String
    var visibleJoined = 0
    var backgroundTracked = 0
    var closedTracked = 0
}

// Only observation. A retained tab is evidence of continuity, not proof that
// participants are still connected. Never uses audio content.
struct NativeMeetContinuity {
    private struct Entry {
        var policy = NativeMeetVisualPolicy()
        var joined = false
        var lastSeen = 0.0
        var closedProof = false
        var missingSince: Double?
    }
    private var entries: [Int: Entry] = [:]
    private var lastTime: Double?
    mutating func update(_ sample: NativeMeetVisualSample, visualState: String, now: Double) -> NativeMeetContinuityResult {
        if let lastTime, now < lastTime || now - lastTime > 6 { entries = [:] }
        lastTime = now
        guard sample.trusted else { entries = [:]; return .init(state: "permission-required") }
        // Preserve identity but reset stability after an incomplete scan.
        guard sample.complete else {
            for id in Array(entries.keys) { entries[id]?.policy = NativeMeetVisualPolicy(); entries[id]?.missingSince = nil }
            return .init(state: "unknown")
        }
        var result = NativeMeetContinuityResult(state: visualState)
        let present = Set(sample.tabs.map(\.id))
        var uncertain = false
        for tab in sample.tabs {
            guard entries[tab.id] != nil || tab.state == "joined" else { continue }
            var entry = entries[tab.id] ?? Entry()
            entry.lastSeen = now; entry.missingSince = nil; entry.closedProof = false
            if let state = tab.state {
                // A selected tab showing another document/reload does not prove
                // hangup. Invalidate cached participation; require fresh evidence.
                if state != "joined" { entry.joined = false }
                var semantic = NativeMeetVisualSample(trusted: true)
                var controls = MeetControlEvidence()
                if state == "joined" { controls.hangup = true; controls.microphone = true; controls.camera = true }
                if state == "left" { controls.home = true; controls.rejoin = true }
                if state == "preparing" { controls.join = true }
                semantic.controls = [controls]
                let stable = entry.policy.update(semantic, now: now)
                if stable == "joined" { entry.joined = true; result.visibleJoined += 1 }
                else if stable != "left" && stable != "preparing" { uncertain = true }
            } else if entry.joined && !tab.selected {
                result.backgroundTracked += 1
            } else { uncertain = true }
            entries[tab.id] = entry
        }
        for id in Array(entries.keys) where !present.contains(id) {
            guard var entry = entries[id] else { continue }
            entry.closedProof = entry.closedProof || sample.closedTabIDs.contains(id)
            if entry.joined && entry.closedProof {
                if entry.missingSince == nil { entry.missingSince = now }
                if now - entry.missingSince! >= 4 { result.closedTracked += 1 }
                else { uncertain = true }
            } else if entry.joined { uncertain = true }
            if now - entry.lastSeen > 60 { entries.removeValue(forKey: id) }
            else { entries[id] = entry }
        }
        if result.visibleJoined > 0 { result.state = "joined" }
        else if result.backgroundTracked > 0 { result.state = "tracking-background" }
        else if uncertain { result.state = "unknown" }
        else if result.closedTracked > 0 && visualState == "not-visible" { result.state = "closed" }
        return result
    }
}
