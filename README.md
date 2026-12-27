# 湘科院小助手 · HUSE VPN

[![Build & Test](https://github.com/One-HuaJi/husevpn/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/One-HuaJi/husevpn/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

`husevpn` 是面向湘科院校园网的非官方 Rust VPN 核心与工具集。Linux 可用命令行发起连接，Windows 和 Android 通过原生接口接入宿主应用。仓库不包含 GUI、APK、驱动或第三方安装包。

[Linux 快速上手](#linux-快速上手) · [平台与接口](#平台与接口) · [协议与安全边界](docs/protocol.md)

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

只有 Linux CLI 支持建立连接。其他平台的 CLI 编译检查不代表具备独立连接能力。CI 上传 Linux CLI 和 Windows FFI，不发布未实现连接的桌面 CLI。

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
