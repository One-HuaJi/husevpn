# 湘科院小助手 · HUSE VPN 发布说明

项目仓库统一为 [`https://github.com/One-HuaJi/husevpn`](https://github.com/One-HuaJi/husevpn)。从对应版本的 **Assets** 选择压缩包或 APK，同时下载 `SHA256SUMS`；以实际发布的附件为准，`Source code` 是源码，不是可执行包。

## `app-v0.1.1` 图形客户端（推荐普通用户）

`app-v0.1.1` 是 **湘科院小助手** C 端图形 App，Android 包名为 **`com.huse.vpn`**。应用已内置唯一学校网关并固定管理地址和端口，普通用户只需输入校园账号和密码，点击连接并在首次使用时确认系统 VPN 授权，即可一键连接；**无需手动填写网关 IP 或端口**。

从 [GitHub Releases · app-v0.1.1](https://github.com/One-HuaJi/husevpn/releases/tag/app-v0.1.1) 的 **Assets** 下载对应平台文件和 `SHA256SUMS`：

| 平台 | 文件 | 安装与使用 |
| --- | --- | --- |
| Windows x64 | `huse-vpn-gui-windows-x64.zip` | 完整解压，保留 `huse_vpn.exe` 与 `huse_vpn_ffi.dll` 同目录；另备可信的 x64 `wintun.dll`，以管理员身份运行图形客户端。 |
| Android arm64-v8a | `huse-vpn-gui-android-arm64-v8a.apk` | 在 64 位 ARM 设备安装 APK，首次连接确认系统 VPN 授权；当前使用调试签名，不同构建可能无法覆盖安装。 |
| Linux x64 | `huse-vpn-gui-linux-x64.tar.gz` | 需要 GTK 3 和 libsecret；解压后运行 `./bundle/huse_vpn`，保留同目录的 `huse-vpn` 命令行工具。 |

### `app-v0.1.1` 修复要点

- 修复 Android 异步状态轮询，连接结果以真实状态为准。
- 修复 Windows 参数传递，认证参数可正确传入 C ABI。
- 内置并固定唯一学校网关，图形客户端不再要求用户填写网关 IP/端口。
- 修正 GitHub 地址，发布和文档统一指向 `https://github.com/One-HuaJi/husevpn`。
- 修复 Android ARM64 SO 的 16 KB 内存页对齐，并清理不需要的 ABI。

## `v0.0.1` CLI 与原生库

从 [GitHub Releases · v0.0.1](https://github.com/One-HuaJi/husevpn/releases/tag/v0.0.1) 的 **Assets** 选择一份压缩包，同时下载 `SHA256SUMS`。**只有 Linux CLI 能独立发起连接**；Windows 和 Android 需要宿主应用，macOS 需要从源码接入核心。

| 平台 | 文件 | 用途 |
| --- | --- | --- |
| Linux x86_64（glibc） | `huse-vpn-linux-x86_64.tar.gz` | 终端连接或配置 systemd 服务 |
| Windows x64 | `huse-vpn-windows-x86_64.zip` | CLI 帮助与版本、供宿主加载的 DLL |
| macOS Apple Silicon | `huse-vpn-macos-aarch64.tar.gz` | ARM64 CLI 帮助与版本 |
| macOS Intel | `huse-vpn-macos-x86_64.tar.gz` | x86_64 CLI 帮助与版本 |
| Android arm64-v8a | `huse-vpn-android-arm64-v8a-jni.tar.gz` | JNI 动态库，不是 APK |

## 先校验，再解压

在下载目录执行。以下命令只检查选中的文件；缺少对应记录或校验失败时不要安装。SHA-256 用于核对文件完整性，不能替代对下载来源的核实。

```sh
# Linux；校验 Android 包时替换 pkg
pkg=huse-vpn-linux-x86_64.tar.gz
awk -v f="$pkg" '$2 == f' SHA256SUMS | sha256sum -c - && tar -xzf "$pkg"
```

```sh
# macOS；Intel 机型将 aarch64 换成 x86_64
pkg=huse-vpn-macos-aarch64.tar.gz
awk -v f="$pkg" '$2 == f' SHA256SUMS | shasum -a 256 -c - && tar -xzf "$pkg"
```

```powershell
# Windows PowerShell
$pkg = 'huse-vpn-windows-x86_64.zip'
$hash = (Get-FileHash -LiteralPath $pkg -Algorithm SHA256 -ErrorAction Stop).Hash
if ((Get-Content -LiteralPath SHA256SUMS -ErrorAction Stop) -notcontains "$hash  $pkg") {
    throw 'SHA-256 校验失败或清单中无此文件'
}
Expand-Archive -LiteralPath $pkg -DestinationPath .\huse-vpn
```

## Linux

需要 `/dev/net/tun`、`iproute2` 和网络管理权限。需要分域 DNS 时，启用 `systemd-resolved` 并安装 `resolvectl`。先在解压目录运行 `./huse-vpn --version`。如包内未附安装脚本，将同一标签下 [packaging/linux](../packaging/linux/) 的 `install.sh`、`huse-vpn.service`、`env.example` 放到 `huse-vpn` 旁边。

### 前台连接（推荐）

```bash
sudo sh ./install.sh
read -r -p '校园网关 IPv4:端口：' gateway
read -r -p '校园账号：' account
sudo /usr/local/bin/huse-vpn --gateway "$gateway" --user "$account"
```

密码由终端无回显读取，不接受密码参数。按 `Ctrl+C` 断开。安装脚本仅更新二进制、在存在 systemd 单元目录时补装缺失的服务模板，不覆盖已有单元或配置，不启用服务。无需安装时也可直接运行 `sudo ./huse-vpn --gateway "$gateway" --user "$account"`。

`sudo sh ./install.sh --setcap` 可选，需要 `setcap`。它会给所有可执行该文件的用户授予 `CAP_NET_ADMIN`，且不能保证 `ip` 子进程获得权限。服务模式请用默认安装，避免额外的文件能力；默认重装会移除旧二进制的文件能力。

### 可选：systemd 服务

需支持 `LoadCredentialEncrypted=` 和 `systemd-creds` 的系统（建议 systemd 250 或更高）。先断开前台连接。仅在首次配置时复制模板，用 `sudoedit` 替换网关和账号，**保持 `HUSE_VPN_PASSWORD=` 为空**。不要用 `source` 加载模板。

```bash
sudo install -d -m 0700 /etc/huse-vpn
sudo test -e /etc/huse-vpn/env || sudo install -m 0600 env.example /etc/huse-vpn/env
sudoedit /etc/huse-vpn/env
sudo -v
systemd-ask-password -n '校园 VPN 密码：' | sudo systemd-creds encrypt - /etc/huse-vpn/password.cred
sudo systemctl daemon-reload
sudo systemctl start huse-vpn.service
systemctl status huse-vpn.service
```

服务用临时用户运行，只保留 `CAP_NET_ADMIN`。凭据在本机加密保存，启动时转换为 CLI 进程的环境变量，特权进程仍可能读取。不能使用加密凭据时请改用前台模式。用 `sudo systemctl stop huse-vpn.service` 断开，确认连接和清理正常后再考虑 `sudo systemctl enable huse-vpn.service`。

## Windows

运行 `.\huse-vpn\huse-vpn.exe --version` 或 `--help`。连接需 64 位宿主加载 `huse_vpn_ffi.dll`，具有创建网卡和管理路由的权限。另备可信的 x64 `wintun.dll`，放在宿主 EXE 旁或用 `HUSE_VPN_WINTUN` 指向文件。调用顺序与字符串释放规则见 [USAGE.txt](../packaging/windows/USAGE.txt) 和 [C ABI](../ffi/src/lib.rs)。

## macOS

运行 `./huse-vpn --version` 核对构建。包内 CLI 不是图形客户端，也没有独立拨号入口。Rust 宿主需从同标签源码集成 [utun 后端](../core/src/tunnel_macos.rs)，取得网络配置权限并完成 SAC/NC 认证，再调用 `run_macos_tunnel` 创建接口、配置 IPv4 分流并转发。宿主负责让网关走原出口、维护心跳及处理 DNS；已有配置好的 utun 可用 `run_macos_utun`。

## Android

1. 将 `libhuse_vpn_mobile_ffi.so` 放入宿主模块 `src/main/jniLibs/arm64-v8a/`，用 `System.loadLibrary("huse_vpn_mobile_ffi")` 加载。保留 [JNI](../mobile-ffi/src/lib.rs) 对应的 `com.huse.vpn.CampusVpnService` 类名与 native 方法名，避免混淆改名。
2. 宿主按 `VpnService` 要求声明服务及 `BIND_VPN_SERVICE` 权限，经 `VpnService.prepare()` 获取用户授权。调用 `nativePrepare`，轮询 `nativeStatusJson()`；到达 `awaiting_tun` 后，将 `virtual_ip`、`routes`、`dns_servers` 交给 `VpnService.Builder`。只添加校园分流，避免网关回环。
3. `establish()` 成功后调用 `nativeStartTunnel(pfd.detachFd())`。fd 所有权一次性转交 Rust，即使返回错误也不要再次关闭。授权撤销、建立失败或停止时调用 `nativeDisconnect()`，结束前台服务。

## 已知限制

- Linux 和 macOS 的网络配置与退出清理均待对应真机实测。Linux 强制终止可能留下网关主机路由，分域 DNS 还受系统服务与授权策略影响。编译通过不等于已验证联网。
- iOS 仍在规划中，没有 IPA 或可直接接入的 XCFramework。见 [NEPacketTunnelProvider 接入清单](../apple/README.md)。
- 本项目不是通用 VPN。请核对 [协议与安全边界](protocol.md)，不要公开账号、密码、票据、完整状态 JSON 或抓包。
