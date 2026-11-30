package dev.codexpocket.app.data

import android.content.Context
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import java.io.File

/**
 * Stash for the whole app: the notes, the AI queue that waits for the computer, and the links that follow
 * the conversations a note was sent to. Notes belong to the phone, so they do not change with the execution location.
 */
@OptIn(ExperimentalCoroutinesApi::class, FlowPreview::class)
internal class StashService(context: Context, locationsProvider: () -> ExecutionLocations) {
    // Quick capture must not wait for the connection layer; it is started on a background thread.
    private val locations by lazy(locationsProvider)
    /** A note the app should open, asked for from outside the app (the capture sheet's "展开"). */
    val openRequests = MutableStateFlow<Int?>(null)
    val store = StashStore(File(context.filesDir, "Stash"))
    val ai = StashAi(store, call = { action, text, images, model ->
        val repository = locations.active.value ?: throw StashAiOffline()
        repository.stashAi(action.wire, text, images, model)
    })
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)

    init {
        scope.launch(Dispatchers.IO) { locations }
        scope.launch {
            locations.active.flatMapLatest { repository ->
                repository?.state?.map { it.online && "stash/ai" in it.capabilities } ?: flowOf(false)
            }.combine(ai.state.map { it.jobs.isNotEmpty() }) { available, waiting -> available && waiting }
                .distinctUntilChanged()
                .collect { ready -> if (ready) scope.launch { ai.drain() } }
        }
        scope.launch {
            locations.active.filterNotNull().flatMapLatest { it.stashSent }.collect { sent -> linkSent(sent) }
        }
        scope.launch { locations.active.filterNotNull().collect { repository -> repository.stashNote = store::note } }
        scope.launch {
            locations.active.filterNotNull().flatMapLatest { repository -> repository.state.map { it.chats } }
                .debounce(2_000).collect { chats -> refreshLinks(chats) }
        }
    }

    /** Saves an editor's text after its page has gone; an empty new note is dropped with its number. */
    fun persistDetached(note: StashNote) = scope.launch {
        if (store.note(note.id) == null) { if (note.blank) store.discard(note.id) else store.save(note) }
        else store.update(note.id) { it.copy(title = note.title, body = note.body) }
    }

    /** Deletes notes after the page that offered to bring them back has gone. */
    fun deleteDetached(ids: Collection<Int>) = scope.launch { store.delete(ids) }

    /** Sending `[Stash #N]` ties the conversation to the note and moves the note on to "实施中". */
    private suspend fun linkSent(sent: StashSent) {
        val key = sent.chat.key.encoded
        StashText.markers(sent.text).forEach { id ->
            store.update(id) { note ->
                val link = StashLink(key, sent.chat.title, sent.chat.cwd, note.links.firstOrNull { it.chat == key }?.last.orEmpty(), System.currentTimeMillis())
                note.copy(status = if (note.status < StashStatus.Doing) StashStatus.Doing else note.status,
                    project = note.project ?: sent.chat.cwd.takeIf(String::isNotBlank),
                    links = note.links.filterNot { it.chat == key } + link)
            }
        }
    }

    /** A linked conversation's latest title and last line, recorded once its turn has ended. */
    private suspend fun refreshLinks(chats: List<ChatEntity>) {
        val byKey = chats.associateBy { it.key.encoded }
        store.notes.value.filter { note -> note.links.any { it.chat in byKey } }.forEach { note ->
            val updated = note.links.map { link ->
                val chat = byKey[link.chat]?.takeUnless { it.status.lowercase() in setOf("active", "inprogress", "in_progress", "running") } ?: return@map link
                if (chat.title == link.title && chat.preview == link.last) link
                else link.copy(title = chat.title, last = chat.preview.take(240), project = chat.cwd.ifBlank { link.project })
            }
            if (updated != note.links) store.update(note.id) { it.copy(links = updated) }
        }
    }
}
