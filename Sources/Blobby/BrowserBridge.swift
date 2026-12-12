import AppKit

struct TabInfo {
    var url: String?
    var title: String?
    var denied = false
}

/// Talks to Chrome / Safari over AppleScript on a background queue
/// (the first call triggers macOS's "Blobby wants to control Chrome" prompt).
final class BrowserBridge {
    static let chrome = "com.google.Chrome"
    static let safari = "com.apple.Safari"
    static func isBrowser(_ id: String) -> Bool { id == chrome || id == safari }

    private let queue = DispatchQueue(label: "blobby.applescript")

    private static func readScript(_ id: String) -> String {
        if id == safari {
            return """
            tell application "Safari"
              if (count of windows) = 0 then return ""
              set t to current tab of front window
              return (URL of t) & linefeed & (name of t)
            end tell
            """
        }
        return """
        tell application "Google Chrome"
          if (count of windows) = 0 then return ""
          set t to active tab of front window
          return (URL of t) & linefeed & (title of t)
        end tell
        """
    }

    private static func closeScript(_ id: String) -> String {
        id == safari
            ? "tell application \"Safari\" to close current tab of front window"
            : "tell application \"Google Chrome\" to close active tab of front window"
    }

    private static func run(_ source: String) -> (out: String?, error: Int?) {
        var err: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&err)
        if let err { return (nil, err[NSAppleScript.errorNumber] as? Int ?? -1) }
        return (result?.stringValue, nil)
    }

    private static func parse(_ out: String?) -> (String?, String?) {
        guard let out, !out.isEmpty else { return (nil, nil) }
        let parts = out.components(separatedBy: "\n")
        return (parts.first, parts.count > 1 ? parts.dropFirst().joined(separator: " ") : nil)
    }

    func activeTab(_ id: String, done: @escaping (TabInfo) -> Void) {
        if id == Self.chrome, let pid = ChromeAE.pid() {
            queue.async {
                let (url, e) = ChromeAE.get("URL ", pid: pid)
                let title = url == nil ? nil : ChromeAE.get("pnam", pid: pid).value
                let info = TabInfo(url: url, title: title, denied: e == -1743)
                DispatchQueue.main.async { done(info) }
            }
            return
        }
        let src = Self.readScript(id)
        queue.async {
            let r = Self.run(src)
            let (url, title) = Self.parse(r.out)
            let info = TabInfo(url: url, title: title, denied: r.error == -1743)
            DispatchQueue.main.async { done(info) }
        }
    }

    struct TabRef { var window: Int; var tab: Int; var url: String; var title: String }

    /// The last ~3000 characters of the front tab's visible text (the latest chat messages).
    /// Needs "Allow JavaScript from Apple Events" turned on in the browser; `blocked` = it's off.
    func pageText(_ id: String, done: @escaping (_ text: String?, _ blocked: Bool) -> Void) {
        let js = "(document.body && document.body.innerText || '').slice(-3000)"
        if id == Self.chrome, let pid = ChromeAE.pid() {
            queue.async {
                let r = ChromeAE.send("CrSu", "ExJa", pid: pid, direct: ChromeAE.frontTab, params: ["JvSc": NSAppleEventDescriptor(string: js)])
                let msg = (r.message ?? "").lowercased()
                let blocked = r.error != nil && (msg.contains("javascript") || msg.contains("apple events"))
                let text = r.error == nil ? r.value?.stringValue : nil
                DispatchQueue.main.async { done(text, blocked) }
            }
            return
        }
        let src = id == Self.safari
            ? "tell application \"Safari\" to do JavaScript \"\(js)\" in current tab of front window"
            : "tell application \"Google Chrome\" to execute active tab of front window javascript \"\(js)\""
        queue.async {
            var err: NSDictionary?
            let out = NSAppleScript(source: src)?.executeAndReturnError(&err)
            let msg = (err?[NSAppleScript.errorMessage] as? String ?? "").lowercased()
            let blocked = err != nil && (msg.contains("javascript") || msg.contains("apple events"))
            let text = err == nil ? out?.stringValue : nil
            DispatchQueue.main.async { done(text, blocked) }
        }
    }

    /// The front tab's address plus its longest video: where it is, how long, and whether it's paused.
    /// Uses single quotes only so it survives being put inside AppleScript too.
    struct Video { var url: String; var pos: Double; var len: Double; var paused: Bool }
    func video(_ id: String, done: @escaping (_ url: String?, _ v: Video?) -> Void) {
        let js = "(function(){var d=[document];try{for(var f of document.querySelectorAll('iframe')){try{if(f.contentDocument)d.push(f.contentDocument)}catch(e){}}}catch(e){}"
            + "var b=null;for(var x of d){for(var v of x.querySelectorAll('video')){if(isFinite(v.duration)&&v.duration>0&&(!b||v.duration>b.duration))b=v}}"
            + "return location.href+'~~'+(b?b.currentTime+'~~'+b.duration+'~~'+(b.paused?1:0):'')})()"
        let finish: (String?) -> Void = { out in
            let p = (out ?? "").components(separatedBy: "~~")
            let url = p.first.flatMap { $0.isEmpty ? nil : $0 }
            var v: Video?
            if p.count >= 4, let pos = Double(p[1]), let len = Double(p[2]) { v = Video(url: url ?? "", pos: pos, len: len, paused: p[3] == "1") }
            DispatchQueue.main.async { done(url, v) }
        }
        if id == Self.chrome, let pid = ChromeAE.pid() {
            queue.async {
                let r = ChromeAE.send("CrSu", "ExJa", pid: pid, direct: ChromeAE.frontTab, params: ["JvSc": NSAppleEventDescriptor(string: js)])
                finish(r.error == nil ? r.value?.stringValue : nil)
            }
            return
        }
        guard id == Self.safari else { finish(nil); return }
        let src = "tell application \"Safari\" to do JavaScript \"\(js)\" in current tab of front window"
        queue.async {
            var err: NSDictionary?
            let out = NSAppleScript(source: src)?.executeAndReturnError(&err)
            finish(err == nil ? out?.stringValue : nil)
        }
    }

    /// Every tab in every window, but only if that browser is already running (never launches it).
    func allTabs(_ id: String, done: @escaping ([TabRef]) -> Void) {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty == false else { done([]); return }
        // Chrome: ask the one on screen by process ID (a hidden headless Chrome can answer "tell application" instead)
        if id == Self.chrome, let pid = ChromeAE.pid() {
            queue.async {
                let tabs = ChromeAE.allTabs(pid: pid)
                DispatchQueue.main.async { done(tabs) }
            }
            return
        }
        let app = id == Self.safari ? "Safari" : "Google Chrome"
        let titleProp = id == Self.safari ? "name" : "title"
        // the separator is made outside the tell block: inside it, `tab` means a browser tab, not a tab character
        let src = """
        set sep to character id 9
        tell application "\(app)"
          set out to ""
          repeat with w from 1 to count of windows
            repeat with t from 1 to count of tabs of window w
              set out to out & w & sep & t & sep & (URL of tab t of window w) & sep & (\(titleProp) of tab t of window w) & linefeed
            end repeat
          end repeat
          return out
        end tell
        """
        queue.async {
            let out = Self.run(src).out ?? ""
            let tabs: [TabRef] = out.components(separatedBy: "\n").compactMap { line in
                let f = line.components(separatedBy: "\t")
                guard f.count >= 3, let w = Int(f[0]), let t = Int(f[1]) else { return nil }
                return TabRef(window: w, tab: t, url: f[2], title: f.count > 3 ? f[3] : "")
            }
            DispatchQueue.main.async { done(tabs) }
        }
    }

    /// Close these tabs (highest index first so the others don't shift), each only if its URL still matches.
    func close(_ id: String, tabs: [TabRef], done: @escaping (Int) -> Void) {
        let app = id == Self.safari ? "Safari" : "Google Chrome"
        let sorted = tabs.sorted { ($0.window, $0.tab) > ($1.window, $1.tab) }
        if id == Self.chrome, let pid = ChromeAE.pid() {
            queue.async {
                let closed = sorted.filter { ChromeAE.close($0, pid: pid) }.count
                DispatchQueue.main.async { done(closed) }
            }
            return
        }
        queue.async {
            var closed = 0
            for t in sorted {
                let esc = t.url.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                let src = "tell application \"\(app)\" to if (URL of tab \(t.tab) of window \(t.window)) is \"\(esc)\" then close tab \(t.tab) of window \(t.window)"
                if Self.run(src).error == nil { closed += 1 }
            }
            DispatchQueue.main.async { done(closed) }
        }
    }

    /// Closes the front tab only if it's still on `host` (you may have switched in the meantime).
    func closeTab(_ id: String, ifHost host: String?, done: @escaping (Bool) -> Void) {
        if id == Self.chrome, let pid = ChromeAE.pid() {
            queue.async {
                let url = ChromeAE.get("URL ", pid: pid).value
                var h = url.flatMap { URL(string: $0)?.host?.lowercased() }
                if let x = h, x.hasPrefix("www.") { h = String(x.dropFirst(4)) }
                var closed = false
                if h == host { closed = ChromeAE.send("core", "clos", pid: pid, direct: ChromeAE.frontTab).error == nil }
                DispatchQueue.main.async { done(closed) }
            }
            return
        }
        let read = Self.readScript(id), close = Self.closeScript(id)
        queue.async {
            let (url, _) = Self.parse(Self.run(read).out)
            var h = url.flatMap { URL(string: $0)?.host?.lowercased() }
            if let x = h, x.hasPrefix("www.") { h = String(x.dropFirst(4)) }
            var closed = false
            if h == host { closed = Self.run(close).error == nil }
            DispatchQueue.main.async { done(closed) }
        }
    }
}

/// Chrome by process ID. `tell application "Google Chrome"` can end up talking to a hidden copy
/// (a headless Chrome some tool left running) instead of the one on screen; these events go to the exact process.
enum ChromeAE {
    static func cc(_ s: String) -> OSType { s.utf8.reduce(0) { $0 << 8 | OSType($1) } }
    static func spec(_ want: String, _ form: String, _ seld: NSAppleEventDescriptor, _ from: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let d = NSAppleEventDescriptor.record().coerce(toDescriptorType: cc("obj "))!
        d.setDescriptor(NSAppleEventDescriptor(typeCode: cc(want)), forKeyword: cc("want"))
        d.setDescriptor(NSAppleEventDescriptor(enumCode: cc(form)), forKeyword: cc("form"))
        d.setDescriptor(seld, forKeyword: cc("seld"))
        d.setDescriptor(from, forKeyword: cc("from"))
        return d
    }
    /// active tab of front window
    static var frontTab: NSAppleEventDescriptor {
        spec("prop", "prop", NSAppleEventDescriptor(typeCode: cc("acTa")), spec("cwin", "indx", NSAppleEventDescriptor(int32: 1), .null()))
    }
    /// The Chrome you're using: the frontmost one if it's Chrome, else a normal (windowed) Chrome, never a headless one.
    static func pid() -> pid_t? {
        if let f = NSWorkspace.shared.frontmostApplication, f.bundleIdentifier == BrowserBridge.chrome { return f.processIdentifier }
        return NSRunningApplication.runningApplications(withBundleIdentifier: BrowserBridge.chrome)
            .first { $0.activationPolicy == .regular }?.processIdentifier
    }
    static func send(_ cls: String, _ id: String, pid: pid_t, direct: NSAppleEventDescriptor,
                     params: [String: NSAppleEventDescriptor] = [:]) -> (value: NSAppleEventDescriptor?, error: Int?, message: String?) {
        let ev = NSAppleEventDescriptor(eventClass: cc(cls), eventID: cc(id), targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                        returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        ev.setParam(direct, forKeyword: keyDirectObject)
        for (k, v) in params { ev.setParam(v, forKeyword: cc(k)) }
        do {
            let r = try ev.sendEvent(options: [.waitForReply], timeout: 5)
            if let n = r.paramDescriptor(forKeyword: keyErrorNumber)?.int32Value, n != 0 {
                return (nil, Int(n), r.paramDescriptor(forKeyword: keyErrorString)?.stringValue)
            }
            return (r.paramDescriptor(forKeyword: keyDirectObject), nil, nil)
        } catch {
            return (nil, (error as NSError).code, error.localizedDescription)
        }
    }
    static func window(_ w: Int) -> NSAppleEventDescriptor { spec("cwin", "indx", NSAppleEventDescriptor(int32: Int32(w)), .null()) }
    static func tab(_ t: Int, of w: Int) -> NSAppleEventDescriptor { spec("CrTb", "indx", NSAppleEventDescriptor(int32: Int32(t)), window(w)) }

    /// Every tab in every window of this exact Chrome (window, tab, URL, title), 1-based like AppleScript.
    static func allTabs(pid: pid_t) -> [BrowserBridge.TabRef] {
        guard let n = send("core", "cnte", pid: pid, direct: .null(), params: ["kocl": NSAppleEventDescriptor(typeCode: cc("cwin"))]).value?.int32Value,
              n > 0 else { return [] }
        var all = cc("all ")
        let every = NSAppleEventDescriptor(descriptorType: cc("abso"), bytes: &all, length: 4)!
        var out: [BrowserBridge.TabRef] = []
        for w in 1...Int(n) {
            let tabs = spec("CrTb", "indx", every, window(w))
            func list(_ prop: String) -> [String] {
                guard let d = send("core", "getd", pid: pid, direct: spec("prop", "prop", NSAppleEventDescriptor(typeCode: cc(prop)), tabs)).value else { return [] }
                if d.numberOfItems == 0 { return d.stringValue.map { [$0] } ?? [] }
                return (1...d.numberOfItems).map { d.atIndex($0)?.stringValue ?? "" }
            }
            let urls = list("URL "), titles = list("pnam")
            for (i, u) in urls.enumerated() { out.append(.init(window: w, tab: i + 1, url: u, title: i < titles.count ? titles[i] : "")) }
        }
        return out
    }

    /// Close tab t of window w, only if it's still on `url`.
    static func close(_ t: BrowserBridge.TabRef, pid: pid_t) -> Bool {
        let now = send("core", "getd", pid: pid, direct: spec("prop", "prop", NSAppleEventDescriptor(typeCode: cc("URL ")), tab(t.tab, of: t.window))).value?.stringValue
        guard now == t.url else { return false }
        return send("core", "clos", pid: pid, direct: tab(t.tab, of: t.window)).error == nil
    }

    /// A property of the front tab ("URL " or "pnam" = title).
    static func get(_ prop: String, pid: pid_t) -> (value: String?, error: Int?) {
        let r = send("core", "getd", pid: pid, direct: spec("prop", "prop", NSAppleEventDescriptor(typeCode: cc(prop)), frontTab))
        return (r.value?.stringValue, r.error)
    }
}

enum WindowInfo {
    /// Frontmost normal window of `pid`, in Cocoa (bottom-left origin) coordinates.
    static func frontWindow(pid: pid_t) -> NSRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for w in list {
            guard (w[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let b = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: b), r.width > 200, r.height > 150 else { continue }
            return NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
        }
        return nil
    }

    /// A floating picture-in-picture video (Chrome's PiP window, or the system PiP used by Safari/TV).
    static func pictureInPicture() -> (owner: String, frame: NSRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        for w in list {
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            guard let b = w[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { continue }
            let videoSized = r.width >= 150 && r.width <= 1200 && r.height >= 90 && r.height <= 900
            let isPiP = owner == "PIPAgent" || (["Google Chrome", "Safari"].contains(owner) && layer > 0 && videoSized)
            if isPiP { return (owner, NSRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)) }
        }
        return nil
    }

    /// Window title — only available if Screen Recording is granted; nil otherwise (that's fine).
    /// The front window's title. Accessibility first (window names from the window list are blank without
    /// Screen Recording permission), then the window list.
    static func title(pid: pid_t) -> String? {
        if AXIsProcessTrusted() {
            let app = AXUIElementCreateApplication(pid)
            var win: CFTypeRef?, title: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &win) == .success, let win,
               AXUIElementCopyAttributeValue(win as! AXUIElement, kAXTitleAttribute as CFString, &title) == .success,
               let t = title as? String, !t.isEmpty { return t }
        }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return list.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }?[kCGWindowName as String] as? String
    }
}
