package dev.codexpocket.app.data

import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class AssistantStorageTest {
    @Test fun omittedFolderKeepsExistingPreparationAndCreationContracts() {
        assertEquals(buildJsonObject {}, AssistantActions.prepare().params)
        assertEquals(buildJsonObject {}, assistantConversationCreate().params)
        assertEquals(buildJsonObject { put("runtimeId", "r") }, AssistantActions.enable("r").params)
        assertEquals(buildJsonObject {}, assistantConversationCreate(" ").params)
    }

    @Test fun materialFolderNeverBecomesAProjectOrRuntimeSelection() {
        val folder = "D:\\Pocket\\会话资料"
        assertEquals(buildJsonObject { put("folder", folder) }, AssistantActions.prepare(folder).params)
        assertEquals(buildJsonObject { put("folder", folder) }, assistantConversationCreate(folder).params)
        assertEquals(buildJsonObject { put("runtimeId", "r"); put("folder", folder) }, AssistantActions.enable("r", folder).params)
        assertEquals("/home/user/Pocket", assistantStorageFolder("/home/user/Pocket"))
        for (invalid in listOf("relative/path", "D:relative", "~/Pocket", "D:/data/../other", "D:/data\nother", "\\\\server\\share", "//server/share")) {
            assertTrue(invalid, runCatching { assistantConversationCreate(invalid) }.isFailure)
        }
    }

    @Test fun serverMaterialFoldersRemainDistinctFromLegacySharedRecords() {
        val legacy = AssistantConversation.from(buildJsonObject { put("id", "old"); put("title", "旧会话") })!!
        assertNull(legacy.folder); assertNull(legacy.storagePath); assertTrue(legacy.legacy)
        val current = AssistantConversation.from(buildJsonObject {
            put("id", "new"); put("folder", "D:/Pocket/conversations"); put("storagePath", "D:/Pocket/conversations/pocket-chat-new")
        })!!
        assertFalse(current.legacy)
        assertEquals("D:/Pocket/conversations/pocket-chat-new", current.storagePath)
        val snapshot = AssistantSnapshot.from(buildJsonObject { put("defaultFolder", "D:/Pocket/conversations") })
        val state = AssistantUiState(snapshot, conversations = listOf(legacy, current))
        assertEquals(listOf("D:/Pocket/conversations"), state.storageFolders())
    }
}
