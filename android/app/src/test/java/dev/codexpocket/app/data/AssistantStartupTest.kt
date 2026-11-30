package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class AssistantStartupTest {
    private val environment = listOf("runtime", "account", "capabilities").map { AssistantStartupStage(it, "ready") }

    @Test fun rc65RetainedRequestIsPreparedButCannotDispatchAndOtherBlocksRemainFailures() {
        val ready = AssistantSnapshot.from(pocketJson.parseToJsonElement("""{
          "enabled":true,"ready":true,"runtimeReady":true,"preparationStatus":"ready",
          "error":"retained_native_request_requires_response",
          "startupStages":[{"id":"runtime","status":"ready"},{"id":"account","status":"ready"},
            {"id":"capabilities","status":"ready"},{"id":"coordinator","status":"blocked","recoveryAction":"inspect_runtime_host_and_retry"}],
          "pendingRequests":[{"method":"item/tool/call","operationId":"original","requestId":"n:14","recoveryAction":"reject_original_tool_answer"}]
        }""").jsonObject)
        for (version in listOf(1, 2)) {
            val snapshot = ready.copy(protocolVersion=version,acceptingMessages=false)
            assertTrue(snapshot.prepared)
            assertNull(snapshot.preparationFailure)
            assertNotNull(snapshot.messageWaiting)
            assertNotNull("The old explicit request block cannot be bypassed by admission alone",snapshot.copy(acceptingMessages=true).messageWaiting)
            assertFalse(snapshot.needsAutomaticPreparation)
            assertEquals(listOf(AssistantRecoveryRequest("original","n:14")),snapshot.recoveries)
            assertNull(AssistantUiState(snapshot,preparationError="旧准备错误").preparationFailure)
            for (invalid in listOf(snapshot.copy(errorCode="assistant_runtime_unavailable"), snapshot.copy(errorCode=null),
                snapshot.copy(ready=false), snapshot.copy(preparationStatus=null), snapshot.copy(startupStages=snapshot.startupStages.filterNot {it.id=="account"}),
                snapshot.copy(startupStages=snapshot.startupStages.map {if(it.id=="account") it.copy(status="blocked",recoveryAction="login_with_codex_cli") else it}))) {
                assertFalse(invalid.prepared)
                assertNotNull("Only the exact retained error with positive environment evidence is compatible",invalid.preparationFailure)
            }
            val recovered = snapshot.copy(errorCode=null,recoveries=emptyList(),startupStages=environment,acceptingMessages=true)
            assertTrue(recovered.prepared)
            assertNull(recovered.messageWaiting)
            if(version==2) {
                assertTrue(recovered.copy(acceptingMessages=false).prepared)
                assertNotNull(recovered.copy(acceptingMessages=false).messageWaiting)
                assertNull("Explicit v2 admission still permits an independent goal",recovered.copy(recoveries=ready.recoveries).messageWaiting)
            }
        }
    }

    @Test fun reconciliationIsWaitingEvenWithTheOldRuntimeUnavailableClassification() {
        for (code in listOf(null, "service_reconciliation_required", "assistant_runtime_unavailable")) {
            val snapshot = AssistantSnapshot(enabled = true, ready = false, preparationStatus = "recoverable_error", errorCode = code,
                startupStages = environment + AssistantStartupStage("coordinator", "reconciling"))
            assertFalse(snapshot.prepared)
            assertNull(code, snapshot.preparationIssue)
            // Named as a wait, never as a check of the computer's state.
            assertEquals("马上就好", snapshot.preparationWaiting)
        }
    }

    @Test fun startingAndReadyEnvironmentDoNotReportPreparationFailure() {
        for (status in listOf("starting", "preparing", "ready")) {
            val snapshot = AssistantSnapshot(enabled = true, ready = false, preparationStatus = status)
            assertNull(snapshot.preparationIssue)
            assertFalse(snapshot.prepared)
            assertNotNull(snapshot.preparationWaiting)
        }
    }

    @Test fun realFailuresTakePriorityOverCoordinatorReconciliationAndReadyFlags() {
        for ((code, hint) in listOf("assistant_needs_login" to "登录", "assistant_missing_cli" to "CLI",
            "assistant_missing_config" to "配置", "assistant_model_unavailable" to "模型")) {
            val snapshot = AssistantSnapshot(enabled = true, ready = true, acceptingMessages = true, protocolVersion = 2,
                preparationStatus = "starting", errorCode = code,
                startupStages = environment + AssistantStartupStage("coordinator", "reconciling"))
            assertFalse(snapshot.prepared)
            assertTrue(snapshot.preparationIssue!!.contains(hint))
        }
        val blocked = AssistantSnapshot(enabled = true, ready = false, errorCode = "assistant_runtime_unavailable",
            startupStages = environment + AssistantStartupStage("coordinator", "blocked", "inspect_runtime_host_and_retry"))
        assertNotNull(blocked.preparationIssue)
        assertNull(blocked.preparationWaiting)
        assertNotNull(blocked.copy(startupStages = emptyList()).preparationIssue)
    }

    @Test fun missingOrUnknownStagesNeverClaimReadyAndLegacySnapshotsStillWork() {
        val base=buildJsonObject {put("enabled",true);put("ready",true)}
        assertTrue(AssistantSnapshot.from(base).prepared)
        val incomplete=JsonObject(base + ("startupStages" to buildJsonArray {
            add(buildJsonObject {put("id","runtime");put("status","ready")})
            add(buildJsonObject {put("id","account");put("status","ready")})
        }))
        assertFalse(AssistantSnapshot.from(incomplete).prepared)
        val stages=listOf("runtime","account","capabilities","coordinator")
        val ready=JsonObject(base + ("startupStages" to buildJsonArray {stages.forEach {id -> add(buildJsonObject {put("id",id);put("status","ready")})}}))
        assertTrue(AssistantSnapshot.from(ready).prepared)
        assertFalse(AssistantSnapshot.from(ready).copy(startupStages=listOf(AssistantStartupStage("runtime","unknown"))).prepared)
    }
}
