import Foundation

// Only explicit, fresh AX participation can start capture. Audio activity and
// retained-tab continuity are deliberately not inputs. Owned/consumed identity
// survives reload, missing controls, permission loss and sleep in this app run.
struct NativeMeetStartPolicy {
    private static let startConfirmation: TimeInterval = 2
    private(set) var suppressedRooms: Set<String>
    private var roomsByTab: [Int: String] = [:]
    private let requireRoomIdentity: Bool
    init(suppressedRooms: Set<String> = [], requireRoomIdentity: Bool = false) {
        self.suppressedRooms = suppressedRooms; self.requireRoomIdentity = requireRoomIdentity
    }
    private var since: [Int: Double] = [:]
    private var leftSince: [Int: Double] = [:]
    private var consumed: Set<Int> = []
    // A tab can navigate through an unrelated page before joining another room.
    // Keep the identity at consumption separate from the current visible URL.
    private var consumedRoom: [Int: String] = [:]
    private var currentJoined: Set<Int> = []
    private var generations: [Int: UUID] = [:]
    private var claimedGenerations: [Int: UUID] = [:]
    private var claimedRooms: [Int: String] = [:]
    private var lastTime: Double?
    private var lastWall: Double?
    private var valid = false
    private(set) var status = "waiting"

    // Re-read exactly once at the earliest pending threshold. Released or
    // already consumed rooms never schedule an indefinite confirmation loop.
    func nextCheck(after now: Double) -> Double? {
        guard valid else { return nil }
        var deadlines = leftSince.values.map { $0 + 8 }
        if status == "confirming-or-consumed" {
            for (id, first) in since where !roomSuppressed(id) {
                deadlines.append(first + Self.startConfirmation)
            }
        }
        return deadlines.filter { $0 > now }.min()
    }

    mutating func invalidateEvidence() {
        valid = false
        currentJoined = []
        since = [:]; leftSince = [:]
        claimedGenerations = [:]; claimedRooms = [:]
        lastTime = nil; lastWall = nil
    }

    mutating func update(_ sample: NativeMeetVisualSample, now: Double, wall: Double,
                         enabled: Bool, occupied: Bool) -> Set<Int>? {
        if let lastTime, let lastWall {
            if now < lastTime || wall < lastWall || abs((wall - lastWall) - (now - lastTime)) > 1 {
                invalidateEvidence()
            } else if now - lastTime > 6 {
                // A delayed entry deadline cannot turn one observation into
                // a start. Keep confirmed participation for explicit resume.
                since = since.filter { consumed.contains($0.key) }
            }
        }
        lastTime = now; lastWall = wall
        valid = sample.trusted && sample.complete && Set(sample.tabs.map(\.id)).count == sample.tabs.count
        currentJoined = []
        guard valid else { since = [:]; leftSince = [:]; status = "unavailable"; return nil }
        let nextGenerations = Dictionary(uniqueKeysWithValues: sample.tabs.compactMap { tab in
            tab.documentGeneration.map { (tab.id, $0) }
        })
        for (id, generation) in nextGenerations where generations[id] != generation {
            since.removeValue(forKey: id); leftSince.removeValue(forKey: id)
        }
        generations = nextGenerations
        for tab in sample.tabs {
            if let room = tab.roomIdentity {
                if roomsByTab[tab.id] != room {
                    leftSince.removeValue(forKey: tab.id)
                    since.removeValue(forKey: tab.id)
                }
                roomsByTab[tab.id] = room
            }
            // A different visible document must not inherit the old room.
            else if tab.state == "other-document" { roomsByTab.removeValue(forKey: tab.id) }
        }
        let joinedTabs = sample.tabs.filter { $0.state == "joined" && $0.documentGeneration != nil }
        currentJoined = Set(joinedTabs.map(\.id))
        // Missing or preparing is not an exit; only explicit terminal evidence
        // held for 8 s or proven tab closure can rearm a consumed participation.
        consumed.subtract(sample.closedTabIDs)
        let left = Set(sample.tabs.filter { $0.state == "left" }.map(\.id))
        leftSince = leftSince.filter { left.contains($0.key) }
        for id in left {
            if leftSince[id] == nil { leftSince[id] = now }
            if now - leftSince[id]! >= 8 { consumed.remove(id) }
        }
        // Only stable explicit departure or proven closure releases a persisted
        // room. Absence, reload, permission loss, sleep and changed AX IDs do not.
        let ended = sample.closedTabIDs.union(left.filter { now - (leftSince[$0] ?? now) >= 8 })
        for id in ended { consumedRoom.removeValue(forKey: id) }
        let endedRooms = Set(ended.compactMap { roomsByTab[$0] })
        for room in endedRooms {
            let aliases = Set(roomsByTab.filter { $0.value == room }.map(\.key))
            if aliases.isSubset(of: ended) {
                suppressedRooms.remove(room)
            }
        }
        for id in sample.closedTabIDs { roomsByTab.removeValue(forKey: id) }
        since = since.filter { currentJoined.contains($0.key) }
        for tab in joinedTabs where since[tab.id] == nil {
            since[tab.id] = max(now, tab.hiddenReadingUptime ?? now)
        }
        if occupied || !enabled { consumeJoined() }
        guard enabled, !occupied else { status = occupied ? "occupied" : "disabled"; return nil }
        let ready = Set(joinedTabs.filter { tab in
            let id = tab.id
            guard let first = since[id], now - first >= Self.startConfirmation else { return false }
            // Hidden snapshots remain valid for three seconds. A cached observation
            // cannot confirm itself or supersede a more recent visible entry.
            if !tab.selected {
                guard let reading = tab.hiddenReadingUptime, reading > first else { return false }
            }
            let changedRoom = consumedRoom[id].map { previous in
                roomsByTab[id].map { $0 != previous } ?? false
            } ?? false
            return (!consumed.contains(id) || changedRoom) && !roomSuppressed(id)
                && (!requireRoomIdentity || roomsByTab[id] != nil)
        }.map(\.id))
        guard !ready.isEmpty else { status = currentJoined.isEmpty ? "waiting" : "confirming-or-consumed"; return nil }
        claimedGenerations = generations.filter { ready.contains($0.key) }
        claimedRooms = roomsByTab.filter { ready.contains($0.key) }
        consumeJoined(); status = "start-requested"
        return ready
    }
    // Reasons are fixed categories. Never put room keys or browser identifiers in logs.
    func startReason(_ sample: NativeMeetVisualSample) -> String? {
        guard valid else { return "incomplete" }
        guard sample.rawState == "joined" else { return nil }
        if status == "start-requested" || status == "occupied" { return status }
        if !sample.visibleJoinedRooms.isDisjoint(with: suppressedRooms) { return "manual-stop" }
        if consumed.contains(where: { id in
            guard let room = consumedRoom[id] else { return false }
            return sample.visibleJoinedRooms.contains(room)
        }) { return "already-handled" }
        if status == "disabled" { return "unavailable" }
        if sample.tabs.contains(where: { $0.retainedState == "joined" && $0.state == nil }) {
            return "retained-read-unconfirmed"
        }
        let observed = sample.tabs.filter { $0.state == "joined" }
        if observed.isEmpty { return "unpaired-document" }
        if currentJoined.isEmpty { return "missing-generation" }
        if requireRoomIdentity && currentJoined.allSatisfy({ roomsByTab[$0] == nil }) { return "missing-room" }
        return "confirming"
    }

    var joinedIDs: Set<Int> { valid ? currentJoined : [] }
    private mutating func consumeJoined() {
        consumed.formUnion(currentJoined)
        for id in currentJoined {
            if let room = roomsByTab[id] { consumedRoom[id] = room }
        }
    }
    private func roomSuppressed(_ id: Int) -> Bool { roomsByTab[id].map { suppressedRooms.contains($0) } ?? false }
    mutating func suppress(persist: Bool = false) {
        consumeJoined(); since = [:]
        if persist {
            // Includes consumed participation hidden during manual stop.
            suppressedRooms.formUnion(consumed.compactMap { consumedRoom[$0] })
        }
    }
    func confirms(_ participation: Set<Int>, now: Double, wall: Double, allowReentry: Bool = false) -> Bool {
        guard valid, let lastTime, let lastWall, now >= lastTime, now - lastTime <= 3,
              wall >= lastWall, wall - lastWall <= 3 else { return false }
        return participation.intersection(currentJoined).contains {
            guard generations[$0] != nil else { return false }
            if allowReentry { return now - (since[$0] ?? now) >= 4 }
            return generations[$0] == claimedGenerations[$0] && roomsByTab[$0] == claimedRooms[$0]
        }
    }
}
