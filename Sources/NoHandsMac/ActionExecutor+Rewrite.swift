import Foundation
import NoHandsCore

/// What a finished rewrite leaves for the board row and the command log: counts and a short preview, never the text.
struct RewriteReport: Equatable, Sendable {
    var from: Int
    var to: Int
    /// The first words of the answer, for the row; "no change" when the answer was the text itself.
    var preview: String
}

extension ActionExecutor {
    static let rewriteNeedsModel = "rewrite needs a model: add a Claude key or set up the local model"
    static let rewriteOff = "rewrite is off: intentBackend is off"
    static let rewriteUnreadable = "can't read the text here: rewrite needs a field NoHands can read"
    static let rewriteChanged = "the text changed: say it again"
    static let rewriteNoChange = "no change"
    static let previewWords = 6

    /// Rewrites the selection (else the last sentence before the caret) of the focused field with the model and types
    /// the answer over it, so the app's own undo takes it back. The field is read off the main actor; the text goes only
    /// to the rewriter. Before anything is typed the field is read again and must be unchanged, and a cancelled task
    /// (a spoken stop) types nothing. The text and the answer are never logged; failure messages never carry them.
    func rewriteText(_ how: RewriteInstruction) async throws -> String? {
        rewriteReport = nil
        guard let rewriter else { return rewriteUnavailable }
        let ax = self.ax
        let first = await Task.detached { ax.isTextFocused() ? (true, ax.focusedText()) : (false, nil) }.value
        if Task.isCancelled { return Self.cancelled }
        guard first.0 else { return Self.noTextField }
        guard let field = first.1, field.rangeSettable else { return Self.rewriteUnreadable }
        let subject: RewriteSubject
        do { subject = try RewriteSubject.pick(in: field.value, selection: field.selection) } catch { return error.message }

        onRewriteStart?()
        let answer: String
        do { answer = try await rewriter.rewrite(subject.text, how) } catch { return Self.rewriteFailure(error) }
        if Task.isCancelled { return Self.cancelled }
        let cleaned: String
        do { cleaned = try RewriteResult.clean(answer, source: subject.text) } catch { return error.message }

        // The user may have typed or clicked elsewhere while the model worked.
        let again = await Task.detached { ax.isTextFocused() ? ax.focusedText() : nil }.value
        if Task.isCancelled { return Self.cancelled }
        guard let again, again.value == field.value, again.selection == field.selection else { return Self.rewriteChanged }
        if cleaned == subject.text {
            rewriteReport = RewriteReport(from: subject.text.count, to: cleaned.count, preview: Self.rewriteNoChange)
            return nil
        }
        let span = subject.span
        let took = await Task.detached { ax.setSelection(span) }.value
        if Task.isCancelled { return Self.cancelled }
        guard took else { return Self.rewriteUnreadable }
        // Never one text segment with a line break in it: typing that would press a plain Return. Each line is typed, and
        // the breaks between them are Shift-Return, which adds a line without sending or submitting anything.
        let lines = cleaned.split(separator: "\n", omittingEmptySubsequences: false)
        for (n, line) in lines.enumerated() {
            await Task.yield()   // the loop is on the main actor: without a suspension a spoken stop could never land
            if Task.isCancelled { return Self.cancelled }
            if n > 0 { try input.press(KeyChord(.return, [.shift])) }
            if !line.isEmpty { try input.type(String(line)) }
        }
        hideStaleOverlay()
        let words = cleaned.split(whereSeparator: \.isWhitespace)
        rewriteReport = RewriteReport(from: subject.text.count, to: cleaned.count,
                                      preview: words.prefix(Self.previewWords).joined(separator: " ") + (words.count > Self.previewWords ? "…" : ""))
        return nil
    }

    /// Reads the selected text aloud (NH-399): read off the main actor, said by the pipeline's speaker, never logged.
    /// Nothing selected or a password field says so on the row; a long selection is cut and the row says that too.
    func readSelection() async -> String? {
        let ax = self.ax
        let read = await Task.detached { ax.selectedText() }.value
        if Task.isCancelled { return Self.cancelled }
        switch ReadAloud.plan(read) {
        case .refuse(let line): return line
        case .say(let text, let row):
            guard onReadAloud?(text) == true else { return Self.cannotReadAloud }
            addResult(row)
            return nil
        }
    }
    static let cannotReadAloud = "can't read aloud now"

    /// The row's text for a rewrite that failed: what the task loop says for the backend's own errors.
    private static func rewriteFailure(_ error: Error) -> String {
        switch error {
        case let e as RewriteError: e.message
        case let e as IntentError: PipelineText.hud(for: e) ?? cancelled
        case is CancellationError: cancelled
        default: "rewrite failed"
        }
    }

    /// The last rewrite's counts and preview, once; nil when there was none.
    func takeRewrite() -> RewriteReport? {
        defer { rewriteReport = nil }
        return rewriteReport
    }

    /// Uses the rewriter for the backend in `config` from the next rewrite on.
    public func useRewriter(config: AppConfig) {
        rewriter = TextRewriters.make(config: config)
        draftRewriter = TextRewriters.make(config: config, use: .draftEdit)
        rewriteUnavailable = config.intentBackend == .off ? Self.rewriteOff : Self.rewriteNeedsModel
    }
}
