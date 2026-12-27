package com.huse.vpn

import android.content.Intent
import android.net.VpnService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var tunnel: MethodChannel? = null
    private var permissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        tunnel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.huse.vpn/tunnel")
            .also { it.setMethodCallHandler(::handleTunnel) }
    }

    private fun handleTunnel(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "prepare" -> requestPermission(result)
            "connect" -> {
                val args = call.arguments as? Map<*, *>
                val username = (args?.get("username") as? String)?.trim()
                val password = args?.get("password") as? String
                val source = (args?.get("authSource") ?: args?.get("auth_source")) as? String
                if (username.isNullOrEmpty() || password.isNullOrEmpty()) {
                    result.error("invalid_credentials", "请输入账号和密码", null)
                    return
                }
                if (VpnService.prepare(this) != null) {
                    result.error("permission_required", "请先授权系统 VPN", null)
                    return
                }
                try {
                    CampusVpnService.connect(this, username, password, source?.ifBlank { null } ?: "SAM-all")
                } catch (_: RuntimeException) {
                    result.error("start_failed", "已有连接或无法启动 VPN 服务", null)
                    return
                }
                result.success(CampusVpnService.status)
            }
            "disconnect" -> {
                CampusVpnService.disconnect()
                result.success(CampusVpnService.status)
            }
            "status" -> result.success(CampusVpnService.status)
            else -> result.notImplemented()
        }
    }

    @Suppress("DEPRECATION")
    private fun requestPermission(result: MethodChannel.Result) {
        if (permissionResult != null) {
            result.error("permission_pending", "正在等待系统 VPN 授权", null)
            return
        }
        val intent = VpnService.prepare(this)
        if (intent == null) {
            result.success(true)
            return
        }
        permissionResult = result
        try {
            startActivityForResult(intent, REQUEST_VPN)
        } catch (_: RuntimeException) {
            permissionResult = null
            result.error("permission_unavailable", "无法打开系统 VPN 授权页面", null)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != REQUEST_VPN) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = permissionResult
        permissionResult = null
        result?.success(resultCode == RESULT_OK && VpnService.prepare(this) == null)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        permissionResult?.success(false)
        permissionResult = null
        tunnel?.setMethodCallHandler(null)
        tunnel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    companion object {
        private const val REQUEST_VPN = 0x4856
    }
}
