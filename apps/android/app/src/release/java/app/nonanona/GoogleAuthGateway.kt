package app.nonanona

import android.app.Activity
import androidx.credentials.CredentialManager
import androidx.credentials.CustomCredential
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.NoCredentialException
import app.nonanona.feature.account.AccountId
import app.nonanona.feature.account.AccountSession
import app.nonanona.feature.account.InteractiveAuthGateway
import app.nonanona.feature.account.SignInException
import app.nonanona.feature.account.SignInFailure
import app.nonanona.feature.account.SignInProvider
import app.nonanona.supabase.SupabaseException
import app.nonanona.supabase.SupabaseSession
import app.nonanona.supabase.signInFailure
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import org.json.JSONException
import java.security.MessageDigest
import java.util.UUID

internal class GoogleAuthGateway(
    private val session: SupabaseSession,
    private val clientId: String,
) : InteractiveAuthGateway {
    override val providers = listOf(SignInProvider.Google)
    override val testOnlyNotice: String? = null

    override suspend fun restoreSession(): AccountSession? = session.stored()?.account()

    override suspend fun signIn(provider: SignInProvider): AccountSession = throw SignInException(SignInFailure.Unavailable)

    override suspend fun signIn(
        provider: SignInProvider,
        activity: Activity,
    ): AccountSession {
        val nonce = UUID.randomUUID().toString()
        val hashedNonce = MessageDigest.getInstance("SHA-256").digest(nonce.toByteArray(Charsets.UTF_8)).toHexString()
        val option = GetSignInWithGoogleOption.Builder(clientId).setNonce(hashedNonce).build()
        val request = GetCredentialRequest.Builder().addCredentialOption(option).build()
        val credential =
            try {
                CredentialManager.create(activity).getCredential(activity, request).credential
            } catch (_: GetCredentialCancellationException) {
                throw SignInException(SignInFailure.Cancelled)
            } catch (_: NoCredentialException) {
                throw SignInException(SignInFailure.Unavailable)
            } catch (_: GetCredentialException) {
                throw SignInException(SignInFailure.Unknown)
            }
        if (credential !is CustomCredential || credential.type != GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL) {
            throw SignInException(SignInFailure.Unknown)
        }
        val token = GoogleIdTokenCredential.createFrom(credential.data).idToken
        return try {
            session.signInWithGoogle(token, nonce).account()
        } catch (e: SupabaseException) {
            throw SignInException(signInFailure(e.outcome))
        } catch (_: JSONException) {
            throw SignInException(SignInFailure.Unknown)
        }
    }

    override suspend fun endSession() = session.clear()

    private fun SupabaseSession.Stored.account(): AccountSession = AccountSession(AccountId(userId), displayName)
}
