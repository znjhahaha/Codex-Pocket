package dev.codexpocket.app.ui

import dev.codexpocket.app.data.*

/** Stable identities and real event times only; a refresh must not duplicate coordinator replies. */
internal sealed interface AssistantTimeline {
    val key:String
    val atMs:Long?
    data class Message(val message:AssistantChatMessage):AssistantTimeline {
        override val key="message:${message.id}"
        override val atMs=message.atMs
    }
    data class Group(val group:AssistantGroup,val tasks:List<AssistantTask>,override val atMs:Long?):AssistantTimeline {override val key="group:${group.id}"}
    data class Task(val task:AssistantTask,override val atMs:Long?):AssistantTimeline {override val key="task:${task.id}"}
    data class Question(val operation:AssistantOperation,override val atMs:Long?):AssistantTimeline {override val key="question:${operation.id}"}
    data class EndedQuestion(val input:AssistantHeldInput,override val atMs:Long?):AssistantTimeline {override val key="ended-question:${input.operationId}:${input.callId}"}
    data class Recovery(val request:AssistantRecoveryRequest,override val atMs:Long?):AssistantTimeline {override val key="recovery:${request.operationId}:${request.requestId}"}
    data class HandoffRecovery(val operation:AssistantOperation,override val atMs:Long?):AssistantTimeline {
        override val key="handoff-recovery:${operation.id}:${operation.handoffRecovery?.generation}"
    }
    data class Delivery(val delivery:AssistantDelivery):AssistantTimeline {override val key="delivery:${delivery.id}";override val atMs=delivery.atMs}
    data class History(val history:AssistantQuestionHistory):AssistantTimeline {override val key="question-history:${history.id}";override val atMs=history.atMs}
    data class Result(val operation:AssistantOperation,override val atMs:Long?):AssistantTimeline {override val key="result:${operation.id}"}
    data class Activity(val operation:AssistantOperation,val verified:Boolean,override val atMs:Long?):AssistantTimeline {override val key="activity:${operation.id}"}
}

internal fun assistantTimeline(state:AssistantUiState):List<AssistantTimeline> {
    val snapshot=state.snapshot ?: return emptyList()
    fun visible(message:AssistantChatMessage):AssistantChatMessage? = if(message.role!="Assistant") message else
        message.copy(text=assistantDisplayText(message.text)).takeIf {it.text.isNotBlank()}
    val displayed=assistantLiveMessages(state).mapNotNull(::visible)
    val itemOperations=displayed.filter {it.role=="Assistant" && it.id.startsWith("assistant-item:")}.mapNotNull {it.operationId}.toSet()
    val replies=snapshot.coordinatorReplies.mapNotNull(::visible).filter {it.operationId !in itemOperations}
    val nativeMessages=displayed.filter {it.role=="User" || it.role=="Assistant"}.map {message ->
        if(message.role=="Assistant" && message.atMs==null && message.operationId!=null) {
            message.copy(atMs=replies.firstOrNull {it.operationId==message.operationId && it.text==message.text && it.atMs!=null}?.atMs)
        } else message
    }
    val messages=(nativeMessages + replies.filter {reply ->
        displayed.none {it.role=="Assistant" && ((it.eventId!=null && it.eventId==reply.eventId) ||
            (it.operationId!=null && it.operationId==reply.operationId && it.text==reply.text && (it.memberId==null || reply.memberId==null || it.memberId==reply.memberId)))}
    }).distinctBy {it.id}
    val events=snapshot.events.groupBy {it.operationId}
    fun at(operation:String?,last:Boolean=false):Long? = operation?.let {id ->
        val times=events[id].orEmpty().mapNotNull {it.atMs}
        if(last) times.maxOrNull() else times.minOrNull()
    }
    // The active attempt is cleared on completion. A job keeps its creation time across retries,
    // so old deliveries must not become untimed rows behind the newest message.
    fun taskTime(task:AssistantTask):Long? = snapshot.job(task.id)?.createdAtMs ?: run {
        val attempts = snapshot.taskOperations(task).map { it.id }.toSet()
        snapshot.events.filter { it.taskId == task.id || it.operationId in attempts ||
            (task.activeRunId != null && it.operationId == task.activeRunId) }.mapNotNull { it.atMs }.minOrNull()
            ?: snapshot.taskArtifacts(task.id).mapNotNull { it.createdAtMs }.minOrNull()
    }
    val items=buildList {
        messages.forEach {add(AssistantTimeline.Message(it))}
        val grouped=mutableSetOf<String>()
        snapshot.groups.distinctBy {it.id}.forEach {group ->
            val tasks=snapshot.tasks.distinctBy {it.id}.filter {it.id !in grouped && (it.id in group.taskIds || snapshot.assignmentFor(it.id)?.groupId==group.id)}
            if(tasks.isNotEmpty()) {
                grouped+=tasks.map {it.id}
                val taskIds=tasks.map {it.id}.toSet()
                val time=(snapshot.events.filter {it.groupId==group.id || it.taskId in taskIds}.mapNotNull {it.atMs}+tasks.mapNotNull(::taskTime)).minOrNull()
                add(AssistantTimeline.Group(group,tasks,time))
            }
        }
        snapshot.tasks.distinctBy {it.id}.filter {it.id !in grouped}.forEach {add(AssistantTimeline.Task(it,taskTime(it)))}
        snapshot.operations.filter {it.handoffRecovery!=null && it.role=="Coordinator" && it.phase==AssistantOperationPhase.Paused && !it.suspended && it.threadId==null}
            .distinctBy {it.id}.forEach {add(AssistantTimeline.HandoffRecovery(it,at(it.id,true)))}
        snapshot.deliveries.filter {it.status != "sent"}.distinctBy {it.id}.forEach {add(AssistantTimeline.Delivery(it))}
        snapshot.questionHistory.distinctBy {it.id}.forEach {add(AssistantTimeline.History(it))}
        snapshot.operations.filter {it.question!=null && snapshot.questionHistory.none {h -> h.operationId==it.id && h.requestId==it.question.requestId}}.distinctBy {it.id}.forEach {add(AssistantTimeline.Question(it,at(it.id,true)))}
        snapshot.operations.distinctBy {it.id}.forEach {op ->
            op.heldInputs.forEach {input -> add(AssistantTimeline.EndedQuestion(input,at(op.id,true)))}
        }
        // The native request can outlive a completed coordinator turn. Keep the original phase.
        snapshot.recoveries.distinct().filter {request -> snapshot.operations.any {it.id==request.operationId && it.role=="Coordinator"}}
            .forEach {add(AssistantTimeline.Recovery(it,at(it.operationId,true)))}
        snapshot.operations.filter {it.role=="Execution" && it.phase in setOf(AssistantOperationPhase.Completed,AssistantOperationPhase.Failed) && !it.result.isNullOrBlank() && snapshot.groups.none {group -> group.requiresSummary &&
                (it.taskId in group.taskIds || snapshot.assignmentFor(it.taskId.orEmpty())?.groupId == group.id)} && messages.none {message -> message.role=="Assistant" && message.operationId==it.id && message.text==it.result}}
            .distinctBy {it.id}.forEach {add(AssistantTimeline.Result(it,at(it.id,true)))}
    }
    // Unknown timestamps keep their source order at the end; never fabricate a send time.
    val ordered=items.sortedBy {it.atMs ?: Long.MAX_VALUE}.toMutableList()
    state.activityOperations().forEach { (operation,verified) ->
        val row=AssistantTimeline.Activity(operation,verified,operation.activity.orEmpty().mapNotNull {it.startedAtMs}.minOrNull() ?: at(operation.id))
        val reply=ordered.indexOfLast {it is AssistantTimeline.Message && it.message.operationId==operation.id && it.message.role=="Assistant"}
        val source=if(reply>=0) reply else ordered.indexOfLast {it is AssistantTimeline.Message && it.message.operationId==operation.id}
        val result=ordered.indexOfLast {it is AssistantTimeline.Result && it.operation.id==operation.id}
        when {
            source>=0 -> ordered.add(source+1,row)
            result>=0 -> ordered.add(result+1,row)
            row.atMs!=null -> ordered.add(ordered.indexOfFirst {it.atMs!=null && it.atMs!!>row.atMs}.takeIf {it>=0} ?: ordered.size,row)
            operation.phase in setOf(AssistantOperationPhase.Completed,AssistantOperationPhase.Failed,AssistantOperationPhase.Paused) -> ordered.add(0,row)
            else -> ordered.add(row)
        }
    }
    return ordered
}

/** A poll may lag behind the live frame. Update the same bubble instead of hiding the remainder. */
private fun assistantLiveMessages(state:AssistantUiState):List<AssistantChatMessage> {
    val operation=state.streamingCoordinatorOpId ?: return state.messages
    if(state.snapshot?.operations?.any {it.id==operation && it.phase in setOf(AssistantOperationPhase.Completed,AssistantOperationPhase.Failed,AssistantOperationPhase.Paused)}==true)
        return state.messages
    val public=state.streamingCoordinatorMessages
    fun newest(stored:String,live:String)=assistantStreamingText(if(stored.startsWith(live)) stored else live)
    if(public==null) return state.messages.map { message ->
        if(message.role=="Assistant" && message.operationId==operation && state.streamingCoordinatorText.isNotBlank())
            message.copy(text=newest(message.text,state.streamingCoordinatorText)) else message
    }
    val byId=state.messages.associateBy {it.id}
    val live=public.filter {it.text.isNotBlank()}.map { item ->
        byId[item.id]?.let {it.copy(text=newest(it.text,item.text))}
            ?: AssistantChatMessage(item.id,"Assistant",assistantStreamingText(item.text),operationId=operation)
    }
    val ids=live.map {it.id}.toSet()
    return state.messages.filterNot {it.id in ids || (it.role=="Assistant" && it.operationId==operation && !it.id.startsWith("assistant-item:"))} + live
}
