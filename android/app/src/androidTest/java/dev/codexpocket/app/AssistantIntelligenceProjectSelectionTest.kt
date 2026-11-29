package dev.codexpocket.app

import androidx.test.ext.junit.runners.AndroidJUnit4
import dev.codexpocket.app.data.*
import org.junit.Assert.*
import org.junit.Test
import org.junit.runner.RunWith

/** Pure selection checks: no Activity, network, model, or persisted live-run mutation. */
@RunWith(AndroidJUnit4::class)
class AssistantIntelligenceProjectSelectionTest {
    private val saved = AssistantWorkspaceChoice("runtime-before", "project-thread", "project", configStoreId = "store").selectionKey
    private fun chat(runtime: String = "runtime-after", computer: String = "computer", store: String = "store",
        thread: String = "project-thread", cwd: String = "D:\\codex2") =
        ChatEntity(ThreadKey(computer, store, thread), runtime, "desktop", "project", "", cwd, 0, "idle", false)

    private fun state(chats: List<ChatEntity> = listOf(chat()), computer: String = "computer") = PocketState(
        computerId = computer, online = true, chats = chats,
        runtimes = chats.map { RuntimeInfo(it.runtimeId, "desktop", "test", it.key.configStoreId, true, setOf(it.key.nativeId), emptySet()) }
    )

    @Test fun restartedRuntimeKeepsTheExactProjectIdentity() {
        val result = resolveIntelligenceProject(state(), saved, "computer")
        assertEquals("runtime-after", result.runtimeId)
        assertEquals("store", result.configStoreId)
        assertEquals("project-thread", result.threadId)
        assertEquals(result, resolveIntelligenceProject(state(), result.selectionKey, "computer"))
    }

    @Test fun computerStoreThreadAndDirectoryCannotBeSubstituted() {
        val changed = listOf(
            state(listOf(chat(computer = "other")), computer = "other"),
            state(listOf(chat(store = "other"))),
            state(listOf(chat(thread = "other"))),
            state(listOf(chat(cwd = "D:/another-project"))),
            state(emptyList())
        )
        changed.forEach { candidate ->
            val failure = runCatching { resolveIntelligenceProject(candidate, saved, "computer") }.exceptionOrNull()
            assertTrue("Must reject a missing or different project even if its title matches",
                failure is IllegalStateException || failure is IllegalArgumentException)
        }
    }

    @Test fun ambiguousLiveOwnersCannotSelectAnArbitraryRuntime() {
        val candidate = state(listOf(chat("runtime-before"), chat("runtime-after")))
        assertTrue(runCatching { resolveIntelligenceProject(candidate, saved, "computer") }.exceptionOrNull() is IllegalStateException)
    }

    @Test fun offlinePreviousRuntimeDoesNotHideItsCurrentReplacement() {
        val candidate = state(listOf(chat("runtime-before"), chat("runtime-after"))).let { state ->
            state.copy(runtimes = state.runtimes.map { if (it.id == "runtime-before") it.copy(online = false) else it })
        }
        assertEquals("runtime-after", resolveIntelligenceProject(candidate, saved, "computer").runtimeId)
    }

    @Test fun independentReadOnlyTaskMaySelectAnotherLoadedSourceInTheSameProjectAndStore() {
        val candidate = state(listOf(chat(thread = "available-source")))
        val choice = resolveIntelligenceProject(candidate, saved, "computer", newReadOnlyTask = true)
        assertEquals("available-source", choice.threadId)
        assertEquals("store", choice.configStoreId)
        // Continuing the original job still cannot substitute this source.
        assertTrue(runCatching { resolveIntelligenceProject(candidate, saved, "computer") }.isFailure)
        assertEquals(choice, resolveIntelligenceProject(candidate, choice.selectionKey, "computer"))
    }

    @Test fun independentSourceStillRequiresOriginalComputerStoreDirectoryAndLoadedOwnership() {
        val candidates = listOf(state(listOf(chat(computer = "other")), computer = "other"),
            state(listOf(chat(store = "other"))), state(listOf(chat(cwd = "D:/another-project"))),
            state().let { it.copy(runtimes = it.runtimes.map { runtime -> runtime.copy(loadedThreadIds = emptySet()) }) },
            state(listOf(chat("runtime-one", thread = "ambiguous"), chat("runtime-two", thread = "ambiguous"))))
        candidates.forEach { candidate ->
            assertTrue(runCatching { resolveIntelligenceProject(candidate, saved, "computer", newReadOnlyTask = true) }.isFailure)
        }
    }
}
