import AppKit
import ApplicationServices

/// Chrome's built-in Gemini side panel isn't a tab, so AppleScript can't see it. With Accessibility permission,
/// Blobby reads the panel's text through the accessibility tree and can press its close button.
enum SidePanel {
    static let chrome = "com.google.Chrome"
    private static let queue = DispatchQueue(label: "blobby.sidepanel", qos: .utility)

    static var allowed: Bool { AXIsProcessTrusted() }

    /// Shows the macOS "allow Accessibility" prompt (once per launch at most).
    private static var asked = false
    static func askIfNeeded() {
        guard !allowed, !asked else { return }
        asked = true
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    struct Panel {
        let text: String
        let close: AXUIElement?
    }

    /// Gemini panels showing in any Chrome window. Calls back on the main queue.
    static func read(_ done: @escaping ([Panel]) -> Void) {
        guard allowed, let app = NSRunningApplication.runningApplications(withBundleIdentifier: chrome).first else { done([]); return }
        queue.async {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            // Chrome only builds the web-page part of the tree once something asks for it.
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            DispatchQueue.main.async { chromeAXOn = true }
            var panels: [Panel] = []
            for w in children(root, attr: kAXWindowsAttribute) {
                for area in find(w, maxDepth: 40, where: { role($0) == "AXWebArea" && isGemini($0) }) {
                    let text = textUnder(area, limit: 4000)
                    guard text.count > 40 else { continue }
                    panels.append(Panel(text: text, close: closeButton(near: area, in: w)))
                }
            }
            DispatchQueue.main.async { done(panels) }
        }
    }

    /// Whether Blobby has asked Chrome to build its accessibility tree (it costs Chrome a bit of memory and CPU).
    private static var chromeAXOn = false

    /// Tell Chrome it can stop keeping that extra tree (not locked in, paused, or Chrome in the background).
    static func release() {
        guard chromeAXOn, let app = NSRunningApplication.runningApplications(withBundleIdentifier: chrome).first else { return }
        chromeAXOn = false
        queue.async {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), "AXManualAccessibility" as CFString, kCFBooleanFalse)
        }
    }

    static func close(_ p: Panel) {
        guard let b = p.close else { return }
        queue.async { AXUIElementPerformAction(b, kAXPressAction as CFString) }
    }

    // MARK: tree helpers

    private static func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    private static func str(_ e: AXUIElement, _ name: String) -> String {
        if let s = attr(e, name) as? String { return s }
        if let u = attr(e, name) as? URL { return u.absoluteString }
        return ""
    }
    private static func role(_ e: AXUIElement) -> String { str(e, kAXRoleAttribute) }
    private static func children(_ e: AXUIElement, attr name: String = kAXChildrenAttribute) -> [AXUIElement] {
        (attr(e, name) as? [AXUIElement]) ?? []
    }
    private static func parent(_ e: AXUIElement) -> AXUIElement? {
        guard let p = attr(e, kAXParentAttribute) else { return nil }
        return (p as! AXUIElement)
    }

    /// The side panel's page (Chrome's Gemini panel loads a "glic" page from gemini.google.com).
    private static func isGemini(_ e: AXUIElement) -> Bool {
        let url = str(e, "AXURL").lowercased()
        let title = str(e, kAXTitleAttribute).lowercased() + " " + str(e, kAXDescriptionAttribute).lowercased()
        if url.contains("glic") { return true }
        if url.contains("gemini.google.com") { return true }
        return url.isEmpty && title.contains("gemini")
    }
    private static func find(_ e: AXUIElement, maxDepth: Int, where match: (AXUIElement) -> Bool) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var stack: [(AXUIElement, Int)] = [(e, 0)]
        var seen = 0
        while let (n, d) = stack.popLast(), seen < 5000 {
            seen += 1
            if match(n) { out.append(n); continue }      // don't descend into a match
            if role(n) == "AXWebArea" { continue }       // other pages: skip their (big) content
            guard d < maxDepth else { continue }
            for c in children(n) { stack.append((c, d + 1)) }
        }
        return out
    }

    /// The panel's text, keeping only the newest part (the end of the chat): a chat that started on something
    /// else but is now about your task counts as on task.
    private static func textUnder(_ e: AXUIElement, limit: Int) -> String {
        var parts: [String] = []
        var stack: [AXUIElement] = [e]
        var seen = 0
        while let n = stack.popLast(), seen < 12000 {
            seen += 1
            if role(n) == "AXStaticText" {
                let v = str(n, kAXValueAttribute)
                if !v.isEmpty { parts.append(v) }
            }
            stack.append(contentsOf: children(n).reversed())
        }
        let all = parts.joined(separator: " ")
        return all.count > limit ? String(all.suffix(limit)) : all
    }

    /// The panel's own close (✕) button ("Close Gemini in Chrome"), which lives inside the panel's page.
    private static func closeButton(near area: AXUIElement, in window: AXUIElement) -> AXUIElement? {
        var stack: [(AXUIElement, Int)] = [(area, 0)]
        var seen = 0
        while let (n, d) = stack.popLast(), seen < 3000 {
            seen += 1
            if role(n) == "AXButton" {
                let label = (str(n, kAXDescriptionAttribute) + " " + str(n, kAXTitleAttribute)).lowercased()
                if label.contains("close") && label.contains("gemini") { return n }
            }
            guard d < 40 else { continue }
            for c in children(n) { stack.append((c, d + 1)) }
        }
        return nil
    }

    /// Debug: write the front Chrome window's tree (roles, titles, URLs) to a file, for working out the panel's shape.
    static func dump(to path: String) {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: chrome).first else { return }
        queue.async {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            var lines = ["trusted: \(allowed)"]
            func walk(_ e: AXUIElement, _ d: Int) {
                guard d < 30, lines.count < 3000 else { return }
                let r = role(e)
                let bits = [r, str(e, kAXSubroleAttribute), str(e, kAXTitleAttribute), str(e, kAXDescriptionAttribute),
                            str(e, "AXURL"), r == "AXStaticText" ? String(str(e, kAXValueAttribute).prefix(60)) : ""]
                lines.append(String(repeating: " ", count: d) + bits.filter { !$0.isEmpty }.joined(separator: " | "))
                for c in children(e) { walk(c, d + 1) }
            }
            for w in children(root, attr: kAXWindowsAttribute) { walk(w, 0) }
            for w in children(root, attr: kAXWindowsAttribute) {
                for area in find(w, maxDepth: 40, where: { role($0) == "AXWebArea" && isGemini($0) }) {
                    let text = textUnder(area, limit: 4000)
                    lines.insert("panel: \(text.count) chars, close button: \(closeButton(near: area, in: w) != nil)", at: 1)
                }
            }
            try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
