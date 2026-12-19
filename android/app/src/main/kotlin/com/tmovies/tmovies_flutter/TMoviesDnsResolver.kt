package com.tmovies.tmovies_flutter

import android.content.Context
import android.util.Base64
import android.util.Log
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.ByteArrayOutputStream
import java.net.InetAddress
import java.net.UnknownHostException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

/**
 * Per-app DNS-over-HTTPS (RFC 8484) resolver for Android Media3 / ExoPlayer.
 * Mirrors the Flutter `DnsService` setting stored in `FlutterSharedPreferences`.
 */
object TMoviesDnsResolver : Dns {
    private const val TAG = "TMoviesDns"
    private const val PREFS_NAME = "FlutterSharedPreferences"
    private const val PREF_KEY = "flutter.custom_dns_provider"

    private data class CacheEntry(
        val addresses: List<InetAddress>,
        val blocked: Boolean,
        val expiresAtMs: Long,
    )

    @Volatile
    private var provider: String = "System Default"

    private val cache = ConcurrentHashMap<String, CacheEntry>()

    // Dedicated bootstrap client using system DNS to query literal DoH IPs
    // (1.1.1.1 / 94.140.14.14 / 8.8.8.8) without re-entering TMoviesDnsResolver.
    private val dohClient: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .dns(Dns.SYSTEM)
            .connectTimeout(4, TimeUnit.SECONDS)
            .readTimeout(4, TimeUnit.SECONDS)
            .callTimeout(5, TimeUnit.SECONDS)
            .build()
    }

    val videoHttpClient: OkHttpClient by lazy {
        val dispatcher = okhttp3.Dispatcher().apply {
            maxRequests = 64
            maxRequestsPerHost = 12
        }
        OkHttpClient.Builder()
            .dns(this)
            .dispatcher(dispatcher)
            .followRedirects(true)
            .followSslRedirects(true)
            .connectionPool(okhttp3.ConnectionPool(8, 2, TimeUnit.MINUTES))
            .retryOnConnectionFailure(true)
            .connectTimeout(8, TimeUnit.SECONDS)
            .readTimeout(20, TimeUnit.SECONDS)
            .build()
    }

    fun initFromPrefs(context: Context) {
        try {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val saved = prefs.getString(PREF_KEY, "System Default") ?: "System Default"
            setProvider(saved)
        } catch (e: Exception) {
            Log.w(TAG, "Failed reading DNS pref: ${e.message}")
        }
    }

    fun setProvider(label: String) {
        val normalized = normalizeProvider(label)
        if (provider != normalized) {
            provider = normalized
            cache.clear()
            videoHttpClient.connectionPool.evictAll()
            Log.i(TAG, "Switched native DNS provider to $normalized")
        }
    }

    private fun normalizeProvider(raw: String): String = when (raw.trim().lowercase()) {
        "adguard" -> "AdGuard"
        "cloudflare", "1.1.1.1" -> "Cloudflare"
        "google", "8.8.8.8" -> "Google"
        else -> "System Default"
    }

    private fun dohBaseUrl(current: String): String? = when (current) {
        "AdGuard" -> "https://94.140.14.14/dns-query"
        "Cloudflare" -> "https://1.1.1.1/dns-query"
        "Google" -> "https://8.8.8.8/dns-query"
        else -> null
    }

    private fun shouldBypass(hostname: String): Boolean {
        if (hostname.isEmpty()) return true
        val lower = hostname.lowercase()
        if (lower == "localhost" || lower.endsWith(".local")) return true
        return isLiteralIp(hostname)
    }

    private fun isLiteralIp(host: String): Boolean {
        // IPv4 literal
        val v4 = Regex("""^\d{1,3}(\.\d{1,3}){3}$""")
        if (v4.matches(host)) return true
        // IPv6 literal (contains colons)
        return host.contains(':')
    }

    override fun lookup(hostname: String): List<InetAddress> {
        val active = provider
        val baseUrl = dohBaseUrl(active)
        if (baseUrl == null || shouldBypass(hostname)) {
            return Dns.SYSTEM.lookup(hostname)
        }

        val key = "$active|${hostname.lowercase()}"
        val now = System.currentTimeMillis()
        val cached = cache[key]
        if (cached != null && now < cached.expiresAtMs) {
            if (cached.blocked) {
                throw UnknownHostException("Blocked by $active DNS: $hostname")
            }
            if (cached.addresses.isNotEmpty()) {
                return cached.addresses
            }
        }

        return try {
            val v4 = queryDoH(baseUrl, hostname, qtype = 1)
            if (v4.blocked) {
                cache[key] = CacheEntry(emptyList(), true, now + v4.ttlSeconds * 1000L)
                throw UnknownHostException("Blocked by $active DNS: $hostname")
            }
            if (v4.addresses.isNotEmpty()) {
                cache[key] = CacheEntry(v4.addresses, false, now + v4.ttlSeconds * 1000L)
                return v4.addresses
            }
            val v6 = queryDoH(baseUrl, hostname, qtype = 28)
            if (v6.blocked) {
                cache[key] = CacheEntry(emptyList(), true, now + v6.ttlSeconds * 1000L)
                throw UnknownHostException("Blocked by $active DNS: $hostname")
            }
            if (v6.addresses.isNotEmpty()) {
                cache[key] = CacheEntry(v6.addresses, false, now + v6.ttlSeconds * 1000L)
                return v6.addresses
            }
            Dns.SYSTEM.lookup(hostname)
        } catch (uhe: UnknownHostException) {
            throw uhe
        } catch (e: Exception) {
            Log.w(TAG, "DoH ($active) failed for $hostname (${e.message}), using system DNS")
            Dns.SYSTEM.lookup(hostname)
        }
    }

    private data class DohAnswer(
        val addresses: List<InetAddress>,
        val blocked: Boolean,
        val ttlSeconds: Long,
    )

    private fun queryDoH(baseUrl: String, host: String, qtype: Int): DohAnswer {
        val wire = encodeDnsQuery(host, qtype)
        val b64 = Base64.encodeToString(wire, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
        val req = Request.Builder()
            .url("$baseUrl?dns=$b64")
            .header("Accept", "application/dns-message")
            .get()
            .build()

        dohClient.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) {
                throw IllegalStateException("DoH HTTP ${resp.code}")
            }
            val body = resp.body?.bytes() ?: throw IllegalStateException("Empty DoH body")
            return decodeDnsResponse(body)
        }
    }

    private fun encodeDnsQuery(host: String, qtype: Int): ByteArray {
        val clean = host.trimEnd('.')
        val out = ByteArrayOutputStream()
        out.write(byteArrayOf(0x00, 0x00, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00))
        for (label in clean.split('.')) {
            if (label.isEmpty()) continue
            val bytes = label.toByteArray(Charsets.UTF_8)
            out.write(bytes.size and 0xFF)
            out.write(bytes)
        }
        out.write(0)
        out.write((qtype shr 8) and 0xFF)
        out.write(qtype and 0xFF)
        out.write(0x00)
        out.write(0x01)
        return out.toByteArray()
    }

    private fun decodeDnsResponse(packet: ByteArray): DohAnswer {
        if (packet.size < 12) throw IllegalStateException("Truncated DNS header")
        val flags = ((packet[2].toInt() and 0xFF) shl 8) or (packet[3].toInt() and 0xFF)
        val rcode = flags and 0x0F
        val qdCount = ((packet[4].toInt() and 0xFF) shl 8) or (packet[5].toInt() and 0xFF)
        val anCount = ((packet[6].toInt() and 0xFF) shl 8) or (packet[7].toInt() and 0xFF)

        var offset = 12
        for (q in 0 until qdCount) {
            offset = skipName(packet, offset) + 4
        }

        val addresses = mutableListOf<InetAddress>()
        var minTtl = 300L
        var hasTtl = false
        var blocked = rcode == 3

        for (a in 0 until anCount) {
            if (offset >= packet.size) break
            offset = skipName(packet, offset)
            if (offset + 10 > packet.size) break

            val type = ((packet[offset].toInt() and 0xFF) shl 8) or (packet[offset + 1].toInt() and 0xFF)
            val cls = ((packet[offset + 2].toInt() and 0xFF) shl 8) or (packet[offset + 3].toInt() and 0xFF)
            val ttl = ((packet[offset + 4].toLong() and 0xFF) shl 24) or
                ((packet[offset + 5].toLong() and 0xFF) shl 16) or
                ((packet[offset + 6].toLong() and 0xFF) shl 8) or
                (packet[offset + 7].toLong() and 0xFF)
            val rdLength = ((packet[offset + 8].toInt() and 0xFF) shl 8) or (packet[offset + 9].toInt() and 0xFF)
            offset += 10
            if (offset + rdLength > packet.size) break

            val rdata = packet.copyOfRange(offset, offset + rdLength)
            offset += rdLength

            if (cls != 1) continue
            if ((type == 1 && rdLength == 4) || (type == 28 && rdLength == 16)) {
                if (rdata.all { it.toInt() == 0 }) {
                    blocked = true
                } else {
                    addresses.add(InetAddress.getByAddress(rdata))
                }
                if (!hasTtl || ttl < minTtl) {
                    minTtl = ttl
                    hasTtl = true
                }
            }
        }

        val clampedTtl = if (hasTtl) minTtl.coerceIn(30L, 3600L) else 60L
        return DohAnswer(addresses, blocked && addresses.isEmpty(), clampedTtl)
    }

    private fun skipName(packet: ByteArray, start: Int): Int {
        var offset = start
        var jumps = 0
        while (offset < packet.size) {
            val len = packet[offset].toInt() and 0xFF
            if (len == 0) return offset + 1
            if ((len and 0xC0) == 0xC0) return offset + 2
            offset += 1 + len
            jumps++
            if (jumps > 64) throw IllegalStateException("Malformed DNS name")
        }
        return packet.size
    }
}
