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
    static func allowsNear(_ phrase: String, _ actions: [Action], asksFirst: Bool) -> Bool {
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
                 .setSpokenFeedback, .openApp, .openURL, .moveWindow, .findOnPage, .checkMedia, .goToTab, .listTabs,
                 .media, .volume, .menuItem:
                return true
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

    func approximate(_ folded: String, frontmost bundleID: String?, textFocused: Bool) -> GrammarMatch? {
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
            if let near = NearMatch.pick(scored) {
                return resolve(near.candidate.phrase.text, as: near.candidate.phrase.text)
            }
        }
        for n in [2, 1] where tokens.count > n && NumberWords.parse(Array(tokens[n...])) != nil {
            let head = tokens[..<n].joined(separator: " ")
            guard let near = NearMatch.best(heard: head, among: Self.numberHeadCandidates) else { continue }
            let phrase = ([near.candidate.phrase.text] + tokens[n...]).joined(separator: " ")
            if let hit = resolve(phrase, as: near.candidate.phrase.text) { return hit }
        }
        return nil
    }
}
