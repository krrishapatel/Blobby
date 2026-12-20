import AppKit

/// What the user is looking at right now.
struct Ctx {
    var bundleID: String
    var appName: String
    var url: String?
    var title: String?
    var isBrowser: Bool

    var host: String? {
        guard let url, let h = URL(string: url)?.host?.lowercased() else { return nil }
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }
    var path: String { url.flatMap { URL(string: $0)?.path } ?? "" }
    var label: String { host ?? appName }
    /// URL (percent-decoded, so file paths like "BIO%202200" match) + tab/window title.
    var haystack: String {
        [url?.removingPercentEncoding ?? url, title].compactMap { $0 }.joined(separator: " ").lowercased()
    }
}

enum Verdict {
    case allowed
    /// Fine in short bursts (Spotify, Messages). Key groups the hourly budget.
    case limited(key: String)
    /// Gray zone: blob peeks and asks, closes after `grace` seconds unless you tap it.
    case warn(grace: Double, line: String)
    /// Never during a session. Closes after `Rules.blockGrace` seconds.
    case block(line: String)

    var kind: String {
        switch self {
        case .allowed: return "allowed"
        case .limited: return "limited"
        case .warn: return "warn"
        case .block: return "block"
        }
    }
}

enum Keywords {
    static let stop: Set<String> = [
        "studying", "study", "for", "my", "the", "exam", "exams", "final", "finals", "midterm", "test", "quiz",
        "on", "in", "to", "and", "of", "im", "am", "working", "work", "locked", "lock", "wanna", "want", "be",
        "doing", "review", "reviewing", "prep", "prepping", "homework", "stuff", "with", "this", "that", "get",
        "getting", "done", "finish", "finishing", "some", "all", "today", "now", "just", "really", "need", "have",
        "from", "about", "will", "gonna", "going", "into", "class", "course", "notes", "lecture", "lectures",
        "currently", "focus", "focusing", "session", "time", "hours", "hour", "min", "mins", "minutes", "until"
    ]

    /// "studying for my BIO 2200 exam" → ["bio 2200", "bio2200", "bio-2200", "2200"]
    static func extract(_ goal: String) -> [String] {
        var text = goal.lowercased()
        var out: [String] = []
        let re = try! NSRegularExpression(pattern: #"\b([a-z]{2,5})\s*-?\s*(\d{3,4})\b"#)
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let letters = ns.substring(with: m.range(at: 1)), digits = ns.substring(with: m.range(at: 2))
            out += ["\(letters) \(digits)", "\(letters)\(digits)", "\(letters)-\(digits)", digits]
        }
        text = re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: " ")
        let words = text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        for w in words where w.count >= 3 && !stop.contains(w) {
            out.append(w)
        }
        // two words that often get written as one: "web dev" → "webdev"
        for (a, b) in zip(words, words.dropFirst()) where !stop.contains(a) && !stop.contains(b) && a.count + b.count >= 5 {
            out.append(a + b)
        }
        if out.isEmpty {
            // Goal was only generic words ("exam", "homework") — use them rather than allowing nothing.
            let filler: Set<String> = ["for", "my", "the", "on", "in", "to", "and", "of", "im", "am", "a", "an", "be", "with", "this", "that", "some", "all", "just", "now", "today", "currently", "studying", "study", "working", "doing", "locked", "lock"]
            out = text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 3 && !filler.contains($0) }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0).inserted }
    }

    /// The spellings of a course code that all mean the same thing: "bio 2200" → bio 2200, bio2200, bio-2200, 2200.
    static func variants(_ k: String) -> [String] {
        let parts = k.split(separator: " ")
        guard parts.count == 2, parts[0].allSatisfy(\.isLetter), parts[1].allSatisfy(\.isNumber) else { return [k] }
        return [k, "\(parts[0])\(parts[1])", "\(parts[0])-\(parts[1])", String(parts[1])]
    }
    /// What the bar shows: one chip per course instead of all its spellings.
    static func display(_ keywords: [String]) -> [String] {
        let hidden = Set(keywords.flatMap { variants($0).dropFirst() })
        return keywords.filter { !hidden.contains($0) }
    }

    /// Whole-word match so "cis" doesn't fire on "decision".
    static func firstMatch(in haystack: String, _ keywords: [String]) -> String? {
        for k in keywords {
            let escaped = NSRegularExpression.escapedPattern(for: k)
            if haystack.range(of: "(?<![a-z0-9])\(escaped)(?![a-z0-9])", options: .regularExpression) != nil { return k }
        }
        return nil
    }
}

enum Rules {
    static let blockGrace: Double = 4
    static let leftBehindDelay: Double = 4    // switched away from a tab about to close: closes this long after
    static let limitedVisit: Double = 15     // seconds per visit
    static let longSleep: Double = 4 * 60 * 60   // asleep this long ends the lock-in instead of resuming it

    /// true when a 5am passed between the two times
    static func crossed5AM(from a: Date, to b: Date) -> Bool {
        guard b > a else { return false }
        let cal = Calendar.current
        var five = cal.date(bySettingHour: 5, minute: 0, second: 0, of: a)!
        if five <= a { five = cal.date(byAdding: .day, value: 1, to: five)! }
        return five <= b
    }

    /// the most recent 5am at or before this time
    static func last5AM(_ now: Date) -> Date {
        let cal = Calendar.current
        let five = cal.date(bySettingHour: 5, minute: 0, second: 0, of: now)!
        return five <= now ? five : cal.date(byAdding: .day, value: -1, to: five)!
    }

    static func sleptThrough(from a: Date, to b: Date) -> Bool {
        b.timeIntervalSince(a) >= longSleep || crossed5AM(from: a, to: b)
    }
    static let musicVisit: Double = 20       // Spotify/Music: a few more secs to pick a song
    static let limitedHourly = 90            // seconds per rolling hour

    static let hardBlock = [
        "instagram.com", "tiktok.com", "x.com", "twitter.com", "facebook.com", "reddit.com", "netflix.com",
        "hulu.com", "disneyplus.com", "max.com", "twitch.tv", "pinterest.com", "snapchat.com", "threads.net",
        "tumblr.com", "amazon.com", "shein.com", "temu.com", "sephora.com", "9gag.com", "buzzfeed.com", "bereal.com",
        "primevideo.com", "peacocktv.com", "paramountplus.com", "crunchyroll.com", "tubitv.com", "pluto.tv",
        "hbomax.com", "hotstar.com", "zee5.com", "kissasian.com", "dramacool.com",
        "discord.com", "discord.gg", "discordapp.com"
    ]
    /// Your own extra blocked sites, one per line in ~/Library/Application Support/Blobby/blocked.txt
    /// (kept on your Mac, not in the code).
    static let extraBlocked: [String] = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Blobby/blocked.txt")
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        return text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }()

    static let jobs = [
        "linkedin.com", "joinhandshake.com", "indeed.com", "glassdoor.com", "wellfound.com", "levels.fyi",
        "simplify.jobs", "greenhouse.io", "lever.co", "myworkdayjobs.com", "workday.com", "ziprecruiter.com",
        "otta.com", "welcometothejungle.com", "jobright.ai", "ashbyhq.com", "teamblind.com"
    ]
    static let interviewPrep = [
        "leetcode.com", "neetcode.io", "hackerrank.com", "codesignal.com", "pramp.com", "interviewing.io",
        "techinterviewhandbook.org", "algoexpert.io", "bigtechinterviews.com", "exponent.com", "tryexponent.com"
    ]
    /// "interview prep", "job apps", "applying to internships"… → job sites + prep sites are on-task.
    static func isCareerGoal(_ goal: String) -> Bool {
        let g = goal.lowercased()
        return ["interview", "job", "recruit", "career", "internship", "apply", "applying", "application", "resume", "networking", "coffee chat", "leetcode"]
            .contains { g.contains($0) }
    }

    static let limitedWeb = ["open.spotify.com", "music.apple.com", "soundcloud.com", "music.youtube.com"]
    /// Always fine, whatever you're locked in on.
    static let workTools = [
        "docs.google.com", "drive.google.com", "notion.so", "overleaf.com", "wolframalpha.com", "desmos.com",
        "quizlet.com", "meet.google.com", "zoom.us", "teams.microsoft.com", "webex.com"
    ]
    /// Fine for coding / project / interview-prep sessions; for exam or class sessions you get asked.
    static let codingSites = [
        "github.com", "gitlab.com", "stackoverflow.com", "stackexchange.com", "localhost", "127.0.0.1",
        "postgresql.org", "w3schools.com", "geeksforgeeks.org", "developer.mozilla.org", "colab.research.google.com",
        "leetcode.com", "neetcode.io"
    ]
    static let email = ["mail.google.com", "outlook.live.com", "outlook.office.com", "outlook.office365.com", "mail.yahoo.com", "icloud.com"]
    static let video = ["youtube.com", "youtu.be"]
    /// Shows and movies: closed even as a background tab, since they can play on the side.
    static let streaming = ["netflix.com", "hulu.com", "disneyplus.com", "max.com", "hbomax.com", "twitch.tv", "primevideo.com",
                            "peacocktv.com", "paramountplus.com", "crunchyroll.com", "tubitv.com", "pluto.tv", "hotstar.com",
                            "zee5.com", "kissasian.com", "dramacool.com"]
    static let searchAndAI = ["google.com", "bing.com", "duckduckgo.com", "chatgpt.com", "claude.ai", "perplexity.ai", "gemini.google.com"]

    static let limitedApps: [String: String] = [
        "com.spotify.client": "music", "com.apple.Music": "music",
        "com.apple.MobileSMS": "messages", "net.whatsapp.WhatsApp": "messages",
        "ru.keepcoder.Telegram": "messages"
    ]
    /// Clearly not for school or work: closed with no "tap me if yes".
    static let blockApps: Set<String> = [
        "com.hnc.Discord", "com.apple.TV", "com.valvesoftware.steam", "com.apple.Photos", "com.apple.FaceTime",
        "com.apple.findmy", "com.apple.PhotoBooth", "com.apple.Maps", "com.apple.weather", "com.apple.AppStore",
        "com.apple.Home", "com.apple.Chess", "com.apple.games", "com.apple.GenerativePlaygroundApp",
        "com.netflix.Netflix", "com.amazon.aiv.AIVApp", "tv.twitch.studio", "com.roblox.RobloxPlayer",
        "com.mojang.minecraftlauncher", "com.epicgames.EpicGamesLauncher", "net.battle.app",
        "com.riotgames.LeagueofLegends.LeagueClient", "com.riotgames.RiotGames.RiotClient"
    ]
    /// Call apps: left alone while you're on a call (mic in use).
    static let callApps: Set<String> = ["com.apple.FaceTime"]
    /// Plain study/work apps that never get questioned.
    static let studyApps: Set<String> = [
        "com.apple.finder", "com.apple.Preview", "com.apple.Notes", "com.apple.TextEdit", "com.apple.iCal",
        "com.apple.reminders", "com.apple.iBooksX", "com.apple.calculator", "com.apple.Dictionary", "com.apple.ActivityMonitor",
        "com.microsoft.Word", "com.microsoft.Excel", "com.microsoft.Powerpoint", "com.microsoft.onenote.mac",
        "md.obsidian", "notion.id", "us.zoom.xos", "com.microsoft.teams2", "com.cisco.webexmeetingsapp", "Cisco-Systems.Spark",
        "com.adobe.Reader", "net.sourceforge.skim-app.skim", "com.respondus.LockDownBrowser",
        // terminals: nobody gets distracted in a terminal
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty",
        "org.alacritty", "co.zeit.hyper", "com.github.wez.wezterm"
    ]
    /// Class sites that are fine during exam/class/homework sessions.
    static let schoolSites = ["edstem.org", "gradescope.com", "piazza.com", "brightspace.com", "blackboard.com",
                              "moodle.org", "kami.app", "notability.com", "goodnotes.com", "wolframalpha.com"]
    /// AI chat apps: like ChatGPT/Claude in the browser, you get asked; tap the blob if it's for your task.
    static let aiApps: Set<String> = ["com.anthropic.claudefordesktop", "com.openai.chat", "com.google.GeminiMacOS", "ai.perplexity.mac"]
    static let conditionalApps: Set<String> = [
        "com.apple.mail", "com.microsoft.Outlook", "com.readdle.smartemail-Mac", "com.superhuman.electron",
        "com.tinyspeck.slackmacgap"
    ]
    static let ignoredApps: Set<String> = [
        "com.apple.loginwindow", "com.apple.dock", "com.apple.systemuiserver", "com.apple.controlcenter",
        "com.apple.notificationcenterui", "com.apple.Spotlight", "com.apple.SecurityAgent",
        "com.apple.UserNotificationCenter", "com.apple.ScreenSaver.Engine", "com.apple.systempreferences"
    ]

    /// True if the page names a course code and none of them is the one in your session goal.
    static func otherCourse(_ haystack: String, _ s: Session) -> Bool {
        let mine = Set(Keywords.extract(s.goal).filter { $0.contains(" ") })   // "bio 2200"
        guard !mine.isEmpty else { return false }                              // no course in the goal → any class is fine
        let re = try! NSRegularExpression(pattern: #"\b([a-z]{2,5})[ _-]?(\d{3,4})\b"#)
        let ns = haystack as NSString
        let found = re.matches(in: haystack, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)) + " " + ns.substring(with: $0.range(at: 2)) }
        return !found.isEmpty && mine.isDisjoint(with: found)
    }

    /// A PDF or a course-files link.
    static func isDoc(_ c: Ctx) -> Bool {
        let u = (c.url?.removingPercentEncoding ?? c.url ?? "").lowercased()
        let t = (c.title ?? "").lowercased()
        return u.contains(".pdf") || t.hasSuffix(".pdf") || c.path.lowercased().contains("/files/")
    }
    /// Class / exam / homework lock-in + a PDF (even "download (3).pdf"): fine, unless it's clearly another class's.
    static func schoolDoc(_ c: Ctx, _ s: Session) -> Bool {
        GoalMatch.kinds(s.goal).contains(.school) && isDoc(c) && !otherCourse(c.haystack, s)
    }

    /// What a "yes, it's for my task" sticks to for the rest of the lock-in: this exact page, file or window.
    /// nil for inboxes, home pages and new chats: there a yes only lasts until you leave.
    static func pageKey(_ c: Ctx) -> String? {
        if !c.isBrowser {
            // mail apps (the main window is the inbox) and AI apps: a yes is just for this visit
            guard !conditionalApps.contains(c.bundleID), !aiApps.contains(c.bundleID),
                  let t = c.title?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
            return c.bundleID + "|" + t
        }
        guard let url = c.url, var comps = URLComponents(string: url) else { return nil }
        let host = c.host ?? ""
        let frag = comps.fragment ?? ""
        // AI chats: just this visit (a chat that's really about your task gets read and allowed anyway)
        if !matches(host, email), matches(host, Topics.chatSites) || matches(host, searchAndAI) { return nil }
        if matches(host, email) {
            // only an opened email (a long id in the link), never the inbox or a folder
            let parts = (comps.path + "/" + frag).split(whereSeparator: { "/#?&=".contains($0) })
            let opened = parts.contains { $0.count >= 16 && $0.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } }
            return opened ? host + comps.path + "#" + frag : nil
        }
        let general: Set<String> = ["", "/", "/new", "/home", "/feed", "/app", "/chat", "/inbox", "/explore", "/search"]
        if general.contains(comps.path.lowercased()) && (comps.path != "/search" || comps.queryItems?.isEmpty != false) { return nil }
        comps.fragment = nil
        comps.queryItems = comps.queryItems?.filter { $0.name != "t" && !$0.name.hasPrefix("utm_") }
        if comps.queryItems?.isEmpty == true { comps.queryItems = nil }
        return host + comps.path + (comps.query.map { "?" + $0 } ?? "")
    }

    /// Meetings in the browser (Google Meet, Teams/Zoom/Webex web).
    static let meetingHosts = ["meet.google.com", "teams.microsoft.com", "teams.live.com", "zoom.us", "webex.com", "whereby.com"]
    static func isMeetingTab(_ url: String) -> Bool {
        guard let u = URL(string: url), let host = u.host?.lowercased() else { return false }
        // class recordings (zoom.us/rec/…, webex recordingservice) aren't live calls
        let path = u.path.lowercased()
        if path.hasPrefix("/rec/") || path.contains("recording") { return false }
        return matches(host, meetingHosts)
    }

    static func matches(_ host: String, _ list: [String]) -> Bool {
        list.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    static func short(_ goal: String) -> String { goal.count > 28 ? String(goal.prefix(26)) + "…" : goal }

    /// Pages where closing by mistake would really hurt (a test, an interview, an application, a form):
    /// the "is this for…?" question waits 20s instead of 15 before closing.
    static func seemsSerious(_ c: Ctx) -> Bool {
        if let h = c.host, matches(h, interviewPrep) || h == "docs.google.com" && c.path.hasPrefix("/forms") || matches(h, ["forms.gle", "typeform.com", "jotform.com"]) { return true }
        let words = ["test", "exam", "quiz", "assessment", "interview", "application", "apply", "submission", "midterm", "final"]
        let parts = c.haystack.split(whereSeparator: { !$0.isLetter })
        return parts.contains { words.contains(String($0)) }
    }

    static func classify(_ c: Ctx, session s: Session) -> Verdict {
        let v = baseVerdict(c, session: s)
        if case .warn(let grace, let line) = v, grace < 20, seemsSerious(c) { return .warn(grace: 20, line: line) }
        return v
    }

    private static func baseVerdict(_ c: Ctx, session s: Session) -> Verdict {
        if c.bundleID == Bundle.main.bundleIdentifier || ignoredApps.contains(c.bundleID) || c.bundleID.isEmpty { return .allowed }
        let goal = short(s.goal)
        let keywordHit = Keywords.firstMatch(in: c.haystack, s.keywords) != nil

        guard c.isBrowser else {
            if s.approvedHosts.contains(c.bundleID) { return .allowed }   // you tapped "it's for my task"
            if let key = limitedApps[c.bundleID] { return keywordHit ? .allowed : .limited(key: key) }
            if blockApps.contains(c.bundleID) { return .block(line: "\(c.appName)?? not during \(goal) 🙅") }
            if aiApps.contains(c.bundleID) {
                return keywordHit ? .allowed : .warn(grace: 15, line: "is \(c.appName) for \(goal)?")
            }
            if conditionalApps.contains(c.bundleID) {
                return keywordHit ? .allowed : .warn(grace: 12, line: "📭 is this about \(goal)?")
            }
            if studyApps.contains(c.bundleID) || c.bundleID.hasPrefix("com.apple.iWork.") { return .allowed }
            // anything else (an IDE, a notes app you don't usually study in…) gets asked about
            return keywordHit ? .allowed : .warn(grace: 15, line: "is \(c.appName) for \(goal)?")
        }

        guard let url = c.url, !url.isEmpty, let host = c.host,
              !url.hasPrefix("chrome://"), !url.hasPrefix("about:"), !url.hasPrefix("favorites:")
        else {
            // new tab, settings, file:// with no host…
            if let url = c.url, url.hasPrefix("file://") {
                if schoolDoc(c, s) { return .allowed }
                return keywordHit ? .allowed : .warn(grace: 15, line: "is this file for \(goal)?")
            }
            return .allowed
        }

        if matches(host, hardBlock + extraBlocked) { return .block(line: "\(host)?? nope, not during \(goal) 🙅") }
        if matches(host, ["youtube.com"]), c.path.hasPrefix("/shorts") { return .block(line: "shorts?? absolutely not 🙅") }
        if matches(host, jobs) {
            return isCareerGoal(s.goal) ? .allowed : .block(line: "job hunting can wait ✋ back to \(goal)")
        }
        if isCareerGoal(s.goal), matches(host, interviewPrep) { return .allowed }
        if s.approvedHosts.contains(host) { return .allowed }
        if keywordHit { return .allowed }
        if schoolDoc(c, s) { return .allowed }
        if matches(host, limitedWeb) { return .limited(key: "music") }
        if matches(host, workTools) { return .allowed }
        if matches(host, codingSites) {
            let k = GoalMatch.kinds(s.goal)
            let codingSession = !k.isDisjoint(with: [.build, .career, .learning]) && !k.contains(.school)
            if codingSession || isCareerGoal(s.goal) { return .allowed }
            return .warn(grace: 15, line: "is \(host) for \(goal)?")
        }
        // exam / class / homework sessions: class sites are fine without having to mention the course
        // …unless the page is clearly for a *different* course than the one you're locked in on
        if GoalMatch.kinds(s.goal).contains(.school)
            && (matches(host, schoolSites) || host.contains("canvas") || host.hasSuffix("instructure.com"))
            && !otherCourse(c.haystack, s) {
            return .allowed
        }
        if host.contains("canvas") || host.hasSuffix("instructure.com") {
            if ["", "/", "/calendar"].contains(c.path) { return .allowed }
            return .warn(grace: 15, line: "different class? or is it for \(goal)?")
        }
        if matches(host, email) { return .warn(grace: 12, line: "📭 not about \(goal)? closing soon") }
        if matches(host, video) { return .warn(grace: 15, line: "is this video for \(goal)?") }
        if matches(host, searchAndAI) { return .warn(grace: 15, line: "quick search ok… is it for \(goal)?") }
        return .warn(grace: 15, line: "is \(host) for \(goal)?")
    }

    /// Feed/TV-type stuff worth a "wanna lock in?" nudge when you're NOT in a session.
    static let tvApps: Set<String> = ["com.apple.TV", "com.netflix.Netflix", "tv.twitch.studio", "com.valvesoftware.steam", "com.hnc.Discord"]
    /// A short, plain name for where you went: "shows" for anything streaming, "youtube", "discord", "gmail", or the app's name.
    static func friendlyLabel(_ c: Ctx) -> String {
        guard c.isBrowser, let h = c.host else { return c.appName.lowercased() }
        let showy = ["watch", "movie", "anime", "drama", "stream", "series", "episode"]
        if matches(h, streaming + extraBlocked) || showy.contains(where: { h.contains($0) }) { return "shows" }
        if matches(h, video) { return "youtube" }
        if h == "mail.google.com" { return "gmail" }
        var parts = h.split(separator: ".").map(String.init)
        if parts.count >= 2 { parts.removeLast() }   // drop ".com"
        return parts.last ?? h
    }

    static func distractionLabel(_ c: Ctx) -> String? {
        if c.isBrowser {
            guard let host = c.host else { return nil }
            if matches(host, hardBlock + extraBlocked) || matches(host, video) { return host }
            return nil
        }
        return tvApps.contains(c.bundleID) || blockApps.contains(c.bundleID) ? c.appName : nil
    }

    /// For background tabs during a lock-in: blocked sites always go; video sites go when a video is floating
    /// in picture-in-picture (unless the tab mentions your task, like a lecture).
    static func closeInBackground(_ c: Ctx, session s: Session, pipShowing: Bool) -> Bool {
        guard let host = c.host else { return false }
        // Background tabs are left alone (job sites, Discord, feeds…) unless they're a show you could be watching.
        if case .block = classify(c, session: s), matches(host, streaming + extraBlocked) { return true }
        guard pipShowing, Keywords.firstMatch(in: c.haystack, s.keywords) == nil, !s.approvedHosts.contains(host) else { return false }
        if matches(host, video + streaming + extraBlocked) { return true }
        // unknown streaming sites: off-topic tabs that look like a show/movie page
        if case .warn = classify(c, session: s) {
            let streamy = ["watch", "episode", "season", "movie", "series", "stream", "/ep-", "/ep/", "drama", "anime"]
            return streamy.contains { c.haystack.contains($0) }
        }
        return false
    }

    static let readingApps: Set<String> = ["com.apple.Preview", "com.adobe.Reader", "com.apple.iBooksX", "us.zoom.xos", "net.sourceforge.skim-app.skim"]

    /// Reading a PDF / watching lecture → longer idle allowance before "are you on your phone?"
    static func isReading(_ c: Ctx?) -> Bool {
        guard let c else { return false }
        if readingApps.contains(c.bundleID) { return true }
        let h = c.haystack
        return h.contains(".pdf") || h.contains("panopto") || h.contains("zoom.us") || h.contains("youtube.com/watch")
            || h.contains("lecture") || h.contains("/files/")
    }
}

enum SelfTest {
    static func run() {
        let s = Session(goal: "studying for my BIO 2200 exam", keywords: Keywords.extract("studying for my BIO 2200 exam"), start: Date())
        print("keywords:", s.keywords)
        let generic = Keywords.extract("exam")
        if generic != ["exam"] { print("  FAIL generic goal keywords", generic) } else { print("  ok   generic goal → [exam]") }
        func web(_ url: String, _ title: String) -> Ctx { Ctx(bundleID: "com.google.Chrome", appName: "Chrome", url: url, title: title, isBrowser: true) }
        func app(_ id: String, _ title: String? = nil) -> Ctx { Ctx(bundleID: id, appName: id, url: nil, title: title, isBrowser: false) }
        let cases: [(String, Ctx, String)] = [
            ("instagram", web("https://www.instagram.com/", "Instagram"), "block"),
            ("canvas 2200", web("https://canvas.example.edu/courses/1812345/assignments", "Assignments: BIO 2200 Fall 2026"), "allowed"),
            ("canvas other class", web("https://canvas.example.edu/courses/1800000", "BIO 1050: Home"), "warn"),
            ("canvas dashboard", web("https://canvas.example.edu/", "Dashboard"), "allowed"),
            ("gmail 2200 TA", web("https://mail.google.com/mail/u/0/#inbox/abc", "BIO 2200 office hours moved - Inbox"), "allowed"),
            ("gmail random", web("https://mail.google.com/mail/u/0/#inbox", "Inbox (3,201)"), "warn"),
            ("linkedin jobs", web("https://www.linkedin.com/jobs/", "Jobs | LinkedIn"), "block"),
            ("linkedin w/ 2200 still blocked", web("https://www.linkedin.com/feed", "BIO 2200 TA post"), "block"),
            ("yt shorts", web("https://www.youtube.com/shorts/xyz", "Shorts"), "block"),
            ("yt lecture 2200", web("https://www.youtube.com/watch?v=1", "BIO 2200 Lecture 12 - Cell Signaling"), "allowed"),
            ("google search", web("https://www.google.com/search?q=enzyme+kinetics", "enzyme kinetics - Google Search"), "warn"),
            ("google docs", web("https://docs.google.com/document/d/1", "Study guide"), "allowed"),
            ("local pdf", web("file:///Users/me/Downloads/BIO%202200/hw4.pdf", "hw4.pdf"), "allowed"),
            ("spotify web", web("https://open.spotify.com/", "Spotify"), "limited"),
            ("new tab", web("chrome://newtab/", "New Tab"), "allowed"),
            ("spotify app", app("com.spotify.client"), "limited"),
            ("vscode (asked)", app("com.microsoft.VSCode"), "warn"),
            ("preview", app("com.apple.Preview"), "allowed"),
            ("unknown app (asked)", app("com.example.someapp"), "warn"),
            ("discord", app("com.hnc.Discord"), "block"),
            ("find my", app("com.apple.findmy"), "block"),
            ("mail app", app("com.apple.mail"), "warn"),
            ("decision ≠ cis", web("https://example.com/decision", "decision trees"), "warn"),
        ]
        var fails = 0
        for (name, ctx, want) in cases {
            let got = Rules.classify(ctx, session: s).kind
            let ok = got == want
            if !ok { fails += 1 }
            print(ok ? "  ok  " : "  FAIL", name, "→", got, ok ? "" : "(want \(want))")
        }
        let now = Date()
        if let p = Commands.parseLockIn("lock in on BIO 2200 exam for 90m", now: now) {
            let ok = p.goal == "BIO 2200 exam" && abs((p.end?.timeIntervalSince(now) ?? 0) - 5400) < 1
            if !ok { fails += 1 }
            print(ok ? "  ok  " : "  FAIL", "parse for 90m →", p.goal, p.end as Any)
        } else { fails += 1; print("  FAIL parse for 90m") }
        if let p = Commands.parseLockIn("lock in on cover letter until 6pm", now: now) {
            let h = Calendar.current.component(.hour, from: p.end ?? now)
            let ok = p.goal == "cover letter" && h == 18
            if !ok { fails += 1 }
            print(ok ? "  ok  " : "  FAIL", "parse until 6pm →", p.goal, p.end as Any)
        } else { fails += 1; print("  FAIL parse until") }
        // a warned tab you switched away from is still found after its address changed
        do {
            let open = ["https://mail.google.com/mail/u/1/#inbox/FMfcg", "https://www.reddit.com/?solution=abc&js=1", "https://docs.google.com/doc/1"]
            let a = Engine.leftBehindTabs(open, url: "https://mail.google.com/mail/u/1/#inbox") == [0]
            let b = Engine.leftBehindTabs(open, url: "https://www.reddit.com/") == [1]
            let c = Engine.leftBehindTabs(open + ["https://docs.google.com/doc/2"], url: "https://docs.google.com/doc/9").isEmpty   // two docs: not sure which → leave both
            let ok = a && b && c
            if !ok { fails += 1 }
            print(ok ? "  ok  " : "  FAIL", "left-behind tab match →", a, b, c)
        }
        // lock-ins end at 5am or after 4+ hours asleep
        do {
            let cal = Calendar.current
            func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(bySettingHour: h, minute: m, second: 0, of: cal.date(byAdding: .day, value: d, to: Date())!)! }
            let a = Rules.sleptThrough(from: at(0, 1), to: at(0, 5, 30))      // 1am → 5:30am: past 5
            let b = !Rules.sleptThrough(from: at(0, 22), to: at(0, 23, 30))   // 1.5h nap at night: resume
            let c = Rules.sleptThrough(from: at(0, 13), to: at(0, 17, 30))    // 4.5h asleep: end
            let d = !Rules.sleptThrough(from: at(0, 6), to: at(0, 8))         // after 5am, short: resume
            let e = Rules.crossed5AM(from: at(-1, 23), to: at(0, 5, 1))
            let f = Rules.last5AM(at(0, 3)) == at(-1, 5) && Rules.last5AM(at(0, 9)) == at(0, 5)   // closed tabs clear at 5am
            let ok = a && b && c && d && e && f
            if !ok { fails += 1 }
            print(ok ? "  ok  " : "  FAIL", "5am / 4h sleep reset →", a, b, c, d, e, f)
        }
        // paper-type goals get a longer "phone down?" wait
        for (g, want) in [("bio worksheet 3", true), ("3360 pset", true), ("flashcards for exam", true), ("chem textbook ch 4", true), ("essay draft", false), ("cover letter", false)] {
            let ok = Engine.isPaperGoal(g) == want
            if !ok { fails += 1 }
            print(ok ? "  ok  " : "  FAIL", "paper goal →", g, want)
        }
        // until done: the same lecture even if the link has a #fragment or a start time; a different lecture isn't
        for (a, b, want) in [
            ("https://school.hosted.panopto.com/Panopto/Pages/Viewer.aspx?id=abc", "https://school.hosted.panopto.com/Panopto/Pages/Viewer.aspx?id=abc&start=812#x", true),
            ("https://school.hosted.panopto.com/Panopto/Pages/Viewer.aspx?id=abc", "https://school.hosted.panopto.com/Panopto/Pages/Viewer.aspx?id=def", false),
            ("https://www.youtube.com/watch?v=q1", "https://www.youtube.com/watch?t=95&v=q1", true)] {
            let ok = Engine.sameThing(a, b) == want
            if !ok { fails += 1 }
            print(ok ? "  ok  " : "  FAIL", "same lecture →", b, want)
        }
        do {
            var u = Session(goal: "3360 lecture 14", keywords: [], start: now.addingTimeInterval(-600))
            u.untilDone = true; u.videoPos = 1800; u.videoLen = 3600
            let ok = u.progress == 0.5 && GoalsBarView.clock(u, now: now).hasSuffix("· 50%") && u.end == nil
            if !ok { fails += 1 }
            print(ok ? "  ok  " : "  FAIL", "until done shows count-up + % →", GoalsBarView.clock(u, now: now))
        }
        let prep = Session(goal: "interview prep", keywords: Keywords.extract("interview prep"), start: Date())
        for (name, ctx, want) in [
            ("interview prep: linkedin", web("https://www.linkedin.com/jobs/", "Jobs | LinkedIn"), "allowed"),
            ("interview prep: leetcode", web("https://leetcode.com/problems/two-sum/", "Two Sum - LeetCode"), "allowed"),
            ("interview prep: instagram", web("https://www.instagram.com/", "Instagram"), "block"),
        ] {
            let got = Rules.classify(ctx, session: prep).kind
            if got != want { fails += 1 }
            print(got == want ? "  ok  " : "  FAIL", name, "→", got)
        }
        // Canvas / Ed parsing (sample payloads shaped like the real APIs)
        func j(_ t: String) -> Any { try! JSONSerialization.jsonObject(with: Data(t.utf8)) }
        func check(_ name: String, _ ok: Bool) { if !ok { fails += 1 }; print(ok ? "  ok  " : "  FAIL", name) }
        check("closed-for-later names", GoalsBarView.laterTitle(LaterItem(url: "https://www.linkedin.com/notifications/", title: "")) == "LinkedIn"
              && GoalsBarView.laterTitle(LaterItem(url: "https://example.com/tv/x", title: "Watch Episode 3 Online Free | ShowSite")) == "ShowSite"
              && GoalsBarView.laterTitle(LaterItem(url: "https://news.ycombinator.com/item", title: "Hacker News")) == "Ycombinator")
        var fd = DayStats(); fd.focusHours = [14: 3600, 15: 3000, 21: 900]
        check("focus best window", StatsCard.focusWindow([fd]) == "2pm–4pm" && StatsCard.focusWindow([DayStats()]) == nil)
        check("meeting tabs", Rules.isMeetingTab("https://meet.google.com/abc-defg-hij") && Rules.isMeetingTab("https://us02web.zoom.us/wc/123")
              && Rules.isMeetingTab("https://teams.microsoft.com/v2/") && !Rules.isMeetingTab("https://www.google.com/search?q=meet")
              && !Rules.isMeetingTab("https://school.zoom.us/rec/play/abc") && !Rules.isMeetingTab("https://x.webex.com/recordingservice/sites/x/recording/1"))
        let fixedNow = ISO.parse("2026-11-28T18:00:00Z")!
        let names = [42: "BIO 2200"]
        let todo = CanvasAPI.parseTodo(j(#"[{"type":"submitting","course_id":42,"html_url":"https://canvas.example.edu/courses/42/assignments/7","assignment":{"id":7,"name":"Homework 6","due_at":"2026-12-01T04:59:00Z","html_url":"https://canvas.example.edu/x"}}]"#), names, now: fixedNow)
        check("canvas todo → BIO 2200: Homework 6", todo.first?.todayText == "BIO 2200: Homework 6" && todo.first?.overdue == false)
        let missing = CanvasAPI.parseMissing(j(#"[{"id":8,"name":"Lab 3","due_at":"2026-11-25T04:59:00Z","course_id":42},{"id":9,"name":"Ancient","due_at":"2026-09-01T04:59:00Z","course_id":42}]"#), names, now: fixedNow)
        check("canvas missing keeps recent, drops old", missing.map(\.title) == ["Lab 3"] && missing[0].overdue)
        let ann = CanvasAPI.parseAnnouncements(j(#"[{"id":1,"title":"Exam room","context_code":"course_42","read_state":"unread","posted_at":"2026-11-27T10:00:00Z"},{"id":2,"title":"Old","context_code":"course_42","read_state":"read"}]"#), names)
        check("canvas announcements: unread only", ann.map(\.title) == ["Exam room"] && ann[0].course == "BIO 2200")
        let ed = EdAPI.parseThreads(j(#"[{"id":5,"type":"announcement","title":"HW6 clarification","is_seen":false,"created_at":"2026-11-27T09:12:44.913164+11:00"},{"id":6,"type":"question","title":"q","is_seen":false},{"id":7,"type":"announcement","title":"seen","is_seen":true}]"#) as! [[String: Any]], courseID: 99, course: "BIO 2200", region: "us", now: fixedNow)
        check("ed: unseen announcements only", ed.map(\.title) == ["HW6 clarification"] && ed[0].url?.absoluteString == "https://edstem.org/us/courses/99/discussion/5")
        check("course name short", CourseName.short("BIO 2200-401 Fall Cell Biology") == "BIO 2200" && CourseName.short("x", code: "XYZ_MATH-3020-002") == "MATH 3020")
        check("skip community courses", !CourseName.isRealCourse(name: "CLUB 2030", code: "zCLUB-001") && CourseName.isRealCourse(name: "ECON 1050", code: "ECON-1050-401"))
        check("canvas token shape", Feeds.looksLikeCanvasToken("1234~" + String(repeating: "a", count: 64)) && !Feeds.looksLikeCanvasToken(String(repeating: "a", count: 136)))
        let dueIn3 = Suggestion(id: "x", source: "Canvas", course: "", title: "t", date: fixedNow.addingTimeInterval(3 * 86400), kind: .task)
        let dueSoon = Suggestion(id: "y", source: "Canvas", course: "", title: "t", date: fixedNow.addingTimeInterval(5 * 3600), kind: .task)
        check("snooze → day before due", abs(Feeds.snoozeUntil(dueIn3, now: fixedNow).timeIntervalSince(fixedNow) - 2 * 86400) < 1
              && abs(Feeds.snoozeUntil(dueSoon, now: fixedNow).timeIntervalSince(fixedNow) - 3 * 3600) < 1)
        let wed = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 15))!
        let cal = Calendar.current
        check("plan: weekend = Sat, next week = Mon, tomorrow = Thu",
              cal.component(.weekday, from: PlanDay.weekend.date(from: wed)) == 7
              && cal.component(.weekday, from: PlanDay.nextWeek.date(from: wed)) == 2
              && cal.component(.day, from: PlanDay.tomorrow.date(from: wed)) == 3)
        let myGoals = ["land an internship or job i'm excited about", "finish the semester strong",
                       "ship apps people actually use", "get better at investing",
                       "drink more water / health", "an hour of self-learning a day"].map { Goal(text: $0) }
        let examPicks = Set((0..<200).compactMap { _ in GoalMatch.pick(myGoals, for: "bio 2200 exam prep")?.text })
        check("exam session never reminds about health", !examPicks.isEmpty && !examPicks.contains("drink more water / health"))
        check("exam session never brings up self-learning", !examPicks.contains("an hour of self-learning a day")
              && examPicks.isSubset(of: ["finish the semester strong", "land an internship or job i'm excited about"]))
        let prepPicks = Set((0..<200).compactMap { _ in GoalMatch.pick(myGoals, for: "behavioral interview prep")?.text })
        check("interview prep → job or self-learning goals only", !prepPicks.isEmpty
              && prepPicks.isSubset(of: ["land an internship or job i'm excited about", "an hour of self-learning a day"]))
        check("health session picks the health goal", GoalMatch.pick(myGoals, for: "gym and drinking water")?.text == "drink more water / health")
        check("self-learning session picks the self-learning goal", GoalMatch.pick(myGoals, for: "self-learning: ai/ml videos")?.text == "an hour of self-learning a day")
        check("interview prep favors the job goal", GoalMatch.pick(myGoals, for: "internship interview prep")?.text == "land an internship or job i'm excited about")
        let sat = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 16))!   // a Saturday
        let mon = DueParse.parse("ask prof abt my extra credit monday", now: sat)
        check("due: '… monday' → Mon Nov 30, text cleaned", mon.text == "ask prof abt my extra credit"
              && Calendar.current.dateComponents([.month, .day], from: mon.date!) == DateComponents(month: 11, day: 30))
        let onMon = DueParse.parse("put slides on drive on mon", now: sat)
        check("due: 'on mon' keeps 'on drive' in the text", onMon.text == "put slides on drive" && onMon.date != nil)
        let dec3 = DueParse.parse("email prof dec 3", now: sat)
        check("due: 'dec 3'", dec3.text == "email prof" && Calendar.current.component(.day, from: dec3.date!) == 3)
        let tmrw = DueParse.parse("do laundry tmrw", now: sat)
        check("due: 'tmrw'", tmrw.text == "do laundry" && Calendar.current.component(.day, from: tmrw.date!) == 29)
        let plain = DueParse.parse("money stuff and sunscreen", now: sat)
        check("due: no false matches (money, sunscreen)", plain.date == nil && plain.text == "money stuff and sunscreen")
        func bg(_ url: String, _ title: String, pip: Bool) -> Bool {
            Rules.closeInBackground(web(url, title), session: s, pipShowing: pip)
        }
        check("side: instagram/job/discord background tabs stay", !bg("https://www.instagram.com/", "Instagram", pip: false)
              && !bg("https://www.linkedin.com/jobs/", "Jobs", pip: false) && !bg("https://discord.com/channels/1/2", "general", pip: true))
        check("side: netflix/primevideo close", bg("https://www.netflix.com/watch/1", "Netflix", pip: false) && bg("https://www.primevideo.com/x", "Prime", pip: false))
        check("side: youtube only closes when a video is floating", !bg("https://www.youtube.com/watch?v=1", "vlog", pip: false) && bg("https://www.youtube.com/watch?v=1", "vlog", pip: true))
        check("side: lecture video mentioning the class stays", !bg("https://www.youtube.com/watch?v=2", "BIO 2200 Lecture 4", pip: true))
        check("side: unknown streaming site closes while a video floats", bg("https://somestream.to/watch/show-s1-episode-3", "Show S1 E3", pip: true) && !bg("https://somestream.to/watch/show-s1-episode-3", "Show S1 E3", pip: false))
        check("side: docs tab stays", !bg("https://docs.google.com/document/d/1", "notes", pip: true))
        let areaCases: [(String, Area)] = [("bio 2200 exam prep", .school), ("ask prof abt extra credit", .school),
            ("schedule ta meeting", .school), ("email prof", .school), ("print exam cheatsheet", .school),
            ("company oa", .growth), ("behavioral prep", .growth), ("reading", .growth), ("ai learning", .growth),
            ("email n reject a company", .growth), ("neetcode 150", .growth), ("top 100 liked", .life),
            ("pushups", .life), ("skincare", .life), ("do laundry", .life)]
        for (text, want) in areaCases { check("label: '\(text)' → \(want.rawValue)", Area.guess(text) == want) }
        do {   // late part of yesterday's lock-in gets added after today already has time: today stays put
            let cal = Calendar.current
            let noon = cal.date(from: DateComponents(year: 2026, month: 11, day: 10, hour: 12))!
            let yNoon = cal.date(byAdding: .day, value: -1, to: noon)!
            var p = Progress()
            p.add(1800, now: yNoon); p.add(600, now: noon); p.add(900, now: yNoon)
            check("adding to yesterday keeps today's minutes", p.daySeconds == 600 && p.byDay?[String(Int(cal.startOfDay(for: yNoon).timeIntervalSince1970))] == 2700)
        }
        do {   // week = since Monday; average over the days so far
            func at(_ d: Int) -> Date { Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: d, hour: 12))! }
            var p = Progress()
            p.add(5 * 3600, now: at(29))   // Sun: last week
            p.add(3600, now: at(30))       // Mon
            p.add(2 * 3600, now: at(31))   // Tue Dec 1
            let w = p.thisWeek(now: at(32))   // Wed Dec 2
            check("week: Mon+Tue only, 3 days in", abs(w.seconds - 3 * 3600) < 1 && w.days == 3)
        }
        let tagged = Area.takeTag("go on a walk #growth")
        check("label: #tag wins", tagged.text == "go on a walk" && tagged.area == .growth)
        var prog = Progress()
        let d1 = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 20))!
        prog.add(10 * 60, now: d1)
        check("streak: 10 min doesn't count yet", prog.streak == 0)
        prog.add(20 * 60, now: d1)
        check("streak: 30 min counts day 1", prog.streak == 1)
        prog.add(30 * 60, now: d1.addingTimeInterval(86400))
        check("streak: next day → 2", prog.streak == 2)
        prog.add(30 * 60, now: d1.addingTimeInterval(4 * 86400))
        check("streak: skipped days → back to 1", prog.streak == 1)
        // dragging: rows of 20, 50 (two lines), 20, 20 with 5 between; the first one is a heading
        let rows = [CGRect(x: 0, y: 0, width: 9, height: 20), CGRect(x: 0, y: 25, width: 9, height: 50),
                    CGRect(x: 0, y: 80, width: 9, height: 20), CGRect(x: 0, y: 105, width: 9, height: 20)]
        check("drag: passes a row at its middle, stays below the first heading",
              DragMath.steps(rows, block: 1..<2, dy: 14, floor: 1) == 0 && DragMath.steps(rows, block: 1..<2, dy: 16, floor: 1) == 1
              && DragMath.steps(rows, block: 1..<2, dy: 500, floor: 1) == 2 && DragMath.steps(rows, block: 2..<3, dy: -500, floor: 1) == -1)
        let down = (0...200).map { DragMath.steps(rows, block: 1..<2, dy: CGFloat($0), floor: 1) }
        check("drag: never flips back while moving one way", down == down.sorted())
        check("drag: others slide by the row's full height",
              DragMath.shifts(rows, block: 1..<2, steps: 2) == [2: -55, 3: -55] && DragMath.shifts(rows, block: 3..<4, steps: -2) == [1: 25, 2: 25])
        check("drag: sub-items move with their item", DragMath.moved(["h", "a", "a1", "b", "c"], block: 1..<3, steps: 1) == ["h", "b", "a", "a1", "c"])
        let ta = TaskItem(text: "a", area: .school), tb = TaskItem(text: "b", area: .life), later = TaskItem(text: "other day", area: .life)
        let re = Store.reordered([ta, later, tb], [.head(.school), .head(.life), .row(tb.id), .row(ta.id)], carried: [.row(ta.id)])
        check("drag: takes the section it lands in, loses nothing", re.map(\.text) == ["b", "a", "other day"] && re[1].area == .life && re.count == 3)
        let opts = ["reading", "ai / ml learning", "Read chapter 3"]
        check("lock-in box: finishes a to-do from its first letters",
              Completion.match("rea", in: opts) == "reading" && Completion.match("READ ", in: opts) == "Read chapter 3" && Completion.match("AI", in: opts) == "ai / ml learning"
              && Completion.match("reading", in: opts) == nil && Completion.match("", in: opts) == nil && Completion.match("  ", in: opts) == nil && Completion.match("learning", in: opts) == nil)
        var yr = Progress()
        for back in [380, 364, 100, 0] { yr.add(60, now: d1.addingTimeInterval(Double(-back) * 86400)) }
        check("stats: a year of focus kept, older dropped", yr.byDay?.count == 3)
        var old = DayStats(); old.focusHours = [9: 600, 10: 300]
        check("stats: days before the totals use the by-hour log",
              Week.focusSecs("100", by: ["200": 50], stats: old) == 900 && Week.focusSecs("200", by: ["200": 50], stats: old) == 50
              && Week.focusSecs("300", by: ["200": 50], stats: old) == 0)
        check("stats: stops at the first week with data",
              Week.oldestBack(days: [], now: d1) == 0
              && Week.oldestBack(days: Week.keys(now: d1), now: d1) == 0
              && Week.oldestBack(days: [Week.keys(now: d1)[1], Week.keys(weeksBack: 3, now: d1)[6]], now: d1) == 3
              && Week.oldestBack(days: [Week.keys(weeksBack: 2, now: d1)[0]], now: d1) == 2)
        check("growth: 0h none, 3h bow, 26h grad cap, 60h crown",
              Growth.accessory(hours: 0) == nil && Growth.accessory(hours: 3) == "🎀"
              && Growth.accessory(hours: 26) == "🎓" && Growth.accessory(hours: 60) == "👑")
        check("daily: 'every day' / 'daily' recognized", "reading every day".range(of: #"\s*\b(every ?day|daily)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
              && "ai work daily".range(of: #"\s*\b(every ?day|daily)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
              && "dailymotion clip".range(of: #"\s*\b(every ?day|daily)\b"#, options: [.regularExpression, .caseInsensitive]) == nil)
        check("apps: facetime blocked, claude app asks, approved claude allowed",
              Rules.classify(app("com.apple.FaceTime"), session: s).kind == "block"
              && Rules.classify(app("com.anthropic.claudefordesktop"), session: s).kind == "warn"
              && Rules.classify(app("com.anthropic.claudefordesktop"), session: { var x = s; x.approvedHosts = ["com.anthropic.claudefordesktop"]; return x }()).kind == "allowed")
        check("calls: meet + zoom allowed, discord still blocked",
              Rules.classify(web("https://meet.google.com/abc-defg-hij", "Meet"), session: s).kind == "allowed"
              && Rules.classify(web("https://us02web.zoom.us/j/123", "Zoom"), session: s).kind == "allowed"
              && Rules.classify(app("us.zoom.xos"), session: s).kind == "allowed"
              && Rules.classify(app("com.hnc.Discord"), session: s).kind == "block")
        check("discord web: closes in front even if it mentions your task, left alone as a background tab",
              Rules.classify(web("https://discord.com/channels/1/2", "BIO 2200 study server"), session: s).kind == "block"
              && !Rules.closeInBackground(web("https://discord.com/channels/1/2", "general"), session: s, pipShowing: false))
        let exam = Session(goal: "bio 2200 exam prep", keywords: Keywords.extract("bio 2200 exam prep"), start: Date())
        let interview = Session(goal: "interview prep", keywords: Keywords.extract("interview prep"), start: Date())
        check("school session: ed / gradescope / any canvas course allowed",
              Rules.classify(web("https://edstem.org/us/courses/1/discussion", "Ed Discussion"), session: exam).kind == "allowed"
              && Rules.classify(web("https://www.gradescope.com/courses/1", "Gradescope"), session: exam).kind == "allowed"
              && Rules.classify(web("https://canvas.example.edu/courses/9/files", "Files"), session: exam).kind == "allowed")
        do {
            func item(_ t: String, done: Bool = false, sub: Bool = false) -> TaskItem {
                var x = TaskItem(text: t); x.done = done; x.indent = sub ? true : nil; x.area = .school; return x
            }
            let order = Store.doneLast([item("a"), item("a2", done: true, sub: true), item("a1", sub: true), item("b", done: true), item("b1", sub: true), item("c")]).map(\.text)
            check("today order: done sub-item stays under its item, done items sink with theirs", order == ["a", "a1", "a2", "c", "b", "b1"])
        }
        do {
            let words = Topics.contextWords(goal: "statistics exam prep", titles: [:])
            let chat = String(repeating: "Let X ~ Binomial(n, p). Find E[X] and the pmf, then use the cdf to get P(X <= 3). ", count: 5)
            check("statistics chat about binomial/pmf counts as on task", Topics.read(chat, keywords: ["statistics"], context: words) == .onTask)
        }
        check("two words written as one: web dev → webdev", Keywords.extract("web dev project").contains("webdev"))
        do {
            func key(_ u: String, _ t: String = "x") -> String? { Rules.pageKey(web(u, t)) }
            check("a yes sticks to that page: one email, a pdf, a video",
                  key("https://mail.google.com/mail/u/0/#inbox/FMfcgzQXJWbcdTnqLpxk") != nil
                  && key("file:///Users/x/Downloads/download%20(3).pdf") != nil
                  && key("https://www.youtube.com/watch?v=abc&t=42") == key("https://www.youtube.com/watch?v=abc"))
            check("…but never the inbox, a home page or a new chat",
                  key("https://mail.google.com/mail/u/0/#inbox") == nil && key("https://mail.google.com/mail/u/0/#sent") == nil
                  && key("https://outlook.office.com/mail/") == nil && key("https://chatgpt.com/") == nil
                  && key("https://claude.ai/new") == nil && key("https://www.youtube.com/") == nil)
            check("…and AI chats are always just this visit",
                  key("https://chatgpt.com/c/6750a1b2-1234") == nil && key("https://claude.ai/chat/abc-123") == nil
                  && Rules.pageKey(Ctx(bundleID: "com.anthropic.claudefordesktop", appName: "Claude", url: nil, title: "Some chat", isBrowser: false)) == nil)
            check("…and two different emails are different pages",
                  key("https://mail.google.com/mail/u/0/#inbox/FMfcgzQXJWbcdTnqLpxk") != key("https://mail.google.com/mail/u/0/#inbox/FMfcgzQXKkkkdTnqLpzz"))
            check("school lock-in: any pdf is fine, even a badly named one; non-school still asks",
                  Rules.classify(web("file:///Users/x/Downloads/download%20(3).pdf", "download (3).pdf"), session: s).kind == "allowed"
                  && Rules.classify(web("https://some-prof-site.org/notes/week4.pdf", "week4.pdf"), session: s).kind == "allowed"
                  && Rules.classify(web("https://some-prof-site.org/notes/week4.pdf", "week4.pdf"), session: interview).kind == "warn")
        }
        check("terminals are never asked about",
              Rules.classify(Ctx(bundleID: "com.apple.Terminal", appName: "Terminal", url: nil, title: "zsh", isBrowser: false), session: s).kind == "allowed"
              && Rules.classify(Ctx(bundleID: "com.googlecode.iterm2", appName: "iTerm2", url: nil, title: "zsh", isBrowser: false), session: s).kind == "allowed")
        do {
            func grace(_ v: Verdict) -> Double { if case .warn(let g, _) = v { return g }; return -1 }
            check("tests / interviews / forms get 20s before closing, normal pages 15s",
                  grace(Rules.classify(web("https://randomsite.org/online-quiz/3", "Quiz 3"), session: s)) == 20
                  && grace(Rules.classify(web("https://someone.typeform.com/to/abc", "Form"), session: s)) == 20
                  && grace(Rules.classify(web("https://randomsite.org/blog/post", "Post"), session: s)) == 15)
        }
        check("stats names: streaming → shows, youtube, discord, gmail",
              Rules.friendlyLabel(web("https://www.watchsomeshow.com/ep/3", "Ep 3")) == "shows"
              && Rules.friendlyLabel(web("https://www.netflix.com/browse", "Netflix")) == "shows"
              && Rules.friendlyLabel(web("https://www.youtube.com/watch?v=1", "x")) == "youtube"
              && Rules.friendlyLabel(web("https://discord.com/channels/1", "Discord")) == "discord"
              && Rules.friendlyLabel(web("https://mail.google.com/mail/u/0", "Inbox")) == "gmail")
        do {
            var a = DayStats(); a.driftHours = [22: 6, 23: 5, 14: 2]
            var b = DayStats(); b.driftHours = [9: 3]
            check("stats: most drifts 10pm–12am", StatsCard.driftWindow([a, b]) == "10pm–12am")
            check("stats: too few drifts → no guess", StatsCard.driftWindow([b]) == nil)
        }
        check("non-school session: ed still asks", Rules.classify(web("https://edstem.org/us/courses/1", "Ed"), session: interview).kind == "warn")
        check("github: asks during exam prep, fine for a coding session",
              Rules.classify(web("https://github.com/someone/repo", "repo"), session: exam).kind == "warn"
              && Rules.classify(web("https://github.com/someone/repo", "repo"),
                                session: Session(goal: "build my app", keywords: Keywords.extract("build my app"), start: Date())).kind == "allowed")
        do {   // notes formatting: saved runs load back the same, and pasted-in styling is dropped
            let ts = NSTextStorage(string: "bold red then plain", attributes: [.backgroundColor: NSColor.yellow])
            let saved = [NoteStyle(loc: 0, len: 4, b: true), NoteStyle(loc: 5, len: 3, color: "red", font: "serif")]
            NoteFormat.apply(saved, to: ts)
            NoteFormat.paint(ts)
            check("notes formatting round-trips", NoteFormat.runs(in: ts) == saved
                  && ts.attribute(.backgroundColor, at: 0, effectiveRange: nil) == nil
                  && (ts.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        }
        check("keyword chips: one per course", Keywords.display(["bio 2200", "bio2200", "bio-2200", "2200", "reading"]) == ["bio 2200", "reading"])
        let titles = ["bio 1200": Topics.cleanTitle("BIO 1200-401 2030 Cell Biology And Genetics")]
        check("course title: cleaned + cross-listed lookup", titles["bio 1200"] == "cell biology and genetics"
              && Topics.title(for: "bio 2200", in: titles) == "cell biology and genetics")
        let ctxWords = Topics.contextWords(goal: "bio 2200 exam prep", titles: titles)
        check("context words include title + subject words", ctxWords.contains("genetics") && ctxWords.contains("enzyme"))
        let kw = Keywords.extract("bio 2200 exam prep")
        check("chat: on-task text", Topics.read("Explain how the Krebs cycle makes ATP in the cell", keywords: kw, context: ctxWords) == .onTask)
        check("chat: off-topic text", Topics.read("best restaurants in nyc for a birthday dinner", keywords: kw, context: ctxWords) == .offTopic("restaurants"))
        let osWords = Topics.contextWords(goal: "cs 3360 operating systems final", titles: [:])
        check("chat: os question about stdio buffers is on task", Topics.read("huh stdio buffers. A stdio buffer is a chunk of memory in your process before a write() call", keywords: Keywords.extract("cs 3360 final"), context: osWords) == .onTask)
        check("chat: unclear text", Topics.read("hey can you help me with something", keywords: kw, context: ctxWords) == .unclear)
        let longOff = String(repeating: "Octopuses have three hearts and blue blood, and each arm can taste and touch on its own. ", count: 5)
        check("chat: long chat with none of the subject's words is off topic", Topics.read(longOff, keywords: kw, context: ctxWords) == .offTopic(""))
        let dbWords = Topics.contextWords(goal: "databases exam", titles: [:])
        check("chat: db question on-task", Topics.read("difference between a B+ tree and hash index for range queries", keywords: Keywords.extract("databases exam"), context: dbWords) == .onTask)
        check("canvas url normalize", Feeds.normalize("canvas.example.edu/courses/1") == "https://canvas.example.edu")

        print(fails == 0 ? "all passed" : "\(fails) failed")
    }
}
