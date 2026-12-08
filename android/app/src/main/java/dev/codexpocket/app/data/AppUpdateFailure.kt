package dev.codexpocket.app.data

internal class UpdateRequestFailure(val status: Int, val limited: Boolean) : java.io.IOException("Update HTTP $status")

internal fun updateCheckMessage(error: Exception): String = when (error) {
    is UpdateRequestFailure -> if (error.limited) "更新请求过于频繁，GitHub 暂时限制了请求。请稍后再试，或打开发布页"
        else if (error.status == 404) "发布的版本信息暂时不可用，可以打开发布页查看"
        else "更新服务暂时无法提供版本信息，请稍后再试，或打开发布页"
    is java.net.SocketTimeoutException -> "检查更新超时，请稍后再试，或打开发布页"
    is java.io.IOException -> "暂时无法访问更新地址，请检查网络后重试，或打开发布页"
    is kotlinx.serialization.SerializationException, is IllegalArgumentException -> "发布的版本信息无法读取，可以打开发布页查看"
    else -> "检查更新未完成，请稍后再试，或打开发布页"
}
