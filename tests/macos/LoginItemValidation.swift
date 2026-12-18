import Foundation
import ServiceManagement

enum LoginItemValidation {
    @MainActor static func run() throws {
        func check(_ value: Bool, _ reason: String) throws {
            if !value { throw ProbeError.message("Login test failed: " + reason) }
        }
        let domain = "app.transcriball.login-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: domain)!
        defer { defaults.removePersistentDomain(forName: domain) }
        var state = SMAppService.Status.notRegistered
        var writes: [Bool] = []
        func instance() -> LoginItem {
            LoginItem(defaults: defaults, read: { state }, change: { enabled in
                writes.append(enabled)
                state = enabled ? .enabled : .notRegistered
            })
        }
        let app = URL(fileURLWithPath: "/Applications/Transcriball.app")
        try check(LoginItem.installed(app, embedded: true), "installed bundle")
        try check(!LoginItem.installed(app, embedded: false), "development bundle")
        try check(!LoginItem.installed(URL(fileURLWithPath: "/tmp/Transcriball.app"), embedded: true), "temporary copy")
        let item = instance()
        item.start(installed: false)
        item.setEnabled(true)
        try check(writes.isEmpty && !item.active, "uninstalled app does not register")
        item.start(installed: true)
        item.start(installed: true)
        try check(writes == [true] && item.status == .enabled, "apply default once")
        item.setEnabled(false)
        let restarted = instance()
        restarted.start(installed: true)
        try check(writes == [true, false] && restarted.status == .notRegistered, "respect disabled after relaunch")
        restarted.setEnabled(true)
        state = .notRegistered
        restarted.refresh()
        instance().start(installed: true)
        try check(writes == [true, false, true] && restarted.status == .notRegistered, "respect removal in System Settings")
        for existing in [SMAppService.Status.enabled, .requiresApproval, .notFound] {
            defaults.removePersistentDomain(forName: domain)
            state = existing
            let previous = instance()
            previous.start(installed: true)
            try check(previous.status == existing && writes.count == 3, "read system state without overriding it")
        }
        defaults.removePersistentDomain(forName: domain)
        state = .notRegistered
        let failure = LoginItem(defaults: defaults, read: { state }, change: { _ in throw ProbeError.message("test") })
        failure.start(installed: true)
        try check(failure.status == .notRegistered && failure.message != nil, "show registration error")
        state = .enabled
        failure.refresh()
        try check(failure.status == .enabled && failure.message == nil, "refresh after system change")
        print("Login default, opt-out, system changes, approval, error and isolation checks passed")
    }
}
