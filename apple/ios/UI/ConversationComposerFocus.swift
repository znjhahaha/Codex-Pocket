/// Composer.kt keeps a history gesture for the whole focus session: the
/// transcript can cross its history threshold after scrolling has stopped.
struct ConversationComposerFocus: Equatable {
    var focused = false
    var keyboardVisible = false
    private(set) var restoringFocus = false
    private(set) var focusRequest = 0
    private(set) var resignRequest = 0
    private var keyboardWasVisible = false
    private var historyGestureSeen = false

    mutating func restore() {
        historyGestureSeen = false
        restoringFocus = true
        focusRequest += 1
    }

    mutating func didFocus(_ value: Bool) {
        focused = value
        restoringFocus = false
        if !value { keyboardWasVisible = false; historyGestureSeen = false }
    }

    mutating func reconcile(readingHistory: Bool, transcriptScrolling: Bool, menuOpen: Bool) {
        if !focused || restoringFocus { historyGestureSeen = false }
        else if transcriptScrolling && !menuOpen { historyGestureSeen = true }
        if focused && !menuOpen && !restoringFocus &&
            ((readingHistory && (transcriptScrolling || historyGestureSeen)) || (keyboardWasVisible && !keyboardVisible)) {
            focused = false
            keyboardWasVisible = false
            historyGestureSeen = false
            resignRequest += 1
        } else if !focused { keyboardWasVisible = false }
        else if keyboardVisible { keyboardWasVisible = true }
    }

    func compact(readingHistory: Bool, menuOpen: Bool) -> Bool {
        readingHistory && !focused && !restoringFocus && !keyboardVisible && !menuOpen
    }

    #if DEBUG
    var diagnosticDescription: String {
        "focused=\(focused) restoring=\(restoringFocus) keyboard=\(keyboardVisible) wasKeyboard=\(keyboardWasVisible) gesture=\(historyGestureSeen) focusRequest=\(focusRequest) resignRequest=\(resignRequest)"
    }
    #endif
}
