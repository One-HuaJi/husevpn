# 湘科院小助手 · HUSE VPN

[![Build & Test](https://github.com/One-HuaJi/husevpn/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/One-HuaJi/husevpn/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

`husevpn` 是面向湘科院校园网的非官方 VPN 客户端，提供 Flutter 图形界面、Linux 命令行工具和 Rust 核心。

[下载图形客户端](https://github.com/One-HuaJi/husevpn/releases) · [Linux 命令行](#linux-快速上手) · [平台与接口](#平台与接口) · [协议与安全边界](docs/protocol.md)

## 湘科院小助手 C 端图形客户端（Windows / Android / Linux）

打开 [GitHub Releases](https://github.com/One-HuaJi/husevpn/releases)，选择 **`app-v` 开头的版本**，在 **Assets** 中下载对应平台的文件和 `SHA256SUMS`，核对 SHA-256 后再安装或解压。`v` 开头的版本提供命令行工具和原生库，不是图形客户端。

| 平台 | 下载文件 | 安装与启动 |
| --- | --- | --- |
| Windows x64 | `huse-vpn-gui-windows-x64.zip` | 完整解压，保留 `huse_vpn.exe` 同目录的 `huse_vpn_ffi.dll`。连接前另备可信的 x64 `wintun.dll` 放在同一目录，以管理员身份运行 `huse_vpn.exe`。 |
| Android arm64-v8a | `huse-vpn-gui-android-arm64-v8a.apk` | 在 64 位 ARM 设备上安装 APK，首次连接时确认系统 VPN 授权。当前使用调试签名，不同构建之间可能无法覆盖安装。 |
| Linux x64 | `huse-vpn-gui-linux-x64.tar.gz` | 需要 GTK 3 和 libsecret。完整解压后运行 `./bundle/huse_vpn`，保留同目录的 `huse-vpn` 命令行工具。连接所需的 TUN 和路由权限见下文。 |

[App Release](https://github.com/One-HuaJi/husevpn/actions/workflows/app-release.yml) 在推送 `app-v*` 标签时构建并发布三端成品；手动选择分支运行只生成 **Artifacts**，不创建 Release。

**替换 Icon**：直接替换 `app/assets/icon/` 下的同名图标资源，再重新构建。若要更换系统启动图标，还需同步更新各平台的原生图标资源。

## Linux 快速上手

需要 `rustup`、可用的 `/dev/net/tun` 和 `iproute2`。分域 DNS 另需启用 `systemd-resolved` 并提供 `resolvectl`。工具链版本由 [rust-toolchain.toml](rust-toolchain.toml) 固定。

```bash
git clone https://github.com/One-HuaJi/husevpn.git
cd husevpn
cargo build --locked --release -p huse-vpn-cli
./target/release/huse-vpn --help
```

使用学校提供的网关和个人账号。下面的命令会交互读取地址与账号，再由客户端无回显地询问密码：

```bash
read -r -p '网关 IPv4:端口：' gateway
read -r -p '校园账号：' account
sudo ./target/release/huse-vpn --gateway "$gateway" --user "$account"
```

| 参数 | 环境变量 | 说明 |
| --- | --- | --- |
| `--gateway` | `HUSE_VPN_GATEWAY` | IPv4 和端口；更改地址不会关闭内置公钥校验 |
| `--user` | `HUSE_VPN_USER` | 校园账号；命令行参数优先于环境变量 |
| 不接受密码参数 | `HUSE_VPN_PASSWORD` | 推荐交互输入；环境变量可能被其他进程读取 |
| `--iface` | — | 新建接口名，默认 `huse-vpn0` |
| `--mtu` | — | 默认 `1400` |

`sudo` 可能过滤环境变量。程序还会调用 `ip` 配置路由，只给主程序设置 `CAP_NET_ADMIN` 并不保证子进程有相应权限。

- **路由**：保留网关当前出口，添加 `/32` 防回环路由；只接受连续掩码的非默认 IPv4 路由。与已有路由冲突时停止配置，不覆盖原路由。
- **DNS**：优先使用网关下发的域名后缀，缺省为 `huse.cn`。分域配置失败时会提示，此时部分校内域名可能无法解析。
- **退出**：按 `Ctrl+C` 或发送 `SIGTERM`，程序会尝试撤销本次路由和分域 DNS。强制终止或断电可能留下网关主机路由。

## 平台与接口

| 平台 | 入口 | 当前边界 |
| --- | --- | --- |
| Linux | [`huse-vpn`](cli/src/main.rs) | TUN、IPv4 分流与分域 DNS 已实现，仍需真机验证 |
| Windows | [`huse_vpn_ffi.dll`](ffi/src/lib.rs) | C ABI；需有权限创建网卡的宿主和可信的 `wintun.dll`，放在宿主程序同目录或设置 `HUSE_VPN_WINTUN` |
| Android | [JNI](mobile-ffi/src/lib.rs) | 包名 `com.huse.vpn`；宿主实现 `CampusVpnService`，负责 VPN 授权、分流和传入已脱离 Java 所有权的 TUN fd |
| macOS | [`run_macos_utun`](core/src/tunnel_macos.rs) | 可接收已配置的 utun 描述符；创建设备、路由、DNS 和真机验证尚未完成 |
| iOS | 规划中 | 尚未实现 `NEPacketTunnelProvider` |

命令行工具中只有 Linux 版支持建立连接。Windows 和 Android 用户请使用上面的图形客户端，而不是单独下载 FFI 或 JNI 库。

## 开发与验证

[`core`](core/src) 封装 SAC 会话、NC 帧和网关兼容 TLS。Android、Linux 与 macOS 共用 [POSIX 转发循环](core/src/tunnel_posix.rs)，Windows 使用 [Wintun 后端](core/src/tunnel.rs)。

```bash
cargo fmt --all --check
cargo test --locked -p huse-vpn-core -p huse-vpn-cli

# Windows 主机
cargo test --locked -p huse-vpn-ffi
cargo build --locked --release -p huse-vpn-ffi

# Android arm64 类型检查；不链接 .so，也不生成 APK
rustup target add aarch64-linux-android
cargo check --locked --target aarch64-linux-android -p huse-vpn-core -p huse-vpn-mobile-ffi
```

测试不需要真实校园账号。提交问题前请移除账号、密码、会话票据、设备标识及网络配置；不要附上原始抓包或签名材料。

## 许可

本项目采用 [MIT](LICENSE) 许可。仓库内的 [wintun-bindings](vendor/wintun-bindings-0.6.4/LICENSE) 保留上游许可。请仅使用本人获准访问的账号和网络资源。
