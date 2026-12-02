package dev.codexpocket.app

import androidx.test.ext.junit.rules.ActivityScenarioRule
import androidx.test.platform.app.InstrumentationRegistry
import dev.codexpocket.app.data.SessionMode
import dev.codexpocket.app.data.creationRuntimes
import dev.codexpocket.app.data.sessionModes
import dev.codexpocket.wire.ExecutionTargetKind
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test

/** Opt-in, isolated QA package with the phone environment. Never sends a model turn. */
class PhoneSessionReadinessDeviceTest {
    @get:Rule val activity = ActivityScenarioRule(MainActivity::class.java)

    @Test fun selectPhoneAndCreateAnOrdinaryCliSession() = runBlocking {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val context = instrumentation.targetContext
        assumeTrue(context.packageName.endsWith(".qa") &&
            InstrumentationRegistry.getArguments().getString("phoneReadiness") == "1")
        val locations = (context.applicationContext as PocketApplication).locations
        val saved = locations.directory.value.targets.firstOrNull { it.kind == ExecutionTargetKind.ThisPhone }
        withTimeout(180_000) {
            if (saved == null) locations.connectThisPhone().join() else locations.select(saved.id).join()
        }
        assertEquals(locations.error.value ?: locations.thisPhone.preparation.value?.message,
            ExecutionTargetKind.ThisPhone, locations.activeLocation.value?.target?.kind)
        val repo = requireNotNull(locations.activeLocation.value).repository
        val online = withTimeout(45_000) { repo.state.first { it.online } }
        assertEquals(listOf(SessionMode.Cli), online.sessionModes)
        val previous = online.selected?.key
        val projects = locations.thisPhone.layout.projects
        withTimeout(90_000) { repo.create(SessionMode.Cli, projects.path, linkProject = true).join() }
        val result = repo.state.value
        assertNull("Creation failed: ${repo.connectionDiagnostics().takeLast(4)}", result.actionStatus["create"]?.error)
        val chat = requireNotNull(result.selected)
        assertNotEquals(previous, chat.key)
        assertEquals(projects.path, chat.cwd)
        val runtime = result.creationRuntimes(SessionMode.Cli).single {
            it.id == chat.runtimeId && it.configStoreId == chat.key.configStoreId
        }
        assertEquals(online.computerId, chat.key.computerId)
        instrumentation.sendStatus(0, android.os.Bundle().apply {
            putString("phoneSession", "role=${runtime.role} stage=${runtime.readinessStage} " +
                "thread=${chat.key.nativeId} cwd=${chat.cwd}")
        })
    }
}
