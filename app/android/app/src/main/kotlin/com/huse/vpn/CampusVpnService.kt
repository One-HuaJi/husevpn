package com.huse.vpn

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.net.VpnService
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.system.OsConstants
import org.json.JSONObject
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class CampusVpnService : VpnService() {
    private external fun nativePrepare(username: String, password: String, authSource: String): Int
    private external fun nativeStatusJson(): String?
    private external fun nativeStartTunnel(tunFd: Int): Int
    private external fun nativeDisconnect(): Int
    private external fun nativeVersion(): String?

    private class Login(val username: String, val password: String, val source: String)

    companion object {
        private const val CHANNEL = "campus_vpn"
        private const val NOTIFICATION = 1
        private const val CONNECT = "com.huse.vpn.CONNECT"
        private const val STOP = "com.huse.vpn.STOP"
        private val main = Handler(Looper.getMainLooper())
        // The Rust host is process-global. Serialize JNI even across service recreation.
        private val worker = Executors.newSingleThreadScheduledExecutor()

        // Main thread only. Never put credentials in an Intent or persist them for restarts.
        private var pending: Login? = null
        private var active: CampusVpnService? = null
        private val idle = mapOf("connected" to false, "stage" to "idle", "message" to "未连接")
        var status: Map<String, Any?> = idle
            private set

        fun connect(context: Context, username: String, password: String, source: String) {
            check(pending == null && active == null)
            val intent = Intent(context, CampusVpnService::class.java).setAction(CONNECT)
            checkNotNull(context.startForegroundService(intent))
            pending = Login(username, password, source)
            status = mapOf("connected" to false, "stage" to "starting", "message" to "正在连接校园网")
        }

        fun disconnect() {
            pending = null
            active?.finishSession(idle) ?: run { status = idle }
        }

        private fun failure(stage: String, message: String) = mapOf(
            "connected" to false, "stage" to stage, "message" to message, "error" to message,
        )
    }

    @Volatile private var session: Any? = null
    private var lastNotice = ""

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action != CONNECT || session != null) {
            if (intent?.action == STOP) disconnect()
            if (session == null) stopSelf(startId)
            return START_NOT_STICKY
        }

        val login = pending
        pending = null
        val token = Any()
        session = token
        active = this
        try {
            getSystemService(NotificationManager::class.java)!!.createNotificationChannel(
                NotificationChannel(CHANNEL, "校园网连接", NotificationManager.IMPORTANCE_LOW),
            )
            showNotice("正在连接校园网")
        } catch (_: RuntimeException) {
            finishSession(failure("service_error", "无法启动 VPN 前台服务"))
            return START_NOT_STICKY
        }
        // A disconnect can arrive between startForegroundService and onStartCommand.
        if (login == null) {
            finishSession(idle)
            return START_NOT_STICKY
        }
        worker.execute {
            if (session !== token) return@execute
            try {
                System.loadLibrary("huse_vpn_mobile_ffi")
                val version = checkNotNull(nativeVersion())
                val code = nativePrepare(login.username, login.password, login.source)
                if (code != 0) {
                    fail(token, "ffi_error", "原生认证启动失败（$code）")
                } else {
                    poll(token, version, SystemClock.elapsedRealtime() + 180_000L)
                }
            } catch (_: LinkageError) {
                fail(token, "ffi_error", "缺少与当前设备匹配的 VPN 原生库或 JNI 接口")
            } catch (_: Exception) {
                fail(token, "ffi_error", "无法初始化 VPN 原生库")
            }
        }
        return START_NOT_STICKY
    }

    // nativePrepare starts an asynchronous operation, not a ready-to-use tunnel.
    private fun poll(token: Any, version: String, deadline: Long) {
        if (session !== token) return
        try {
            var state = JSONObject(checkNotNull(nativeStatusJson()))
            if (state.getString("stage") == "awaiting_tun") {
                if (session !== token) return
                val code = establishTunnel(state, token)
                if (code != 0) {
                    fail(token, "tun_error", "隧道启动失败（$code）")
                    return
                }
                state = JSONObject(checkNotNull(nativeStatusJson()))
                check(state.getString("stage") != "awaiting_tun")
            }
            val stage = state.getString("stage")
            val connected = state.getBoolean("connected")
            val terminal = stage == "idle" || stage == "tunnel_stopped" ||
                (stage.endsWith("_error") && stage != "heartbeat_error")
            if (!terminal && !connected && SystemClock.elapsedRealtime() >= deadline) {
                fail(token, "timeout_error", "校园网连接超时")
                return
            }
            val snapshot = state.snapshot() + ("version" to version)
            main.post {
                if (session !== token) return@post
                if (terminal) {
                    finishSession(snapshot)
                } else {
                    status = snapshot
                    val notice = when {
                        stage == "heartbeat_error" -> "校园网心跳异常，正在重试"
                        connected -> "校园网已连接"
                        else -> "正在连接校园网"
                    }
                    try {
                        showNotice(notice)
                    } catch (_: RuntimeException) {
                        finishSession(failure("service_error", "无法更新 VPN 前台通知"))
                    }
                }
            }
            if (!terminal) {
                worker.schedule({ poll(token, version, deadline) }, if (connected) 2000L else 250L,
                    TimeUnit.MILLISECONDS)
            }
        } catch (_: LinkageError) {
            fail(token, "ffi_error", "VPN 原生接口不匹配")
        } catch (_: Exception) {
            fail(token, "tun_error", "无法读取网络配置或建立 VPN，请检查系统授权")
        }
    }

    private fun establishTunnel(state: JSONObject, token: Any): Int {
        val ip = requireNotNull(CampusRoutes.endpoint(state.getString("virtual_ip")))
        val routes = CampusRoutes.from(state.strings("routes"))
        require(routes.isNotEmpty())
        val builder = Builder()
            .setSession(applicationInfo.loadLabel(packageManager).toString())
            .addAddress(ip, 32)
            .allowFamily(OsConstants.AF_INET6)
            .setBlocking(false)
        for ((network, length) in routes) builder.addRoute(network, length)
        for (dns in state.strings("dns_servers").distinct()) {
            CampusRoutes.endpoint(dns)?.let { builder.addDnsServer(it) }
        }
        check(session === token && prepare(this) == null)
        val fd = checkNotNull(builder.establish()).use {
            check(session === token)
            it.detachFd()
        }
        // Rust constructs OwnedFd before checking the session, including on nonzero returns.
        return try {
            nativeStartTunnel(fd)
        } catch (missing: UnsatisfiedLinkError) {
            // Symbol resolution failed before the native function could take ownership.
            ParcelFileDescriptor.adoptFd(fd).close()
            throw missing
        }
    }

    private fun JSONObject.strings(key: String): List<String> {
        val array = optJSONArray(key) ?: return emptyList()
        return List(array.length()) { array.getString(it) }
    }

    // Expose only codec-safe fields, not account identifiers or SAC diagnostics.
    private fun JSONObject.snapshot(): Map<String, Any?> = buildMap {
        for (key in listOf("connected", "stage", "message", "error", "warning", "virtual_ip",
            "connected_since", "required_route_count")) {
            if (!isNull(key)) put(key, opt(key))
        }
        put("routes", strings("routes"))
        put("dns_servers", strings("dns_servers"))
    }

    private fun fail(token: Any, stage: String, message: String) {
        main.post { if (session === token) finishSession(failure(stage, message)) }
    }

    private fun finishSession(finalStatus: Map<String, Any?>) {
        if (session == null) return
        session = null
        active = null
        status = finalStatus
        worker.execute {
            val code = try {
                nativeDisconnect()
            } catch (_: LinkageError) {
                return@execute
            }
            if (code != 0) main.post {
                if (status === finalStatus) status = failure("ffi_error", "断开隧道失败（$code）")
            }
        }
        lastNotice = ""
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onRevoke() {
        val token = session ?: return
        fail(token, "permission_error", "系统已撤销 VPN 授权")
    }

    override fun onDestroy() {
        finishSession(idle)
        super.onDestroy()
    }

    private fun showNotice(text: String) {
        if (text == lastNotice) return
        val open = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE)
        val stop = PendingIntent.getService(this, 0,
            Intent(this, CampusVpnService::class.java).setAction(STOP), PendingIntent.FLAG_IMMUTABLE)
        val notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_lock_lock)
            .setContentTitle(applicationInfo.loadLabel(packageManager))
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(Notification.Action.Builder(null, "断开", stop).build())
            .build()
        startForeground(NOTIFICATION, notification)
        lastNotice = text
    }
}
