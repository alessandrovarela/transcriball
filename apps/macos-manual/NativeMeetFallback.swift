import Foundation

// No polling. The observer schedules one fresh sample at the deadline.
// Only an explicit click can start a manual session from this prompt.
struct NativeMeetFallback {
    private var room: String?
    private var dismissed: String?
    private var since: Double?
    private(set) var status = "idle"
    var showing: Bool { status == "shown" }
    var deadline: Double? { status == "pending" ? since.map { $0 + 5 } : nil }

    mutating func dismiss() {
        dismissed = room
        status = "dismissed"
    }

    mutating func invalidate() {
        room = nil
        since = nil
        status = "idle"
    }

    mutating func update(_ sample: NativeMeetVisualSample, now: Double, allowed: Bool) {
        if sample.trusted && sample.complete && sample.rawState == "left" { dismissed = nil }
        guard allowed, sample.trusted, sample.complete, sample.rawState == "joined",
              sample.visibleJoinedRooms.count == 1, let key = sample.visibleJoinedRooms.first else {
            invalidate()
            return
        }
        if room != key {
            room = key
            since = now
        }
        if dismissed == key { status = "dismissed"; return }
        dismissed = nil
        status = now - (since ?? now) >= 5 ? "shown" : "pending"
    }
}
