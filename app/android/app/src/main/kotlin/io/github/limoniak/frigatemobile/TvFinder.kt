package io.github.limoniak.frigatemobile

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface

/**
 * Télés Android du réseau local, par leurs annonces mDNS : télécommande (toute Android TV récente) et débogage ADB
 * (`_adb`, `_adb-tls-connect`, et `_adb-tls-pairing` tant que le code d'association est affiché).
 */
object TvFinder {
    private val TYPES = listOf("_androidtvremote2._tcp", "_adb._tcp", "_adb-tls-connect._tcp", "_adb-tls-pairing._tcp")
    private const val SEARCH_MS = 5_000L

    /** Rend après 5 s la liste des annonces `{host, port, type, name}` (nom du service, sans le point final). */
    fun find(ctx: Context, done: (List<Map<String, Any>>) -> Unit) {
        val nsd = ctx.applicationContext.getSystemService(NsdManager::class.java) ?: return done(emptyList())
        val main = Handler(Looper.getMainLooper())
        val mine = runCatching {
            NetworkInterface.getNetworkInterfaces().toList().flatMap { it.inetAddresses.toList() }.toSet()
        }.getOrDefault(emptySet())
        val found = mutableListOf<Map<String, Any>>()
        val queue = ArrayDeque<NsdServiceInfo>()
        var busy = false

        // Avant Android 14, une seule résolution à la fois : les autres échoueraient.
        fun next() {
            if (busy) return
            val service = queue.removeFirstOrNull() ?: return
            busy = true
            @Suppress("DEPRECATION")
            nsd.resolveService(service, object : NsdManager.ResolveListener {
                override fun onServiceResolved(s: NsdServiceInfo) {
                    main.post {
                        val hosts: List<InetAddress> = if (Build.VERSION.SDK_INT >= 34) s.hostAddresses else listOfNotNull(s.host)
                        hosts.firstOrNull { it is Inet4Address && it !in mine }?.let {
                            found += mapOf("host" to it.hostAddress!!, "port" to s.port, "type" to s.serviceType.trim('.'), "name" to s.serviceName)
                        }
                        busy = false
                        next()
                    }
                }

                override fun onResolveFailed(s: NsdServiceInfo, code: Int) {
                    main.post { busy = false; next() }
                }
            })
        }

        val listeners = TYPES.map { type ->
            object : NsdManager.DiscoveryListener {
                override fun onServiceFound(s: NsdServiceInfo) { main.post { queue += s; next() } }
                override fun onServiceLost(s: NsdServiceInfo) = Unit
                override fun onDiscoveryStarted(t: String) = Unit
                override fun onDiscoveryStopped(t: String) = Unit
                override fun onStartDiscoveryFailed(t: String, code: Int) = Unit
                override fun onStopDiscoveryFailed(t: String, code: Int) = Unit
            }.also { nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, it) }
        }
        main.postDelayed({
            listeners.forEach { runCatching { nsd.stopServiceDiscovery(it) } } // recherche jamais démarrée
            done(found.distinct())
        }, SEARCH_MS)
    }
}
