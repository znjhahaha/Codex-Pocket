package dev.codexpocket.app.ui

import dev.codexpocket.app.data.*
import androidx.compose.runtime.*

internal val LocalConnectionLoading = staticCompositionLocalOf { false }

@Composable
internal fun ConnectionPresentation(state: PocketState, grace: ConnectionGraceWindow, content: @Composable (PocketState) -> Unit) {
    val shown = state.withConnectionGrace(grace)
    CompositionLocalProvider(LocalConnectionLoading provides shown.connectionLoading) { content(shown) }
}

/** Directory refresh is independent of transport recovery. Terminal auth errors never spin. */
internal val PocketState.restoringConnection: Boolean
    get() = connectionLoading || (!connectionGraceExpired && paired && !online && connectionPhase in setOf("connecting", "authenticating", "syncing", "recovering"))
