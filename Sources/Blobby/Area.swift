import SwiftUI

/// Which part of your life a to-do belongs to. Guessed from its words (no AI); you can always change it.
enum Area: String, Codable, CaseIterable {
    case school, growth, life

    var title: String {
        switch self { case .school: return "School"; case .growth: return "Growth"; case .life: return "Life" }
    }
    /// Three shades of the current theme: all pinks, or all lavenders.
    var color: Color {
        let lav = MainActor.assumeIsolated { ThemeStore.shared.theme == .lavender }
        switch self {
        case .school: return lav ? Color(red: 0.42, green: 0.34, blue: 0.80) : Color(red: 0.83, green: 0.33, blue: 0.49)   // deep
        case .growth: return lav ? Color(red: 0.62, green: 0.55, blue: 0.90) : Color(red: 0.91, green: 0.53, blue: 0.67)   // medium
        case .life:   return lav ? Color(red: 0.79, green: 0.75, blue: 0.95) : Color(red: 0.96, green: 0.72, blue: 0.81)   // light
        }
    }

    /// Class stuff: anything for an actual course or TA work.
    static let schoolWords = ["exam", "exams", "midterm", "midterms", "final", "finals", "hw", "homework", "pset", "psets",
                              "problem set", "lecture", "lectures", "recitation", "cheatsheet", "cheat sheet", "office hours",
                              "ta", "tas", "grading", "quiz", "quizzes", "lab", "syllabus", "canvas", "gradescope", "ed",
                              "piazza", "prof", "professor", "class", "classes", "peer review", "slides", "section"]
    /// Learning and career that isn't a class: interview prep, OAs, recruiting, reading, side projects.
    static let growthWords = ["interview", "interviews", "behavioral", "oa", "oas", "leetcode", "neetcode", "resume",
                              "apply", "application", "applications", "recruit", "recruiting", "recruiter", "reject",
                              "offer", "coffee chat", "networking", "linkedin", "reading", "read", "learning", "learn",
                              "ai", "project", "side project", "cover letter", "superday", "hirevue", "mock", "case prep",
                              "system design", "book", "course", "tutorial", "research", "news",
                              "assessment", "assessments", "hackerrank", "codesignal", "codility"]

    private static func regex(_ words: [String]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "(?<![a-z0-9])(" + words.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")(?![a-z0-9])")
    }
    private static let schoolRegex = regex(schoolWords)
    private static let growthRegex = regex(growthWords)
    /// A course code like "bio 2100" or "chem-1010" (but not "top 100" or "page 200").
    private static let courseRegex = try! NSRegularExpression(pattern: #"(?<![a-z])(?!(?:top|day|page|pg|ch|lc|blind|q)\b)[a-z]{2,5}[ -]?\d{3,4}(?!\d)"#)

    static func guess(_ text: String) -> Area {
        let t = text.lowercased()
        let r = NSRange(location: 0, length: (t as NSString).length)
        if courseRegex.firstMatch(in: t, range: r) != nil { return .school }
        if schoolRegex.firstMatch(in: t, range: r) != nil { return .school }
        if growthRegex.firstMatch(in: t, range: r) != nil { return .growth }
        return .life
    }

    /// "do pushups #life" → ("do pushups", .life)
    static func takeTag(_ text: String) -> (text: String, area: Area?) {
        guard let r = text.range(of: #"\s*#(school|growth|life)\b"#, options: [.regularExpression, .caseInsensitive]) else { return (text, nil) }
        let tag = text[r].lowercased().replacingOccurrences(of: "#", with: "").trimmingCharacters(in: .whitespaces)
        var rest = text
        rest.removeSubrange(r)
        return (rest.trimmingCharacters(in: .whitespaces), Area(rawValue: tag))
    }
}
