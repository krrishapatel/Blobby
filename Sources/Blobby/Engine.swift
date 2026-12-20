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
    var onOpenStats: (() -> Void)?
    private var recapAsking = false
    private var recapShownAt = Date.distantPast
    var onMorning: (() -> Void)?
    var courseTitles: (() -> [String: String])?
    private var chatRead: (id: String, at: Date, result: Topics.ChatRead)?
    private var chatReading = false
    private var offTopicSince: Date?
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
    private var visitApproved: String?   // you tapped "it's for my task" on this site/app: good until you leave it
    private var switches: [Date] = []
    private var driftCounted: String?   // the tab/app whose visit just counted as a drift
    private var lastThrash = Date.distantPast
    private var offenses: [Date] = []
    private var usage: [String: [Date]] = [:]   // seconds spent in Spotify/Messages, rolling hour
    private var acting = false
    private var querying = false
    private var queryStarted = Date()
    private var queryToken = 0
    private var idleOut = false
    private var pendingClose: Ctx?   // a tab Blobby warned it'll close: switching away doesn't save it
    private var idleAskedAt = Date.distantPast   // when "phone down?" last popped up
    private var awayPending: Double = 0
    private var lastCtx: Ctx?
    private var sideTick = 0
    private var sideBusy = false
    private var lastCheer = Date()

    static let cheerEvery: TimeInterval = 20 * 60
    static let cheers = [
        "you're doing great, keep going 💗", "future you is so grateful rn", "one more page. then another.",
        "locked in looks good on you ✨", "small steps still count",
        "you're closer than you think", "focus now, flex later 😌", "proud of you for sitting here",
        "tiny progress is still progress", "deep breath. back to it 🫧", "the hard part was starting. you did that",
        "you > distractions", "stay with it, it's working", "slow is fine. stopping isn't 💪",
    ]

    static let idleLimit: Double = 240         // normal
    static let idleLimitReading: Double = 450  // PDF / lecture video
    static let idleLimitPaper: Double = 450    // worksheet, pset, flashcards…: you're working off the screen

    /// Goals you mostly do off the screen, so no keyboard/mouse for a while is normal.
    nonisolated static func isPaperGoal(_ goal: String) -> Bool {
        goal.range(of: #"\b(worksheets?|psets?|problem sets?|by hand|paper|flash ?cards?|textbooks?|handwrit\w*|notebook)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }


    init(store: Store, blob: BlobController) {
        self.store = store
        self.blob = blob
        blob.onTap = { [weak self] in self?.blobTapped() }
        blob.onClickAway = { [weak self] in self?.clickedAway() }
    }

    func start() {
        blob.model.accessory = store.accessory
        // blocked apps (FaceTime, TV, games…) are quit the moment they open or come to the front during a lock-in
        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification] {
            ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                MainActor.assumeIsolated { self?.quitIfBlocked(app) }
            }
        }
        // Mac asleep (lid closed): the lock-in pauses, so the timer doesn't run out and sleep doesn't count as locked in
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.macWillSleep() }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.macDidWake() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if let s = store.state.session {
            let kw = Keywords.extract(s.goal)   // picks up new matching after an update ("web dev" → "webdev")
            if s.keywords.isEmpty || !Set(kw).isSubset(of: s.keywords) { store.state.session?.keywords = Array(Set(s.keywords + kw)).sorted() }
            let fresh = Topics.contextWords(goal: s.goal, titles: courseTitles?() ?? [:])   // picks up new subject words after an update
            if (s.contextWords ?? []).count < fresh.count { store.state.session?.contextWords = fresh }
            if !s.isPaused {
                blob.showHome()
                FocusSync.turnOn()
            }
        }
    }

    private func quitIfBlocked(_ app: NSRunningApplication) {
        guard let s = store.state.session, !s.isPaused, !inMeeting,
              let id = app.bundleIdentifier, Rules.blockApps.contains(id) else { return }
        app.forceTerminate()
        blob.peek(.mad, "\(app.localizedName ?? "that")?? not during \(Rules.short(s.goal)) 🙅", clickable: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.blob.isPeeking == true { self?.blob.showHome() }
        }
    }

    // MARK: session control

    func startSession(goal: String, end: Date?, untilDone: Bool = false) {
        pauseTimes = []
        store.startSession(goal: goal, end: end, untilDone: untilDone)
        resetVideo()
        store.state.session?.contextWords = Topics.contextWords(goal: goal, titles: courseTitles?() ?? [:])
        resetTracking()
        FocusSync.turnOn()   // phone goes quiet too (if the Shortcuts are set up)
        blob.showHome()
        if untilDone {
            pinFrontTab()
            blob.say(.happy, "locked in on \(Rules.short(goal)) till it's done ✨", for: 3.5)
            return
        }
        if let g = GoalMatch.pick(store.goals, for: goal) {
            blob.say(.happy, "locked in on \(Rules.short(goal)) ✨ \(g.reminder)", for: 5)
            lastReminder = Date()
        } else {
            blob.say(.happy, "locked in on \(Rules.short(goal)) ✨ I'm watching 👀", for: 3.5)
        }
    }

    func endSession() {
        SidePanel.release()
        flushAway()
        closeDrift()
        flushFocus()
        var unlocked: String?
        // early = timer still had time left (or no timer and under 25 min)
        var early = false
        if let s = store.state.session {
            let now = s.pausedAt ?? Date()
            early = s.isUntilDone ? !finishing : (s.end.map { now < $0 } ?? (s.focusedSeconds() < 25 * 60))
            if s.isUntilDone { finishedGoal = finishing ? s.goal : nil }
            unlocked = store.recordFocus(s.focusedSeconds(), now: s.pausedAt ?? Date(), beforeDay: s.focusBeforeDay)   // paused: counts on the day it was paused
        }
        blob.model.accessory = store.accessory
        store.endSession()
        FocusSync.turnOff()
        resetTracking()
        resetVideo()
        let finished = finishedGoal
        finishedGoal = nil
        finishing = false
        if sleptThrough {
            sleptThrough = false
            blob.cheer("ur lock-in ended while u were asleep 🌙 fresh start 💗", hold: 4) { [weak self] in self?.blob.hide() }
            blob.model.mood = .calm
        } else if let g = finished {
            blob.cheer("finished \(Rules.short(g))!! 🎉 go take a breather 💗", hold: 5) { [weak self] in self?.blob.hide() }
        } else if early {
            blob.cheer("ended early… next time go the full timer 💪", hold: 4) { [weak self] in self?.blob.hide() }
            blob.model.mood = .calm
        } else if let a = unlocked {
            blob.cheer("new look unlocked \(a) \(Growth.hoursText(store.progress.hours)) locked in!", hold: 5) { [weak self] in self?.blob.hide() }
        } else {
            blob.cheer(nextUp?().map { "nice work 💗 next up: \(Rules.short($0))?" } ?? "nice work 💗", hold: 4.5) { [weak self] in self?.blob.hide() }
        }
    }

    // On a call (Zoom, Teams, Meet, Webex, FaceTime): Blobby goes quiet. Lock-in timer pauses; nudges wait till after.
    private(set) var inMeeting = false
    private var callSeconds = 0
    private var noCallSeconds = 0
    private var meetingTab = false
    private var tabScanAt = Date.distantPast
    private var tabScanBusy = false

    private func meetingCheck() {
        var onCall = false
        if CallDetect.micInUse() {
            if CallDetect.callAppOpen() { onCall = true } else {
                scanMeetingTabs()
                onCall = meetingTab
            }
        } else { meetingTab = false }
        if onCall { callSeconds += 1; noCallSeconds = 0 } else { noCallSeconds += 1; callSeconds = 0 }
        if !inMeeting, callSeconds >= 3 {
            inMeeting = true
            // anything already on screen goes away
            if blob.mode == .peeking || blob.mode == .talking {
                if store.state.session == nil { blob.hide() } else { blob.goHome() }
            }
        } else if inMeeting, noCallSeconds >= 10 {
            inMeeting = false
        }
    }

    /// Mic is on but no call app: is a Meet/Teams/Zoom tab open? (every 5s)
    private func scanMeetingTabs() {
        guard !tabScanBusy, Date().timeIntervalSince(tabScanAt) >= 5 else { return }
        tabScanBusy = true; tabScanAt = Date()
        var pending = 2, found = false
        for b in [BrowserBridge.chrome, BrowserBridge.safari] {
            bridge.allTabs(b) { [weak self] tabs in
                guard let self else { return }
                if tabs.contains(where: { Rules.isMeetingTab($0.url) }) { found = true }
                pending -= 1
                if pending == 0 { self.meetingTab = found; self.tabScanBusy = false }
            }
        }
    }

    private var sleptThrough = false

    /// a lock-in started before 5am never carries past it
    private func fiveAMCheck() {
        guard let s = store.state.session, Rules.crossed5AM(from: s.start, to: Date()) else { return }
        sleptThrough = true
        endSession()
    }

    private func macWillSleep() {
        guard let s = store.state.session, !s.isPaused else { return }
        flushAway()
        store.pause()
        store.state.session?.sleepPaused = true
    }

    private func macDidWake() {
        guard let s = store.state.session, s.isPaused, s.sleepPaused == true else { return }
        // asleep 4+ hours, or slept past 5am: the lock-in is over, don't pick it back up
        if let at = s.pausedAt, Rules.sleptThrough(from: at, to: Date()) {
            sleptThrough = true
            endSession()
            return
        }
        store.resume()
        resetTracking()
        blob.showHome()
        blob.say(.happy, "welcome back 💗 timer's back on", for: 3)
    }

    private func callPauseCheck(_ s: Session) {
        if !s.isPaused && inMeeting {
            store.pause()
            store.state.session?.autoPaused = true
            FocusSync.turnOff()
            resetTracking()
        } else if s.isPaused && s.autoPaused == true && s.sleepPaused != true && !inMeeting {
            store.resume()
            FocusSync.turnOn()
            resetTracking()
            blob.showHome()
            blob.say(.happy, "call's over, timer's back on 💪", for: 3)
        }
    }

    // MARK: until done

    private var finishing = false
    private var finishedGoal: String?
    private var videoBusy = false
    private var videoAt = Date.distantPast
    private var videoSeenAt = Date.distantPast   // last time the lecture's video was read
    private var videoPlaying = false
    private var videoPausedSince: Date?
    private var pausedNudged = false
    private var doneAskBlocked = false            // said "not yet": don't ask again till the video's back before the end

    private func resetVideo() {
        videoBusy = false; videoAt = .distantPast; videoSeenAt = .distantPast
        videoPlaying = false; videoPausedSince = nil; pausedNudged = false; doneAskBlocked = false
    }

    /// Done: you finished the thing.
    func finish() {
        guard store.state.session?.isUntilDone == true else { endSession(); return }
        finishing = true
        endSession()
    }

    /// "Finished?" → not yet.
    func notYet() {
        store.state.session?.askedDone = false
        doneAskBlocked = true
        blob.say(.happy, "ok keep going 💪", for: 2)
    }

    /// The same lecture: same page, ignoring #fragments and "start at" times.
    nonisolated static func sameThing(_ a: String, _ b: String) -> Bool {
        func key(_ u: String) -> String {
            guard let c = URLComponents(string: u) else { return u }
            let skip: Set<String> = ["t", "start", "time", "ts", "starttime", "position"]
            let q = (c.queryItems ?? []).filter { !skip.contains($0.name.lowercased()) }
                .map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
            return (c.host ?? "").lowercased() + c.path + "?" + q
        }
        return key(a) == key(b)
    }

    /// Until done: the tab you're on when you lock in becomes "the thing" (if it's on task).
    private func pinFrontTab() {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        let running = { (id: String) in !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty }
        let bid = BrowserBridge.isBrowser(front) ? front : running(BrowserBridge.chrome) ? BrowserBridge.chrome : running(BrowserBridge.safari) ? BrowserBridge.safari : ""
        guard !bid.isEmpty else { return }
        bridge.activeTab(bid) { [weak self] info in
            guard let self, let s = self.store.state.session, s.isUntilDone, s.thingURL == nil, let url = info.url else { return }
            let ctx = Ctx(bundleID: bid, appName: bid == BrowserBridge.safari ? "Safari" : "Google Chrome", url: url, title: info.title, isBrowser: true)
            if case .allowed = Rules.classify(ctx, session: s) { self.pin(ctx) }
        }
    }

    private func pin(_ ctx: Ctx) {
        guard let url = ctx.url else { return }
        store.state.session?.thingURL = url
        let t = (ctx.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        store.state.session?.thingTitle = String((t.isEmpty ? (ctx.host ?? url) : t).prefix(70))
        if let k = Rules.pageKey(ctx) {
            var pages = store.state.session?.approvedPages ?? []
            if !pages.contains(k) { pages.append(k); store.state.session?.approvedPages = pages }
        }
    }

    private static func clockText(_ t: Double) -> String {
        let t = Int(t), h = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    /// Until done: reads the lecture video (where it is, how long, paused?) every few seconds.
    private func videoCheck(_ s: Session) {
        guard s.isUntilDone, !videoBusy, Date().timeIntervalSince(videoAt) >= 4,
              let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, BrowserBridge.isBrowser(bid) else { return }
        videoBusy = true
        videoAt = Date()
        bridge.video(bid) { [weak self] url, v in
            guard let self else { return }
            self.videoBusy = false
            guard let s = self.store.state.session, s.isUntilDone, !s.isPaused, let url else { return }
            // no lecture pinned yet: the first on-task page with a real video (5+ min) becomes it
            if s.thingURL == nil, let v, v.len >= 300 {
                let ctx = Ctx(bundleID: bid, appName: self.lastCtx?.appName ?? "", url: url,
                              title: self.lastCtx?.url == url ? self.lastCtx?.title : nil, isBrowser: true)
                if case .allowed = Rules.classify(ctx, session: s) {
                    self.pin(ctx)
                    self.blob.say(.happy, "got it, sticking to this lecture till it's done ✨", for: 3)
                }
            }
            guard let thing = self.store.state.session?.thingURL, Self.sameThing(thing, url), let v else { return }
            let now = Date()
            self.store.state.session?.videoPos = v.pos
            self.store.state.session?.videoLen = v.len
            self.videoSeenAt = now
            self.videoPlaying = !v.paused
            if v.paused { if self.videoPausedSince == nil { self.videoPausedSince = now } }
            else { self.videoPausedSince = nil; self.pausedNudged = false }
            let p = v.pos / v.len
            if p < 0.9 { self.doneAskBlocked = false }
            // the video hit the end: "finished?"
            if (p >= 0.97 || v.len - v.pos < 30), self.store.state.session?.askedDone != true, !self.doneAskBlocked, !self.acting {
                self.store.state.session?.askedDone = true
                NSSound(named: "Glass")?.play()
                self.blob.cheer("you got thru it?? 🎉 tap Done if \(Rules.short(s.goal))'s finished", hold: 8)
                self.onTimeUp?()   // opens the panel so Done is right there
                return
            }
            // paused a while and you're not doing anything: nudge to finish the next bit
            let anyInput = CGEventType(rawValue: ~0)!
            let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
            if let since = self.videoPausedSince, now.timeIntervalSince(since) >= 120, idle >= 45,
               !self.pausedNudged, !self.acting, !self.blob.isPeeking, p < 0.97 {
                self.pausedNudged = true
                let left = Int(((v.len - v.pos) / 60).rounded())
                let chunk = left <= 12 ? "the last \(max(1, left)) min" : "the next 10 min"
                self.blob.say(.happy, "paused at \(Self.clockText(v.pos)), wanna finish \(chunk)? 💪", for: 5)
            }
        }
    }

    /// Until done: a light "still on it?" every 25 min (no timer to push you).
    private func checkInCheck(_ s: Session) {
        guard s.isUntilDone, !acting, !blob.isPeeking else { return }
        let now = Date()
        guard now.timeIntervalSince(s.lastCheckIn ?? s.start) >= 25 * 60 else { return }
        store.state.session?.lastCheckIn = now
        let what = Rules.short(s.goal)
        if let p = s.progress, p > 0.02 {
            blob.say(.happy, "still on \(what)? you're \(Int((p * 100).rounded()))% in 💪", for: 5)
        } else {
            blob.say(.happy, "still on \(what)? \(Int(s.focusedSeconds() / 60)) min in, keep going 💪", for: 5)
        }
    }

    /// "halfway there" right when the timer hits half (pauses don't count), checked every second.
    private func halfwayCheck(_ s: Session) {
        guard s.saidHalfway != true, let end = s.end, !acting, !blob.isPeeking else { return }
        let planned = end.timeIntervalSince(s.start) - (s.pausedTotal ?? 0)   // the time you set
        let left = end.timeIntervalSinceNow
        guard planned >= 20 * 60, left <= planned / 2 else { return }
        store.state.session?.saidHalfway = true
        // only say it near the actual halfway mark (not late, e.g. right after Blobby restarts)
        guard left > planned / 2 - 120 else { return }
        lastCheer = Date()
        blob.say(.happy, "halfway there!! 🎉", for: 4)
    }

    /// Your own pauses in the last hour (call auto-pauses don't count).
    private var pauseTimes: [Date] = []

    func pause() {
        SidePanel.release()
        store.pause()
        FocusSync.turnOff()
        resetTracking()
        let now = Date()
        pauseTimes.append(now)
        pauseTimes.removeAll { now.timeIntervalSince($0) > 3600 }
        let n = pauseTimes.count
        let wait: Double
        if n >= 3 {
            blob.sitCenter(.grumpy, "that's \(n) pauses this hour 😤 lock tf in", for: 4)
            wait = 4.3
        } else {
            blob.say(.calm, "paused ⏸ take a breather", for: 2.5)
            wait = 2.8
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            if self?.store.state.session?.isPaused == true { self?.blob.hide() }
        }
    }

    func resume() {
        store.resume()
        if store.state.session?.isUntilDone == true { store.state.session?.lastCheckIn = Date() }   // no "still on it?" right after a break
        FocusSync.turnOn()
        resetTracking()
        blob.showHome()
        blob.say(.happy, "back to it 💪", for: 2.5)
    }

    func extend(minutes: Int) {
        store.extend(minutes: minutes)
        blob.say(.happy, "ok, \(minutes) more min 💪", for: 2.5)
    }

    /// The off-task place you're on right now (for "time lost" on the stats card).
    private var driftOpen: (label: String, hour: Int, since: Date)?
    private var focusBuf: [Int: Double] = [:]   // saved once a minute, not every second
    private func flushFocus() {
        guard !focusBuf.isEmpty else { return }
        let buf = focusBuf; focusBuf = [:]
        store.bumpStats { d in
            var f = d.focusHours ?? [:]
            for (h, secs) in buf { f[h, default: 0] += secs }
            d.focusHours = f
        }
    }
    private func closeDrift(_ now: Date = Date()) {
        guard let d = driftOpen else { return }
        driftOpen = nil
        let secs = min(now.timeIntervalSince(d.since), 30 * 60)   // walked away and left it open: cap it
        guard secs > 0 else { return }
        store.bumpStats(d.since) { var m = $0.distractionSecs ?? [:]; m[d.label, default: 0] += secs; $0.distractionSecs = m }
    }

    private func resetTracking() {
        closeDrift()
        funSince = nil; lastNudge = Date()
        hostID = ""; peekedID = nil; pendingApproval = nil; pendingClose = nil
        switches = []; offenses = []; usage = [:]
        idleOut = false; awayPending = 0
        lastCheer = Date()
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
        store.noteDayEdge()
        fiveAMCheck()
        meetingCheck()
        store.noteTodayTasks()   // "3 of 8 done" for the stats card (only writes when it changed)
        store.pullScheduledLater()
        if !inMeeting {   // on a call: these just wait till it's over
            morningCheck()
            announceScheduled()
            eveningCheck()
            waterCheck()
            weeklyRecapCheck()
        }
        guard let s = store.state.session else { if !inMeeting { watchWhileNotLockedIn() }; return }
        callPauseCheck(s)
        guard let s = store.state.session, !s.isPaused else { return }   // paused: nothing gets blocked, timer is frozen
        halfwayCheck(s)
        checkInCheck(s)
        videoCheck(s)

        // Time's up always wins, even mid-grab or while a tab read is slow.
        if s.isTimeUp, !s.timeUpAsked {
            store.state.session?.timeUpAsked = true
            NSSound(named: "Glass")?.play()
            blob.cheer("time's up!! 🎉 keep going?", hold: 10)   // ignored → back to the corner after 10s
            onTimeUp?()
            return
        }
        // Time's up and you didn't add more: nothing gets blocked while you decide, and once the bubble's gone (10s) it counts as done.
        if s.isTimeUp {
            if let end = s.end, Date().timeIntervalSince(end) >= 11 { endSession() }
            return
        }

        // on task this second (not drifting, not away): counts toward "focus best 2pm–4pm"
        if driftOpen == nil, !idleOut { focusBuf[Calendar.current.component(.hour, from: Date()), default: 0] += 1 }
        if focusBuf.values.reduce(0, +) >= 60 { flushFocus() }

        sideTick += 1
        if sideTick % 5 == 0 { closeBlockedAppsInBackground(s); sideCheck(s) }
        if sideTick % 5 == 0 { panelCheck(s) }

        // A tab read that hangs (e.g. macOS permission popup open) shouldn't freeze the blob forever.
        if querying, Date().timeIntervalSince(queryStarted) > 5 { querying = false; queryToken += 1 }
        guard !acting, !querying else { return }

        // "Are you on your phone?" — no mouse/keyboard for a while.
        let anyInput = CGEventType(rawValue: ~0)!
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
        let base = Self.isPaperGoal(s.goal) ? Self.idleLimitPaper : Rules.isReading(lastCtx) ? Self.idleLimitReading : Self.idleLimit
        let limit = base * (s.idleScale ?? 1)
        // until done: watching the lecture with your hands off the keyboard isn't "away"
        let watching = s.isUntilDone && videoPlaying && Date().timeIntervalSince(videoSeenAt) < 12
        if idle > limit, !watching {
            awayPending += 1
            if !idleOut {
                idleOut = true
                awayPending += limit   // the idle stretch before we noticed counts too
                idleAskedAt = Date()
                blob.tapGlass("hellooo? 👀 phone down, back to \(Rules.short(s.goal))")
            }
            return
        } else if idleOut {
            idleOut = false
            if Date().timeIntervalSince(idleAskedAt) <= 10 {
                // back within 10s of being asked: you were working offline (worksheet, notes), not on your phone.
                // That stretch doesn't count as away, and the wait doubles for the rest of this lock-in.
                awayPending = 0
                let scale = min(32, (s.idleScale ?? 1) * 2)
                store.state.session?.idleScale = scale
                let mins = Int((limit / (s.idleScale ?? 1) * scale / 60).rounded())
                blob.say(.calm, "oh ur working offline 💗 I'll wait \(mins) min next time", for: 3)
            } else {
                flushAway()
                blob.say(.calm, "welcome back 💗", for: 2)
            }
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
            closeDrift(now)
            // you switched away from a tab Blobby was about to close: it still gets closed
            if let p = pendingClose {
                pendingClose = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + Rules.leftBehindDelay) { [weak self] in
                    guard let self, self.lastCtx?.url != p.url else { return }   // went back to it: handled as usual
                    self.closeLeftBehind(p)
                }
            }
            hostID = id; since = now; peekedID = nil; pendingApproval = nil
            visitApproved = nil   // came back later → ask again (could be for something else this time)
            offTopicSince = nil
            if ctx.bundleID != Bundle.main.bundleIdentifier { switches.append(now) }
            if case .allowed = Rules.classify(ctx, session: s) {} else if !(Rules.callApps.contains(ctx.bundleID) && CallDetect.micInUse()) {
                store.state.session?.stats.drifts = (store.state.session?.stats.drifts ?? 0) + 1
                driftCounted = id
                let label = Rules.friendlyLabel(ctx), hour = Calendar.current.component(.hour, from: now)
                store.bumpStats(now) {
                    $0.drifts += 1
                    var m = $0.distractions ?? [:]; m[label, default: 0] += 1; $0.distractions = m
                    var h = $0.driftHours ?? [:]; h[hour, default: 0] += 1; $0.driftHours = h
                }
                driftOpen = (label, hour, now)
            } else { driftCounted = nil }
            if blob.isPeeking, !(waterAsking && blob.model.bubble?.contains("💧") == true) { blob.goHome() }   // you left on your own 💗
        }

        // Bouncing between tabs/apps nonstop
        switches.removeAll { now.timeIntervalSince($0) > 60 }
        if switches.count >= 10, now.timeIntervalSince(lastThrash) > 180 {
            lastThrash = now; switches.removeAll()
            bump("tab hopping")
            blob.sitCenter(.grumpy, "sooo much tab hopping 😵‍💫 pick ONE thing for \(Rules.short(s.goal))", for: 5)
            return
        }

        let t = now.timeIntervalSince(since)
        // on a call → don't touch FaceTime/Discord
        if Rules.callApps.contains(ctx.bundleID) && CallDetect.micInUse() {
            if peekedID == id { peekedID = nil; blob.goHome() }
            return
        }
        if Self.debug { NSLog("blobby eval \(ctx.bundleID) host=\(ctx.host ?? "-") verdict=\(Rules.classify(ctx, session: s).kind) t=\(Int(t))") }
        if visitApproved == id { return }   // okayed for this visit
        if let k = Rules.pageKey(ctx), s.approvedPages?.contains(k) == true {   // okayed this exact page earlier in the lock-in
            if peekedID == id { peekedID = nil; pendingApproval = nil; blob.goHome() }
            return
        }
        if handleChat(ctx, s, id: id, pid: pid, now: now) { return }
        switch Rules.classify(ctx, session: s) {
        case .allowed:
            if peekedID == id { peekedID = nil; pendingApproval = nil; blob.goHome() }
            else if blob.mode == .home || blob.mode == .hidden { maybeCheer(s, now: now) }

        case .limited(let key):
            var u = usage[key, default: []]
            u.append(now)
            u.removeAll { now.timeIntervalSince($0) > 3600 }
            usage[key] = u
            let overBudget = u.count > Rules.limitedHourly
            let visit = key == "music" ? Rules.musicVisit : Rules.limitedVisit
            if t >= visit || overBudget {
                act(ctx, pid: pid, after: overBudget ? "that's your \(key) budget for the hour 🎧" : "back to it 🎶")
            } else if t >= visit - 5, peekedID != id {
                peekedID = id
                blob.peek(.curious, "5 more secs… 🎵", clickable: false)
            }

        case .warn(let grace, let line):
            if t >= grace {
                act(ctx, pid: pid, after: nil)
            } else {
                if peekedID != id {
                    peekedID = id
                    pendingApproval = ctx.host ?? ctx.bundleID
                    blob.peek(.curious, line, clickable: true)
                }
            }

        case .block(let line):
            if t >= Rules.blockGrace {
                act(ctx, pid: pid, after: nil)
            } else if peekedID != id {
                peekedID = id
                if ctx.isBrowser { pendingClose = ctx }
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
            // system PiP (Safari/TV) with nothing to close in a browser: quit the TV app if that's the source
            if pip?.owner == "PIPAgent", let tv = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TV").first {
                tv.terminate()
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
                    self.store.saveClosed(url: t.url, title: t.title)
                }
            }
        }, done: { [weak self] in
            guard let self else { return }
            self.acting = false
            self.sideBusy = false
            self.blob.say(.calm, pip != nil ? "no shows on the side 🙅 back to it" : "closed \(label) in the background 👀", for: 3)
        })
    }

    /// AI chat tabs: read what the chat is about (every ~20s, chat tabs only) and decide with plain word matching.
    /// Returns true if it handled this tick; false = unclear, fall back to the normal "tap me if yes" question.
    private func handleChat(_ ctx: Ctx, _ s: Session, id: String, pid: pid_t, now: Date) -> Bool {
        guard ctx.isBrowser, let host = ctx.host, Rules.matches(host, Topics.chatSites) else { return false }
        var context = s.contextWords ?? []
        if context.isEmpty, let titles = courseTitles?(), !titles.isEmpty {   // course titles may have loaded after you locked in
            context = Topics.contextWords(goal: s.goal, titles: titles)
            if !context.isEmpty { store.state.session?.contextWords = context }
        }
        let fromTitle = Topics.read(ctx.title ?? "", keywords: s.keywords, context: context)
        // refresh the page read at most every 20 seconds
        if !chatReading, chatRead?.id != id || now.timeIntervalSince(chatRead!.at) > 20 {
            chatReading = true
            bridge.pageText(ctx.bundleID) { [weak self] text, blocked in
                guard let self else { return }
                self.chatReading = false
                if let text {
                    self.chatRead = (id, Date(), Topics.read(text, keywords: s.keywords, context: context))
                    if self.store.chatHint?.contains("JavaScript") == true { self.store.chatHint = nil }
                } else {
                    self.chatRead = (id, Date(), fromTitle)
                    let app = ctx.bundleID == BrowserBridge.safari ? "Safari → Develop" : "Chrome → View → Developer"
                    let hint = "To let Blobby read chats, turn on \(app) → Allow JavaScript from Apple Events."
                    if blocked, self.store.chatHint != hint { self.store.chatHint = hint }
                }
            }
        }
        let result = fromTitle == .onTask ? .onTask : (chatRead?.id == id ? chatRead!.result : fromTitle)
        switch result {
        case .onTask:
            offTopicSince = nil
            if peekedID == id { peekedID = nil; pendingApproval = nil; blob.goHome() }
            return true
        case .offTopic(let word):
            // warn first; close only if you're still on it 15s later (tap the blob to keep it)
            if offTopicSince == nil {
                offTopicSince = now
                peekedID = id
                pendingApproval = host
                blob.peek(.curious, (word.isEmpty ? "that chat isn't about" : "that chat's about \(word), not") + " \(Rules.short(s.goal)) 👀", clickable: true)
            } else if now.timeIntervalSince(offTopicSince!) >= 15 {
                offTopicSince = nil
                act(ctx, pid: pid, after: nil)
            }
            return true
        case .unclear:
            offTopicSince = nil
            return false
        }
    }

    /// Blob walks over and closes the tab (or hides the app).
    /// Which open tabs are the one you left: the exact address, else the same page whose address changed
    /// since (Gmail's #inbox → #inbox/123, a redirect adding ?query), else the only tab on that site.
    nonisolated static func leftBehindTabs(_ urls: [String], url: String) -> [Int] {
        let exact = urls.indices.filter { urls[$0] == url }
        if !exact.isEmpty { return exact }
        func parts(_ u: String) -> (String, String)? {
            guard let c = URLComponents(string: u), let h = c.host?.lowercased() else { return nil }
            return (h.hasPrefix("www.") ? String(h.dropFirst(4)) : h, c.path)
        }
        guard let want = parts(url) else { return [] }
        let samePage = urls.indices.filter { parts(urls[$0]).map { $0 == want } ?? false }
        if !samePage.isEmpty { return samePage }
        let sameSite = urls.indices.filter { parts(urls[$0])?.0 == want.0 }
        return sameSite.count == 1 ? sameSite : []
    }

    private func closeLeftBehind(_ ctx: Ctx, quiet: Bool = false) {
        guard ctx.isBrowser, let url = ctx.url, let s = store.state.session, !s.isPaused else { return }
        if let k = Rules.pageKey(ctx), s.approvedPages?.contains(k) == true { return }   // you okayed it after all
        bridge.allTabs(ctx.bundleID) { [weak self] tabs in
            guard let self else { return }
            let match = Self.leftBehindTabs(tabs.map(\.url), url: url).map { tabs[$0] }
            guard !match.isEmpty else { return }   // you closed it yourself
            self.bridge.close(ctx.bundleID, tabs: match) { [weak self] n in
                guard let self, n > 0, self.store.state.session != nil else { return }
                self.store.saveClosed(url: url, title: ctx.title ?? "")
                if !quiet, !self.acting, !self.blob.isPeeking {
                    self.blob.say(.calm, "closed \(ctx.label) behind you 👋 it's in “closed for later”", for: 3)
                }
            }
        }
    }

    private func act(_ ctx: Ctx, pid: pid_t, after line: String?) {
        pendingClose = nil
        acting = true
        let now = Date()
        offenses.append(now)
        offenses.removeAll { now.timeIntervalSince($0) > 600 }
        let strikes = offenses.count
        bump(ctx.label)

        var target: NSPoint?
        if let r = WindowInfo.frontWindow(pid: pid) {
            target = ctx.isBrowser
                ? NSPoint(x: r.minX + min(240, r.width * 0.3), y: r.maxY - 18)   // the tab strip
                : NSPoint(x: r.midX, y: r.maxY - 14)                             // title bar
        }

        blob.grab(at: target, label: ctx.label, perform: { [weak self] in
            guard let self else { return }
            if ctx.isBrowser {
                self.bridge.closeTab(ctx.bundleID, ifHost: ctx.host) { closed in
                    // you switched tabs mid-grab: find that tab and close it anyway
                    if !closed { self.closeLeftBehind(ctx, quiet: true); return }
                    guard let url = ctx.url, self.store.state.session != nil else { return }
                    self.store.saveClosed(url: url, title: ctx.title ?? "")
                }
            } else if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                      let app = NSRunningApplication(processIdentifier: pid) {
                // music keeps playing in the background (just hidden); everything else off-task gets quit
                // (apps with unsaved work still ask to save first)
                if let id = app.bundleIdentifier, Rules.limitedApps[id] == "music" { app.hide() } else { app.terminate() }
            }
        }, done: { [weak self] in
            guard let self else { return }
            self.acting = false
            self.hostID = ""
            self.peekedID = nil
            let goal = GoalMatch.pick(self.store.goals, for: self.store.state.session?.goal)
            if strikes >= 3 {
                self.blob.sitCenter(.grumpy, "that's \(strikes) in 10 min 😤 " + Self.lockInLines.randomElement()!, for: 5)
            } else if strikes == 2, let goal, self.reminderDue() {
                self.blob.say(.calm, goal.reminder, for: 5)
            } else if let line {
                self.blob.say(.calm, line, for: 2.5)
            } else if ctx.isBrowser {
                self.blob.say(.calm, "saved it to “closed for later” 💗", for: 2.5)
            } else {
                self.blob.say(.calm, "closed \(ctx.label) 👋", for: 2.5)
            }
        })
    }

    /// "remember why: …" shows at most once an hour (lock-in start counts).
    private var lastReminder = Date.distantPast
    private func reminderDue() -> Bool {
        guard Date().timeIntervalSince(lastReminder) >= 3600 else { return false }
        lastReminder = Date()
        return true
    }

    /// On track and the blob is just chilling → occasionally say something nice.
    private func maybeCheer(_ s: Session, now: Date) {
        if now.timeIntervalSince(lastCheer) >= Self.cheerEvery {
            lastCheer = now
            // every so often, a goal instead of a generic cheer
            if let g = GoalMatch.pick(store.goals, for: s.goal), Int.random(in: 0..<3) == 0, reminderDue() {
                blob.say(.happy, g.reminder, for: 5)
            } else {
                blob.say(.happy, Self.cheers.randomElement()!, for: 4)
            }
        }
    }

    /// Once a day: "today: ask prof abt extra credit 💗" for things you scheduled for today.
    /// First time you're actually using the Mac each day (after 5am): open the goals check-in.
    private func morningCheck() {
        let cal = Calendar.current
        let now = Date()
        let dayKey = Calendar.current.startOfDay(for: now).timeIntervalSince1970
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
        let dayKey = Calendar.current.startOfDay(for: now).timeIntervalSince1970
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
        let water = waterToday == 0 ? "no water logged today 💧" : "💧 \(waterToday) \(waterToday == 1 ? "glass" : "glasses") of water today"
        guard left > 0 || !tomorrowNames.isEmpty else {
            if always || waterToday > 0 { blob.nudge("🌙 nothing left today · " + water, for: 60) }
            return
        }
        var parts: [String] = []
        if left > 0 { parts.append("\(left) left today") }
        if !tomorrowNames.isEmpty {
            parts.append("\(tomorrowNames.count) due tomorrow")
        }
        let msg = "🌙 " + parts.joined(separator: ", ") + " · " + water
        if store.state.session == nil {
            blob.nudge(msg + " · tap to plan", for: 60)
        } else {
            blob.say(.calm, msg, for: 20)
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
        let dayKey = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
        guard UserDefaults.standard.double(forKey: "announcedDay") != dayKey, !acting else { return }
        // let the morning check-in finish first (if it's happening today)
        if UserDefaults.standard.double(forKey: "morningStartedDay") == dayKey,
           UserDefaults.standard.double(forKey: "morningDoneDay") != dayKey { return }
        let due = store.state.tasks.filter { t in !t.done && t.planned.map { Calendar.current.isDateInToday($0) } == true }
        UserDefaults.standard.set(dayKey, forKey: "announcedDay")
        guard !due.isEmpty else { return }
        let list = due.prefix(2).map { Rules.short($0.text) }.joined(separator: " + ")
        let more = due.count > 2 ? " (+\(due.count - 2) more)" : ""
        if store.state.session == nil {
            blob.nudge("today: \(list)\(more) 💗", for: 60)
        } else {
            blob.say(.happy, "today: \(list)\(more) 💗", for: 15)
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

    private var funLabels: [String] = []
    private func noteDistraction(_ ctx: Ctx) {
        guard store.state.session == nil, let label = Rules.distractionLabel(ctx) else { return }
        let now = Date()
        // a short break (< 2 min) doesn't reset the clock
        if funSince == nil || now.timeIntervalSince(funLastSeen) > 120 { funSince = now; funLabels = [] }
        // everything this stretch went to, the one you're on now last
        let name = Rules.friendlyLabel(ctx)
        _ = label
        funLabels.removeAll { $0 == name }; funLabels.append(name)
        funLabel = funLabels.suffix(2).joined(separator: " + ")
        funLastSeen = now
        guard let since = funSince else { return }
        let spent = now.timeIntervalSince(since)
        guard spent >= Self.nudgeAfter, now.timeIntervalSince(lastNudge) >= Self.nudgeAfter else { return }
        lastNudge = now
        let today = store.todayTasks.first { !$0.done }?.text
        let later = (store.laterDue().first ?? store.backlog.first)?.text
        let ask = today.map { "lock in on \(Rules.short($0))?" }
            ?? later.map { "nothing on today, wanna pull in \(Rules.short($0))?" }
            ?? "wanna lock in?"
        blob.nudge("\(Int(spent / 60)) min on \(funLabel) 👀 " + ask, for: 12)
    }

    /// About once an hour while you're on the Mac: a little "drink water" from the blob.
    private var lastWater = Date()
    private var waterSeen = Date()   // last time you were actually at the Mac
    private static let waterEvery: TimeInterval = 60 * 60
    /// 3+ drifts in 10 min: no gentle reminders, just get back to it.
    private static let lockInLines = ["lock tf in", "LOCK IN. now.", "stop it. lock tf in", "nope. back to work. lock in",
                                      "I'm not playing. lock tf in", "seriously?? lock in"]
    private static let waterLines = ["sip of water? 💧", "hydration check 💧", "drink some water pls 💧",
                                     "water break 💧", "your brain wants water 💧"]
    private var waterAsking = false

    /// Glasses of water you tapped for today (resets when your day does).
    var waterToday: Int {
        let d = UserDefaults.standard
        return d.double(forKey: "waterDay") == Calendar.current.startOfDay(for: Date()).timeIntervalSince1970 ? d.integer(forKey: "waterCount") : 0
    }
    private func drankWater() {
        let d = UserDefaults.standard
        let n = waterToday + 1          // read before stamping the day, so a new day starts at 1
        d.set(Calendar.current.startOfDay(for: Date()).timeIntervalSince1970, forKey: "waterDay")
        d.set(n, forKey: "waterCount")
        store.bumpStats { $0.water = n }
    }

    /// Screen locked or asleep.
    private static func screenOn() -> Bool {
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return false }
        let info = CGSessionCopyCurrentDictionary() as? [String: Any]
        return info?["CGSSessionScreenIsLocked"] as? Bool != true
    }

    /// Sunday night (10pm to midnight): how this week went next to last week. Once a week, tap for the stats card.
    private func weeklyRecapCheck() {
        let now = Date()
        let cal = Calendar.current
        let hour = cal.component(.hour, from: now)
        guard cal.component(.weekday, from: now) == 1, hour >= 22 else { return }
        guard !acting, blob.mode == .home || blob.mode == .hidden else { return }
        if let s = store.state.session, !s.isPaused { return }   // locked in: wait till you're done
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        guard idle < 60, Self.screenOn() else { return }
        let keys = Week.keys(now: now), lastKeys = Week.keys(weeksBack: 1, now: now)
        let d = UserDefaults.standard
        guard d.string(forKey: "recap-week") != keys[0] else { return }
        // closed it within 5 secs earlier tonight: one more go at 11pm
        let replay = d.string(forKey: "recap-replay") == keys[0]
        if replay { guard hour >= 23 else { return } }
        d.set(keys[0], forKey: "recap-week")
        d.removeObject(forKey: "recap-replay")
        if replay { d.set(keys[0], forKey: "recap-replayed") }
        recapShownAt = now
        lastNudge = now
        blob.peek(.happy, Self.recapLine(store: store, keys: keys, lastKeys: lastKeys, waterToday: waterToday), clickable: true)
        blob.dismissOnClickAway = true
        recapAsking = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self, self.recapAsking else { return }
            self.recapAsking = false
            if self.blob.model.bubble?.contains("week") == true {
                if self.store.state.session == nil { self.blob.hide() } else { self.blob.goHome() }
            }
        }
    }

    /// "🎉 your week: 32h locked in (4h more than last week) · 41 drifts (12 fewer) · 💧 18 glasses"
    static func recapLine(store: Store, keys: [String], lastKeys: [String], waterToday: Int) -> String {
        let by = store.liveProgress().byDay ?? [:]
        let hours = keys.map { (by[$0] ?? 0) / 3600 }.reduce(0, +)
        let lastHours = lastKeys.map { (by[$0] ?? 0) / 3600 }.reduce(0, +)
        var days = keys.map { store.stats($0) }
        days[6].water = max(days[6].water, waterToday)
        let last = lastKeys.map { store.stats($0) }
        let drifts = days.map(\.drifts).reduce(0, +), lastDrifts = last.map(\.drifts).reduce(0, +)
        let water = days.map(\.water).reduce(0, +)
        func h(_ x: Double) -> String { x < 10 ? String(format: "%.1fh", x).replacingOccurrences(of: ".0h", with: "h") : "\(Int(x.rounded()))h" }
        var hoursPart = "\(h(hours)) locked in"
        let dh = hours - lastHours
        if lastHours > 0, abs(dh) >= 0.5 { hoursPart += " (\(h(abs(dh))) \(dh > 0 ? "more" : "less") than last week)" }
        var driftPart = "\(drifts) drift\(drifts == 1 ? "" : "s")"
        let dd = drifts - lastDrifts
        if lastDrifts > 0, dd != 0 { driftPart += " (\(abs(dd)) \(dd < 0 ? "fewer" : "more"))" }
        var parts = [hoursPart, driftPart]
        parts.append("💧 \(water) glass\(water == 1 ? "" : "es")")
        return "🎉 your week: " + parts.joined(separator: " · ")
    }

    private func waterCheck() {
        let now = Date()
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        let here = idle < 60 && Self.screenOn()
        // the hour only counts time you're at the Mac: asleep overnight / away 5+ min → start the hour over when you're back
        if now.timeIntervalSince(waterSeen) > 300 { lastWater = now }
        if here { waterSeen = now }
        guard here, now.timeIntervalSince(lastWater) >= Self.waterEvery, !acting, blob.mode == .home || blob.mode == .hidden else { return }
        lastWater = now
        waterAsking = true
        blob.peek(.happy, Self.waterLines.randomElement()!, clickable: true)
        blob.dismissOnClickAway = true
        // no tap for 2.5 min: let it go (and tuck the blob away again if you're not locked in)
        DispatchQueue.main.asyncAfter(deadline: .now() + 150) { [weak self] in
            guard let self, self.waterAsking else { return }
            self.waterAsking = false
            if self.blob.model.bubble?.contains("💧") == true {
                if self.store.state.session == nil { self.blob.hide() } else { self.blob.goHome() }
            }
        }
    }

    // MARK: Chrome's Gemini side panel

    private var panelBusy = false
    private var panelWarnedAt: Date?
    private var panelOkUntil: Date?

    /// Reads Chrome's Gemini side panel (needs Accessibility). Off-topic → warn, then close it 15s later.
    private func panelCheck(_ s: Session) {
        // only while Chrome is the app in front: that's the only time its side panel is in your face
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SidePanel.chrome else {
            SidePanel.release(); panelWarnedAt = nil; return
        }
        guard !panelBusy, !acting else { return }
        guard SidePanel.allowed else {
            SidePanel.askIfNeeded()
            let hint = "To let Blobby check Chrome's Gemini side panel, turn on Blobby in System Settings → Privacy & Security → Accessibility."
            if store.chatHint != hint { store.chatHint = hint }
            return
        }
        if let until = panelOkUntil, until > Date() { return }
        panelBusy = true
        SidePanel.read { [weak self] panels in
            guard let self else { return }
            self.panelBusy = false
            guard let s = self.store.state.session, !s.isPaused, !self.acting else { return }
            let off = panels.first { p in
                if case .offTopic = Topics.read(p.text, keywords: s.keywords, context: s.contextWords ?? []) { return true }
                return false
            }
            guard let off else { self.panelWarnedAt = nil; return }
            if let warned = self.panelWarnedAt, Date().timeIntervalSince(warned) >= 15 {
                self.panelWarnedAt = nil
                self.bump("gemini panel")
                if off.close != nil {
                    SidePanel.close(off)
                    self.blob.say(.calm, "closed the gemini panel 👋", for: 3)
                } else {
                    self.blob.say(.grumpy, "close that gemini panel pls 🙅", for: 5)
                }
            } else if self.panelWarnedAt == nil {
                self.panelWarnedAt = Date()
                self.pendingApproval = "gemini-panel"
                self.blob.peek(.curious, "that gemini chat isn't about \(Rules.short(s.goal)) 👀", clickable: true)
            }
        }
    }

    /// You clicked elsewhere while water / a nudge / chatter was up: you saw it, so get out of the way.
    private func clickedAway() {
        guard !acting else { return }
        waterAsking = false
        if recapAsking {   // the Sunday recap closed within 5 secs (barely read): show it again at 11pm, once
            recapAsking = false
            let d = UserDefaults.standard, week = Week.keys()[0]
            if Date().timeIntervalSince(recapShownAt) < 5, d.string(forKey: "recap-replayed") != week {
                d.removeObject(forKey: "recap-week")
                d.set(week, forKey: "recap-replay")
            }
        }
        if store.state.session == nil { blob.hide() } else { blob.goHome() }
    }

    private func blobTapped() {
        // tapped the Sunday recap: open the week's stats
        if recapAsking, blob.isPeeking {
            recapAsking = false
            blob.hide()
            onOpenStats?()
            return
        }
        // tapped the water reminder: count a glass
        if waterAsking, blob.isPeeking, blob.model.bubble?.contains("💧") == true {
            waterAsking = false
            drankWater()
            blob.say(.happy, "yay 💧 that's \(waterToday) today", for: 2.5)
            if store.state.session == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    if self?.store.state.session == nil, self?.blob.mode == .home { self?.blob.hide() }
                }
            }
            return
        }
        if store.state.session == nil {   // tapped a "wanna lock in?" nudge
            blob.hide()
            onNudgeTap?()
            return
        }
        pendingClose = nil   // tapped the warning (it's for your task): leave that tab alone
        if pendingApproval == "gemini-panel", blob.isPeeking {
            panelOkUntil = Date().addingTimeInterval(600)   // leave the panel alone for 10 minutes
            panelWarnedAt = nil
            pendingApproval = nil
            blob.say(.happy, "ok, this time 🫡", for: 2)
        } else if pendingApproval != nil, blob.isPeeking {
            visitApproved = hostID   // this visit…
            // …and this exact page / file / window for the rest of the lock-in (not inboxes or home pages)
            if let c = lastCtx, let k = Rules.pageKey(c), store.state.session?.approvedPages?.contains(k) != true {
                store.state.session?.approvedPages = (store.state.session?.approvedPages ?? []) + [k]
            }
            if driftCounted == hostID, let n = store.state.session?.stats.drifts, n > 0 {   // you said it's for your task: not a drift
                store.state.session?.stats.drifts = n - 1
                driftCounted = nil
                if let d = driftOpen {
                    store.bumpStats(d.since) {
                        $0.drifts = max(0, $0.drifts - 1)
                        var m = $0.distractions ?? [:]; m[d.label] = max(0, (m[d.label] ?? 1) - 1); if m[d.label] == 0 { m[d.label] = nil }; $0.distractions = m
                        var h = $0.driftHours ?? [:]; h[d.hour] = max(0, (h[d.hour] ?? 1) - 1); $0.driftHours = h
                    }
                    driftOpen = nil
                }
            }
            pendingApproval = nil
            peekedID = nil
            blob.say(.happy, "ok, this time 🫡", for: 2)
        } else if store.state.session?.isTimeUp == true {
            onTimeUp?()
            blob.goHome()
        }
    }
}
