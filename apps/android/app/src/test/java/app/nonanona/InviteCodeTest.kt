package app.nonanona

import app.nonanona.feature.trip.InviteCode
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class InviteCodeTest {
    @Test
    fun parsesInviteLink() {
        assertEquals(InviteCode("SYNTHINVITE01"), InviteCode.fromLink("nonanona://invite/SYNTHINVITE01"))
        assertEquals(InviteCode("SYNTHINVITE01"), InviteCode.fromLink("nonanona://invite/SYNTHINVITE01/?from=chat"))
    }

    @Test
    fun rejectsOtherLinks() {
        assertNull(InviteCode.fromLink("https://example.com/invite/SYNTHINVITE01"))
        assertNull(InviteCode.fromLink("nonanona://invite/short"))
        assertNull(InviteCode.fromLink("nonanona://invite/has space in it"))
        assertNull(InviteCode.fromLink("nonanona://invite/../../etc"))
    }

    @Test
    fun acceptsHttpsInviteOnlyFromConfiguredHostAndPath() {
        val host = "pilot.example.com"
        assertEquals(InviteCode("SYNTHINVITE01"), InviteCode.fromLink("https://$host/invite/SYNTHINVITE01/?from=chat", host))
        assertNull(InviteCode.fromLink("https://$host.evil.example/invite/SYNTHINVITE01", host))
        assertNull(InviteCode.fromLink("https://other.example@$host/invite/SYNTHINVITE01", host))
        assertNull(InviteCode.fromLink("https://$host:444/invite/SYNTHINVITE01", host))
        assertNull(InviteCode.fromLink("https://$host/other/SYNTHINVITE01", host))
        assertNull(InviteCode.fromLink("https://$host/invite/SYNTH%49NVITE01", host))
    }
}
