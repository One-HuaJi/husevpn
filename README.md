<p align="center">
  <img src="app/assets/icon/app_icon.png" width="96" alt="湘科院小助手的小猫图标">
</p>
<h1 align="center">湘科院小助手 · husevpn</h1>
<p align="center">面向湘科院师生的非官方校园 VPN 客户端，方便你在校外访问教务系统等校内资源。</p>
<p align="center">
  <a href="https://github.com/One-HuaJi/husevpn/releases/tag/app-v0.1.4"><img alt="Latest Release: app-v0.1.4" src="https://img.shields.io/badge/Latest%20Release-app--v0.1.4-62CBE9?style=flat-square&amp;labelColor=006B8F"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/License-MIT-62CBE9?style=flat-square&amp;labelColor=006B8F"></a>
  <a href="#快速开始"><img alt="Platforms: Windows | Android | Linux" src="https://img.shields.io/badge/Platforms-Windows%20%7C%20Android%20%7C%20Linux-62CBE9?style=flat-square&amp;labelColor=006B8F"></a>
  <a href="https://github.com/One-HuaJi/husevpn/actions/workflows/ci.yml"><img alt="CI: Build &amp; Test" src="https://img.shields.io/github/actions/workflow/status/One-HuaJi/husevpn/ci.yml?branch=main&amp;label=CI%20%2F%20Build%20%26%20Test&amp;color=62CBE9&amp;style=flat-square&amp;labelColor=006B8F"></a>
</p>

## 下载与安装

**最新版本：[app-v0.1.4](https://github.com/One-HuaJi/husevpn/releases/tag/app-v0.1.4)**。点击文件名直接下载，或在发布页的 **Assets** 中选择对应文件。安装或解压前，请用同一版本的 `SHA256SUMS` 核对文件。

| 平台 | 下载文件 | 大小 | 安装说明 |
| --- | --- | --- | --- |
| [Windows x64](#windows) | [`husevpn-v0.1.4-windows-x64-setup.exe`](https://github.com/One-HuaJi/husevpn/releases/download/app-v0.1.4/husevpn-v0.1.4-windows-x64-setup.exe) | 约 10.2 MB | Inno Setup 自解压安装，内置 Wintun 0.14.1。默认安装到 `C:\Program Files\HuseVPN`，自动请求管理员权限（UAC），自带卸载程序。 |
| [Android arm64-v8a](#android) | [`husevpn-v0.1.4-android-arm64-v8a.apk`](https://github.com/One-HuaJi/husevpn/releases/download/app-v0.1.4/husevpn-v0.1.4-android-arm64-v8a.apk) | 约 7.6 MB | 固定发布签名，纯白底自适应图标，原生库按 16 KB 内存页对齐。 |
| [Linux x64](#linux-快速上手) | [`husevpn-v0.1.4-linux-x64.tar.gz`](https://github.com/One-HuaJi/husevpn/releases/download/app-v0.1.4/husevpn-v0.1.4-linux-x64.tar.gz) | 约 9.1 MB | GTK 3 图形界面（GUI）与命令行工具（CLI）同包，完整解压后使用。 |
| 校验清单 | [`SHA256SUMS`](https://github.com/One-HuaJi/husevpn/releases/download/app-v0.1.4/SHA256SUMS) / [`SHA1SUMS`](https://github.com/One-HuaJi/husevpn/releases/download/app-v0.1.4/SHA1SUMS) | — | 两份清单均覆盖以上三个文件，优先使用 SHA-256。 |

<details>
<summary>如何校验下载的文件？</summary>

把安装包和 `SHA256SUMS` 放在同一目录，在该目录执行对应命令。校验失败或找不到文件记录时，请勿安装。校验只能确认文件完整性，不能替代对下载来源的核实。

**Windows · PowerShell**

```powershell
$pkg = 'husevpn-v0.1.4-windows-x64-setup.exe'
$hash = (Get-FileHash -LiteralPath $pkg -Algorithm SHA256 -ErrorAction Stop).Hash
if ((Get-Content -LiteralPath SHA256SUMS -ErrorAction Stop) -notcontains "$hash  $pkg") {
    throw 'SHA-256 校验失败或清单中无此文件'
}
'SHA-256 校验通过'
```

**Linux · Bash**（核对 Android 安装包时，将 `pkg` 换成 APK 文件名）

```bash
pkg=husevpn-v0.1.4-linux-x64.tar.gz
awk -v f="$pkg" '$2 == f' SHA256SUMS | sha256sum -c -
```

</details>

在 [GitHub Releases](https://github.com/One-HuaJi/husevpn/releases) 中，`app-v*` 是图形客户端，`v*` 是命令行工具和原生库。`Source code` 是源码，不是安装包。

## 核心特性

- **三端轻量界面**：Windows、Android、Linux 均提供独立的 Flutter 客户端，统一使用晴蓝浅色主题。桌面端默认打开 `340×460` 小窗；Android 仅打包 `arm64-v8a`，原生库采用 16 KB 页对齐。
- **只填账号和密码**：图形客户端已内置学校唯一的 VPN 网关，无需填写 IP 或端口。账号和密码默认隐藏，可分别切换显隐，开始连接或离开应用时自动隐藏。
- **校园分流**：合并网关下发的有效 IPv4 路由与 4 条固定的校内主机 `/32` 路由。Android 和 Linux 还为有效的 IPv4 DNS 服务器补充 `/32` 路由。客户端不接管公网默认路由。
- **Windows 系统代理兼容**：使用 FlClash 系统代理时，连接后自动将 `*.huse.cn` 和 `222.243.204.22` 加入代理例外。正常断开时只撤销本次新增的条目，保留已有设置。
- **会话保活**：每 60 秒发送一次 SAC 心跳。连续失败后依次等待 10、20、30 秒再试，间隔最多 30 秒；成功后恢复为 60 秒。心跳重试不会重新登录。

## 快速开始

打开**湘科院小助手**，输入校园账号和密码，点击「一键连接」。界面显示「已连接」后即可访问校内资源，使用完毕点击「断开连接」。

### Windows

1. 双击安装包，按向导完成安装，无需另装 Wintun。从开始菜单启动应用时，程序会自动申请管理员权限（UAC），用于创建网卡和配置路由。
2. 连接后直接打开教务系统：**[http://jw.huse.cn/jsxsd/](http://jw.huse.cn/jsxsd/)**。请使用 **HTTP**，不要改成 HTTPS。

如果旧测试版仍在运行，先断开并退出，**无需卸载**。旧 ZIP 版可直接改用安装版；更新安装版时，运行新版安装程序覆盖即可。

### Android

仅支持 **64 位 ARM（`arm64-v8a`）**，包名为 `com.huse.vpn`。首次连接时，请确认系统的 VPN 授权请求。

- **从测试版升级**：早期 APK 使用随机调试签名，升级到 `app-v0.1.4` 时需先卸载旧版，再安装一次。自 `app-v0.1.4` 起使用固定发布签名，后续同签名版本可直接覆盖安装。
- **与 FlClash 冲突时**：两个应用不能同时占用 Android 系统 VPN。请先关闭 FlClash 的 TUN 模式，再独立使用湘科院小助手。

### Linux 快速上手

在 Ubuntu、Debian 或 WSL2 的下载目录中安装运行依赖并解压。图形界面需要可用的桌面环境，WSL2 可使用 WSLg。

```bash
sudo apt update
sudo apt install libgles2 libgtk-3-0 libsecret-1-0 iproute2 fonts-noto-cjk
tar -xzf husevpn-v0.1.4-linux-x64.tar.gz
cd bundle
```

两种入口任选其一。连接都需要可用的 `/dev/net/tun` 和网络管理权限。**图形界面不会自动提权**，如果能打开窗口但没有权限创建网卡或配置路由，请改用下方 CLI。

**图形界面**（下划线）：保留同目录的 `huse-vpn`，它负责实际连接。

```bash
./huse_vpn
```

**命令行**（连字符）：用法为 `sudo ./huse-vpn --gateway 222.243.204.22:6443 --user <学号>`。也可直接运行下面两行，按提示输入账号和密码。密码不回显，按 `Ctrl+C` 断开。

```bash
read -r -p '校园账号：' account
sudo ./huse-vpn --gateway 222.243.204.22:6443 --user "$account"
```

**已连接但打不开校内域名？** 分域 DNS 优先使用网关下发的域名后缀，缺省为 `huse.cn`。若 `resolvectl` 不可用或 `systemd-resolved` 未运行（如部分 WSL2 环境），客户端只发出警告，隧道和路由仍可工作，但 `jw.huse.cn` 等域名可能无法解析。

<details>
<summary>Linux 运行依赖、CLI 参数与退出清理</summary>

Flutter 引擎会动态加载 `libgles2` 提供的 `libGLESv2.so.2`。`libgtk-3-0` 和 `libsecret-1-0` 分别用于图形界面和凭据存储，`iproute2` 提供 `ip` 命令，`fonts-noto-cjk` 可避免中文显示为方块。

| 参数 | 环境变量 | 说明 |
| --- | --- | --- |
| `--gateway` | `HUSE_VPN_GATEWAY` | IPv4 地址和非零端口；更改地址不会关闭内置公钥校验 |
| `--user` | `HUSE_VPN_USER` | 校园账号；命令行参数优先于环境变量 |
| 不接受密码参数 | `HUSE_VPN_PASSWORD` | 推荐交互输入；环境变量可能被其他进程读取 |
| `--iface` | — | 新建接口名，默认 `huse-vpn0` |
| `--mtu` | — | 默认 `1400` |

- **权限**：`sudo` 可能过滤环境变量。只给主程序设置 `CAP_NET_ADMIN` 不能保证它调用的 `ip` 子进程也有权限。
- **路由**：用 `/32` 防回环路由保留网关原有出口。客户端跳过默认路由和掩码不连续的路由，将其余下发路由与固定主机、DNS 路由合并去重。即使网关下发的路由列表为空也可连接。遇到路由冲突时停止配置，不覆盖已有路由。
- **断开**：按 `Ctrl+C` 或发送 `SIGTERM`，程序会尝试撤销本次路由和分域 DNS。强制终止或断电可能留下网关主机路由。

如需安装到 `/usr/local/bin/huse-vpn` 或配置 systemd 服务，参见 [Linux 部署说明](docs/releases.md#linux) 和 [服务模板](packaging/linux/)。

</details>

## 仓库结构

| 目录 | 内容 |
| --- | --- |
| [`app/`](app/) | Flutter 界面、[平台桥接](app/lib/vpn_bridge.dart) 和三端原生工程 |
| [`core/`](core/) | Rust 核心：SAC 会话、NC 帧和与网关兼容的 TLS 实现。Android、Linux 和 macOS 共用 [POSIX 转发循环](core/src/tunnel_posix.rs)，Windows 使用 [Wintun 后端](core/src/tunnel.rs) |
| [`cli/`](cli/) · [`ffi/`](ffi/) · [`mobile-ffi/`](mobile-ffi/) | Linux 命令行、Windows C ABI 和 Android JNI |
| [`packaging/`](packaging/) · [`.github/workflows/`](.github/workflows/) | Linux 安装脚本与服务模板、[Windows 安装器](packaging/windows/huse_vpn.iss)、构建测试与发布流程 |
| [`docs/`](docs/) · [`apple/`](apple/) | [协议与安全边界](docs/protocol.md)、[历史发布与部署](docs/releases.md)、[iOS 接入计划](apple/README.md) |

### 平台与接口

命令行工具中只有 **Linux 版** 能独立建立连接。Windows 和 Android 用户请下载图形客户端，单独的 DLL 或 JNI 库不能代替应用。

| 平台 | 入口 | 接入要求与限制 |
| --- | --- | --- |
| Linux | [`huse-vpn`](cli/src/main.rs) | 已实现 TUN、IPv4 分流与分域 DNS。已在 WSL2 Ubuntu 下通过真实网关拨号验收：`huse-vpn0` 配置了 7 条路由，访问 `http://jw.huse.cn/jsxsd/` 返回 HTTP 200，公网分流正常。无 `systemd-resolved` 时，`resolvectl` 失败仅触发警告，不影响隧道和路由。 |
| Windows | [`huse_vpn_ffi.dll`](ffi/src/lib.rs) | 自建 64 位宿主需有创建网卡及管理路由的权限。将可信的 x64 `wintun.dll` 放在宿主 EXE 旁，或用 `HUSE_VPN_WINTUN` 指向该文件。参见 [C ABI 调用说明](packaging/windows/USAGE.txt)。 |
| Android | [JNI](mobile-ffi/src/lib.rs) | [`CampusVpnService`](app/android/app/src/main/kotlin/com/huse/vpn/CampusVpnService.kt) 负责 VPN 授权和分流，通过 `detachFd()` 将 TUN 描述符的所有权一次性交给 Rust。 |
| macOS | [utun 后端](core/src/tunnel_macos.rs) | `run_macos_tunnel` 可创建接口并配置 IPv4 分流；`run_macos_utun` 接收已配置的描述符。宿主负责网关原出口、心跳和 DNS。网络配置与清理仍待真机验证。 |
| iOS | [接入清单](apple/README.md) | 仍在规划中，尚未实现 `NEPacketTunnelProvider`，没有 IPA 或可直接接入的 XCFramework。 |

## 从源码构建

先安装 Git 和 `rustup`。Rust 工具链由 [rust-toolchain.toml](rust-toolchain.toml) 固定。构建图形客户端还需 Flutter（发布流程使用 `3.44.8`）及对应平台的开发工具。

```bash
git clone https://github.com/One-HuaJi/husevpn
cd husevpn
```

以下命令均从仓库根目录执行。

<details>
<summary>Linux · CLI 与 GTK 图形客户端</summary>

```bash
cargo build --locked --release -p huse-vpn-cli
./target/release/huse-vpn --help
```

直接从构建目录连接时，可交互输入网关（`222.243.204.22:6443`）和账号：

```bash
read -r -p '网关 IPv4:端口：' gateway
read -r -p '校园账号：' account
sudo ./target/release/huse-vpn --gateway "$gateway" --user "$account"
```

构建 Linux x64 图形客户端时，先完成上面的 CLI 构建。Flutter 会重建 `bundle/`，因此在构建结束后再复制 CLI：

```bash
sudo apt-get update
sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev libstdc++-12-dev libsecret-1-dev
(cd app && flutter build linux --release --split-debug-info=build/symbols --tree-shake-icons --dart-define=TreeShakeIcons=true)
install -m755 target/release/huse-vpn app/build/linux/x64/release/bundle/huse-vpn
```

</details>

<details>
<summary>Windows x64 · Rust FFI 与桌面客户端（PowerShell）</summary>

```powershell
cargo build --locked --release -p huse-vpn-ffi
Push-Location app
flutter build windows --release --split-debug-info=build/symbols --tree-shake-icons --dart-define=TreeShakeIcons=true
Pop-Location
$bundle = 'app/build/windows/x64/runner/Release'
Copy-Item -LiteralPath target/release/huse_vpn_ffi.dll -Destination $bundle
```

本地构建需自行提供可信的 x64 `wintun.dll`。将它放在 `$bundle` 内的 `huse_vpn.exe` 旁，或设置 `HUSE_VPN_WINTUN`。发布流程会校验并打包 Wintun，再调用 Inno Setup 生成安装程序。

</details>

<details>
<summary>Android arm64-v8a · Rust JNI 与 APK（Linux x64）</summary>

需配置 JDK 17、Android SDK 和 `sdkmanager`，并设置 `ANDROID_SDK_ROOT` 或 `ANDROID_HOME`。

```bash
sdkmanager --install "ndk;28.2.13676358"
export ANDROID_NDK_HOME="${ANDROID_SDK_ROOT:-$ANDROID_HOME}/ndk/28.2.13676358"
rustup target add aarch64-linux-android
export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android26-clang"
export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-Wl,-z,common-page-size=16384"
cargo build --locked --release --target aarch64-linux-android -p huse-vpn-mobile-ffi
lib=libhuse_vpn_mobile_ffi.so
install -Dm755 "target/aarch64-linux-android/release/$lib" "app/android/app/src/main/jniLibs/arm64-v8a/$lib"
(cd app && flutter build apk --release --target-platform android-arm64 --split-debug-info=build/symbols)
```

产物为 `app/build/app/outputs/flutter-apk/app-release.apk`。未配置[发布签名](app/android/app/build.gradle.kts)时，本地构建使用调试密钥，不能覆盖安装发布版。

</details>

<details>
<summary>开发与验证 · 无需真实校园账号</summary>

```bash
cargo fmt --all --check
cargo test --locked -p huse-vpn-core -p huse-vpn-cli

# Windows 主机
cargo test --locked -p huse-vpn-ffi

# Android arm64 类型检查；不链接 .so，也不生成 APK
rustup target add aarch64-linux-android
cargo check --locked --target aarch64-linux-android -p huse-vpn-core -p huse-vpn-mobile-ffi
```

如需更换图标，替换 `app/assets/icon/` 下的同名资源并重新构建。系统启动图标还需同步更新各平台原生资源。

</details>

[App Release](https://github.com/One-HuaJi/husevpn/actions/workflows/app-release.yml) 在推送 `app-v*` 标签时构建并发布三端成品。手动选择分支运行只生成 **Artifacts**，不创建 Release。

<details>
<summary>历史版本 · 旧包名与兼容性</summary>

**[app-v0.1.1](https://github.com/One-HuaJi/husevpn/releases/tag/app-v0.1.1)** 内置了学校唯一的 VPN 网关，并统一了[项目仓库地址](https://github.com/One-HuaJi/husevpn)。该版修复了 Windows C ABI 认证参数传递问题。Android 端修复了异步状态轮询，等待真实连接结果后再显示成功或失败，同时修正 ARM64 动态库的 16 KB 页对齐并移除多余 ABI。

| 旧版文件 | 当时的安装方式 |
| --- | --- |
| `huse-vpn-gui-windows-x64.zip` | 完整解压，保留 `huse_vpn.exe` 与 `huse_vpn_ffi.dll` 在同一目录，另放入可信的 x64 `wintun.dll`，以管理员身份启动。 |
| `huse-vpn-gui-android-arm64-v8a.apk` | 调试签名可能随构建变化，不能保证覆盖安装。 |
| `huse-vpn-gui-linux-x64.tar.gz` | 安装运行依赖后执行 `./bundle/huse_vpn`，保留同目录的 `huse-vpn`。 |

**[v0.0.1](https://github.com/One-HuaJi/husevpn/releases/tag/v0.0.1)** 仅提供 CLI 和原生库。旧包校验、安装、服务配置与宿主接入命令见[发布说明](docs/releases.md)。

| 旧版文件 | 用途 |
| --- | --- |
| `huse-vpn-linux-x86_64.tar.gz` | Linux x86_64（glibc）CLI，支持前台连接和 systemd 服务。 |
| `huse-vpn-windows-x86_64.zip` | Windows x64 宿主用 DLL，CLI 仅显示帮助和版本。 |
| `huse-vpn-macos-aarch64.tar.gz` / `huse-vpn-macos-x86_64.tar.gz` | 分别面向 Apple Silicon 和 Intel，CLI 仅显示帮助和版本。 |
| `huse-vpn-android-arm64-v8a-jni.tar.gz` | Android JNI 动态库，不是 APK。 |

</details>

## 安全与隐私

- **网关身份**：客户端在 TLS 1.2 握手时核对网关证书公钥信息的 SHA-256 摘要（SPKI pin），不匹配即停止。网关更换公钥时，需独立核实后更新钉扎值。
- **账号与密码**：登录凭据仅通过加密通道提交给学校网关，不在网络上明文传输。密码和会话票据不写入诊断日志。勾选「记住账号和密码」后，应用在连接成功时将凭据存入本机安全存储，可在「设置」中清除。
- **本机数据**：Linux 图形客户端通过 `HUSE_VPN_PASSWORD` 向 CLI 子进程传递密码，有权限的进程仍可能读取。Windows 和 Android 会尝试向网关提交本机网卡 MAC 地址列表；Linux CLI 发送空列表。
- **反馈问题**：请移除账号、密码、会话票据、设备标识和网络配置，不要公开完整状态 JSON、原始抓包或签名材料。详见[协议与安全边界](docs/protocol.md)。

本项目不是通用 VPN，请仅使用本人获准访问的账号和网络资源。

## 许可

项目采用 [MIT 协议](LICENSE)，仓库中的 [wintun-bindings](vendor/wintun-bindings-0.6.4/LICENSE) 保留上游许可。
