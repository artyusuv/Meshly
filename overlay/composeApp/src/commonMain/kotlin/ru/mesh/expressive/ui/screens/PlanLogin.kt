package ru.mesh.expressive.ui.screens

import androidx.compose.material3.*
import androidx.compose.runtime.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import ru.mesh.expressive.data.ai.*

interface ChatReply {
    fun finish(answer: String, error: String)
}

interface ChatPlanBridge {
    fun connect()
    fun disconnect()
    fun answer(prompt: String, reply: ChatReply)
}

private var plan: ChatPlanBridge? = null
private var planName by mutableStateOf("")
private var status by mutableStateOf("")
fun installChatPlan(bridge: ChatPlanBridge) { plan = bridge }
fun updateChatPlan(model: String, message: String) {
    planName = model
    status = message
}

internal fun activeAi(store: AiEndpointStore): AiEndpoint? =
    if (planName.isBlank()) store.activeReadyEndpoint()
    else AiEndpoint("chatgpt-plan", "ChatGPT", "chatgpt:plan", model = planName)

internal suspend fun planAnswer(prompt: String): Result<String> = withContext(Dispatchers.Main) {
    val bridge = plan ?: return@withContext Result.failure(IllegalStateException("Нет подключения ChatGPT"))
    suspendCancellableCoroutine { continuation ->
        bridge.answer(prompt, object : ChatReply {
            override fun finish(answer: String, error: String) {
                if (continuation.isActive) continuation.resume(if (error.isBlank()) Result.success(answer)
                    else Result.failure(IllegalStateException(error)))
            }
        })
    }
}

@Composable
internal fun PlanLogin() {
    val bridge = plan ?: return
    ListItem(headlineContent = { Text("ChatGPT · Plus / Pro") }, supportingContent = {
        Text("При подключении запросы ИИ отправляются через тариф ChatGPT вместо выбранного API. Действуют лимиты аккаунта.")
    })
    if (status.isNotBlank()) Text(status)
    if (planName.isBlank()) {
        Button(onClick = { bridge.connect() }) { Text("Continue with ChatGPT") }
    } else {
        Text("Активная модель · " + planName)
        OutlinedButton(onClick = { bridge.disconnect() }) { Text("Отключить ChatGPT") }
    }
}
