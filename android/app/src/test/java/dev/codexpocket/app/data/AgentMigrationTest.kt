package dev.codexpocket.app.data

import android.app.Application
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.sqlite.db.SupportSQLiteOpenHelper
import androidx.sqlite.db.framework.FrameworkSQLiteOpenHelperFactory
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

/** A genuine exported v5 database, opened through PocketDatabase.create: every conversation it held is Codex's. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
class AgentMigrationTest {
    private lateinit var application: Application
    private lateinit var database: PocketDatabase
    private val desktop = ThreadKey("迁移电脑", "store", "桌面会话")
    private val cli = desktop.copy(nativeId = "cli-thread")
    private val child = desktop.copy(nativeId = "child-thread")

    @Before fun createVersionFiveDatabase() {
        application = ApplicationProvider.getApplicationContext()
        val v5 = pocketJson.parseToJsonElement(schemaFile(5).readText()).jsonObject["database"]!!.jsonObject
        assertEquals(5, v5["version"]!!.jsonPrimitive.int)
        // Robolectric's own app directory, never an installed phone's database.
        application.deleteDatabase("pocket.db")
        val helper = FrameworkSQLiteOpenHelperFactory().create(SupportSQLiteOpenHelper.Configuration.builder(application).name("pocket.db")
            .callback(object : SupportSQLiteOpenHelper.Callback(5) {
                override fun onCreate(db: SupportSQLiteDatabase) {
                    v5["entities"]!!.jsonArray.map { it.jsonObject }.forEach { entity ->
                        val table = entity["tableName"]!!.jsonPrimitive.content
                        db.execSQL(expandTable(entity["createSql"]!!.jsonPrimitive.content, table))
                        entity["indices"]?.jsonArray?.forEach { db.execSQL(expandTable(it.jsonObject["createSql"]!!.jsonPrimitive.content, table)) }
                    }
                    db.execSQL("CREATE TABLE IF NOT EXISTS room_master_table (id INTEGER PRIMARY KEY,identity_hash TEXT)")
                    db.execSQL("INSERT OR REPLACE INTO room_master_table (id,identity_hash) VALUES(42,?)", arrayOf(v5["identityHash"]!!.jsonPrimitive.content))
                }
                override fun onUpgrade(db: SupportSQLiteDatabase, oldVersion: Int, newVersion: Int) = error("The v5 seed helper must never perform an upgrade")
            }).build())
        try {
            val db = helper.writableDatabase
            assertFalse("v5 knows nothing of agents", "agent" in columns(db))
            listOf(desktop to "desktop", cli to "cli", child to "cli").forEachIndexed { index, (key, source) ->
                db.execSQL("INSERT INTO chats(`key`,runtimeId,source,title,preview,cwd,updatedAt,status,conflict,archived,pinned,isSubagent,parentThreadId,relationSource) " +
                    "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)", arrayOf<Any?>(key.encoded, "runtime-$index", source, "迁移标题 $index", "保留预览", "D:/中文项目",
                    1794040000000L + index, "idle", 0, index % 2, 1 - index % 2, if (key == child) 1 else 0, if (key == child) cli.nativeId else null,
                    if (key == child) "native" else null))
            }
            assertEquals(5, db.version)
        } finally { helper.close() }
        database = PocketDatabase.create(application)
        // Room's real open, migration and schema validation; no SQL of the test's own.
        assertEquals(7, database.openHelper.writableDatabase.version)
    }

    @After fun close() {
        if (::database.isInitialized) database.close()
        if (::application.isInitialized) application.deleteDatabase("pocket.db")
    }

    @Test fun everyConversationKeptFromBeforeIsCodexsAndNothingElseOfItChanges() = runBlocking {
        val db = database.openHelper.writableDatabase
        assertEquals(listOf("TEXT", "1", "'codex'"), columns(db)["agent"])
        // None of them was brought in from an agent's own sessions: those come only with a helper that says so.
        assertEquals(listOf("INTEGER", "1", "0"), columns(db)["imported"])
        db.query("SELECT agent FROM chats").use {
            assertEquals(3, it.count)
            while (it.moveToNext()) assertEquals(CodexAgent, it.getString(0))
        }
        val dao = database.dao()
        val kept = dao.allChats().associateBy { it.key }
        assertEquals(setOf(desktop, cli, child), kept.keys)
        assertTrue(kept.values.all { it.isCodex && it.agent == CodexAgent && !it.imported })
        assertEquals(ChatEntity(desktop, "runtime-0", "desktop", "迁移标题 0", "保留预览", "D:/中文项目", 1794040000000L, "idle", false, archived = false, pinned = true), kept[desktop])
        assertEquals(ChatEntity(child, "runtime-2", "cli", "迁移标题 2", "保留预览", "D:/中文项目", 1794040000002L, "idle", false, archived = false, pinned = true,
            isSubagent = true, parentThreadId = cli.nativeId, relationSource = "native"), kept[child])
        assertTrue(kept.getValue(cli).archived)
    }

    @Test fun anotherAgentsConversationIsKeptWithItsAgentBesideTheMigratedOnes() = runBlocking {
        val dao = database.dao()
        val theirs = ChatEntity(ThreadKey(desktop.computerId, "claude-store", "agent-thread"), "claude-rt", "cli", "Claude 的对话", "", "D:/work", 5, "idle", false, agent = "claude",
            imported = true)
        dao.putChat(theirs)
        assertEquals(theirs, dao.chat(theirs.key))
        assertFalse(dao.chat(theirs.key)!!.isCodex)
        // A row written without naming an agent, as an older build's SQL would, is Codex's by the column's own default.
        database.openHelper.writableDatabase.execSQL("INSERT INTO chats(`key`,runtimeId,source,title,preview,cwd,updatedAt,status,conflict,archived,pinned,isSubagent) " +
            "VALUES(?,?,?,?,?,?,?,?,?,?,?,?)", arrayOf<Any?>(desktop.copy(nativeId = "late").encoded, "runtime-0", "desktop", "t", "", "", 1, "idle", 0, 0, 0, 0))
        assertEquals(CodexAgent, dao.chat(desktop.copy(nativeId = "late"))!!.agent)
        assertEquals(4, dao.allChats().count { it.isCodex })
    }

    /** Each column of `chats` as (type, notnull, default). */
    private fun columns(db: SupportSQLiteDatabase): Map<String, List<String?>> {
        val result = linkedMapOf<String, List<String?>>()
        db.query("PRAGMA table_info(chats)").use {
            while (it.moveToNext()) result[it.getString(1)] = listOf(it.getString(2), it.getInt(3).toString(), if (it.isNull(4)) null else it.getString(4))
        }
        return result
    }
    private fun expandTable(sql: String, table: String) = sql.replace("$" + "{TABLE_NAME}", table)
    private fun schemaFile(version: Int): File {
        val relative = "schemas/dev.codexpocket.app.data.PocketDatabase/$version.json"
        return generateSequence(File(System.getProperty("user.dir")).absoluteFile) { it.parentFile }
            .flatMap { root -> sequenceOf(File(root, relative), File(root, "android/app/$relative")) }.firstOrNull { it.isFile }
            ?: error("Exported v$version Room schema not found from the unit-test working directory")
    }
}
