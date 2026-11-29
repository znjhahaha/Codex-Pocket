package dev.codexpocket.app

import android.content.Intent
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.codexpocket.app.data.*
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Opt-in metadata check for one named existing conversation; never sends a message. */
@RunWith(AndroidJUnit4::class)
class ConversationConnectionDeviceTest {
    @Test fun connectedConversationHasAnAccurateStatus() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val args = InstrumentationRegistry.getArguments()
        assumeTrue(args.getString("pocketConnectionProbe") == "true")
        val context = instrumentation.targetContext
        assumeTrue(context.packageName.startsWith("dev.codexpocket.app.qa"))
        val expectedTitle = requireNotNull(args.getString("pocketConversationTitle"))
        requireLunaLivePreconditions(context, "connection-status-preflight.json")
        val report = File(context.getExternalFilesDir(null), "connection-status-rc76.json")
        val app = context.applicationContext as PocketApplication
        ActivityScenario.launch<MainActivity>(Intent(context, MainActivity::class.java)).use {
            runBlocking {
                val repo = withTimeout(30_000) { app.locations.active.filterNotNull().first() }
                fun matches(chat: ChatEntity) = chat.title.filterNot(Char::isWhitespace) == expectedTitle.filterNot(Char::isWhitespace)
                val initial = withTimeout(30_000) { repo.state.first { it.online && it.chats.any(::matches) } }
                val chat = initial.chats.filter(::matches).distinctBy { it.key }.single()
                repo.select(chat)
                val state = withTimeout(40_000) { repo.state.first {
                    it.selected?.key == chat.key && it.online &&
                        it.conversationLoadState in setOf(ConversationLoadState.Ready, ConversationLoadState.Failed)
                } }
                val access = state.accessFor()
                val recovery = state.conversationRecovery[chat.key]
                val label = state.automaticConnectionLabel()
                val snapshot = buildJsonObject {
                    put("checkedAtMs", System.currentTimeMillis()); put("title", chat.title); put("selectedKey", chat.key.encoded)
                    put("online", state.online); put("connectionPhase", state.connectionPhase); put("label", label)
                    put("animated", label?.let { !connectionLabelIsSettled(it) } ?: false)
                    put("runtimeOnline", state.activeRuntime?.online); put("ownershipVerified", state.ownershipVerifiedFor())
                    put("accessFresh", chat.key in state.accessFresh); put("accessPhase", access?.phase?.wire)
                    put("accessCanSend", access?.canSend); put("accessReason", access?.reason)
                    put("recoveryPhase", recovery?.phase); put("recoveryReason", recovery?.reason)
                    put("loadState", state.conversationLoadState.name); put("readSource", state.conversationReadSource)
                    put("settingsFresh", state.settingsFresh); put("modelCount", state.models.size); put("model", state.model)
                    put("uncertainSend", state.uncertainSend)
                }
                report.writeText(snapshot.toString())
                assertTrue("Paired transport is online", state.online)
                assertNotEquals("An online conversation must not be labelled as connecting to the computer", "连接中", label)
                if (state.ownershipVerifiedFor() && !state.uncertainSend && state.conversationLoadState == ConversationLoadState.Ready) assertNull(label)
            }
        }
    }
}
