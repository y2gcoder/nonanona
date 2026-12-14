package app.nonanona

import app.nonanona.supabase.Outcome
import app.nonanona.supabase.SessionCipher
import app.nonanona.supabase.SupabaseException
import app.nonanona.supabase.SupabaseSession
import com.sun.net.httpserver.HttpServer
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.net.InetSocketAddress
import java.util.concurrent.atomic.AtomicInteger

class SupabaseSessionTest {
    @get:Rule val folder = TemporaryFolder()
    private lateinit var server: HttpServer

    @Before
    fun start() {
        server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.start()
    }

    @After
    fun stop() = server.stop(0)

    @Test
    fun exchangesGoogleTokenAndRestoresTheEncryptedSession() =
        runBlocking {
            var request: JSONObject? = null
            var grant: String? = null
            server.createContext("/auth/v1/token") { exchange ->
                request = JSONObject(exchange.requestBody.readBytes().decodeToString())
                grant = exchange.requestURI.query
                val body =
                    """{"access_token":"access","refresh_token":"refresh","expires_in":3600,"user":{"id":"user","user_metadata":{"full_name":"다라"}}}"""
                        .encodeToByteArray()
                exchange.sendResponseHeaders(200, body.size.toLong())
                exchange.responseBody.use { it.write(body) }
            }
            val file = folder.newFile()
            val cipher =
                object : SessionCipher {
                    // 변환 적용 여부를 검증하는 테스트 대역. 기기에서는 AndroidKeyStore를 쓴다.
                    override fun encrypt(bytes: ByteArray): ByteArray = bytes.map { it.toInt().inv().toByte() }.toByteArray()

                    override fun decrypt(bytes: ByteArray): ByteArray = encrypt(bytes)
                }
            val url = "http://127.0.0.1:${server.address.port}"
            val session = SupabaseSession(url, "synthetic-key", file, clock = { 10_000 }, cipher = cipher)
            val signedIn = session.signInWithGoogle("google-id-token", "raw-nonce")
            assertEquals("grant_type=id_token", grant)
            assertEquals("google", request?.getString("provider"))
            assertEquals("google-id-token", request?.getString("id_token"))
            assertEquals("raw-nonce", request?.getString("nonce"))
            assertEquals("다라", signedIn.displayName)
            assertEquals(3_610_000L, signedIn.expiresAtMillis)
            assertFalse(file.readText().contains("accessToken"))
            val restored = SupabaseSession(url, "synthetic-key", file, cipher = cipher)
            assertEquals(signedIn, restored.stored())
            file.writeText("invalid")
            assertNull(restored.stored())
        }

    @Test
    fun doesNotFollowRedirectForARequestWithSessionCredentials() =
        runBlocking {
            val redirected = AtomicInteger()
            server.createContext("/rest/v1/rpc/redirect") { exchange ->
                exchange.responseHeaders.set("Location", "/rest/v1/rpc/target")
                exchange.sendResponseHeaders(307, -1)
                exchange.close()
            }
            server.createContext("/rest/v1/rpc/target") { exchange ->
                redirected.incrementAndGet()
                exchange.sendResponseHeaders(200, -1)
                exchange.close()
            }
            val file = folder.newFile()
            file.writeText("accessToken=token\nrefreshToken=refresh\nexpiresAt=60000\nuserId=user\n")
            val session = SupabaseSession("http://127.0.0.1:${server.address.port}", "synthetic-key", file, clock = { 0 })
            try {
                session.rpcRaw("redirect", JSONObject())
                fail("expected redirect rejection")
            } catch (e: SupabaseException) {
                assertEquals(Outcome.Http(307, null), e.outcome)
            }
            assertEquals(0, redirected.get())
        }
}
