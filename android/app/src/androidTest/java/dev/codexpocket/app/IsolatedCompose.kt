package dev.codexpocket.app

import android.app.Activity
import android.content.Intent
import androidx.activity.ComponentActivity
import androidx.compose.ui.test.junit4.AndroidComposeTestRule
import androidx.test.ext.junit.rules.ActivityScenarioRule
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.runner.MonitoringInstrumentation
import androidx.test.runner.intercepting.InterceptingActivityFactory
import org.junit.rules.TestRule
import org.junit.runners.model.Statement

/** Use the manifest's entry point even in release QA builds, without starting the live app UI. */
internal class IsolatedActivityRule : TestRule {
    private val runner = InstrumentationRegistry.getInstrumentation() as MonitoringInstrumentation
    private val launch = ActivityScenarioRule<ComponentActivity>(Intent(runner.targetContext, MainActivity::class.java))
    fun activity(): ComponentActivity {
        lateinit var current: ComponentActivity
        launch.scenario.onActivity { current = it }
        return current
    }
    override fun apply(base: Statement, description: org.junit.runner.Description) = object : Statement() {
        override fun evaluate() {
            runner.interceptActivityUsing(object : InterceptingActivityFactory {
                override fun shouldIntercept(loader: ClassLoader, name: String, intent: Intent) =
                    name == MainActivity::class.java.name
                override fun create(loader: ClassLoader, name: String, intent: Intent): Activity = ComponentActivity()
            })
            try {
                launch.apply(base, description).evaluate()
            } finally {
                runner.useDefaultInterceptingActivityFactory()
            }
        }
    }
}

internal fun isolatedComposeRule() = AndroidComposeTestRule(IsolatedActivityRule()) { it.activity() }
