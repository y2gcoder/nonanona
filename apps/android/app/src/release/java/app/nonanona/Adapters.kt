package app.nonanona

import android.content.Context
import app.nonanona.feature.account.UnavailableAuthGateway
import app.nonanona.feature.trip.UnavailableTripGateway
import app.nonanona.supabase.SupabaseSession
import app.nonanona.supabase.SupabaseSettlementGateway
import app.nonanona.supabase.SupabaseTripGateway
import java.io.File

internal fun createAdapters(context: Context): Adapters {
    val url = BuildConfig.SUPABASE_URL.trimEnd('/')
    val key = BuildConfig.SUPABASE_PUBLISHABLE_KEY
    val clientId = BuildConfig.GOOGLE_WEB_CLIENT_ID
    if (!Regex("https://[a-z0-9]+\\.supabase\\.co").matches(url) ||
        !key.startsWith("sb_publishable_") ||
        !clientId.endsWith(".apps.googleusercontent.com")
    ) {
        return Adapters(UnavailableAuthGateway, UnavailableTripGateway)
    }
    val session =
        SupabaseSession(
            url,
            key,
            File(context.noBackupFilesDir, "supabase-auth/${url.substringAfter("://")}.bin"),
            cipher = KeystoreSessionCipher(url),
        )
    return Adapters(
        auth = GoogleAuthGateway(session, clientId),
        trips = SupabaseTripGateway(session),
        settlement = SupabaseSettlementGateway(session),
        uploadUi = ReceiptUploadSection,
        inviteHost = BuildConfig.INVITE_HOST.takeIf { it.isNotEmpty() },
    )
}
