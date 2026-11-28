import AppKit

/// Once a second: what are you looking at, is it on-task, and what should the blob do about it.
@MainActor
final class Engine {
    let store: Store
    let blob: BlobController
    let bridge = BrowserBridge()
    var onTimeUp: (() -> Void)?
    var nextUp: (() -> String?)?
    var onNudgeTap: (() -> Void)?
    var onMorning: (() -> Void)?
    var canvasDueTomorrow: (() -> [String])?   // Canvas assignments due by end of tomorrow

    // not-locked-in watcher: long stretches on feeds/TV get a gentle "wanna lock in?"
    private var funSince: Date?
    private var funLastSeen = Date.distantPast
    private var funLabel = ""
    private var lastNudge = Date.distantPast
    private var watchTick = 0
    static let nudgeAfter: TimeInterval = 15 * 60

    private var timer: Timer?
    private var hostID = ""            // app + site you're on
    private var since = Date()         // when you got there
    private var peekedID: String?      // already warned about this one
    private var pendingApproval: String?
    private var switches: [Date] = []
    private var lastThrash = Date.distantPast
    private var offenses: [Date] = []
    private var usage: [String: [Date]] = [:]   // seconds spent in Spotify/Messages, rolling hour
    private var acting = false
    private var querying = false
    private var queryStarted = Date()
    private var queryToken = 0
    private var idleOut = false
    private var awayPending: Double = 0
    private var lastCtx: Ctx?
    private var sideTick = 0
    private var sideBusy = false
    private var lastCheer = Date()
    private var saidHalfway = false

    static let cheerEvery: TimeInterval = 20 * 60
    static let cheers = [
        "you're doing great, keep going 💗", "future you is so grateful rn", "one more page. then another.",
        "locked in looks good on you ✨", "small steps still count", "phone can wait. you've got this",
        "you're closer than you think", "focus now, flex later 😌", "proud of you for sitting here",
        "tiny progress is still progress", "deep breath. back to it 🫧", "the hard part was starting. you did that",
        "you > distractions", "stay with it, it's working", "slow is fine. stopping isn't 💪",
    ]

    static let idleLimit: Double = 120         // normal
    static let idleLimitReading: Double = 300  // PDF / lecture video

    init(store: Store, blob: BlobController) {
        self.store = store
        self.blob = blob
        blob.onTap = { [weak self] in self?.blobTapped() }
    }

    func start() {
        blob.model.accessory = store.accessory
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if let s = store.state.session {
            if s.keywords.isEmpty { store.state.session?.keywords = Keywords.extract(s.goal) }
            blob.showHome()
            FocusSync.turnOn()
        }
    }

    // MARK: session control

    func startSession(goal: String, end: Date?) {
        store.startSession(goal: goal, end: end)
        resetTracking()
        FocusSync.turnOn()   // phone goes quiet too (if the Shortcuts are set up)
        blob.showHome()
        if let g = GoalMatch.pick(store.goals, for: goal) {
            blob.say(.happy, "locked in on \(Rules.short(goal)) ✨ \(g.reminder)", for: 5)
        } else {
            blob.say(.happy, "locked in on \(Rules.short(goal)) ✨ I'm watching 👀", for: 3.5)
        }
    }

    func endSession() {
        flushAway()
        var unlocked: String?
        if let s = store.state.session {
            let focused = Date().timeIntervalSince(s.start) - s.stats.awaySeconds
            unlocked = store.recordFocus(focused)
        }
        blob.model.accessory = store.accessory
        store.endSession()
        FocusSync.turnOff()
        resetTracking()
        if let a = unlocked {
            blob.cheer("new look unlocked \(a) \(Growth.hoursText(store.progress.hours)) locked in!", hold: 5) { [weak self] in self?.blob.hide() }
        } else {
            blob.cheer(nextUp?().map { "nice work 💗 next up: \(Rules.short($0))?" } ?? "nice work 💗", hold: 4.5) { [weak self] in self?.blob.hide() }
        }
    }

    func extend(minutes: Int) {
        store.extend(minutes: minutes)
        blob.say(.happy, "ok, \(minutes) more min 💪", for: 2.5)
    }

    private func resetTracking() {
        funSince = nil; lastNudge = Date()
        hostID = ""; peekedID = nil; pendingApproval = nil
        switches = []; offenses = []; usage = [:]
        idleOut = false; awayPending = 0
        lastCheer = Date(); saidHalfway = false
    }

    private func flushAway() {
        guard awayPending > 0 else { return }
        store.state.session?.stats.awaySeconds += awayPending
        awayPending = 0
    }

    private func bump(_ label: String) {
        store.state.session?.stats.interventions += 1
        store.state.session?.stats.distractions[label, default: 0] += 1
    }

    // MARK: loop

    static let debug = ProcessInfo.processInfo.environment["BLOBBY_DEBUG"] != nil

    private func tick() {
        if Self.debug, store.state.session != nil { NSLog("blobby tick acting=\(acting) querying=\(querying) sideBusy=\(sideBusy)") }
        newDayCleanup()
        morningCheck()
        announceScheduled()
        eveningCheck()
        guard let s = store.state.session else { watchWhileNotLockedIn(); return }

        // Time's up always wins, even mid-grab or while a tab read is slow.
        if s.isTimeUp, !s.timeUpAsked {
            store.state.session?.timeUpAsked = true
            NSSound(named: "Glass")?.play()
            blob.cheer("time's up!! 🎉 keep going? tap me", hold: nil)
            onTimeUp?()
            return
        }

        sideTick += 1
        if sideTick % 5 == 0 { closeBlockedAppsInBackground(s); sideCheck(s) }

        // A tab read that hangs (e.g. macOS permission popup open) shouldn't freeze the blob forever.
        if querying, Date().timeIntervalSince(queryStarted) > 5 { querying = false; queryToken += 1 }
        guard !acting, !querying else { return }

        // "Are you on your phone?" — no mouse/keyboard for a while.
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        let limit = Rules.isReading(lastCtx) ? Self.idleLimitReading : Self.idleLimit
        if idle > limit {
            awayPending += 1
            if !idleOut {
                idleOut = true
                awayPending += limit   // the idle stretch before we noticed counts too
                blob.tapGlass("hellooo? 👀 phone down, back to \(Rules.short(s.goal))")
            }
            return
        } else if idleOut {
            idleOut = false
            flushAway()
            blob.say(.calm, "welcome back 💗", for: 2)
        }

        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let bid = app.bundleIdentifier ?? ""
        let name = app.localizedName ?? bid
        let pid = app.processIdentifier

        if BrowserBridge.isBrowser(bid) {
            querying = true
            queryStarted = Date()
            queryToken += 1
            let token = queryToken
            bridge.activeTab(bid) { [weak self] info in
                guard let self, token == self.queryToken else { return }   // stale reply
                self.querying = false
                let hint = info.denied
                    ? "Blobby can't see your \(bid == BrowserBridge.safari ? "Safari" : "Chrome") tabs. Turn it on in System Settings → Privacy & Security → Automation → Blobby."
                    : nil
                if self.store.automationHint != hint { self.store.automationHint = hint }
                self.evaluate(Ctx(bundleID: bid, appName: name, url: info.url, title: info.title, isBrowser: true), pid: pid)
            }
        } else {
            evaluate(Ctx(bundleID: bid, appName: name, url: nil, title: WindowInfo.title(pid: pid), isBrowser: false), pid: pid)
        }
    }

    private func evaluate(_ ctx: Ctx, pid: pid_t) {
        guard let s = store.state.session, !acting else { return }
        lastCtx = ctx
        let now = Date()
        let id = ctx.bundleID + "|" + (ctx.host ?? "")

        if id != hostID {
            hostID = id; since = now; peekedID = nil; pendingApproval = nil
            if ctx.bundleID != Bundle.main.bundleIdentifier { switches.append(now) }
            if blob.isPeeking { blob.goHome() }   // you left on your own 💗
        }

        // Bouncing between tabs/apps nonstop
        switches.removeAll { now.timeIntervalSince($0) > 60 }
        if switches.count >= 10, now.timeIntervalSince(lastThrash) > 180 {
            lastThrash = now; switches.removeAll()
            bump("tab hopping")
            blob.sitCenter(.grumpy, "sooo much tab hopping 😵‍💫 pick ONE thing for \(Rules.short(s.goal))", for: 6)
            return
        }

        let t = now.timeIntervalSince(since)
        // on a call → don't touch FaceTime/Discord
        if Rules.callApps.contains(ctx.bundleID) && CallDetect.micInUse() {
            if peekedID == id { peekedID = nil; blob.goHome() }
            return
        }
        if Self.debug { NSLog("blobby eval \(ctx.bundleID) host=\(ctx.host ?? "-") verdict=\(Rules.classify(ctx, session: s).kind) t=\(Int(t))") }
        switch Rules.classify(ctx, session: s) {
        case .allowed:
            if peekedID == id { peekedID = nil; pendingApproval = nil; blob.goHome() }
            else if blob.mode == .home { maybeCheer(s, now: now) }

        case .limited(let key):
            var u = usage[key, default: []]
            u.append(now)
            u.removeAll { now.timeIntervalSince($0) > 3600 }
            usage[key] = u
            let overBudget = u.count > Rules.limitedHourly
            if t >= Rules.limitedVisit || overBudget {
                act(ctx, pid: pid, hideApp: true,
                    after: overBudget ? "that's your \(key) budget for the hour 🎧" : "back to it 🎶")
            } else if t >= Rules.limitedVisit - 5, peekedID != id {
                peekedID = id
                blob.peek(.curious, "5 more secs… 🎵", clickable: false)
            }

        case .warn(let grace, let line):
            if t >= grace {
                act(ctx, pid: pid, hideApp: false, after: nil)
            } else if peekedID != id {
                peekedID = id
                pendingApproval = ctx.host ?? ctx.bundleID
                blob.peek(.curious, line, clickable: true)
            }

        case .block(let line):
            if t >= Rules.blockGrace {
                act(ctx, pid: pid, hideApp: false, after: nil)
            } else if peekedID != id {
                peekedID = id
                blob.peek(.mad, line, clickable: false)
            }
        }
    }

    /// Things on the side while you're locked in: a picture-in-picture show, or blocked sites in other tabs/windows.
    private func sideCheck(_ s: Session) {
        guard !sideBusy, !acting else { return }
        let pip = WindowInfo.pictureInPicture()
        sideBusy = true
        let browsers = [BrowserBridge.chrome, BrowserBridge.safari]
        var pending = browsers.count
        var toClose: [(String, [BrowserBridge.TabRef])] = []
        for b in browsers {
            bridge.allTabs(b) { [weak self] tabs in
                guard let self else { return }
                let bad = tabs.filter { t in
                    let ctx = Ctx(bundleID: b, appName: b, url: t.url, title: t.title, isBrowser: true)
                    return Rules.closeInBackground(ctx, session: s, pipShowing: pip != nil)
                }
                if !bad.isEmpty { toClose.append((b, bad)) }
                pending -= 1
                if pending == 0 { self.finishSideCheck(toClose, pip: pip) }
            }
        }
    }

    /// FaceTime / Discord / TV showing on screen behind what you're doing → hide them.
    /// FaceTime / Discord / TV / Steam / Photos open behind what you're doing → quit them.
    private func closeBlockedAppsInBackground(_ s: Session) {
        guard !acting else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let onCall = CallDetect.micInUse()
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier, Rules.blockApps.contains(id), !s.approvedHosts.contains(id),
                  app.processIdentifier != front else { continue }
            if onCall && Rules.callApps.contains(id) { continue }   // FaceTime call in progress
            let name = app.localizedName ?? id
            app.terminate()
            bump(name)
            blob.say(.calm, "closed \(name) 👋", for: 3)
        }
    }

    private func finishSideCheck(_ toClose: [(String, [BrowserBridge.TabRef])], pip: (owner: String, frame: NSRect)?) {
        guard store.state.session != nil, !toClose.isEmpty, !acting else {
            sideBusy = false
            // system PiP (Safari/TV) with nothing to close in a browser: hide the TV app if that's the source
            if pip?.owner == "PIPAgent", let tv = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TV").first {
                tv.hide()
            }
            return
        }
        acting = true
        let first = toClose[0].1[0]
        let label = URL(string: first.url)?.host?.replacingOccurrences(of: "www.", with: "") ?? "that"
        bump(label)
        // walk to the floating video if there is one, otherwise just do it from the corner
        let target = pip.map { NSPoint(x: $0.frame.midX, y: $0.frame.maxY - 10) }
        blob.grab(at: target, label: label, perform: { [weak self] in
            guard let self else { return }
            for (b, tabs) in toClose {
                self.bridge.close(b, tabs: tabs) { _ in }
                for t in tabs {
                    self.store.state.later.insert(LaterItem(url: t.url, title: t.title.isEmpty ? t.url : t.title), at: 0)
                }
            }
        }, done: { [weak self] in
            guard let self else { return }
            self.acting = false
            self.sideBusy = false
            self.blob.say(.calm, pip != nil ? "no shows on the side 🙅 back to it" : "closed \(label) in the background 👀", for: 3)
        })
    }

    /// Blob walks over and closes the tab (or hides the app).
    private func act(_ ctx: Ctx, pid: pid_t, hideApp: Bool, after line: String?) {
        acting = true
        let now = Date()
        offenses.append(now)
        offenses.removeAll { now.timeIntervalSince($0) > 600 }
        let strikes = offenses.count
        bump(ctx.label)

        var target: NSPoint?
        if let r = WindowInfo.frontWindow(pid: pid) {
            target = ctx.isBrowser && !hideApp
                ? NSPoint(x: r.minX + min(240, r.width * 0.3), y: r.maxY - 18)   // the tab strip
                : NSPoint(x: r.midX, y: r.maxY - 14)                             // title bar
        }

        blob.grab(at: target, label: ctx.label, perform: { [weak self] in
            guard let self else { return }
            if ctx.isBrowser && !hideApp {
                self.bridge.closeTab(ctx.bundleID, ifHost: ctx.host) { closed in
                    guard closed, let url = ctx.url, self.store.state.session != nil else { return }
                    self.store.state.later.insert(LaterItem(url: url, title: ctx.title ?? url), at: 0)
                    if self.store.state.later.count > 50 { self.store.state.later.removeLast() }
                }
            } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let app = NSRunningApplication(processIdentifier: pid) {
                // blocked apps (FaceTime, Discord, TV…) get closed; time-limited ones (Spotify, Messages) just hidden
                if let id = app.bundleIdentifier, Rules.blockApps.contains(id) { app.terminate() } else { app.hide() }
            }
        }, done: { [weak self] in
            guard let self else { return }
            self.acting = false
            self.hostID = ""
            self.peekedID = nil
            let goal = GoalMatch.pick(self.store.goals, for: self.store.state.session?.goal)
            if strikes >= 3 {
                self.blob.sitCenter(.grumpy, "that's \(strikes) in 10 min… 😤 " + (goal?.reminder ?? "I'm sitting right here"), for: 15)
            } else if strikes == 2, let goal {
                self.blob.say(.calm, goal.reminder, for: 5)
            } else if let line {
                self.blob.say(.calm, line, for: 2.5)
            } else {
                self.blob.say(.calm, "saved it to “closed for later” 💗", for: 2.5)
            }
        })
    }

    /// On track and the blob is just chilling → occasionally say something nice.
    private func maybeCheer(_ s: Session, now: Date) {
        if !saidHalfway, let end = s.end {
            let total = end.timeIntervalSince(s.start)
            if total >= 20 * 60, now.timeIntervalSince(s.start) >= total / 2 {
                saidHalfway = true; lastCheer = now
                blob.say(.happy, "halfway there!! 🎉", for: 4)
                return
            }
        }
        if now.timeIntervalSince(lastCheer) >= Self.cheerEvery {
            lastCheer = now
            // every so often, a goal instead of a generic cheer
            if let g = GoalMatch.pick(store.goals, for: s.goal), Int.random(in: 0..<3) == 0 {
                blob.say(.happy, g.reminder, for: 5)
            } else {
                blob.say(.happy, Self.cheers.randomElement()!, for: 4)
            }
        }
    }

    /// Once a day: "today: post on ed abt extra credit 💗" for things you scheduled for today.
    /// First time you're actually using the Mac each day (after 5am): open the goals check-in.
    private func morningCheck() {
        let cal = Calendar.current
        let now = Date()
        let dayKey = cal.startOfDay(for: now).timeIntervalSince1970
        let d = UserDefaults.standard
        guard d.double(forKey: "morningStartedDay") != dayKey, cal.component(.hour, from: now) >= 5 else { return }
        if store.goals.isEmpty { d.set(dayKey, forKey: "morningStartedDay"); d.set(dayKey, forKey: "morningDoneDay"); return }
        guard store.state.session == nil, !acting else { return }   // never interrupts a lock-in
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle < 30 else { return }                               // wait until you're actually here
        d.set(dayKey, forKey: "morningStartedDay")
        startMorning()
    }

    /// New day: yesterday's checked-off items go away (unfinished ones simply stay in Today).
    private func newDayCleanup() {
        let dayKey = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        let d = UserDefaults.standard
        let last = d.double(forKey: "lastSeenDay")
        guard last != dayKey else { return }
        d.set(dayKey, forKey: "lastSeenDay")
        if last != 0 { store.startNewDay() }
    }

    /// Once a night (9pm+, while you're on the Mac): what's left today and what's due tomorrow.
    private func eveningCheck() {
        let cal = Calendar.current
        let now = Date()
        let dayKey = cal.startOfDay(for: now).timeIntervalSince1970
        let d = UserDefaults.standard
        guard d.double(forKey: "eveningDay") != dayKey, cal.component(.hour, from: now) >= 21, !acting else { return }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle < 60 else { return }
        d.set(dayKey, forKey: "eveningDay")
        nightCheckIn(always: false)
    }

    /// The night message itself. `always` = show even when nothing's left (menu "Night check-in now").
    func nightCheckIn(always: Bool) {

        let left = store.todayTasks.filter { !$0.done }.count
        let tomorrowNames = store.dueTomorrow.map(\.text) + (canvasDueTomorrow?() ?? [])
        guard left > 0 || !tomorrowNames.isEmpty else {
            if always { blob.nudge("🌙 nothing left today, nothing due tomorrow") }
            return
        }
        var parts: [String] = []
        if left > 0 { parts.append("\(left) left today") }
        if !tomorrowNames.isEmpty {
            parts.append("\(tomorrowNames.count) due tomorrow")
        }
        let msg = "🌙 " + parts.joined(separator: ", ")
        if store.state.session == nil {
            blob.nudge(msg + " · tap to plan")
        } else {
            blob.say(.calm, msg, for: 6)
        }
    }

    /// blobby://preview: the corner blob tries on every look it can earn.
    func previewLooks() {
        let looks = Growth.tiers
        for (i, tier) in looks.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 2.4) { [weak self] in
                guard let self else { return }
                self.blob.model.accessory = tier.1
                self.blob.say(.happy, "\(Int(tier.0))h locked in", for: 2.3)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(looks.count) * 2.4) { [weak self] in
            guard let self else { return }
            self.blob.model.accessory = self.store.accessory
            if self.store.state.session == nil { self.blob.hide() } else { self.blob.goHome() }
        }
    }

    func startMorning() {
        onMorning?()
        blob.nudge("morning 💗 here's what you're working toward")
    }

    private func announceScheduled() {
        let cal = Calendar.current
        let dayKey = cal.startOfDay(for: Date()).timeIntervalSince1970
        guard UserDefaults.standard.double(forKey: "announcedDay") != dayKey, !acting else { return }
        // let the morning check-in finish first (if it's happening today)
        if UserDefaults.standard.double(forKey: "morningStartedDay") == dayKey,
           UserDefaults.standard.double(forKey: "morningDoneDay") != dayKey { return }
        let due = store.state.tasks.filter { t in !t.done && t.planned.map { cal.isDateInToday($0) } == true }
        UserDefaults.standard.set(dayKey, forKey: "announcedDay")
        guard !due.isEmpty else { return }
        let list = due.prefix(2).map { Rules.short($0.text) }.joined(separator: " + ")
        let more = due.count > 2 ? " (+\(due.count - 2) more)" : ""
        if store.state.session == nil {
            blob.nudge("today: \(list)\(more) 💗 tap me")
        } else {
            blob.say(.happy, "today: \(list)\(more) 💗", for: 5)
        }
    }

    /// Every 5s while not locked in: are you on Instagram / TV / YouTube, and for how long?
    private func watchWhileNotLockedIn() {
        watchTick += 1
        if querying, Date().timeIntervalSince(queryStarted) > 5 { querying = false; queryToken += 1 }
        guard watchTick % 5 == 0, !querying, let app = NSWorkspace.shared.frontmostApplication else { return }
        let bid = app.bundleIdentifier ?? "", name = app.localizedName ?? bid
        if BrowserBridge.isBrowser(bid) {
            querying = true; queryStarted = Date(); queryToken += 1
            let token = queryToken
            bridge.activeTab(bid) { [weak self] info in
                guard let self, token == self.queryToken else { return }
                self.querying = false
                self.noteDistraction(Ctx(bundleID: bid, appName: name, url: info.url, title: info.title, isBrowser: true))
            }
        } else {
            noteDistraction(Ctx(bundleID: bid, appName: name, url: nil, title: nil, isBrowser: false))
        }
    }

    private func noteDistraction(_ ctx: Ctx) {
        guard store.state.session == nil, let label = Rules.distractionLabel(ctx) else { return }
        let now = Date()
        // a short break (< 2 min) doesn't reset the clock
        if funSince == nil || now.timeIntervalSince(funLastSeen) > 120 { funSince = now; funLabel = label }
        funLastSeen = now
        guard let since = funSince else { return }
        let spent = now.timeIntervalSince(since)
        guard spent >= Self.nudgeAfter, now.timeIntervalSince(lastNudge) >= Self.nudgeAfter else { return }
        lastNudge = now
        let today = store.todayTasks.first { !$0.done }?.text
        let later = (store.laterDue().first ?? store.backlog.first)?.text
        let ask = today.map { "lock in on \(Rules.short($0))? tap me" }
            ?? later.map { "nothing on today, wanna pull in \(Rules.short($0))? tap me" }
            ?? "wanna lock in? tap me"
        blob.nudge("\(Int(spent / 60)) min on \(funLabel) 👀 " + ask)
    }

    private func blobTapped() {
        if store.state.session == nil {   // tapped a "wanna lock in?" nudge
            blob.hide()
            onNudgeTap?()
            return
        }
        if let host = pendingApproval, blob.isPeeking {
            if store.state.session?.approvedHosts.contains(host) == false {
                store.state.session?.approvedHosts.append(host)
            }
            pendingApproval = nil
            peekedID = nil
            blob.say(.happy, "ok ok, trusting you 🫡", for: 2)
        } else if store.state.session?.isTimeUp == true {
            onTimeUp?()
            blob.goHome()
        }
    }
}
