import Foundation
import AVFoundation

enum MicrophonePermissionValidation {
    static func run() throws {
        var passed: [String] = []
        func check(_ value: Bool, _ name: String) throws {
            guard value else { throw ProbeError.message("Permission test: " + name) }; passed.append(name)
        }
        var callback: ((Bool) -> Void)?
        var results: [MicrophonePermissionRequest.Outcome] = []
        let granted = MicrophonePermissionRequest()
        granted.begin(request: { callback = $0 }, completion: { results.append($0) })
        callback?(true); callback?(false); granted.cancel()
        try check(results == [.granted], "grant completes once despite duplicate callbacks")
        let cancelled = MicrophonePermissionRequest(); results = []
        cancelled.begin(request: { callback = $0 }, completion: { results.append($0) })
        cancelled.cancel(); callback?(true)
        try check(results == [.cancelled], "late grant cannot revive cancelled attempt")
        let beforeStart = MicrophonePermissionRequest(); beforeStart.cancel(); results = []
        var prompted = false
        beforeStart.begin(request: { _ in prompted = true }, completion: { results.append($0) })
        try check(results == [.cancelled] && !prompted, "cancellation before begin does not prompt")
        let denied = MicrophonePermissionRequest(); results = []
        denied.begin(request: { $0(false) }, completion: { results.append($0) })
        try check(results == [.denied], "denial returns without waiting for timeout")
        let timed = MicrophonePermissionRequest(), done = DispatchSemaphore(value: 0)
        let resultLock = NSLock(); var timedResults: [MicrophonePermissionRequest.Outcome] = []
        timed.begin(seconds: 0.02, request: { callback = $0 }, completion: {
            resultLock.lock(); timedResults.append($0); resultLock.unlock(); done.signal()
        })
        try check(done.wait(timeout: .now() + 2) == .success, "unanswered prompt releases application")
        callback?(true); timed.cancel()
        resultLock.lock(); let actual = timedResults; resultLock.unlock()
        try check(actual == [.timedOut], "late grant after timeout cannot start capture")
        print(try LibraryDatabase.encode(["count": passed.count, "passed": passed, "requestsSystemPermission": false]))
    }
}
