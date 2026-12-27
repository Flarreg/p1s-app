package com.printdeck.android.model

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import java.util.UUID

/**
 * Undo for edits made in the app (favorites, renames, queue order, adding to
 * the queue, removing models), as on the iPad. Printer commands can't be
 * taken back, so they're never recorded. The banner after an edit carries
 * an Undo button for that step only.
 */
class UndoHistory {
    class Step(val name: String, val undo: () -> Unit, val redo: () -> Unit, val token: UUID? = null) {
        val id: UUID = UUID.randomUUID()
    }

    private val undoStack = ArrayDeque<Step>()
    private val redoStack = ArrayDeque<Step>()
    private val _revision = MutableStateFlow(0)
    val revision: StateFlow<Int> = _revision

    val undoName get() = undoStack.lastOrNull()?.name
    val redoName get() = redoStack.lastOrNull()?.name
    val lastStepId get() = undoStack.lastOrNull()?.id

    fun record(name: String, token: UUID? = null, undo: () -> Unit, redo: () -> Unit) {
        undoStack.addLast(Step(name, undo, redo, token))
        while (undoStack.size > LIMIT) undoStack.removeFirst()
        redoStack.clear()
        _revision.value++
    }

    fun forget(token: UUID) {
        undoStack.removeAll { it.token == token }
        redoStack.removeAll { it.token == token }
        _revision.value++
    }

    fun undo() {
        val s = undoStack.removeLastOrNull() ?: return
        s.undo(); redoStack.addLast(s); _revision.value++
    }

    /** Undo from a banner: only if its step is still the latest. */
    fun undo(stepId: UUID) { if (lastStepId == stepId) undo() }

    fun redo() {
        val s = redoStack.removeLastOrNull() ?: return
        s.redo(); undoStack.addLast(s); _revision.value++
    }

    companion object { const val LIMIT = 50 }
}
