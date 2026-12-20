import AppKit

extension Task where Success == Void, Failure == Never {
    /// Runs the work after a pause, unless it's cancelled first.
    @MainActor @discardableResult
    static func after(_ pause: Duration, _ work: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        Task<Void, Never> { @MainActor in
            try? await Task<Never, Never>.sleep(for: pause)
            if !Task<Never, Never>.isCancelled { work() }
        }
    }
}

extension NSText {
    /// Selects everything in the field that just got the keyboard, so typing replaces it.
    /// The field may not have it yet. Then the page still does, and must be left alone; AppKit selects the field's text itself.
    @MainActor static func selectAllInFocusedField() {
        DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSText)?.selectAll(nil) }
    }
}
