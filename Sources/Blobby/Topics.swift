import Foundation

/// Plain word matching (no AI) for "is this chat about what I'm locked in on?"
enum Topics {
    /// Chat sites whose page text gets read while you're on them.
    static let chatSites = ["chatgpt.com", "chat.openai.com", "claude.ai", "gemini.google.com", "perplexity.ai",
                            "copilot.microsoft.com", "poe.com", "chat.deepseek.com", "grok.com", "chat.mistral.ai"]

    /// Subject words added for a course or goal that mentions one of the trigger words.
    static let subjects: [(triggers: [String], words: [String])] = [
        (["database", "information systems", "data management", "sql"],
         ["database", "databases", "sql", "query", "queries", "index", "indexes", "b+ tree", "btree", "join", "joins",
          "relational", "schema", "normalization", "transaction", "transactions", "nosql", "mongodb", "postgres",
          "mysql", "primary key", "foreign key", "tuple", "relation", "relational algebra", "er diagram", "buffer pool"]),
        (["operating system"],
         ["process", "processes", "thread", "threads", "scheduler", "scheduling", "kernel", "syscall", "system call",
          "mutex", "semaphore", "deadlock", "virtual memory", "paging", "page table", "file system", "fork", "pthread",
          "stdio", "buffer", "buffers", "fflush", "printf", "file descriptor", "pipe", "pipes", "signal", "signals",
          "exec", "execvp", "waitpid", "malloc", "context switch", "interrupt", "shell", "dup2", "stdout", "stdin"]),
        (["algorithm", "data structure"],
         ["algorithm", "algorithms", "runtime", "big o", "recursion", "graph", "heap", "dynamic programming",
          "sorting", "dijkstra", "bfs", "dfs", "complexity", "binary search"]),
        (["statistic", "probability", "stat "],
         ["probability", "probabilities", "distribution", "distributions", "variance", "regression", "hypothesis",
          "p-value", "confidence interval", "random variable", "random variables", "expectation", "expected value",
          "bayes", "sampling", "sample", "samples", "standard deviation", "estimator", "statistic", "statistics",
          "mean", "median", "binomial", "poisson", "normal", "exponential", "geometric", "hypergeometric", "uniform",
          "gamma", "pdf", "cdf", "pmf", "density", "covariance", "correlation", "independent", "independence",
          "conditional", "marginal", "joint", "mgf", "moment", "central limit", "law of large numbers", "likelihood",
          "mle", "chi-square", "t-test", "z-score", "quantile", "percentile", "outcome", "outcomes", "event", "events",
          "combinatorics", "permutation", "permutations", "combinations", "choose", "dice", "die", "coin", "coins"]),
        (["finance", "corporate", "investment", "valuation"],
         ["valuation", "npv", "dcf", "bond", "bonds", "yield", "equity", "portfolio", "capm", "wacc", "option",
          "options", "derivative", "arbitrage", "cash flow", "discount rate"]),
        (["machine learning", "artificial intelligence", "deep learning"],
         ["model", "training", "neural", "gradient", "loss", "classifier", "overfitting", "dataset", "transformer",
          "embedding", "backpropagation"]),
        (["network"],
         ["tcp", "packet", "router", "protocol", "latency", "bandwidth", "dns", "http", "socket"]),
        (["biology", "bio "],
         ["cell", "cells", "protein", "dna", "rna", "enzyme", "gene", "mitosis", "atp", "membrane", "organism", "krebs"]),
        (["chemistry", "chem "],
         ["reaction", "molecule", "acid", "base", "equilibrium", "mole", "electron", "orbital", "bond"]),
        (["economics", "econ "],
         ["supply", "demand", "elasticity", "market", "equilibrium", "utility", "gdp", "inflation", "marginal"]),
        (["calculus", "linear algebra", "math "],
         ["derivative", "integral", "limit", "matrix", "vector", "eigenvalue", "proof", "theorem"]),
        (["management", "mgmt", "strategy", "organization"],
         ["strategy", "organization", "leadership", "competitive", "stakeholder", "case study"]),
        (["spanish", "french", "language", "chinese", "japanese", "korean", "german", "italian"],
         ["vocabulary", "grammar", "translate", "translation", "conjugation", "verb", "noun", "script",
          "alphabet", "pronunciation", "sentence"]),
        (["interview", "behavioral", "recruiting"],
         ["interview", "behavioral", "star method", "leetcode", "resume", "recruiter", "offer", "system design"]),
        (["essay", "writing", "paper"],
         ["essay", "thesis", "draft", "citation", "paragraph", "argument", "outline"]),
    ]

    /// Things that are clearly not studying.
    static let offTopic = [
        "restaurant", "restaurants", "recipe", "recipes", "dinner", "brunch", "outfit", "outfits", "fashion",
        "movie", "movies", "episode", "episodes", "tv show", "song", "songs", "lyrics", "playlist", "celebrity",
        "celebrities", "flight", "flights", "hotel", "hotels", "vacation", "trip", "shopping", "sale", "discount",
        "coupon", "dating", "boyfriend", "girlfriend", "crush", "birthday", "party", "makeup", "skincare",
        "horoscope", "zodiac", "netflix", "tiktok", "instagram", "anime", "kdrama", "k-drama", "concert",
        "tickets", "sneakers", "gift", "gifts", "meme", "memes", "nails", "haircut",
    ]

    private static let stopTitleWords: Set<String> = ["and", "the", "of", "for", "to", "in", "intro", "introduction",
                                                      "with", "fall", "spring", "summer", "part", "section"]

    /// "BIO 1100-401 2030 Cell Biology" → "cell biology"
    static func cleanTitle(_ name: String) -> String {
        var s = name.replacingOccurrences(of: #"[A-Za-z]{2,5}[ _-]?\d{3,4}(/\d{3,4})?(-\d{3})?"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[\d/_\-]+"#, with: " ", options: .regularExpression)
        return s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// Find a course's title: exact code first, else a cross-listed one (same department, same last 3 digits,
    /// e.g. a 2100 that's listed as 1100 on Canvas).
    static func title(for code: String, in titles: [String: String]) -> String? {
        if let t = titles[code] { return t }
        let parts = code.split(separator: " ")
        guard parts.count == 2, parts[1].count >= 3 else { return nil }
        let dept = parts[0], tail = parts[1].suffix(3)
        return titles.first { k, _ in
            let p = k.split(separator: " ")
            return p.count == 2 && p[0] == dept && p[1].suffix(3) == tail
        }?.value
    }

    /// Words that mean "this is about my task", worked out once when you lock in.
    static func contextWords(goal: String, titles: [String: String]) -> [String] {
        var text = goal.lowercased()
        for k in Keywords.extract(goal) where k.contains(" ") {
            if let t = title(for: k, in: titles) { text += " " + t }
        }
        var words: [String] = []
        // the course title's own words ("database", "information", "systems")
        for k in Keywords.extract(goal) where k.contains(" ") {
            if let t = title(for: k, in: titles) {
                words += t.split(separator: " ").map(String.init).filter { $0.count >= 4 && !stopTitleWords.contains($0) }
            }
        }
        // plus a subject list when the goal or title mentions one
        let padded = " " + text + " "
        for s in subjects where s.triggers.contains(where: { padded.contains($0) }) { words += s.words }
        var seen = Set<String>()
        return words.filter { seen.insert($0).inserted }
    }

    enum ChatRead: Equatable { case onTask, offTopic(String), unclear }

    private static let offTopicRegex = try! NSRegularExpression(
        pattern: "(?<![a-z0-9])(" + offTopic.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|") + ")(?![a-z0-9])")

    /// Your task's words anywhere → on task. Otherwise a clearly-off-topic word → off topic. Otherwise, if we know
    /// the subject's words and a longer chat uses none of them → off topic. Otherwise unclear.
    static func read(_ raw: String, keywords: [String], context: [String]) -> ChatRead {
        let text = raw.lowercased()
        if Keywords.firstMatch(in: text, keywords + context) != nil { return .onTask }
        let ns = text as NSString
        if let m = offTopicRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) {
            return .offTopic(ns.substring(with: m.range(at: 1)))
        }
        // We know the subject's vocabulary (a class) and a real chat never uses any of it → it's about something else.
        if !context.isEmpty && text.count > 300 { return .offTopic("") }
        return .unclear
    }
}
