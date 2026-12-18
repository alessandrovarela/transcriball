import Foundation

// Native evidence only. Never starts recording, never stops manual sessions.
// Every tab observed participating in this automatic session must explicitly
// leave or be proven closed. Missing/hidden controls and audio silence are not exits.
struct NativeMeetStopPolicy {
    private var sessionID: String?
    private var owned: Set<Int> = []
    private var closed: Set<Int> = []
    private var needsRevalidation: Set<Int> = []
    private var exitSince: [Int: Double] = [:]
    private var readGapSince: [Int: Double] = [:]
    private var confirmedDepartures: Set<Int> = []
    private var generations: [Int: UUID] = [:]
    private var leaveSince: Double?
    private var clock = NativeMeetClock()
    private var emitted = false
    private(set) var status = "unarmed"
    var trackedCount: Int { owned.count }
    var confirmedDepartureCount: Int { confirmedDepartures.count }

    // Individual receipts matter even while another room remains joined.
    func nextCheck(after now: Double) -> Double? {
        guard !emitted else { return nil }
        var deadlines = exitSince.values.map { $0 + 8 }
        if let leaveSince { deadlines.append(leaveSince + 8) }
        return deadlines.filter { $0 > now }.min()
    }

    mutating func invalidateEvidence() {
        needsRevalidation.formUnion(owned); closed = []; leaveSince = nil
        exitSince = [:]; readGapSince = [:]; confirmedDepartures = []; generations = [:]
    }

    mutating func update(_ sample: NativeMeetVisualSample, sessionID: String?, eligible: Bool, now: Double, wall: Double? = nil) -> Bool {
        guard eligible, let sessionID else { self = Self(); return false }
        if self.sessionID != sessionID { self = Self(); self.sessionID = sessionID }
        if clock.discontinuity(now: now, wall: wall ?? now) {
            // Re-observe participation after sleep; don't trust cached exits.
            invalidateEvidence()
        }
        guard !emitted else { return false }
        guard sample.trusted, sample.complete else {
            if !sample.trusted { needsRevalidation.formUnion(owned) }
            exitSince = [:]; readGapSince = [:]; confirmedDepartures = []
            leaveSince = nil; status = "uncertain"; return false
        }
        let duplicateIDs = Set(Dictionary(grouping: sample.tabs, by: \.id).filter { $0.value.count > 1 }.keys)
        var bridged: Set<Int> = []
        for tab in sample.tabs {
            // Expiry is checked on recovery too, so a fresh terminal cannot
            // inherit an arbitrarily long blind interval.
            if let gap = readGapSince[tab.id], now - gap > 4 {
                exitSince.removeValue(forKey: tab.id); leaveSince = nil
                readGapSince.removeValue(forKey: tab.id)
            }
            let sameGeneration = tab.documentGeneration != nil && generations[tab.id] == tab.documentGeneration
            if let generation = tab.documentGeneration {
                if let previous = generations[tab.id], previous != generation {
                    exitSince.removeValue(forKey: tab.id); confirmedDepartures.remove(tab.id)
                    if owned.contains(tab.id) { needsRevalidation.insert(tab.id) }
                }
                generations[tab.id] = generation
            } else if generations[tab.id] != nil {
                // A stale/missing retained-reader snapshot cannot carry receipts.
                exitSince.removeValue(forKey: tab.id); confirmedDepartures.remove(tab.id)
            }
            if tab.state == "joined" { owned.insert(tab.id); needsRevalidation.remove(tab.id) }
            // A completed participation remains completed when its terminal
            // document disappears during the Meet home redirect. This is a
            // receipt for an observed departure, not fresh terminal evidence.
            // Positive transition/reentry evidence always revokes that receipt.
            let canBridge = tab.state == nil && tab.transientReadGap && sameGeneration &&
                exitSince[tab.id] != nil && !confirmedDepartures.contains(tab.id) &&
                !needsRevalidation.contains(tab.id) && !duplicateIDs.contains(tab.id)
            if canBridge {
                if readGapSince[tab.id] == nil { readGapSince[tab.id] = now }
                bridged.insert(tab.id)
            } else if duplicateIDs.contains(tab.id) || (tab.state != nil && !["left", "other-document"].contains(tab.state!)) {
                exitSince.removeValue(forKey: tab.id); confirmedDepartures.remove(tab.id)
            } else if tab.state == "left", owned.contains(tab.id), !needsRevalidation.contains(tab.id) {
                if exitSince[tab.id] == nil { exitSince[tab.id] = now }
                if now - exitSince[tab.id]! >= 8 { confirmedDepartures.insert(tab.id) }
            } else {
                // Missing controls cannot complete an unconfirmed departure.
                exitSince.removeValue(forKey: tab.id)
            }
            if !canBridge { readGapSince.removeValue(forKey: tab.id) }
            closed.remove(tab.id)
        }
        let present = Set(sample.tabs.map(\.id))
        confirmedDepartures.formIntersection(present)
        exitSince = exitSince.filter { present.contains($0.key) }
        readGapSince = readGapSince.filter { present.contains($0.key) }
        closed.formUnion(sample.closedTabIDs.intersection(owned))
        needsRevalidation.subtract(sample.closedTabIDs)
        guard !owned.isEmpty else { status = "unarmed"; return false }
        guard needsRevalidation.isEmpty else { leaveSince = nil; status = "revalidate"; return false }
        // A visible Meet lobby/loading page may be a reconnect/replacement of a
        // prior AX object. Do not finish while that transition is unresolved.
        guard !sample.controls.contains(where: { ["unknown", "preparing"].contains($0.state) }) else {
            leaveSince = nil; status = "uncertain"; return false
        }
        guard sample.controls.filter({ $0.state == "joined" }).count <= sample.tabs.filter({ $0.state == "joined" }).count else {
            leaveSince = nil; status = "uncertain"; return false
        }
        let states = Dictionary(sample.tabs.map { ($0.id, $0.state ?? "unknown") }, uniquingKeysWith: { _, _ in "unknown" })
        let allLeft = owned.allSatisfy { closed.contains($0) || confirmedDepartures.contains($0) || states[$0] == "left" || bridged.contains($0) }
        guard allLeft else { leaveSince = nil; status = "tracking"; return false }
        if leaveSince == nil { leaveSince = now }
        // Even after the eight-second deadline, a gap never requests stop.
        // Fresh explicit terminal evidence must return for every pending owner.
        guard bridged.isEmpty else { status = "waiting-exit-read"; return false }
        status = "confirming-exit"
        guard now - leaveSince! >= 8 else { return false }
        status = "stop-requested"; emitted = true; return true
    }
}
