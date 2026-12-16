import Foundation

/// The approximate pass of `CommandGrammar.match`: a near miss of one phrase of the closed command set (the global
/// table, a few fixed pattern phrases, the frontmost app's pack) or of a numbered command's head ("clique twelve").
/// Never for a stop, a phrase left hanging, or anything destructive or hard to undo: those need the exact words.
extension CommandGrammar {
    /// Pattern phrases with no slot, matched like table keys.
    static let fixedPatternPhrases: [String] = [
        "scroll up", "scroll down", "scroll left", "scroll right", "move up", "move down", "move left", "move right",
        "move to center", "skip ahead", "skip forward", "skip back", "skip backward", "volume up", "volume down",
        "turn it up", "turn it down", "scroll to top", "scroll to bottom", "first tab", "last tab", "list tabs",
    ]

    /// Heads of the commands said with a number, matched on their own when the rest parses as a number.
    static let numberHeads: [String] = ["click", "double click", "right click", "triple click", "middle click", "move to", "zoom"]

    /// Words that keep a phrase out of the approximate pass whatever it does.
    static let hardWords: Set<String> = [
        "close", "quit", "delete", "remove", "trash", "clear", "erase", "empty", "lock", "kill", "interrupt",
        "archive", "junk", "mark", "send", "cancel", "huddle", "debugging",
    ]

    /// Whether a near miss may reach this phrase: not one that asks first, names a hard word or an irreversible verb,
    /// or does something the shortcut guard refuses, presses Return (or Control-M, Control-J) or Space without Command,
    /// deletes, locks, or changes a held state
    /// (mode, mouse button).
    /// `inflected`: the words were heard exactly but for the first verb's ending ("dragged 5 to 12"), so a numbered drag
    /// and opening a file are allowed too.
    static func allowsNear(_ phrase: String, _ actions: [Action], asksFirst: Bool, inflected: Bool = false) -> Bool {
        let words = phrase.split(separator: " ").map(String.init)
        guard !asksFirst, !actions.isEmpty, hardWords.isDisjoint(with: words), !IrreversibleGuard.namesVerb(words),
              ShortcutGuard.blocked(actions, goal: "") == nil else { return false }
        return actions.allSatisfy { action in
            switch action {
            case .pressKey(let chord):
                // Return (with any modifier, or as Control-M or Control-J) sends, and Space presses the focused
                // button: "under" must not send a Slack message. Command-Space ("spotlite") is fine.
                let returnLike = chord.key == .return || ([.m, .j].contains(chord.key) && chord.modifiers.contains(.control))
                    || (chord.key == .space && !chord.modifiers.contains(.command))
                return ![.delete, .forwardDelete].contains(chord.key) && !returnLike
                    && !(chord.key == .x && chord.modifiers.contains(.command))
            case .system(let command):
                switch command {
                case .lockScreen, .emptyTrash: return false
                default: return true
                }
            case .click, .moveCursor, .scroll, .showGrid, .zoomGrid, .showLabels, .hideOverlay, .releaseMouse,
                 .setSpokenFeedback, .adjustLook, .openApp, .openURL, .moveWindow, .findOnPage, .checkMedia, .goToTab, .listTabs,
                 .media, .volume, .menuItem:
                return true
            case .drag, .openFile:
                return inflected
            default:
                return false
            }
        }
    }

    /// Every global table key and fixed pattern phrase, the destructive ones too: a near miss closest to one of those
    /// is refused, never sent to the next closest phrase.
    static let globalNearCandidates: [NearMatch.Candidate<[Action]>] = {
        let plain = CommandGrammar(packs: PackSet([]))
        let patterns = fixedPatternPhrases.compactMap { phrase in
            plain.matchRules(phrase, frontmost: nil, textFocused: false, stop: false).map { (phrase, $0.actions) }
        }
        return (exact.map { ($0.key, $0.value) } + patterns).map { NearMatch.Candidate(phrase: $0.0, payload: $0.1) }
    }()

    /// The built-in packs' phrases per app, worked out once; installed packs are worked out per call.
    static let builtInPackNearCandidates: [String: [NearMatch.Candidate<[Action]>]] = {
        let set = PackSet.builtIns
        let apps = Set(set.packs.flatMap(\.bundleIDs))
        return Dictionary(uniqueKeysWithValues: apps.map { app in
            (app, (set.phrases(for: app) ?? [:]).map { NearMatch.Candidate(phrase: $0.key, payload: $0.value) })
        })
    }()

    private func packNearCandidates(_ bundleID: String) -> [NearMatch.Candidate<[Action]>] {
        if packs.packs.map(\.id) == PackSet.builtIns.packs.map(\.id) { return Self.builtInPackNearCandidates[bundleID] ?? [] }
        return (packs.phrases(for: bundleID) ?? [:]).map { NearMatch.Candidate(phrase: $0.key, payload: $0.value) }
    }

    /// What the global phrases a near miss may not reach do (they ask first, name a hard word, …). Hiding the overlay
    /// is never hard to undo: "cancel" is refused for its word, but "hide grit" still hides.
    static let globalRefusedActions: [[Action]] = exact.compactMap { phrase, actions in
        allowsNear(phrase, actions, asksFirst: confirmed.contains(phrase)) || actions == [.hideOverlay] ? nil : actions
    }

    /// What the phrases a near miss may not reach do, globally and in the front app's pack: a near miss never does
    /// the same thing by another name ("cancel command" is Terminal's refused "interrupt").
    private func refusedActions(_ bundleID: String?) -> [[Action]] {
        guard let bundleID, let pack = packs.phrases(for: bundleID) else { return Self.globalRefusedActions }
        let asks = packs.confirms(for: bundleID)
        return Self.globalRefusedActions + pack.compactMap { phrase, actions in
            Self.allowsNear(phrase, actions, asksFirst: asks.contains(phrase)) ? nil : actions
        }
    }

    static let numberHeadCandidates = numberHeads.map { NearMatch.Candidate(phrase: $0, payload: $0) }

    /// The words of the global phrases (table keys, fixed pattern phrases, numbered heads), for joining and splitting
    /// compounds; a front app adds its pack's phrases.
    static let globalVocabulary = PhraseVocabulary(exact.keys.sorted() + fixedPatternPhrases + numberHeads)

    static let builtInPackVocabularies: [String: PhraseVocabulary] = builtInPackNearCandidates.mapValues { candidates in
        globalVocabulary.adding(PhraseVocabulary(candidates.map(\.phrase.text)))
    }

    func phraseVocabulary(_ bundleID: String?) -> PhraseVocabulary {
        guard let bundleID else { return Self.globalVocabulary }
        if packs.packs.map(\.id) == PackSet.builtIns.packs.map(\.id) { return Self.builtInPackVocabularies[bundleID] ?? Self.globalVocabulary }
        return Self.globalVocabulary.adding(PhraseVocabulary((packs.phrases(for: bundleID) ?? [:]).keys))
    }

    /// The leads of the pattern rules (press, move, open, go, …), which no table key starts with on its own.
    static let patternLeads: Set<String> = [
        "press", "move", "scroll", "find", "drag", "zoom", "open", "go", "search", "spell", "type", "click", "select",
        "delete", "replace", "make", "say", "fix", "proofread", "translate", "rewrite", "skip", "volume", "turn", "set",
        "switch", "menu", "tab",
    ]

    /// The words that start a command: the first words of the global phrases and the pattern leads.
    static let globalStartWords: Set<String> = patternLeads.union(
        (exact.keys + fixedPatternPhrases + numberHeads).compactMap { $0.split(separator: " ").first.map(String.init) })

    /// The words that start a command, with the front app's pack phrases.
    func startWords(_ bundleID: String?) -> Set<String> {
        guard let bundleID else { return Self.globalStartWords }
        return Self.globalStartWords.union(packNearCandidates(bundleID).compactMap { $0.phrase.text.split(separator: " ").first.map(String.init) })
    }

    /// What a guessed `press` or `click <name>` may not reach on top of `allowsNear`: a chord without Command that is no
    /// table or pack phrase's chord (Control-D, Control-\ in Terminal), and a button that is hard to take back by name
    /// (Don't Save, Restart, Log Out: `LabelAssigner.nearRefused`).
    func inflectedRefuses(_ actions: [Action], frontmost bundleID: String?) -> Bool {
        actions.contains { action in
            switch action {
            case .pressKey(let chord):
                guard !chord.modifiers.contains(.command) else { return false }
                let pack = bundleID.flatMap(packs.phrases(for:)).map { Array($0.values) } ?? []
                return !Self.exact.values.contains(actions) && !pack.contains(actions)
            case .click(.element(let name), _, _):
                return LabelAssigner.nearRefused(LabelAssigner.comparable(name).joined(separator: " "))
            default:
                return false
            }
        }
    }

    /// The transcript with its first verb in its base form ("Dragged 5 to 12."): its own words, then their canonical
    /// form and compounds. Kept only when a near miss could reach it (plus a numbered drag or opening a file, and
    /// minus `inflectedRefuses`), as a near miss of the base-form words: "Closed tab." is not "close tab".
    func inflected(_ base: String, vocabulary: PhraseVocabulary, frontmost bundleID: String?, textFocused: Bool) -> GrammarMatch? {
        let folded = CommandCanonical.fold(base)
        // Like any near miss: never words left hanging on "the", "to" and the like.
        guard let last = Self.normalize(folded).last, !UtteranceMerger.functionWords.contains(last) else { return nil }
        let phrase = Self.normalize(folded).joined(separator: " ")
        var forms = [base, folded]
        let joined = CommandCanonical.compounds(folded, vocabulary: vocabulary)
        if joined != folded { forms.append(joined) }
        for form in forms {
            guard var hit = matchRules(form, frontmost: bundleID, textFocused: textFocused, stop: false) else { continue }
            guard Self.allowsNear(phrase, hit.actions, asksFirst: hit.confirm != nil, inflected: true),
                  !refusedActions(bundleID).contains(hit.actions), !inflectedRefuses(hit.actions, frontmost: bundleID) else { return nil }
            hit.kind = .approximate(phrase: phrase)
            return hit
        }
        return nil
    }

    /// `lead`: how many first words are a verbatim lead with more words after it ("select hall"); only a phrase that
    /// starts with the same words may be reached, and never a numbered head. 0 for any other transcript.
    func approximate(_ folded: String, frontmost bundleID: String?, textFocused: Bool, lead: Int = 0) -> GrammarMatch? {
        let tokens = Self.normalize(folded)
        guard let last = tokens.last, !UtteranceMerger.functionWords.contains(last) else { return nil }
        let heard = tokens.joined(separator: " ")
        // A number is never part of a near miss of a whole phrase: "volume up 11" is out of range, not "volume up".
        let hasNumber = tokens.contains { NumberWords.isNumeral($0) }
        /// The phrase's own match, when a near miss may reach it: never the actions of a phrase it may not reach.
        func resolve(_ phrase: String, as nearPhrase: String) -> GrammarMatch? {
            guard var hit = matchRules(phrase, frontmost: bundleID, textFocused: textFocused, stop: false),
                  Self.allowsNear(nearPhrase, hit.actions, asksFirst: hit.confirm != nil),
                  !refusedActions(bundleID).contains(hit.actions) else { return nil }
            hit.kind = .approximate(phrase: phrase)
            return hit
        }
        if !hasNumber {
            var scored = NearMatch.close(heard, Self.globalNearCandidates, .command)
            if let bundleID { scored += NearMatch.close(heard, packNearCandidates(bundleID), .command) }
            // "zoom" is the start of "zoom in", not a near miss of it: the rest may still be coming.
            scored = scored.filter { !$0.0.phrase.text.hasPrefix(heard + " ") }
            if lead > 0 {
                let leadWords = tokens.prefix(lead).joined(separator: " ") + " "
                scored = scored.filter { $0.0.phrase.text.hasPrefix(leadWords) }
            }
            if let near = NearMatch.pick(scored) {
                return resolve(near.candidate.phrase.text, as: near.candidate.phrase.text)
            }
        }
        for n in [2, 1] where lead == 0 && tokens.count > n && NumberWords.parse(Array(tokens[n...])) != nil {
            let head = tokens[..<n].joined(separator: " ")
            guard let near = NearMatch.best(heard: head, among: Self.numberHeadCandidates) else { continue }
            let phrase = ([near.candidate.phrase.text] + tokens[n...]).joined(separator: " ")
            if let hit = resolve(phrase, as: near.candidate.phrase.text) { return hit }
        }
        return nil
    }
}

/// The grammar commands the router may choose from for one utterance the grammar did not match (L2, plan section 4
/// "Repair a misheard command").
extension CommandGrammar {
    /// Global and front-app phrases close to `heard`: those that sound close (`NearMatch.score`, the near-miss pass's
    /// own measure) first, then those sharing at least half their words by sound ("close the other taps" shares
    /// close, other, tabs). Destructive phrases are offered too: a chosen one runs through the grammar as if heard
    /// right, so it still asks first where it would. Never a stop phrase or a longer form of a one-syllable command (its
    /// short phrase is offered, so the router's choices stay as they were), and nothing for an utterance over 8 words.
    public func routerCandidates(_ heard: String, frontmost bundleID: String?, limit: Int = RouterRequest.maxCandidates) -> [String] {
        let tokens = Self.normalize(heard)
        guard !tokens.isEmpty, tokens.count <= 8, limit > 0 else { return [] }
        let h = NearMatch.Phrase(tokens.joined(separator: " "))
        func keys(_ words: [String]) -> [String] {
            words.filter { !UtteranceMerger.functionWords.contains($0) }.map(PhoneticKey.word).filter { !$0.isEmpty }
        }
        let said = Set(keys(tokens))
        var scored: [String: Int] = [:]
        for c in Self.globalNearCandidates + (bundleID.map(packNearCandidates) ?? [])
        where !StopWords.isStop(c.phrase.text) && ShortCommandForms.added[c.phrase.text] == nil {
            let score: Int
            if let s = NearMatch.score(h, c.phrase, .command) {
                score = s
            } else {
                let words = keys(c.phrase.text.split(separator: " ").map(String.init))
                let shared = words.filter(said.contains).count
                guard shared > 0, shared * 2 >= words.count else { continue }
                score = 100 - 10 * shared + 5 * (words.count - shared)   // after every sound match
            }
            scored[c.phrase.text] = min(score, scored[c.phrase.text] ?? .max)
        }
        return scored.sorted { $0.value != $1.value ? $0.value < $1.value : $0.key < $1.key }.prefix(limit).map(\.key)
    }
}
