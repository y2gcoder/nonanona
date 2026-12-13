package app.nonanona.localbackend

import java.net.URI

/** 로컬 debug 모드 설정. 로컬 스택(에뮬레이터에서 본 호스트 10.0.2.2)만 받아들인다. */
class LocalBackendConfig private constructor(
    val baseUrl: String,
    val publishableKey: String,
    val testEmail: String,
    val testPassword: String,
) {
    companion object {
        private val allowedHosts = setOf("10.0.2.2", "127.0.0.1", "localhost")

        fun of(
            baseUrl: String,
            publishableKey: String,
            testEmail: String,
            testPassword: String,
        ): LocalBackendConfig? {
            if (listOf(baseUrl, publishableKey, testEmail, testPassword).any { it.isBlank() }) return null
            val uri = runCatching { URI(baseUrl) }.getOrNull() ?: return null
            val pathless = uri.rawPath.isNullOrEmpty() || uri.rawPath == "/"
            if (uri.scheme != "http" || uri.host !in allowedHosts || !pathless || uri.rawQuery != null) return null
            return LocalBackendConfig(baseUrl.trimEnd('/'), publishableKey, testEmail, testPassword)
        }
    }
}
