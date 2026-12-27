package com.huse.vpn

import java.net.InetAddress

internal object CampusRoutes {
    // mobile-ffi/src/lib.rs SERVER. The TLS transport and heartbeat must stay outside TUN.
    const val GATEWAY = "222.243.204.22"
    private val gateway = checkNotNull(ipv4(GATEWAY))

    private fun ipv4(text: String): Int? {
        val parts = text.split('.')
        if (parts.size != 4) return null
        var address = 0
        for (part in parts) {
            val octet = part.toIntOrNull() ?: return null
            if (octet !in 0..255 || part != octet.toString()) return null
            address = (address shl 8) or octet
        }
        return address
    }

    private fun address(bits: Int) =
        InetAddress.getByAddress(ByteArray(4) { (bits ushr (24 - it * 8)).toByte() })

    fun endpoint(text: String): InetAddress? {
        val bits = ipv4(text) ?: return null
        if (bits == gateway || (bits ushr 24) !in 1..223) return null
        return address(bits).takeUnless { it.isLoopbackAddress }
    }

    fun configureDns(
        servers: List<String>,
        routes: Set<Pair<InetAddress, Int>>,
        addDnsServer: (InetAddress) -> Unit,
        addRoute: (InetAddress, Int) -> Unit,
    ) {
        for (server in servers.distinct()) {
            val dns = endpoint(server) ?: continue
            addDnsServer(dns)
            if ((dns to 32) !in routes) addRoute(dns, 32)
        }
    }

    fun from(cidrs: List<String>): Set<Pair<InetAddress, Int>> = buildSet {
        for (cidr in cidrs) {
            val prefix = cidr.substringAfter('/', "").toIntOrNull() ?: continue
            // Never install a default or a split-default route.
            if (prefix !in 2..32) continue
            val network = ipv4(cidr.substringBefore('/')) ?: continue
            val mask = -1 shl (32 - prefix)
            if (network == 0 || (network and mask) != network) continue
            if ((gateway and mask) != network) {
                add(address(network) to prefix)
                continue
            }
            // API 26 has no excludeRoute. Keep each sibling subnet on the path
            // down to the gateway /32, so nearby campus hosts remain reachable.
            for (length in (prefix + 1)..32) {
                val bit = 1 shl (32 - length)
                val sibling = (gateway and -bit) xor bit
                add(address(sibling) to length)
            }
        }
    }
}
