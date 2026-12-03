final class ChatPreviewEntryGate {
    private var awaitingConfirmation = false
    private var generation: UInt64 = 0

    func open(requiresConfirmation: Bool, confirm: (@escaping (Bool) -> Void) -> Void, perform: @escaping () -> Void) {
        guard !awaitingConfirmation else { return }
        guard requiresConfirmation else {
            perform()
            return
        }
        awaitingConfirmation = true
        generation &+= 1
        let current = generation
        confirm { [weak self] accepted in
            guard let self, self.awaitingConfirmation, self.generation == current else { return }
            self.awaitingConfirmation = false
            if accepted { perform() }
        }
    }
}
