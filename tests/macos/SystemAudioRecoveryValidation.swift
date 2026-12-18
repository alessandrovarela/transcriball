import Foundation

enum SystemAudioRecoveryValidation {
    static func run() throws -> [String] {
        var passed = [String]()
        func check(_ ok: Bool, _ name: String) throws {
            guard ok else { throw ProbeError.message("System audio: " + name) }
            passed.append(name)
        }
        let zero = AudioLevel(receiving: true, hasSamples: true)
        let signal = AudioLevel(peak: 0.01, receiving: true, hasSamples: true)
        var watch = SystemAudioWatch()
        func simulate(_ range: ClosedRange<Int>, level: AudioLevel, chrome: Bool) -> [Int] {
            var attempts = [Int]()
            for n in range {
                let t = Double(n) * 0.25
                let action = watch.observe(level, now:t)
                if action == .recover || (action == .checkOutput && watch.confirmOutput(chrome, now:t)) {
                    attempts.append(n)
                }
            }
            return attempts
        }
        try check(simulate(0...160,level:zero,chrome:false).isEmpty && !watch.warning, "quiet Mac leaves healthy capture alone")
        watch = SystemAudioWatch()
        try check(simulate(0...120,level:signal,chrome:true).isEmpty, "normal audio never triggers replacement")
        try check(simulate(121...155,level:zero,chrome:true).isEmpty, "short conversational gap ignored")
        try check(simulate(156...180,level:signal,chrome:true).isEmpty, "speech resets suspicion")
        try check(simulate(181...237,level:zero,chrome:true) == [237], "sustained zeros and three positive output checks trigger once")
        try check(!watch.warning && simulate(238...470,level:zero,chrome:true).isEmpty && !watch.warning, "no alarm after both taps are silent")
        _ = simulate(471...478,level:signal,chrome:true)
        _ = simulate(479...540,level:zero,chrome:true)
        try check(!watch.warning, "return to silence is not a capture error")
        watch = SystemAudioWatch()
        let longQuiet = simulate(0...2400,level:zero,chrome:true)
        try check(longQuiet.count >= 2 && longQuiet.count <= 10 && !watch.warning, "ten minutes of Chrome silence: bounded probes, no warning")
        watch = SystemAudioWatch()
        _ = simulate(0...48,level:zero,chrome:true)
        try check(simulate(100...150,level:zero,chrome:true).isEmpty, "sleep gap invalidates prior evidence")
        watch = SystemAudioWatch()
        _ = simulate(0...56,level:zero,chrome:true)
        let missing = AudioLevel(stalled:true)
        for tick in 57...69 {
            guard watch.observe(missing, now:Double(tick)/4, repairInProgress:true) == .none else {
                throw ProbeError.message("Overlapping system audio probes")
            }
        }
        try check(watch.observe(missing,now:17.5) == .recover && !watch.warning,
                  "stall during quiet probe gets immediate retry when probe ends")
        for chrome in [true, false] {
            watch = SystemAudioWatch()
            _ = simulate(0...56,level:zero,chrome:true)
            let stalled = AudioLevel(stalled:true)
            try check(simulate(57...61,level:stalled,chrome:chrome) == [61] && !watch.warning, "stall bypasses quiet cooldown, Chrome=\(chrome)")
            try check(simulate(62...76,level:stalled,chrome:chrome).isEmpty && !watch.warning, "allow repair time without an alert")
            _ = simulate(77...78,level:stalled,chrome:chrome)
            try check(watch.warning, "sustained loss of callbacks raises alarm")
            try check(simulate(79...121,level:stalled,chrome:chrome) == [121], "bounded retry during persistent stall")
            _ = simulate(122...123,level:zero,chrome:chrome)
            try check(!watch.warning, "fresh silent buffers are proof of restored delivery")
        }
        watch = SystemAudioWatch()
        _ = simulate(0...55,level:zero,chrome:true)
        try check(watch.observe(zero,now:14) == .checkOutput, "third output probe requested")
        _ = watch.observe(signal,now:14.1)
        try check(!watch.confirmOutput(true,now:14.2), "late output result cannot replace a recovered stream")
        watch = SystemAudioWatch()
        let noData = AudioLevel(receiving:true,hasSamples:false)
        try check(simulate(0...100,level:noData,chrome:true).isEmpty && !watch.warning, "empty meter reads are not evidence of silence or failure")
        let silentRouter = SystemTapRouter()
        let silentDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:silentDir, withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:silentDir) }
        let silentTrack = try Track("system",directory:silentDir)
        try silentRouter.queue.sync {
            let pcm = [Float](repeating:0,count:512)
            func send(_ id: Int) {
                pcm.withUnsafeBufferPointer {
                    silentRouter.receive(id,track:silentTrack,$0.baseAddress!,frames:512,stride:1,rate:48000,host:0,ticksPerFrame:1)
                }
            }
            silentRouter.begin(1)
            for _ in 0..<32 { send(0); send(1) }
            try check(silentRouter.choose() == nil, "two functioning quiet streams never trigger a switch")
            silentRouter.end(); silentRouter.begin(2)
            for _ in 0..<32 { send(2) }
            try check(silentRouter.choose() == .switched, "dead primary can recover even while the room stays silent")
            silentRouter.end()
        }
        _ = silentTrack.finish()

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let track = try Track("system",directory:dir)
        let router = SystemTapRouter()
        func feed(_ id: Int, _ value: Float, _ host: UInt64) {
            let pcm = [Float](repeating:value,count:512)
            pcm.withUnsafeBufferPointer { router.receive(id,track:track,$0.baseAddress!,frames:512,stride:1,rate:48000,host:host,ticksPerFrame:1) }
        }
        try router.queue.sync {
            feed(0,0,1000)
            router.begin(1)
            feed(1,0,1512); feed(0,0,1512)
            try check(router.choose() == nil, "silent candidate never displaces original")
            feed(1,0.1,2024); feed(1,0.1,2536); feed(0,0.2,2024)
            try check(router.choose() == .originalRecovered, "prefer original when both have signal")
            router.end()
            router.begin(2); feed(0,0,2536); feed(2,0.3,2024)
            try check(router.choose() == nil, "one nonzero block insufficient")
            feed(2,0.3,2536)
            try check(router.choose() == .switched, "switch only on verified signal")
            router.end()
            feed(2,0.3,2536); feed(0,0.9,3048); feed(2,0.4,3048)
        }
        _ = track.finish()
        let pcm = try Data(contentsOf:dir.appendingPathComponent("system.wav")).dropFirst(44)
        let expected: [Float] = [Float(0),0,0.2,0,0.4].flatMap { Array(repeating:$0,count:512) }
        try check(expected.withUnsafeBytes { Data($0) == pcm } && track.issue == nil, "real Rust ring and WAV have one writer, no duplicate or stale blocks")
        return passed
    }
}
