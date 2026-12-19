import Foundation
import ApplicationServices

// Private in-memory identity. Never encoded in diagnostics.
struct HiddenMeetReading {
    var tabID: Int
    var generation: UUID
    var report: HiddenDocumentReport
}
struct HiddenMeetSnapshot {
    var uptime: Double
    var wallTime: Double
    var trusted: Bool
    var readings: [HiddenMeetReading]
}

// Enriches only hidden tabs in the current inventory. A terminal page may stop
// only after this document generation was observed joined in this same session.
struct NativeHiddenMeetIntegration {
    private var sessionID: String?
    private var sessionSince = 0.0
    private var joined: [Int: UUID] = [:]
    private var associationSeen: [Int: Double] = [:]
    private var clock = NativeMeetClock()
    private var lastCompleteInventory: Double?
    private(set) var appliedCount = 0
    mutating func merge(_ visual: NativeMeetVisualSample, snapshot: HiddenMeetSnapshot?,
                        sessionID: String?, eligible: Bool, now: Double, wall: Double, observationStart: Double? = nil) -> NativeMeetVisualSample {
        appliedCount = 0
        guard eligible, let sessionID else { self = Self(); return visual }
        if self.sessionID != sessionID {
            self = Self(); self.sessionID = sessionID; sessionSince = observationStart ?? now
        }
        if clock.discontinuity(now: now, wall: wall) {
            joined = [:]; sessionSince = now
        }
        guard visual.trusted, visual.complete else {
            // A single destroyed AX child can invalidate the whole Chrome scan.
            // Keep historical participation briefly, but return the incomplete
            // sample unchanged: stop policy revokes receipts and cannot advance.
            // Recovery still requires fresh valid same-generation document data.
            let shortInventoryFailure = visual.trusted && !visual.errors.isEmpty &&
                visual.errors.allSatisfy { $0 == AXError.invalidUIElement.rawValue || $0 == AXError.cannotComplete.rawValue } &&
                lastCompleteInventory.map { now >= $0 && now - $0 <= 6 } == true
            if !shortInventoryFailure { joined = [:]; associationSeen = [:]; sessionSince = now }
            return visual
        }
        lastCompleteInventory = now
        guard let snapshot, snapshot.trusted,
              snapshot.uptime >= sessionSince, now >= snapshot.uptime, now - snapshot.uptime <= 3,
              wall >= snapshot.wallTime, wall - snapshot.wallTime <= 3 else {
            joined = [:]; return visual
        }
        let present = Set(visual.tabs.map(\.id))
        joined = joined.filter { present.contains($0.key) && !visual.closedTabIDs.contains($0.key) }
        associationSeen = associationSeen.filter { joined[$0.key] != nil }
        var output = visual
        for reading in snapshot.readings {
            guard let index = output.tabs.firstIndex(where: { $0.id == reading.tabID }) else { continue }
            let r = reading.report
            if let expected = output.tabs[index].retainedState {
                guard output.tabs[index].selected, output.tabs[index].roomIdentity != nil,
                      r.selected == true, r.tabValid, r.documentValid, r.originalMeetDocument,
                      r.complete, !r.selectionChanged, !r.budgetExceeded, r.errors.isEmpty,
                      r.state == expected, r.controls.state == expected else { continue }
                output.tabs[index].state = expected
            }
            // Losing the old document after a confirmed departure is expected.
            // Timeout/budget/selection failures are not continuity evidence.
            if r.tabValid, r.selected != nil,
               r.complete || (!r.errors.isEmpty && r.errors.allSatisfy({ $0 == AXError.invalidUIElement.rawValue })) {
                output.tabs[index].documentGeneration = reading.generation
            }
            let valid = r.tabValid && r.documentValid && r.originalMeetDocument && r.complete
            // AX can briefly fail a tab read or destroy a child during a modal.
            // An invalid child is recoverable only while tab AND document remain
            // valid. Never preserve a destroyed/replaced document. Keep historical
            // participation for <=6 s; the failed sample still contributes no exit
            // evidence. Fresh valid controls must then restart full confirmation.
            let recoverableReadError = !r.errors.isEmpty && r.errors.allSatisfy {
                    $0 == AXError.cannotComplete.rawValue ||
                    (r.tabValid && $0 == AXError.invalidUIElement.rawValue)
                }
            // Switching selected tabs mid-traversal invalidates this sample,
            // not the historical document identity. Budget failures remain fatal.
            let selectionTransition = r.tabValid && r.selectionChanged && r.errors.isEmpty
            let transientTabRead = !valid && r.documentValid && r.originalMeetDocument &&
                !r.budgetExceeded && (recoverableReadError || selectionTransition) &&
                joined[reading.tabID] == reading.generation &&
                now - (associationSeen[reading.tabID] ?? -Double.infinity) <= 6
            if joined[reading.tabID] != reading.generation || (!valid && !transientTabRead) {
                joined.removeValue(forKey: reading.tabID); associationSeen.removeValue(forKey: reading.tabID)
            }
            // Preserve only a bounded timer, never synthesize a terminal state.
            // A selected-tab race can leave the visual inventory without controls
            // while the same retained document still reports terminal controls.
            let terminalSelectionGap = valid && r.state == "left" &&
                joined[reading.tabID] == reading.generation &&
                (output.tabs[index].selected || r.selected != false)
            if output.tabs[index].state == nil && (transientTabRead || terminalSelectionGap) {
                output.tabs[index].documentGeneration = reading.generation
                output.tabs[index].transientReadGap = true
            }
            guard valid else { continue }
            associationSeen[reading.tabID] = now
            let tab = output.tabs[index]
            // Visible/transition evidence always wins over an asynchronous reading.
            if let visible = tab.state, visible != r.state {
                if !["unknown", "left"].contains(visible) { joined.removeValue(forKey: reading.tabID) }
                continue
            }
            if r.state == "joined" { joined[reading.tabID] = reading.generation }
            // A modal can temporarily hide controls in the same valid document.
            // Keep its observed participation through unknown, but emit unknown
            // now so policy revokes receipts and restarts the exit timer. Only a
            // later explicit terminal state can confirm departure. Preparation,
            // invalid identity and generation replacement still revoke ownership.
            if ["preparing", "unavailable"].contains(r.state) { joined.removeValue(forKey: reading.tabID) }
            guard !tab.selected, tab.state == nil, r.selected == false else { continue }
            // Unknown is an explicit veto; never use stale terminal controls.
            let state = r.state == "left" && joined[reading.tabID] != reading.generation ? "unknown" : r.state
            output.tabs[index].state = state
            output.tabs[index].hiddenReadingUptime = snapshot.uptime
            var controls = r.controls
            if state == "unknown" { controls = MeetControlEvidence() }
            output.controls.append(controls)
            appliedCount += 1
        }
        return output
    }
}
