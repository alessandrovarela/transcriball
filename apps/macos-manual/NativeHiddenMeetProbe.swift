import Foundation
import AppKit
import ApplicationServices

// References never leave memory. Only a document positively associated with a
// selected Meet tab by the existing reader can seed this reader.
struct NativeMeetDocumentReference {
    let tabID: Int
    let tab: AXUIElement
    let document: AXUIElement
    let address: String
}

struct HiddenDocumentReport: Codable {
    var selected: Bool?
    var tabValid = false
    var documentValid = false
    var originalMeetDocument = false
    var complete = true
    var selectionChanged = false
    var budgetExceeded = false
    var controls = MeetControlEvidence()
    var state = "unavailable"
    var visitedNodes = 0
    var errors: [Int32] = []
}

enum HiddenMeetEvidence {
    static func state(tabValid: Bool, documentValid: Bool, sameDocument: Bool, complete: Bool,
                      controls: MeetControlEvidence) -> String {
        guard tabValid, documentValid, sameDocument, complete else { return "unavailable" }
        // Classification alone never requests a stop; session ownership is checked downstream.
        return controls.state
    }
}

// Owned by the same serial queue as NativeMeetAccessibility. A reference
// is read only on a signal or a pending confirmation. No reader thread.
final class NativeHiddenMeetProbe {
    private struct Entry {
        let reference: NativeMeetDocumentReference
        let generation = UUID()
        var seen: Double
    }
    private var entries: [Int: Entry] = [:]

    func matches(_ reference: NativeMeetDocumentReference) -> Bool {
        guard let previous = entries[reference.tabID]?.reference else { return false }
        return CFEqual(previous.tab, reference.tab) && CFEqual(previous.document, reference.document)
            && previous.address == reference.address
    }

    func observe(_ reference: NativeMeetDocumentReference) {
        let now = ProcessInfo.processInfo.systemUptime
        let id = reference.tabID
        if let old = entries[id], CFEqual(old.reference.document, reference.document),
           old.reference.address == reference.address {
            entries[id]?.seen = now
            return
        }
        if entries[id] == nil, entries.count >= 8, let oldest = entries.min(by: { $0.value.seen < $1.value.seen })?.key {
            entries[oldest] = nil
        }
        entries[id] = Entry(reference: reference, seen: now)
    }

    func snapshot(for visual: NativeMeetVisualSample) -> HiddenMeetSnapshot? {
        guard visual.trusted else { entries.removeAll(); return nil }
        for id in visual.closedTabIDs { entries[id] = nil }
        guard visual.complete else { return nil }
        // Retain the generation after Meet redirects to its home page. A
        // confirmed departure must survive that redirect in another room.
        // A closed tab releases the reference. A new Meet document replaces it.
        let start = ProcessInfo.processInfo.systemUptime
        let deadline = start + 0.6
        var readings: [HiddenMeetReading] = []
        for entry in entries.sorted(by: { $0.key < $1.key }).map(\.value) {
            var value = HiddenDocumentReport()
            func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
                guard ProcessInfo.processInfo.systemUptime < deadline, value.visitedNodes < 1600 else {
                    value.complete = false; value.budgetExceeded = true; return nil
                }
                AXUIElementSetMessagingTimeout(element, 0.1)
                var result: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(element, key as CFString, &result)
                if status != .success && status != .attributeUnsupported && status != .noValue {
                    value.complete = false
                    if !value.errors.contains(status.rawValue), value.errors.count < 8 { value.errors.append(status.rawValue) }
                }
                return result
            }
            let reference = entry.reference
            value.tabValid = read(reference.tab, kAXRoleAttribute) != nil
            value.selected = (read(reference.tab, kAXValueAttribute) as? NSNumber)?.boolValue
            value.documentValid = read(reference.document, kAXRoleAttribute) as? String == "AXWebArea"
            let rawAddress = read(reference.document, kAXURLAttribute)
            let address = (rawAddress as? URL)?.absoluteString ?? (rawAddress as? String) ?? ""
            value.originalMeetDocument = NativeMeetAccessibility.isMeetDocument(address) && address == reference.address
            if value.tabValid && value.documentValid && value.originalMeetDocument {
                var queue = ChromeTraversal<AXUIElement>()
                _ = queue.append([reference.document], depth: 0, scope: nil)
                while value.complete, value.controls.state != "joined", let (element, depth, _) = queue.next() {
                    value.visitedNodes += 1
                    let role = read(element, kAXRoleAttribute) as? String ?? ""
                    // Never traverse unrelated nested documents or editable/content text.
                    if role == "AXWebArea" && !CFEqual(element, reference.document) { continue }
                    if role == "AXButton" {
                        for name in [kAXTitleAttribute, kAXDescriptionAttribute] {
                            if let label = read(element, name) as? String { value.controls.observe(button: label) }
                        }
                    }
                    if role == "AXHeading", (read(element, kAXValueAttribute) as? NSNumber)?.intValue == 1 {
                        for name in [kAXTitleAttribute, kAXDescriptionAttribute] {
                            if let label = read(element, name) as? String { value.controls.observe(statusHeading: label) }
                        }
                        for child in ((read(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).prefix(4)
                            where read(child, kAXRoleAttribute) as? String == "AXStaticText" {
                            if let label = read(child, kAXValueAttribute) as? String { value.controls.observe(statusHeading: label) }
                        }
                        continue
                    }
                    if ChromeTraversal<AXUIElement>.leaf(role) { continue }
                    let children = (read(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
                    if !queue.append(children, depth: depth + 1, scope: nil) {
                        value.complete = false; value.budgetExceeded = true
                    }
                }
            }
            // Recheck identity/selection after traversal; a navigation mid-scan is uncertain.
            let finalURL = read(reference.document, kAXURLAttribute)
            let finalAddress = (finalURL as? URL)?.absoluteString ?? (finalURL as? String) ?? ""
            value.originalMeetDocument = value.originalMeetDocument && finalAddress == reference.address
            let finalSelected = (read(reference.tab, kAXValueAttribute) as? NSNumber)?.boolValue
            if value.selected != finalSelected {
                value.complete = false
                value.selectionChanged = value.selected != nil && finalSelected != nil
            }
            value.state = HiddenMeetEvidence.state(tabValid: value.tabValid, documentValid: value.documentValid,
                sameDocument: value.originalMeetDocument, complete: value.complete, controls: value.controls)
            readings.append(HiddenMeetReading(tabID: reference.tabID, generation: entry.generation, report: value))
        }
        return HiddenMeetSnapshot(uptime: start, wallTime: Date().timeIntervalSince1970,
                                  trusted: AXIsProcessTrusted(), readings: readings)
    }
}
