# 湘科院小助手 · iOS 接入计划

**v0.0.1 尚无 iOS 客户端、可供 Swift 调用的桥接层或预编译框架。** 下列步骤待具备 macOS、完整 Xcode、iPhone 和 Apple Developer Program 账号（通常 $99/年，地区价格可能不同）的贡献者验证。编译静态库和打包本身不需要付费签名；扩展签名与真机联网是另外两项验收。

## 试构建 HuseVpnCore.xcframework

从仓库根目录运行。需要 `rustup`、iOS 和模拟器 SDK。下面用 `cargo rustc` 临时指定 `staticlib`，无需修改 [core 清单](../core/Cargo.toml)。分别构建 arm64 真机和 Apple Silicon 模拟器切片，不能将这两种切片用 `lipo` 合并。

```sh
(
  set -eu
  xcodebuild -version
  xcrun --sdk iphoneos --show-sdk-path
  xcrun --sdk iphonesimulator --show-sdk-path
  rustup target add aarch64-apple-ios aarch64-apple-ios-sim
  out="$PWD/target/HuseVpnCore.xcframework"
  test ! -e "$out" || { echo "请先移走旧的 $out"; exit 1; }
  for triple in aarch64-apple-ios aarch64-apple-ios-sim; do
    cargo rustc --locked --release --target-dir target --target "$triple" \
      -p huse-vpn-core --lib --crate-type staticlib
  done
  xcodebuild -create-xcframework \
    -library "$PWD/target/aarch64-apple-ios/release/libhuse_vpn_core.a" \
    -library "$PWD/target/aarch64-apple-ios-sim/release/libhuse_vpn_core.a" \
    -output "$out"
  plutil -p "$out/Info.plist"
)
```

预期 `AvailableLibraries` 能区分 `ios` 真机和 `simulator`。这只验证归档流程，**不意味着 Swift 能直接调用 Rust**。正式集成前需新增 iOS C ABI：定义会话句柄、认证与配置回调、双向 IP 包传递、取消及内存释放规则。改用该桥接库构建两个切片，每个 `-library` 后配套 `-headers` 指向匹配的公开头文件与模块映射目录，再将静态 XCFramework 链接到扩展。现有 Windows DLL 和 Android JNI 不适用。

## 签名与 Network Extension 清单

- [ ] 用同一开发团队创建主 App 和嵌入式 Packet Tunnel Provider Extension。拟用 `com.huse.vpn` 与 `com.huse.vpn.PacketTunnel`，以团队实际可注册的显式 App ID 为准。
- [ ] 在开发者后台和 Xcode 的 Signing & Capabilities 中配置 Network Extensions → Packet Tunnel；检查两个目标的签名证书、描述文件、Bundle ID 和 `com.apple.developer.networking.networkextension` 中的 `packet-tunnel-provider`。扩展点为 `com.apple.networkextension.packet-tunnel`，主类继承 `NEPacketTunnelProvider`。
- [ ] 主 App 用 `NETunnelProviderManager` 保存并重新加载配置，令 `NETunnelProviderProtocol.providerBundleIdentifier` 对准扩展，按系统提示授权。凭据使用受控的共享钥匙串访问组；不要写入 `providerConfiguration`、日志或仓库。
- [ ] 扩展在 `startTunnel` 中完成 [SAC 登录、激活与 NC 认证](../docs/protocol.md)，依据虚拟 IPv4、校园网段、DNS 后缀和 MTU 创建 `NEPacketTunnelNetworkSettings`。排除网关、拒绝默认路由；`setTunnelNetworkSettings` 成功且转发就绪后才报告启动成功。
- [ ] 经 `packetFlow.readPackets` 和 `writePackets` 双向转发 IP 包，保留对应协议族。不要读取私有 fd 或套用 macOS utun 四字节头。限制队列，避免阻塞扩展回调。
- [ ] `stopTunnel`、启动失败和网络切换时取消转发与心跳、释放会话，确保每个完成回调只执行一次。真机检查首次授权、校园分流、校外直连、DNS、断线重连和停用后网络恢复；只反馈脱敏结果，不提交签名材料。

参考：[Rust iOS 目标](https://doc.rust-lang.org/rustc/platform-support/apple-ios.html) · [Apple XCFramework 打包](https://developer.apple.com/documentation/xcode/creating-a-multiplatform-binary-framework-bundle) · [NEPacketTunnelProvider](https://developer.apple.com/documentation/networkextension/nepackettunnelprovider) · [开发者计划](https://developer.apple.com/programs/enroll/)
