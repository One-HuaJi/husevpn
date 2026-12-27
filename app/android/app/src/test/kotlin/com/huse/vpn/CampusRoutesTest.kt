package com.huse.vpn

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CampusRoutesTest {
    @Test
    fun rejectsDefaultsMalformedNetworksAndTheGatewayItself() {
        val routes = CampusRoutes.from(listOf(
            "0.0.0.0/0", "0.0.0.0/1", "128.0.0.0/1", "::/0", "222.243.204.22/32",
            "172.19.1.1/16", "256.0.0.1/32", "172.20.0.0/33", "example.invalid/32",
        ))
        assertTrue(routes.isEmpty())
        assertNull(CampusRoutes.endpoint("222.243.204.22"))
        assertNull(CampusRoutes.endpoint("0.0.0.0"))
    }

    @Test
    fun preservesOnlyTheOtherHostsWhenANetworkCoversTheGateway() {
        val routes = CampusRoutes.from(listOf("222.243.204.0/24", "222.243.204.22/31"))
        assertEquals(8, routes.size)
        for (host in 0..255) {
            val matches = routes.count { (network, length) ->
                assertTrue(length in 25..32)
                val bytes = network.address
                assertEquals("222.243.204", network.hostAddress!!.substringBeforeLast('.'))
                (host ushr (32 - length)) == ((bytes.last().toInt() and 255) ushr (32 - length))
            }
            assertEquals(if (host == 22) 0 else 1, matches)
        }
    }

    @Test
    fun preservesExplicitCampusNetworksAndDeduplicatesHostRoutes() {
        val routes = CampusRoutes.from(listOf("172.19.0.0/16", "222.243.204.25/32", "222.243.204.25/32"))
        assertEquals(setOf("172.19.0.0/16", "222.243.204.25/32"),
            routes.map { (address, bits) -> "${address.hostAddress}/$bits" }.toSet())
    }
}
