import Foundation
import AVFoundation

// A system permission prompt can remain unanswered (or hidden after an ad-hoc
// update). Bound the application's wait; a late callback cannot start capture.
final class MicrophonePermissionRequest: @unchecked Sendable {
    enum Outcome: Equatable { case granted, denied, timedOut, cancelled }
    private let lock = NSLock()
    private var result: Outcome?
    private var completion: ((Outcome) -> Void)?
    private var timeout: DispatchWorkItem?

    func begin(seconds: Double = 30, request: (@escaping (Bool) -> Void) -> Void,
               completion: @escaping (Outcome) -> Void) {
        lock.lock()
        if let result { lock.unlock(); completion(result); return }
        self.completion = completion
        let timeout = DispatchWorkItem { [weak self] in self?.resolve(.timedOut) }
        self.timeout = timeout
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: timeout)
        request { [weak self] granted in self?.resolve(granted ? .granted : .denied) }
    }
    private func resolve(_ outcome: Outcome) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = outcome; let callback = completion; completion = nil
        timeout?.cancel(); timeout = nil; lock.unlock()
        callback?(outcome)
    }
    func cancel() { resolve(.cancelled) }
    func request() async -> Outcome {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        default:
            return await withCheckedContinuation { continuation in
                begin(request: { AVCaptureDevice.requestAccess(for: .audio, completionHandler: $0) },
                      completion: { continuation.resume(returning: $0) })
            }
        }
    }
}
