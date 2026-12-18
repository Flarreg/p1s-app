import Foundation
import Observation

/// Undo and redo for edits made in the app: favourites, renames, queue
/// order, adding to the queue and removing models. ⌘Z and ⇧⌘Z in the Edit menu, and an Undo button on the banner
/// that confirms each edit.
///
/// Only edits that can be put back exactly are recorded. Printer commands
/// (pause, stop, a started print) can't be taken back, so they never are.
@MainActor
@Observable
final class UndoHistory {
    struct Step {
        let id = UUID()
        /// What the menu says: "Undo Rename".
        let name: String
        let undo: () -> Void
        let redo: () -> Void
        /// Names a step that can stop being undoable, like a removal whose
        /// grace period ran out; see `forget(_:)`.
        var token: UUID?
    }

    private(set) var undoStack: [Step] = []
    private(set) var redoStack: [Step] = []
    /// Steps kept, oldest dropped first.
    static let limit = 50

    var undoName: String? { undoStack.last?.name }
    /// The step Undo would take back now. A banner keeps the id of the step
    /// it confirms, so its Undo button can't take back a later edit.
    var lastStepID: UUID? { undoStack.last?.id }
    var redoName: String? { redoStack.last?.name }

    /// Record an edit that has just been made.
    func record(_ name: String, token: UUID? = nil, undo: @escaping () -> Void, redo: @escaping () -> Void) {
        undoStack.append(Step(name: name, undo: undo, redo: redo, token: token))
        if undoStack.count > Self.limit { undoStack.removeFirst(undoStack.count - Self.limit) }
        redoStack.removeAll()
    }

    /// Drop a step that can no longer be taken back, from both stacks.
    func forget(_ token: UUID) {
        undoStack.removeAll { $0.token == token }
        redoStack.removeAll { $0.token == token }
    }

    func undo() {
        guard let step = undoStack.popLast() else { return }
        step.undo()
        redoStack.append(step)
    }

    func redo() {
        guard let step = redoStack.popLast() else { return }
        step.redo()
        undoStack.append(step)
    }
}
