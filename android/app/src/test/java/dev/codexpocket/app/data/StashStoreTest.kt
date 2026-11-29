package dev.codexpocket.app.data

import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

class StashStoreTest {
    @get:Rule val folder = TemporaryFolder()
    private var now = 1_000L
    private fun store(root: File = folder.root) = StashStore(root) { now }.also { runBlocking { it.reload() } }

    @Test fun fileRoundTripKeepsEveryFieldAndUnknownOnes() {
        val note = StashNote(7, title = "标题: 含冒号\n与换行", body = "正文\n---\n第二段 ![图](7/a.png)", status = StashStatus.Doing, pinned = true,
            created = 1, updated = 2, revision = 3, project = "D:\\codex2", sourceChat = "k", sourceTitle = "来源",
            links = listOf(StashLink("chat", "会话", "D:\\codex2", "最后一句", 9)),
            extra = mapOf("issue" to kotlinx.serialization.json.JsonPrimitive("future")))
        val decoded = StashFile.decode(StashFile.encode(note), 7)
        assertEquals(note, decoded)
        assertNull("a file named for another number is not this note", StashFile.decode(StashFile.encode(note), 8))
        assertNull(StashFile.decode("no front matter", 7))
    }

    @Test fun emptyDraftsAreDiscardedAndGiveTheirNumberBack() = runBlocking {
        val store = store()
        val first = store.draft()
        assertEquals(1, first.id)
        assertNull(store.save(first))
        assertEquals("the number of a discarded last draft is reused", 1, store.draft().id)
        val kept = store.save(StashNote(1, body = "记下"))!!
        val second = store.draft()
        assertEquals(2, second.id)
        val third = store.draft()
        store.discard(second.id)
        assertEquals("only the newest number goes back", 4, store.settings.value.next)
        store.discard(third.id)
        assertEquals(3, store.settings.value.next)
        assertEquals(listOf(kept.id), store.notes.value.map { it.id })
    }

    @Test fun reloadRebuildsFromFilesAndNeverReusesAStoredNumber() = runBlocking {
        val store = store()
        store.save(store.draft().copy(body = "一"))
        store.save(store.draft().copy(body = "二"))
        File(folder.root, ".stash.json").delete()
        val again = store()
        assertEquals(listOf(2, 1), again.notes.value.map { it.id })
        assertEquals(3, again.draft().id)
    }

    @Test fun textChangesBumpTheRevisionButStatusChangesDoNot() = runBlocking {
        val store = store()
        val saved = store.save(store.draft().copy(body = "a"))!!
        val edited = store.update(saved.id) { it.copy(body = "b") }!!
        assertEquals(saved.revision + 1, edited.revision)
        val moved = store.update(saved.id) { it.copy(status = StashStatus.Done) }!!
        assertEquals(edited.revision, moved.revision)
        assertNull("emptying a note removes it", store.update(saved.id) { it.copy(body = "", title = "") })
        assertTrue(store.notes.value.isEmpty())
    }

    @Test fun mergeFoldsIntoTheOldestAndMovesAttachments() = runBlocking {
        val store = store()
        val a = store.save(store.draft().copy(body = "甲", status = StashStatus.Ready, links = listOf(StashLink("x", "", "", "", 1))))!!
        val bDraft = store.draft()
        val path = store.addAsset(bDraft.id, "png".byteInputStream(), "shot.png")
        val b = store.save(bDraft.copy(title = "乙", body = "看图 ![shot]($path)", pinned = true, links = listOf(StashLink("y", "", "", "", 2))))!!
        val merged = store.merge(listOf(b.id, a.id))!!
        assertEquals(a.id, merged.id)
        assertTrue(merged.body.startsWith("甲"))
        assertTrue(merged.body.contains("## 乙"))
        assertTrue(merged.body.contains("](${a.id}/"))
        assertNotNull(store.asset(StashText.imagePaths(merged.body).single()))
        assertTrue(merged.pinned)
        assertEquals(StashStatus.Collect, merged.status)
        assertEquals(setOf("x", "y"), merged.links.map { it.chat }.toSet())
        assertEquals(listOf(a.id), store.notes.value.map { it.id })
        assertFalse(File(folder.root, b.id.toString()).exists())
    }

    @Test fun attachmentsAreBoundedAndConfinedToTheStashFolder() = runBlocking {
        val store = store()
        try { store.addAsset(1, ByteArray(11).inputStream(), "big.bin", maxBytes = 10); fail() } catch (_: StashTooLarge) {}
        assertTrue(File(folder.root, "1").listFiles().orEmpty().isEmpty())
        assertNull(store.asset("../secret"))
        assertNull(store.asset("1/../../x"))
        val path = store.addAsset(1, "ok".byteInputStream(), "a.txt")
        assertEquals("ok", store.asset(path)!!.readText())
    }

    @Test fun groupsPutPinnedFirstHideFinishedAndFilterInEveryDimension() {
        val day = 24L * 60 * 60 * 1000
        val notes = listOf(
            StashNote(1, body = "旧的想法", updated = 0, project = "A"),
            StashNote(2, body = "置顶 修复登录", pinned = true, updated = 10 * day, project = "B"),
            StashNote(3, title = "已做完", body = "x", status = StashStatus.Done, updated = 10 * day),
            StashNote(4, body = "最近 修复列表", status = StashStatus.Ready, updated = 10 * day, project = "A"),
        )
        val all = StashFilter().groups(notes, now = 10 * day)
        assertEquals(listOf(2), all.pinned.map { it.id })
        assertEquals(listOf(4, 1), all.others.map { it.id })
        assertTrue(all.done.isEmpty())
        assertEquals(listOf(3), StashFilter(showDone = true).groups(notes, 10 * day).done.map { it.id })
        assertEquals(listOf(4, 2), StashFilter(query = "修复").groups(notes, 10 * day).let { it.others + it.pinned }.map { it.id })
        assertEquals(listOf(4), StashFilter(statuses = setOf(StashStatus.Ready)).groups(notes, 10 * day).others.map { it.id })
        assertEquals(listOf(4), StashFilter(within = StashWithin.Week, projects = setOf("A")).groups(notes, 10 * day).others.map { it.id })
        assertEquals(listOf(1), StashFilter(query = "#1").groups(notes, 10 * day).others.map { it.id })
    }
}
