import Foundation
import AppKit
import ApplicationServices

// Semantic evidence only. Labels and URLs remain local to the sampling stack;
// no page text, window titles, meeting codes or raw accessibility trees are logged.
struct MeetControlEvidence: Codable, Equatable {
    var microphone = false
    var camera = false
    var hangup = false
    var join = false
    var rejoin = false
    var home = false
    var hostEnded = false
    mutating func observe(button: String) {
        let label = button.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        guard label.count <= 180 else { return }
        func matches(_ expression: String) -> Bool { label.range(of: expression, options: .regularExpression) != nil }
        microphone = microphone || matches("^(turn (on|off) microphone|mute( microphone)?|unmute( microphone)?|ativar microfone|desativar microfone|activer le micro|desactiver le micro|activar microfono|desactivar microfono)([ (]|$)")
        camera = camera || matches("^(turn (on|off) camera|ativar camera|desativar camera|activer la camera|desactiver la camera|activar camara|desactivar camara)([ (]|$)")
        hangup = hangup || matches("^(leave( the)? call|sair da chamada|quitter l'appel|salir de la llamada|abandonar la llamada)([ (]|$)")
        join = join || matches("^(join now|ask to join|participar agora|pedir para participar|rejoindre maintenant|demander a participer|unirse ahora|solicitar unirse)$")
        rejoin = rejoin || matches("^(rejoin|return to call|voltar para a sala|voltar a participar|participar novamente|rejoindre a nouveau|revenir a l'appel|volver a unirse)$")
        home = home || matches("^(return to home screen|return to home|back to home|voltar a tela inicial|retour a l'accueil|revenir a l'accueil|volver a la pantalla de inicio)$")
    }
    mutating func observe(statusHeading: String) {
        let label = statusHeading.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
        guard label.count <= 180 else { return }
        hostEnded = hostEnded || label.range(of: "^(voce encerrou a reuniao para todos|seu organizador encerrou a reuniao para todos|you ended the (meeting|call) for everyone|your host ended the (meeting|call) for everyone|the host (has )?ended the (meeting|call)( for everyone)?|vous avez mis fin a la reunion pour tous les participants|votre hote a mis fin a la reunion pour tous les participants|has finalizado la reunion para todos|tu anfitrion ha finalizado la reunion para todos)$", options: .regularExpression) != nil
    }
    var state: String {
        if hangup && microphone && camera { return "joined" }
        if join && !hangup { return "preparing" }
        if !hangup && !microphone && !camera && home && (rejoin || hostEnded) { return "left" }
        return "unknown"
    }
}

struct NativeMeetTab: Equatable {
    var id: Int
    var selected: Bool
    var state: String? = nil // nil: document not exposed, not evidence of exit.
    // Retained-reader generation, only in memory. A replacement participation
    // must not inherit a previously confirmed departure in the same tab.
    var documentGeneration: UUID? = nil
    // Same retained document temporarily unreadable; never terminal evidence.
    var transientReadGap = false
    var retainedState: String? = nil
    // A retained document may supply the same reading to two consecutive polls.
    var hiddenReadingUptime: Double? = nil
    var roomIdentity: String? = nil // Keyed local fingerprint; excluded from diagnostic CodingKeys.
}

struct NativeMeetVisualSample: Codable, Equatable {
    var trusted = false
    var complete = true
    var browserRunning = false
    var webAreas = 0
    var documentAreas = 0
    var requestedChromeAccessibility = false
    var visitedNodes = 0
    var budgetExceeded = false
    var controls: [MeetControlEvidence] = []
    var errors: [Int32] = []
    var tabCount = 0
    var associatedDocuments = 0
    var retainedMatches: Int?
    var ambiguousWindows: Int?
    // Prompt identity only. Never use an unpaired room to authorize recording.
    var visibleJoinedRooms: Set<String> = []
    // Ephemeral AX identities, never serialized or derived from titles/URLs.
    var tabs: [NativeMeetTab] = []
    var closedTabIDs: Set<Int> = []
    enum CodingKeys: String, CodingKey {
        case trusted, complete, browserRunning, webAreas, documentAreas, requestedChromeAccessibility,
             visitedNodes, budgetExceeded, controls, errors, tabCount, associatedDocuments, retainedMatches, ambiguousWindows
    }
    var rawState: String {
        guard trusted else { return "permission-required" }
        guard complete else { return "unknown" }
        let states = controls.map(\.state)
        if states.contains("joined") { return "joined" }
        if states.contains("unknown") { return "unknown" }
        if states.contains("left") { return "left" }
        if states.contains("preparing") { return "preparing" }
        return "not-visible"
    }
}

struct NativeMeetVisualPolicy {
    private var candidate = "unknown"
    private var since = 0.0
    private var lastTime: Double?
    mutating func update(_ sample: NativeMeetVisualSample, now: Double) -> String {
        let state = sample.rawState
        if let lastTime, now < lastTime || now - lastTime > 6 { candidate = "unknown"; since = now }
        lastTime = now
        guard ["joined", "left", "preparing"].contains(state) else { candidate = state; since = now; return state }
        if state != candidate { candidate = state; since = now }
        return now - since >= 4 ? state : "confirming"
    }
}

// Deduplicate AX references before charging the traversal budget. A Chrome
// subtree can be reachable from more than one parent, including its ancestors.
struct ChromeTraversal<Element: Hashable> {
    private var seen = Set<Element>()
    private var queue: [(Element, Int, Int?)] = []
    private var index = 0
    mutating func append(_ elements: [Element], depth: Int, scope: Int?) -> Bool {
        for element in elements where seen.insert(element).inserted {
            guard queue.count < 4096 else { return false }
            queue.append((element, depth, scope))
        }
        return true
    }
    mutating func next() -> (Element, Int, Int?)? {
        guard index < queue.count else { return nil }
        defer { index += 1 }
        return queue[index]
    }
    static func leaf(_ role: String) -> Bool {
        ["AXTextField", "AXTextArea", "AXStaticText", "AXImage", "AXLink", "AXButton",
         "AXMenu", "AXMenuBar", "AXMenuItem", "AXScrollBar"].contains(role)
    }
}

final class NativeMeetAccessibility {
    // Non-blocking document association for the independent retained-document reader.
    var observedDocument: ((NativeMeetDocumentReference) -> Void)?
    var roomIdentity: ((String) -> String?)?
    var previouslyAssociated: ((NativeMeetDocumentReference) -> Bool)?

    // Select within one Chrome window only. Extra views (such as a side panel)
    // cannot establish an association or disambiguate two Meet documents.
    static func documentIndex(selectedCount: Int, scopes: [Int?], matches: (Int) -> Bool) -> Int? {
        guard selectedCount == 1 else { return nil }
        if scopes.count == 1 { return 0 }
        let candidates = scopes.indices.filter { scopes[$0] != nil }
        guard candidates.count == 1, let index = candidates.first, matches(index) else { return nil }
        return index
    }
    // Used only on the observer's serial sampling queue. Never toggle support
    // off: another assistive client may depend on it. Requests are throttled
    // because Chromium debounces them for two seconds.
    private var activation = NativeChromeAccessibilityActivation()
    private var tabHandles: [(AXUIElement, Int)] = []
    private var nextTabID = 0
    // Match the whole path before extracting the code. Both routes identify
    // the same room, including for manual stops saved by earlier releases.
    static func roomCode(_ value: String) -> String? {
        guard let url = URLComponents(string: value), url.scheme == "https",
              url.host == "meet.google.com", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443 else { return nil }
        let path = url.percentEncodedPath
        guard path.range(of: "^/(?:meet/)?[a-z]{3}-[a-z]{4}-[a-z]{3}/?$",
                         options: .regularExpression) != nil else { return nil }
        return path.split(separator: "/").last.map(String.init)
    }
    static func isMeetDocument(_ value: String) -> Bool {
        roomCode(value) != nil
    }
    @MainActor static func requestPermission() {
        // Only invoked by an explicit Settings button. Never changes TCC directly.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }
    func sample() -> NativeMeetVisualSample {
        var result = NativeMeetVisualSample()
        result.trusted = AXIsProcessTrusted()
        guard result.trusted else { activation = NativeChromeAccessibilityActivation(); return result }
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
        activation.retain(Set(apps.map(\.processIdentifier)))
        result.browserRunning = !apps.isEmpty
        let deadline = ProcessInfo.processInfo.systemUptime + 0.8
        func expired() -> Bool {
            if result.visitedNodes >= 4096 || ProcessInfo.processInfo.systemUptime >= deadline {
                result.complete = false; result.budgetExceeded = true; return true
            }
            return false
        }
        func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            guard !expired() else { return nil }
            AXUIElementSetMessagingTimeout(element, 0.1)
            var value: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, name as CFString, &value)
            if error != .success && error != .attributeUnsupported && error != .noValue {
                result.complete = false
                if !result.errors.contains(error.rawValue) && result.errors.count < 8 { result.errors.append(error.rawValue) }
            }
            return value
        }
        func children(_ element: AXUIElement) -> [AXUIElement] {
            (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        }
        for app in apps.prefix(4) {
            if expired() { break }
            let application = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(application, 0.1)
            let activationTime = ProcessInfo.processInfo.systemUptime
            if activation.requestIfNeeded(pid: app.processIdentifier, now: activationTime) {
                _ = AXUIElementSetAttributeValue(application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                result.requestedChromeAccessibility = true
            }
            // The setter's result is not proof of activation. Wait out Chrome's
            // debounce, then require real document controls and identity as usual.
            if activation.warming(pid: app.processIdentifier, now: activationTime) {
                result.complete = false
                continue
            }
            _ = attribute(application, kAXRoleAttribute)
            let documentCountBefore = result.documentAreas
            let windows = (attribute(application, kAXWindowsAttribute) as? [AXUIElement]) ?? []
            if windows.count > 12 { result.complete = false }
            // Breadth first, bounded. Never focus, select, activate or click a tab.
            for window in windows.prefix(12) {
            var windowTabs: [(AXUIElement, Int, Bool)] = []
            var windowDocuments: [(AXUIElement, String, Int?)] = []
            var queue = ChromeTraversal<AXUIElement>()
            _ = queue.append([window], depth: 0, scope: nil)
            while !expired(), let (element, depth, document) = queue.next() {
                // Joined has precedence over all other states. Continue reading
                // browser tabs and other documents, not the rest of this page.
                if let document, result.controls[document].state == "joined" { continue }
                result.visitedNodes += 1
                guard depth < 35 else { result.complete = false; continue }
                let role = attribute(element, kAXRoleAttribute) as? String ?? ""
                var scope = document
                if document == nil && role == "AXRadioButton",
                   attribute(element, kAXSubroleAttribute) as? String == "AXTabButton" {
                    guard let selected = attribute(element, kAXValueAttribute) as? NSNumber else {
                        result.complete = false; continue
                    }
                    let id: Int
                    if let found = tabHandles.first(where: { CFEqual($0.0, element) }) { id = found.1 }
                    else {
                        guard tabHandles.count < 512 else { result.complete = false; continue }
                        nextTabID += 1; id = nextTabID; tabHandles.append((element, id))
                    }
                    windowTabs.append((element, id, selected.boolValue))
                    continue
                }
                if role == "AXWebArea" {
                    result.documentAreas += 1
                    // Also reject unrelated subframes. URL is used only to check
                    // origin/path in memory and is never emitted or persisted.
                    let value = attribute(element, kAXURLAttribute)
                    let address = (value as? URL)?.absoluteString ?? (value as? String) ?? ""
                    guard Self.isMeetDocument(address) else {
                        if document == nil { windowDocuments.append((element, address, nil)) }
                        continue
                    }
                    result.webAreas += 1
                    guard result.controls.count < 12 else { result.complete = false; continue }
                    result.controls.append(MeetControlEvidence()); scope = result.controls.count - 1
                    if document == nil { windowDocuments.append((element, address, scope)) }
                }
                if let scope, role == "AXButton" {
                    // No AXValue reads: these can contain editable text or chat.
                    let title = attribute(element, kAXTitleAttribute) as? String ?? ""
                    let description = attribute(element, kAXDescriptionAttribute) as? String ?? ""
                    result.controls[scope].observe(button: title)
                    result.controls[scope].observe(button: description)
                }
                if let scope, role == "AXHeading",
                   (attribute(element, kAXValueAttribute) as? NSNumber)?.intValue == 1 {
                    // Chromium exposes heading level via numeric AXValue, not AXHeadingLevel.
                    // Only terminal page headings. Never inspect editable fields,
                    // captions, chat or participant lists; don't serialize text.
                    for name in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
                        if let value = attribute(element, name) as? String {
                            result.controls[scope].observe(statusHeading: value)
                        }
                    }
                    for child in children(element).prefix(4) where attribute(child, kAXRoleAttribute) as? String == "AXStaticText" {
                        if let value = attribute(child, kAXValueAttribute) as? String {
                            result.controls[scope].observe(statusHeading: value)
                        }
                    }
                    continue
                }
                if ChromeTraversal<AXUIElement>.leaf(role) { continue }
                if !queue.append(children(element), depth: depth + 1, scope: scope) {
                    result.complete = false; result.budgetExceeded = true; break
                }
            }
            let selectedTabs = windowTabs.filter { $0.2 }
            let scopes = windowDocuments.map { $0.2 }
            for (_, address, scope) in windowDocuments {
                if let scope, result.controls[scope].state == "joined", let key = roomIdentity?(address) {
                    result.visibleJoinedRooms.insert(key)
                }
            }
            if scopes.contains(where: { $0 != nil }), scopes.count > 1 || selectedTabs.count != 1 {
                result.ambiguousWindows = (result.ambiguousWindows ?? 0) + 1
            }
            for (element, id, selected) in windowTabs {
                var observed: String?
                var identity: String?
                var retainedState: String?
                if selected, let index = Self.documentIndex(selectedCount: selectedTabs.count, scopes: scopes, matches: { i in
                    let (doc, address, _) = windowDocuments[i]
                    return self.previouslyAssociated?(NativeMeetDocumentReference(
                        tabID: id, tab: element, document: doc, address: address)) == true
                }) {
                    let (doc, address, scope) = windowDocuments[index]
                    let currentURL = attribute(doc, kAXURLAttribute)
                    let currentAddress = (currentURL as? URL)?.absoluteString ?? (currentURL as? String) ?? ""
                    // Refuse a mixed snapshot while the user changes tabs or navigates.
                    if (attribute(element, kAXValueAttribute) as? NSNumber)?.boolValue == true,
                       !address.isEmpty, address == currentAddress {
                        if windowDocuments.count > 1 {
                            result.retainedMatches = (result.retainedMatches ?? 0) + 1
                            retainedState = scope.map { result.controls[$0].state }
                            // Defer the state to the independent, same-pass document read.
                            // A failed or conflicting read must not provide a generation for entry.
                        } else {
                            observed = scope.map { result.controls[$0].state } ?? "other-document"
                        }
                        result.associatedDocuments += 1
                        if scope != nil {
                            identity = roomIdentity?(address)
                            observedDocument?(NativeMeetDocumentReference(tabID: id, tab: element, document: doc, address: address))
                        }
                    } else { result.complete = false }
                }
                result.tabs.append(NativeMeetTab(id: id, selected: selected, state: observed, retainedState: retainedState, roomIdentity: identity))
            }
            }
            // A missing AX tree can itself exhaust the scan. Never require a
            // complete inventory just to request a fresh one after cooldown.
            if result.documentAreas == documentCountBefore && (result.complete || result.budgetExceeded) {
                let now = ProcessInfo.processInfo.systemUptime
                if activation.requestIfNeeded(pid: app.processIdentifier, now: now, missingDocuments: true) {
                    // Chromium's supported AT activation mechanism. This asks
                    // for the accessible tree; it does not focus/click controls.
                    // The setter can report notImplemented after handling it;
                    // only a later real tree is proof of successful activation.
                    _ = AXUIElementSetAttributeValue(application, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
                    result.requestedChromeAccessibility = true
                    result.complete = false
                }
            }
        }
        // Absence from AXWindows alone is insufficient (minimized/hidden window).
        // Confirm that a known tab object is invalid or its Chrome PID exited.
        let present = Set(result.tabs.map(\.id))
        let pids = Set(apps.map(\.processIdentifier))
        for (element, id) in tabHandles where !present.contains(id) {
            guard !expired() else { break }
            var pid: pid_t = 0
            let pidResult = AXUIElementGetPid(element, &pid)
            if pidResult == .success && !pids.contains(pid) { result.closedTabIDs.insert(id); continue }
            AXUIElementSetMessagingTimeout(element, 0.1)
            var role: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            if error == .invalidUIElement { result.closedTabIDs.insert(id) }
            else if error == .success { result.tabs.append(NativeMeetTab(id: id, selected: false)) }
            else { result.complete = false }
        }
        result.tabCount = result.tabs.count
        tabHandles.removeAll { result.closedTabIDs.contains($0.1) }
        return result
    }
}
