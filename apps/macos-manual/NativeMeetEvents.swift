import AppKit
import ApplicationServices

// A quiet Chrome can legitimately go hours without sending a notification.
// systemUptime excludes sleep. Workspace sleep/wake events are the primary
// invalidation signal; comparing the clocks also catches delayed notifications.
struct NativeMeetClock {
    private var last: (Double, Double)?
    mutating func discontinuity(now: Double, wall: Double) -> Bool {
        defer { last = (now, wall) }
        guard let (uptime, date) = last else { return false }
        return now < uptime || wall < date || abs((wall - date) - (now - uptime)) > 1
    }
}

// Fixed leading window: a burst coalesces into one read, without pushing a
// confirmation further into the future on a busy page. No repeating timers.
@MainActor
final class MeetOneShot {
    private var work: DispatchWorkItem?
    private var deadline: Double?
    func cancel() {
        work?.cancel()
        work = nil
        deadline = nil
    }
    func schedule(at time: Double, _ block: @escaping @MainActor () -> Void) {
        if let deadline, deadline <= time { return }
        cancel()
        deadline = time
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.deadline = nil
            self.work = nil
            block()
        }
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, time - ProcessInfo.processInfo.systemUptime), execute: item)
    }
    deinit { work?.cancel() }
}

// All AX sources are delivered on the main run loop. The callback only signals
// a change; the separate serial reader owns AX traversal and retained documents.
@MainActor
final class NativeMeetEvents {
    enum Event { case chrome, workspace, sleep, wake, permission }
    private static let chrome = "com.google.Chrome"
    private static let names = ["AXTitleChanged", "AXLoadComplete", "AXWindowCreated",
        "AXFocusedWindowChanged", "AXSelectedChildrenChanged", "AXUIElementDestroyed",
        "AXLayoutChanged", "AXValueChanged"]
    private var observers: [pid_t: AXObserver] = [:]
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var onEvent: ((Event) -> Void)?
    var followingMeet = false
    private(set) var failed = false

    func start(_ receive: @escaping (Event) -> Void) {
        stop()
        onEvent = receive
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didActivateApplicationNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            let token = ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if name == NSWorkspace.willSleepNotification { self.onEvent?(.sleep); return }
                    if name == NSWorkspace.didWakeNotification || name == NSWorkspace.sessionDidBecomeActiveNotification {
                        self.disconnect()
                        self.connect()
                        self.onEvent?(.wake)
                        return
                    }
                    let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                    if app?.bundleIdentifier == Self.chrome {
                        self.connect()
                        self.onEvent?(.workspace)
                    } else if name == NSWorkspace.didActivateApplicationNotification {
                        self.checkPermission()
                    }
                }
            }
            tokens.append((ws, token))
        }
        let center = NotificationCenter.default
        let token = center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPermission() }
        }
        tokens.append((center, token))
        connect()
    }

    private var trusted = false
    private func checkPermission() {
        guard trusted != AXIsProcessTrusted() || failed else { return }
        connect()
        onEvent?(.permission)
    }

    private func connect() {
        trusted = AXIsProcessTrusted()
        if failed || !trusted { disconnect() }
        failed = false
        guard trusted else { return }
        let pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: Self.chrome).map(\.processIdentifier))
        for pid in Set(observers.keys).subtracting(pids) {
            if let old = observers.removeValue(forKey: pid) {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .commonModes)
            }
        }
        for pid in pids where observers[pid] == nil {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.1)
            var created: AXObserver?
            let code = AXObserverCreate(pid, { _, _, name, ptr in
                guard let ptr else { return }
                MainActor.assumeIsolated {
                    let source = Unmanaged<NativeMeetEvents>.fromOpaque(ptr).takeUnretainedValue()
                    if NativeMeetEvents.wants(name as String, following: source.followingMeet) {
                        source.onEvent?(.chrome)
                    }
                }
            }, &created)
            guard code == .success, let created else { failed = true; continue }
            var registered = Set<String>()
            for name in Self.names {
                let result = AXObserverAddNotification(created, app, name as CFString, Unmanaged.passUnretained(self).toOpaque())
                if result == .success || result == .notificationAlreadyRegistered { registered.insert(name) }
            }
            if !registered.contains("AXTitleChanged") { failed = true }
            observers[pid] = created
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
        }
    }

    static func wants(_ name: String, following: Bool) -> Bool {
        names.contains(name) && (following || !["AXValueChanged", "AXLayoutChanged", "AXUIElementDestroyed"].contains(name))
    }

    func reconcile() {
        if trusted != AXIsProcessTrusted() || failed { connect() }
    }

    private func disconnect() {
        for observer in observers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observers.removeAll()
    }
    func stop() {
        onEvent = nil
        for (center, token) in tokens { center.removeObserver(token) }
        tokens = []
        disconnect()
        followingMeet = false
    }
    deinit {
        for (center, token) in tokens { center.removeObserver(token) }
        for observer in observers.values {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
    }
}
