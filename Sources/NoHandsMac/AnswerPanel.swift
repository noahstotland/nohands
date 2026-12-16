import Foundation
import NoHandsCore

/// The answer panel (plan C6, decision D4): an answer the local answer step or the Claude agent's `answer` tool wrote,
/// on a multi-line panel in the draft card's look that never takes the keyboard. It closes on "close", "dismiss" or a
/// stop (`AnswerPanelContent.closes`), when a new answer replaces it, or after `AnswerPanelContent.shownFor`. It only
/// shows text: nothing on it can run.
@MainActor public final class AnswerPanel {
    private let overlay: any OverlayPresenting
    /// Called with the answer each time one shows; the pipeline speaks it when `speakAnswers` is on.
    public var onShown: ((String) -> Void)?
    /// How long a shown answer stays up. Tests shorten it.
    var closeAfter: (AnswerPanelContent) -> Duration = { $0.shownFor }
    private var timer: Task<Void, Never>?
    private var generation = 0
    public private(set) var isOpen = false

    public init(overlay: any OverlayPresenting) { self.overlay = overlay }

    /// Shows `answer` under `title`, replacing any answer up. False when the overlay cannot show it (the caller then
    /// puts the answer on the row instead).
    @discardableResult
    public func show(title: String, answer: String) -> Bool {
        let content = AnswerPanelContent(title: title, answer: answer)
        generation += 1
        timer?.cancel()
        guard overlay.showAnswerPanel(content) else { isOpen = false; return false }
        isOpen = true
        let gen = generation, wait = closeAfter(content)
        timer = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self, self.generation == gen else { return }
            self.close()
        }
        onShown?(answer)
        return true
    }

    /// Words the user said with no task running: true when they closed the panel (the words are then used up).
    public func hear(_ transcript: String) -> Bool {
        guard isOpen, AnswerPanelContent.closes(transcript) else { return false }
        close()
        return true
    }

    public func close() {
        timer?.cancel(); timer = nil
        generation += 1
        guard isOpen else { return }
        isOpen = false
        overlay.hideAnswerPanel()
    }
}
