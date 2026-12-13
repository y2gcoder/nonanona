package app.nonanona.localbackend

import app.nonanona.feature.account.AccountId
import app.nonanona.feature.account.AccountSession
import app.nonanona.feature.account.AuthGateway
import app.nonanona.feature.account.SignInException
import app.nonanona.feature.account.SignInFailure
import app.nonanona.feature.account.SignInProvider
import app.nonanona.supabase.SupabaseException
import app.nonanona.supabase.SupabaseSession
import app.nonanona.supabase.signInFailure
import org.json.JSONException
import org.json.JSONObject

/** 로컬 debug 모드의 인증 구현체. 실제 소셜 로그인이 아니라, 로컬 스택의 가상 계정으로 비밀번호 로그인한다. */
internal class LocalAuthGateway(
    private val session: SupabaseSession,
    private val config: LocalBackendConfig,
    notice: String,
) : AuthGateway {
    override val providers = listOf(SignInProvider.Google)
    override val testOnlyNotice: String = notice

    override suspend fun restoreSession(): AccountSession? = session.stored()?.let { AccountSession(AccountId(it.userId), it.displayName) }

    override suspend fun signIn(provider: SignInProvider): AccountSession {
        val stored =
            try {
                session.exchangeToken(
                    "password",
                    JSONObject().put("email", config.testEmail).put("password", config.testPassword),
                )
            } catch (e: SupabaseException) {
                throw SignInException(signInFailure(e.outcome))
            } catch (e: JSONException) {
                throw SignInException(SignInFailure.Unknown)
            }
        return AccountSession(AccountId(stored.userId), stored.displayName)
    }

    override suspend fun endSession() = session.clear()
}
