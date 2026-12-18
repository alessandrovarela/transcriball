import Foundation

// A readable Chrome tree does not prove complete AT mode is active. Request it
// before retaining documents, even when a partial tree already exists. Chrome
// debounces AXEnhancedUserInterface for two seconds; never keep resetting that
// timer on each sample, and never turn accessibility off for other clients.
struct NativeChromeAccessibilityActivation {
    private var requested: [Int32: Double] = [:]

    mutating func retain(_ pids: Set<Int32>) {
        requested = requested.filter { pids.contains($0.key) }
    }
    mutating func requestIfNeeded(pid: Int32, now: Double, missingDocuments: Bool = false) -> Bool {
        if let previous = requested[pid], now >= previous,
           !missingDocuments || now - previous < 60 { return false }
        requested[pid] = now
        return true
    }
    func warming(pid: Int32, now: Double) -> Bool {
        guard let previous = requested[pid] else { return true }
        return now < previous || now - previous < 3
    }
}
