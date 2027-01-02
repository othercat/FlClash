package com.follow.clash

import android.app.Activity
import android.content.Intent
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Handler
import android.os.Looper
import android.os.Build
import android.provider.Settings
import com.follow.clash.common.GlobalState

internal object VpnProtection {
    val supported: Boolean
        get() = GlobalState.application.packageName == "dev.othercat.flclash.ninert" &&
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

    // These public queries check the caller UID. Android can return false
    // after the network disappears, even when the always-on setting is intact.
    private val query by lazy { VpnService() }

    fun alwaysOn(): Boolean? = if (supported && Build.VERSION.SDK_INT >= 29) {
        runCatching { query.isAlwaysOn }.getOrNull()
    } else false

    // A force-stop clears all in-process ownership tokens. Until a VPN exists
    // the live service query can return false. Lockdown is a readable policy
    // flag, not proof of ownership: prepare() also has to accept this package.
    // Android rejects another package while an always-on owner is configured.
    @Suppress("DEPRECATION")
    fun shouldResumeOnOpen(activity: Activity?): Boolean {
        if (!supported || activity == null || activity.isFinishing || activity.isDestroyed) return false
        return runCatching {
            val app = GlobalState.application
            fun managed() = alwaysOn() == true ||
                Settings.Secure.getInt(app.contentResolver, "always_on_vpn_lockdown", 0) == 1
            if (State.runStateFlow.value != RunState.STOP || !managed()) return false
            val cm = app.getSystemService(ConnectivityManager::class.java) ?: return false
            if (cm.allNetworks.any {
                    cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
                }) return false
            VpnService.prepare(app) == null && managed() && State.runStateFlow.value == RunState.STOP
        }.getOrDefault(false)
    }

    // Watch only the policy key while an actual VPN session is in use.
    // A fresh token on each change cancels any recovery for a previous policy.
    @Volatile var owner: Any? = null
        private set
    private var observing = false
    private val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
        override fun onChange(selfChange: Boolean) = refreshOwner()
    }

    @Synchronized
    private fun refreshOwner() {
        owner = null
        if (observing && alwaysOn() == true) owner = Any()
    }

    @Synchronized
    fun watch() {
        if (!supported) return
        if (!observing) {
            observing = runCatching {
                GlobalState.application.contentResolver.registerContentObserver(
                    Settings.Secure.getUriFor("always_on_vpn_app"), false, observer
                )
            }.isSuccess
        }
        refreshOwner()
    }

    @Synchronized
    fun clear() {
        owner = null
        if (!observing) return
        observing = false
        GlobalState.application.contentResolver.unregisterContentObserver(observer)
    }

    fun read(): Map<String, Boolean?> {
        if (!supported || Build.VERSION.SDK_INT < 29) return emptyMap()
        return mapOf(
            "restore" to if (Build.VERSION.SDK_INT >= 36) SharingRestoreService.connected else null,
            "restoreUsed" to if (Build.VERSION.SDK_INT >= 36) runCatching {
                SharingRestoreService.wasUsed(GlobalState.application)
            }.getOrNull() else null,
            "always" to alwaysOn(),
            "block" to runCatching { query.isLockdownEnabled }.getOrNull(),
            "sharing" to runCatching {
                when (Settings.Secure.getInt(
                    GlobalState.application.contentResolver, "tethering_allow_vpn_upstreams", -1
                )) {
                    0 -> false
                    1 -> true
                    else -> null
                }
            }.getOrNull(),
        )
    }

    fun open(activity: Activity?, sharing: Boolean): Boolean {
        if (!supported || activity == null) return false
        val action = if (sharing) "android.settings.TETHER_SETTINGS" else Settings.ACTION_VPN_SETTINGS
        return try {
            activity.startActivity(Intent(action).setPackage("com.android.settings")
                .addFlags(if (sharing) Intent.FLAG_ACTIVITY_CLEAR_TOP else 0))
            if (sharing && Build.VERSION.SDK_INT >= 36) SharingRestoreService.inspectNextPage()
            true
        } catch (_: RuntimeException) {
            false
        }
    }
}
