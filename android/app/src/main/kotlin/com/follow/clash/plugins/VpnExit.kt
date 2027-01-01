package com.follow.clash.plugins

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Process
import com.follow.clash.common.GlobalState
import kotlinx.coroutines.delay
import java.net.Proxy
import java.net.URL
import javax.net.ssl.HttpsURLConnection

// This build deliberately has no mixed listener. Bind both DNS and HTTPS to
// the app's own Android VPN. Never retry this request on the default network.
internal object VpnExit {
    private const val endpoint = "https://speed.cloudflare.com/cdn-cgi/trace"

    private fun owns(cm: ConnectivityManager, network: Network): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        val caps = cm.getNetworkCapabilities(network) ?: return false
        return caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
            caps.ownerUid == Process.myUid() &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
    }

    @Suppress("DEPRECATION")
    fun active(): Boolean {
        val cm = GlobalState.application.getSystemService(ConnectivityManager::class.java)
            ?: return true // No reliable way to rule out an existing tunnel.
        return cm.allNetworks.any { owns(cm, it) }
    }

    @Suppress("DEPRECATION")
    suspend fun read(): String? {
        val context = GlobalState.application
        if (context.packageName != "dev.othercat.flclash.ninert") return null
        val cm = context.getSystemService(ConnectivityManager::class.java) ?: return null
        // The switch may be rendered before VpnService publishes the network.
        repeat(12) {
            val vpn = cm.allNetworks.singleOrNull { owns(cm, it) }
            if (vpn != null) {
                val connection = vpn.openConnection(URL(endpoint), Proxy.NO_PROXY)
                    as HttpsURLConnection
                return try {
                    connection.instanceFollowRedirects = false
                    connection.useCaches = false
                    connection.connectTimeout = 3500
                    connection.readTimeout = 3500
                    connection.setRequestProperty("Cache-Control", "no-cache")
                    connection.setRequestProperty("Connection", "close")
                    if (connection.responseCode != 200) return null
                    val text = connection.inputStream.use { input ->
                        val buffer = ByteArray(2049)
                        var pos = 0
                        while (pos < buffer.size) {
                            val n = input.read(buffer, pos, buffer.size - pos)
                            if (n < 0) break
                            pos += n
                        }
                        if (pos !in 1..2048) return null
                        String(buffer, 0, pos, Charsets.US_ASCII)
                    }
                    if (owns(cm, vpn)) text else null
                } finally {
                    connection.disconnect()
                }
            }
            delay(150)
        }
        return null
    }
}
