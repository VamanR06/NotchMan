import Foundation

/// What to do with something you said. Rules only, no model: a few spoken prefixes pick who handles it, short
/// yes/no answers settle what's waiting, and everything else goes to the "Do it" runner.
public enum VoiceRoute: Equatable {
    /// Run the command-bar row with this id, built for `text` (the request without its spoken prefix).
    case row(String, text: String)
    /// Answer a pending decision.
    case decide(id: String, answer: Answer)
    /// Nothing to run; show this instead ("Two requests are waiting. Say which project.").
    case message(String)
    /// "open Spotify", "quit Slack": an app by name, run at once if one matches (else it's Do it's).
    case app(name: String, open: Bool, text: String)

    public enum Answer: Equatable { case allow, deny }
}

public enum VoiceRouting {
    /// Rows the Agents app offers for anything typed (see `ClaudeFallback`).
    public static let chatGPTRow = "chat.chatgpt"
    public static let askClaudeRow = "claude.ask"
    public static let agentRow = "claude.agent"
    public static let doItRow = "mac.do"

    /// Spoken prefixes, longest first, and the row each one picks.
    static let prefixes: [(String, String)] = [
        ("hey chatgpt", chatGPTRow), ("hey chat gpt", chatGPTRow), ("ask chatgpt", chatGPTRow),
        ("ask chat gpt", chatGPTRow), ("hey chat", chatGPTRow), ("chatgpt", chatGPTRow), ("chat gpt", chatGPTRow),
        ("start an agent to", agentRow), ("start an agent", agentRow), ("start agent", agentRow), ("agent", agentRow),
        ("hey claude", askClaudeRow), ("ask claude", askClaudeRow),
    ]

    /// Ways of saying "in ChatGPT" in the middle of a request.
    static let chatGPTMentions = ["chatgpt", "chat gpt", "on chat", "in chat", "from chat", "my chats", "on gpt",
                                  "in gpt"]

    static let yesWords: Set<String> = ["yes", "yeah", "yep", "yup", "allow", "approve", "approved", "sure", "ok", "okay",
                                        "go ahead", "do it", "allow it", "approve it", "yes please", "go for it"]
    static let noWords: Set<String> = ["no", "nope", "nah", "deny", "deny it", "don't", "dont", "do not", "cancel",
                                       "stop", "reject", "no thanks"]

    /// Settings → General → Voice: services only your ChatGPT is connected to. A request that mentions one goes to
    /// ChatGPT without saying "hey chat" first. Empty by default: Do it reaches the connectors you add on claude.ai
    /// (Trello, Notion, …) itself.
    public static let chatGPTTopicsKey = "voice.chatGPTTopics"
    public static let defaultChatGPTTopics: [String] = []

    public static var chatGPTTopics: [String] {
        get {
            guard let saved = UserDefaults.standard.string(forKey: chatGPTTopicsKey) else { return defaultChatGPTTopics }
            return saved.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        set { UserDefaults.standard.set(newValue.joined(separator: ", "), forKey: chatGPTTopicsKey) }
    }

    public static func route(_ transcript: String, pending: [PendingDecision],
                             chatGPTTopics: [String] = VoiceRouting.chatGPTTopics) -> VoiceRoute {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = normalized(text)
        if let answer = answer(in: spoken) {
            return decide(answer, spoken: spoken, pending: pending)
        }
        for (prefix, row) in prefixes where spoken == prefix || spoken.hasPrefix(prefix + " ") {
            let rest = dropping(prefixWords: prefix.split(separator: " ").count, from: text)
            return rest.isEmpty ? .message("Say what you want after “\(prefix)”.") : .row(row, text: rest)
        }
        // ChatGPT named anywhere ("find the resume I made on chat", "what did ChatGPT say about…"): it goes there.
        let words = " " + spoken + " "
        if chatGPTMentions.contains(where: { words.contains(" " + $0 + " ") }) {
            return .row(chatGPTRow, text: text)
        }
        // A service only ChatGPT is connected to (Settings → Voice): it goes there.
        if chatGPTTopics.contains(where: { words.contains(" " + normalized($0) + " ") }) {
            return .row(chatGPTRow, text: text)
        }
        if let (name, open) = appRequest(spoken) {
            return .app(name: name, open: open, text: text)
        }
        return text.isEmpty ? .message("Didn't catch that.") : .row(doItRow, text: text)
    }

    static let openVerbs = ["open up", "open", "launch", "start up", "switch to", "go to", "bring up", "pull up", "show me",
                            "fire up"]
    static let quitVerbs = ["quit", "close", "kill", "exit"]

    /// "open Spotify" → ("spotify", open), "quit the Slack app" → ("slack", quit). Only a short name and nothing
    /// chained ("open Safari and go to …" is Do it's).
    static func appRequest(_ spoken: String) -> (String, Bool)? {
        for (verbs, open) in [(openVerbs, true), (quitVerbs, false)] {
            for verb in verbs where spoken.hasPrefix(verb + " ") {
                var words = spoken.dropFirst(verb.count + 1).split(separator: " ").map(String.init)
                while let first = words.first, ["my", "the", "up", "a"].contains(first) { words.removeFirst() }
                while let last = words.last, ["app", "application", "please", "now"].contains(last) { words.removeLast() }
                guard (1...3).contains(words.count), !words.contains("and"), !words.contains("then") else { return nil }
                return (words.joined(separator: " "), open)
            }
        }
        return nil
    }

    /// "yes", "approve orbit", "no" — an answer when the whole thing is one of the answer words, optionally followed
    /// by which project.
    static func answer(in spoken: String) -> (VoiceRoute.Answer, target: String?)? {
        for (words, answer) in [(yesWords, VoiceRoute.Answer.allow), (noWords, .deny)] {
            if words.contains(spoken) { return (answer, nil) }
            for word in ["approve", "allow", "deny"] where spoken.hasPrefix(word + " ") {
                let target = String(spoken.dropFirst(word.count + 1))
                guard target.split(separator: " ").count <= 3 else { continue }
                return (word == "deny" ? .deny : .allow, target)
            }
        }
        return nil
    }

    static func decide(_ answer: (VoiceRoute.Answer, target: String?), spoken: String,
                       pending: [PendingDecision]) -> VoiceRoute {
        var candidates = pending
        if let target = answer.target {
            let key = target.replacingOccurrences(of: " ", with: "")
            candidates = pending.filter { normalized($0.project).replacingOccurrences(of: " ", with: "").contains(key) }
        }
        guard !pending.isEmpty else { return .message("Nothing is waiting for an answer.") }
        guard candidates.count == 1, let request = candidates.first else {
            return .message(candidates.isEmpty ? "No request from that project is waiting."
                                               : "\(candidates.count) requests are waiting. Say which project.")
        }
        // A bare "yes" doesn't pass something risky: you have to name it.
        if answer.0 == .allow, answer.target == nil, isRisky(request) {
            return .message("That one \(request.risk ?? "is risky"). Say “approve \(request.project)” or use Allow.")
        }
        return .decide(id: request.id, answer: answer.0)
    }

    static func isRisky(_ request: PendingDecision) -> Bool {
        request.risk != nil || isRiskyCommand(request.summary)
    }

    /// Commands a bare spoken "yes" won't allow: deleting, pushing, discarding work, installing, administrator.
    public static func isRiskyCommand(_ command: String) -> Bool {
        let rules = [#"\brm\s"#, #"\bsudo\b"#, #"\bgit\s+push\b"#, #"\bgit\s+(reset\s+--hard|clean\b|checkout\s+--)"#,
                     #"\b(brew|npm|pnpm|yarn|pip3?|gem|cargo)\s+(install|i|add|uninstall|remove)\b"#,
                     #"\b(mkfs|dd\s+if=|diskutil\s+erase)"#, #"\bkillall\b"#, #"\bshutdown\b|\breboot\b"#]
        let lowered = command.lowercased()
        return rules.contains { lowered.range(of: $0, options: .regularExpression) != nil }
    }

    /// Lowercased words without punctuation: "Yes." → "yes", "ChatGPT, add…" → "chatgpt add…".
    public static func normalized(_ text: String) -> String {
        let kept = text.lowercased().map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " }
        return String(kept).split(separator: " ").joined(separator: " ")
    }

    /// `text` without its first `count` words (and the punctuation after them).
    static func dropping(prefixWords count: Int, from text: String) -> String {
        var rest = Substring(text)
        for _ in 0..<count {
            rest = rest.drop { !($0.isLetter || $0.isNumber) }
            rest = rest.drop { $0.isLetter || $0.isNumber || $0 == "'" }
        }
        let trimmed = rest.drop { !($0.isLetter || $0.isNumber || $0 == "\"" || $0 == "“" || $0 == "'") }
        guard let first = trimmed.first else { return "" }
        return first.uppercased() + trimmed.dropFirst()
    }
}

/// The part of a reply worth saying out loud: no code, Markdown or links, and only its first sentences.
public enum SpokenText {
    /// The last sentences (where a question usually is).
    public static func ending(_ text: String, sentences: Int = 2) -> String {
        var found: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            if let sentence = sentence?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty {
                found.append(sentence)
            }
        }
        return found.suffix(sentences).joined(separator: " ")
    }

    public static func summary(_ text: String, sentences: Int = 8) -> String {
        var text = text
        // Fenced code blocks, then inline code, links (keep their text), bare URLs, Markdown marks.
        let replacements: [(String, String)] = [
            (#"```[\s\S]*?(```|$)"#, " "),
            (#"`[^`\n]*`"#, " "),
            (#"!?\[([^\]]*)\]\([^)]*\)"#, "$1"),
            (#"https?://\S+"#, " "),
            (#"(?m)^\s{0,3}(#{1,6}|>|[-*+]|\d+[.)])\s+"#, ""),
            (#"[*_~]{1,3}"#, ""),
            (#"\s*—\s*"#, ", "),
            (#"\s+"#, " "),
        ]
        for (pattern, template) in replacements {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        var count = 0
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, stop in
            guard let sentence = sentence?.trimmingCharacters(in: .whitespaces), !sentence.isEmpty else { return }
            result += (result.isEmpty ? "" : " ") + sentence
            count += 1
            if count >= sentences { stop = true }
        }
        return result
    }
}

/// Snaps misheard names to ones NotchMan knows ("bus trucker" → "bus-tracker", "notch man" → "NotchMan"): every run of
/// one to three spoken words is compared with each name, letters only, and replaced when it's within a small edit
/// distance.
public enum VocabularyFix {
    public static func correct(_ text: String, names: [String]) -> String {
        let keyed = names.compactMap { name -> (key: String, name: String)? in
            let key = letters(name)
            return key.count >= 5 ? (key, name) : nil
        }
        guard !keyed.isEmpty else { return text }
        var words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var index = 0
        while index < words.count {
            for length in stride(from: min(3, words.count - index), through: 1, by: -1) {
                let window = words[index..<(index + length)]
                let key = letters(window.joined())
                guard key.count >= 5 else { continue }
                let best = keyed.map { ($0, distance(key, $0.key)) }
                    .filter { Double($0.1) <= Double($0.0.key.count) * 0.2 }
                    .min { $0.1 < $1.1 }
                guard let (match, _) = best else { continue }
                // Leave a single ordinary word alone unless it's clearly the name ("tracker" stays "tracker").
                if length == 1 && key != match.key && match.key.count < 8 { continue }
                let trailing = String(window.last!.reversed().prefix { !($0.isLetter || $0.isNumber) }.reversed())
                words.replaceSubrange(index..<(index + length), with: [match.name + trailing])
                break
            }
            index += 1
        }
        return words.joined(separator: " ")
    }

    static func letters(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[b.count]
    }
}

/// The wake word: "Scott, open Spotify" → "open Spotify"; "Scott" alone → "" (wait for what comes next); anything
/// that doesn't start with it → nil.
public enum WakeWord {
    public static let nameKey = "voice.wakeName"
    public static let enabledKey = "voice.wakeWord"
    public static let defaultName = "Scott"

    public static var name: String {
        let saved = UserDefaults.standard.string(forKey: nameKey)?.trimmingCharacters(in: .whitespaces) ?? ""
        return saved.isEmpty ? defaultName : saved
    }

    public static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    static let greetings: Set<String> = ["hey", "hi", "ok", "okay", "yo"]
    /// Said to stop it talking (or forget the request).
    static let stopWords: Set<String> = ["stop", "cancel", "never mind", "nevermind", "shut up", "quiet", "be quiet",
                                         "that's all", "thanks", "thank you"]

    /// What quiet or noisy speech turns "hey Scott" into, from running synthetic voices through the model: "Face got
    /// open Spotify", "Pay Scott", "Hey stark". Only for the default name, and only as the first words of a phrase.
    private static let misheardHey: Set<String> = ["face", "case", "ace", "pay", "faith", "age", "stage", "babe", "place", "page", "hay", "a"]
    private static let misheardScott: Set<String> = ["scott", "scot", "scots", "got", "god", "cot", "slot"]
    private static let afterHey: Set<String> = ["got", "god", "scan", "scar", "scarf", "scarlett", "spot", "star", "start",
                                                "stark", "starts", "stalls"]
    private static let runTogether: Set<String> = ["heyscott", "heyscot", "hayscott", "hayscot", "facecot", "facegot", "pscot", "pscott",
                                                   "pescot", "pescott"]

    public static func strip(_ heard: String, name: String = WakeWord.name) -> String? {
        let key = VocabularyFix.letters(name)
        guard !key.isEmpty else { return nil }
        // "Скот" is the same word in another alphabet, as the many-language model sometimes writes it.
        let heard = heard.applyingTransform(.toLatin, reverse: false) ?? heard
        let words = heard.split(separator: " ").map(String.init)
        let spoken = words.map(VocabularyFix.letters)
        func rest(after count: Int) -> String {
            VoiceRouting.dropping(prefixWords: 0, from: words.dropFirst(count).joined(separator: " "))
        }
        guard let first = spoken.first else { return nil }
        if isName(first, key: key) { return rest(after: 1) }
        if words.count == 1, isNearly(first, key: key) { return "" }  // "Scotch.", all on its own
        if words.count > 1, greetings.contains(first) {
            if isName(spoken[1], key: key) || isNearly(spoken[1], key: key) { return rest(after: 2) }
        }
        if key == VocabularyFix.letters(defaultName) {
            if runTogether.contains(first) { return rest(after: 1) }
            if words.count > 1 {
                if first == "hey", afterHey.contains(spoken[1]) { return rest(after: 2) }
                // "A scot…" but not "a slot", "a god".
                if misheardHey.contains(first), misheardScott.contains(spoken[1]), first != "a" || isName(spoken[1], key: key) {
                    return rest(after: 2)
                }
            }
        }
        // Said on the heels of something else ("…that should work. Hey Scott, open Spotify"): only with the "hey".
        for index in spoken.indices.dropLast() where spoken[index] == "hey" && isName(spoken[index + 1], key: key) {
            return rest(after: index + 2)
        }
        return nil
    }

    /// Two letters off, starting the same: enough when there's a "hey" before it or nothing else was said.
    private static func isNearly(_ spoken: String, key: String) -> Bool {
        key.count >= 5 && spoken.count >= 4 && spoken.first == key.first && VocabularyFix.distance(spoken, key) <= 2
    }

    /// The request in a phrase that has the wake word: from its start, or after the name wherever it was said.
    public static func request(in heard: String, name: String = WakeWord.name) -> String? {
        strip(heard, name: name) ?? after(heard, name: name)
    }

    /// The name anywhere in what was heard ("…and dark mode is Scott stop"): what follows its last mention. For
    /// interrupting while NotchMan is talking, when the mic hears its voice too.
    public static func after(_ heard: String, name: String = WakeWord.name) -> String? {
        let key = VocabularyFix.letters(name)
        guard !key.isEmpty else { return nil }
        let words = heard.split(separator: " ").map(String.init)
        guard let index = words.lastIndex(where: { isName($0, key: key) }) else { return nil }
        return VoiceRouting.dropping(prefixWords: 0, from: words[(index + 1)...].joined(separator: " "))
    }

    /// "Scott", "Scot", "Scotty", "Scott's": close enough to the name, and no longer than it plus a little.
    static func isName(_ word: String, key: String) -> Bool {
        let spoken = VocabularyFix.letters(word)
        return spoken == key || (spoken.hasPrefix(key) && spoken.count <= key.count + 2)
            || (key.count >= 4 && VocabularyFix.distance(spoken, key) <= 1 && spoken.first == key.first)
    }

    public static func isStop(_ text: String) -> Bool {
        stopWords.contains(VoiceRouting.normalized(text))
    }
}
