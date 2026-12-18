import Foundation

enum NativeMeetContinuityValidation {
    static func run() throws {
        var passed: [String] = []
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw ProbeError.message("Continuity test failed: " + name) }; passed.append(name)
        }
        func sample(_ tabs: [NativeMeetTab], closed: Set<Int> = [], complete: Bool = true) -> NativeMeetVisualSample {
            var s = NativeMeetVisualSample(trusted: true, complete: complete)
            s.tabs = tabs; s.closedTabIDs = closed; return s
        }
        let joined = NativeMeetTab(id: 1, selected: true, state: "joined")
        let hidden = NativeMeetTab(id: 1, selected: false)
        var p = NativeMeetContinuity()
        try check(p.update(sample([hidden]), visualState: "not-visible", now: 0).state == "not-visible", "unseen background tab never proves join")
        _ = p.update(sample([joined]), visualState: "confirming", now: 2)
        _ = p.update(sample([joined]), visualState: "confirming", now: 4)
        try check(p.update(sample([joined]), visualState: "joined", now: 6).visibleJoined == 1, "associate stable joined tab")
        try check(p.update(sample([hidden]), visualState: "not-visible", now: 8).state == "tracking-background", "retain known tab on switch")
        try check(p.update(sample([hidden]), visualState: "not-visible", now: 10).backgroundTracked == 1, "muted or silent background does not imply exit")
        try check(p.update(sample([]), visualState: "not-visible", now: 12).state == "unknown", "missing inventory alone never proves closure")
        try check(p.update(sample([],closed:[1]), visualState: "not-visible", now: 14).state == "unknown", "confirm invalid handle before declaring closed")
        _ = p.update(sample([]), visualState: "not-visible", now: 16)
        try check(p.update(sample([]), visualState: "not-visible", now: 18).state == "closed", "closed after proof and stable absence")
        var q = NativeMeetContinuity()
        for t in [0.0,2,4] { _ = q.update(sample([joined]), visualState: "joined", now:t) }
        try check(q.update(sample([hidden],complete:false), visualState:"unknown",now:6).state == "unknown", "incomplete scan is uncertain")
        try check(q.update(sample([hidden]), visualState:"not-visible",now:8).state == "tracking-background", "recover identity after short read failure")
        try check(q.update(sample([hidden]), visualState:"not-visible",now:30).state == "not-visible", "sleep gap invalidates cached participation")
        for t in [32.0,34,36] { _ = q.update(sample([joined]), visualState: "joined", now:t) }
        let other = NativeMeetTab(id:1,selected:true,state:"other-document")
        try check(q.update(sample([other]),visualState:"not-visible",now:38).state == "unknown", "navigation invalidates cached join")
        try check(q.update(sample([hidden]),visualState:"not-visible",now:40).state == "unknown", "navigation cannot leave phantom background join")
        var r = NativeMeetContinuity()
        let second=NativeMeetTab(id:2,selected:true,state:"joined")
        for t in [0.0,2,4] { _ = r.update(sample([joined,second]),visualState:"joined",now:t) }
        _ = r.update(sample([NativeMeetTab(id:2,selected:false)],closed:[1]),visualState:"not-visible",now:6)
        let multi=r.update(sample([NativeMeetTab(id:2,selected:false)]),visualState:"not-visible",now:10)
        try check(multi.state == "tracking-background" && multi.backgroundTracked == 1 && multi.closedTracked == 1, "one closed tab cannot end another tracked call")
        _ = r.update(NativeMeetVisualSample(),visualState:"permission-required",now:12)
        try check(r.update(sample([hidden]),visualState:"not-visible",now:14).state == "not-visible", "permission revocation clears identity")
        let encoded=String(decoding:try JSONEncoder().encode(sample([joined],closed:[99])),as:UTF8.self)
        try check(!encoded.contains("selected") && !encoded.contains("closedTabIDs") && !encoded.contains("\"id\""), "no tab identities serialized")
        print(try LibraryDatabase.encode(["count":passed.count,"passed":passed,"controlsRecording":false]))
    }
}
