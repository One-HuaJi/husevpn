//! Linux VPN client. Help and version are available on all build hosts.

#[cfg(any(target_os = "linux", test))]
use huse_vpn_core::nc::ProfileRoute;
use std::net::SocketAddrV4;
use std::process::ExitCode;

#[cfg_attr(not(target_os = "linux"), allow(dead_code))]
struct CliArgs {
    gateway: SocketAddrV4,
    username: String,
    if_name: String,
    mtu: u16,
}

enum Action {
    Help,
    Version,
    Connect(CliArgs),
}

fn parse_args(args: impl IntoIterator<Item = String>) -> Result<Action, String> {
    let mut gateway = None;
    let mut username = None;
    let mut if_name = "huse-vpn0".to_owned();
    let mut mtu = 1400;
    let mut it = args.into_iter();
    while let Some(arg) = it.next() {
        let mut value = || {
            it.next()
                .filter(|v| !v.starts_with('-') && !v.trim().is_empty())
                .ok_or_else(|| format!("missing value for {arg}"))
        };
        match arg.as_str() {
            "-h" | "--help" => return Ok(Action::Help),
            "-v" | "--version" => return Ok(Action::Version),
            "--gateway" => gateway = Some(value()?),
            "--user" => username = Some(value()?),
            "--iface" => if_name = value()?,
            "--mtu" => {
                mtu = value()?
                    .parse::<u16>()
                    .ok()
                    .filter(|&n| n >= 68)
                    .ok_or("MTU must be 68..65535")?
            }
            _ => return Err("unknown argument (password flags are not supported)".into()),
        }
    }
    let gateway = gateway
        .or_else(|| std::env::var("HUSE_VPN_GATEWAY").ok())
        .ok_or("missing --gateway or HUSE_VPN_GATEWAY")?
        .parse::<SocketAddrV4>()
        .ok()
        .filter(|s| s.port() != 0)
        .ok_or("gateway must be IPv4:PORT with a non-zero port")?;
    let username = username
        .or_else(|| std::env::var("HUSE_VPN_USER").ok())
        .filter(|user| !user.trim().is_empty())
        .ok_or("missing --user or HUSE_VPN_USER")?;
    Ok(Action::Connect(CliArgs {
        gateway,
        username,
        if_name,
        mtu,
    }))
}

fn print_help() {
    println!(
        "湘科院小助手 · huse-vpn {} (com.huse.vpn)

用法：huse-vpn --gateway <IPv4:PORT> --user <ACCOUNT> [选项]

  --gateway <IPv4:PORT>   校园网关，也可设置 HUSE_VPN_GATEWAY
  --user <ACCOUNT>        校园账号，也可设置 HUSE_VPN_USER
  --iface <NAME>          新建的 TUN 接口名（默认 huse-vpn0）
  --mtu <MTU>             接口 MTU（默认 1400）
  -h, --help              显示帮助
  -v, --version           显示版本

仅 Linux 支持连接。需 /dev/net/tun、iproute2 和网络管理权限。
密码从终端无回显读取，或使用 HUSE_VPN_PASSWORD；不接受密码参数。
按 Ctrl+C 或发送 SIGTERM 断开并清理路由与分域 DNS。",
        env!("CARGO_PKG_VERSION")
    );
}

#[cfg(any(target_os = "linux", test))]
fn routes_to_cidrs(routes: &[ProfileRoute]) -> Vec<String> {
    let mut seen = std::collections::HashSet::new();
    routes
        .iter()
        .filter_map(ProfileRoute::cidr)
        .filter(|cidr| seen.insert(cidr.clone()))
        .collect()
}

#[cfg(target_os = "linux")]
async fn run_platform(args: CliArgs) -> Result<(), String> {
    use tokio::signal::unix::{signal, SignalKind};
    use zeroize::Zeroizing;

    let password = match std::env::var("HUSE_VPN_PASSWORD") {
        Ok(pw) if !pw.is_empty() => Zeroizing::new(pw),
        _ => Zeroizing::new(
            rpassword::prompt_password("Password: ")
                .map_err(|_| "cannot read password from terminal")?,
        ),
    };
    if password.is_empty() {
        return Err("empty password".into());
    }
    // Install both handlers before any change to the host network.
    let mut interrupt = signal(SignalKind::interrupt()).map_err(|e| e.to_string())?;
    let mut terminate = signal(SignalKind::terminate()).map_err(|e| e.to_string())?;
    tokio::select! {
        result = connect(args, password) => return result,
        _ = interrupt.recv() => (),
        _ = terminate.recv() => (),
    }
    eprintln!("Disconnected.");
    Ok(())
}

#[cfg(target_os = "linux")]
async fn connect(args: CliArgs, password: zeroize::Zeroizing<String>) -> Result<(), String> {
    use huse_vpn_core::gateway_linux::LinuxGatewayRoute;
    use huse_vpn_core::sac::{notify_safeupdate_via, SacClient};
    use huse_vpn_core::tunnel_linux::{run_linux_tunnel, LinuxTunnelConfig};
    use std::time::Duration;

    let gw_route = LinuxGatewayRoute::discover(*args.gateway.ip()).map_err(|e| e.to_string())?;
    let client = SacClient::new(args.gateway.into());
    eprintln!("[1/4] Authenticating via SAC...");
    let (login, _) = client
        .login(&args.username, &password)
        .await
        .map_err(|e| format!("SAC login failed: {e:?}"))?;
    drop(password);

    // Activate the session before NC auth. Do not enumerate host MACs on Linux.
    eprintln!("[2/4] Activating session...");
    let (_, _, status) = client
        .get_userdata(&login.ticket, &[])
        .await
        .map_err(|e| format!("session setup failed: {e:?}"))?;
    if status != 0 {
        return Err(format!("session rejected: 0x{status:08x}"));
    }

    eprintln!("[3/4] Opening NC channel...");
    let mut tls = client
        .open_channel()
        .await
        .map_err(|e| format!("NC channel failed: {e:?}"))?;
    tls.send_nc_auth(&login.ticket, &args.username)
        .await
        .map_err(|e| format!("NC auth failed: {e:?}"))?;
    if notify_safeupdate_via(&client, &login.ticket).await.is_err() {
        eprintln!("warning: gateway session notification failed");
    }
    let reply = tls
        .read_nc_auth_reply()
        .await
        .map_err(|e| format!("NC reply failed: {e:?}"))?;
    let routes = routes_to_cidrs(&reply.profile_routes);
    if routes.is_empty() {
        return Err("gateway returned no usable campus routes".into());
    }
    let suffix = reply.dns_suffix.trim().trim_matches('.');
    let config = LinuxTunnelConfig {
        if_name: args.if_name,
        local_ip: reply
            .virtual_ip
            .parse()
            .map_err(|_| "invalid virtual IPv4 from gateway")?,
        prefix_len: 32,
        mtu: args.mtu,
        routes,
        dns_servers: reply
            .dns_servers
            .iter()
            .filter_map(|s| s.parse().ok())
            .collect(),
        dns_domains: vec![format!(
            "~{}",
            if suffix.is_empty() { "huse.cn" } else { suffix }
        )],
    };
    eprintln!(
        "[4/4] Configuring {} ({} routes). Ctrl+C to disconnect.",
        config.if_name,
        config.routes.len()
    );
    let heartbeat = async {
        loop {
            tokio::time::sleep(Duration::from_secs(60)).await;
            if let Err(e) = client.heartbeat(&login.ticket).await {
                eprintln!("warning: heartbeat failed: {e:?}");
            }
        }
    };
    tokio::select! {
        result = run_linux_tunnel(tls, config, Some(gw_route)) => result.map_err(|e| e.to_string()),
        () = heartbeat => unreachable!(),
    }
}

#[cfg(not(target_os = "linux"))]
async fn run_platform(_args: CliArgs) -> Result<(), String> {
    Err("Standalone connections require Linux. Use the Windows FFI or Android JNI on supported hosts.".into())
}

#[tokio::main]
async fn main() -> ExitCode {
    match parse_args(std::env::args().skip(1)) {
        Ok(Action::Help) => print_help(),
        Ok(Action::Version) => println!("huse-vpn {} (com.huse.vpn)", env!("CARGO_PKG_VERSION")),
        Ok(Action::Connect(args)) => {
            if let Err(message) = run_platform(args).await {
                eprintln!("error: {message}");
                return ExitCode::FAILURE;
            }
        }
        Err(message) => {
            eprintln!("error: {message}\nRun `huse-vpn --help` for usage.");
            return ExitCode::from(2);
        }
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn help_and_version_do_not_require_credentials() {
        for flag in ["-h", "--help"] {
            assert!(matches!(parse_args([flag.to_owned()]), Ok(Action::Help)));
        }
        assert!(matches!(parse_args(["-v".into()]), Ok(Action::Version)));
    }

    #[test]
    fn validates_cli_values_and_rejects_password_flags() {
        for (key, value) in [
            ("--gateway", "[::1]:443"),
            ("--gateway", "192.0.2.1:0"),
            ("--mtu", "0"),
            ("--user", "--iface"),
            ("--password", "demo-secret"),
        ] {
            let args = [
                "--gateway",
                "192.0.2.1:443",
                "--user",
                "demo-account",
                key,
                value,
            ];
            assert!(parse_args(args.map(String::from)).is_err());
        }
    }

    #[test]
    fn converts_netmask_routes_to_cidrs() {
        let routes = vec![
            ProfileRoute {
                address: "10.0.0.0".into(),
                netmask: "255.0.0.0".into(),
            },
            ProfileRoute {
                address: "172.16.10.0".into(),
                netmask: "255.255.255.0".into(),
            },
        ];
        assert_eq!(
            routes_to_cidrs(&routes),
            vec!["10.0.0.0/8", "172.16.10.0/24"]
        );
    }
    #[test]
    fn rejects_default_broken_and_invalid_routes_and_deduplicates_networks() {
        let routes = [
            ("10.0.0.1", "0.0.0.0"),
            ("10.0.0.1", "255.0.255.0"),
            ("10.0.0.1", "255.255.255.1"),
            ("invalid", "255.0.0.0"),
            ("192.0.2.1", "invalid"),
            ("192.0.2.8", "255.255.255.0"),
            ("192.0.2.7", "255.255.255.0"),
            ("192.0.2.9", "255.255.255.255"),
        ]
        .map(|(ip, mask)| ProfileRoute {
            address: ip.into(),
            netmask: mask.into(),
        });
        assert_eq!(routes_to_cidrs(&routes), ["192.0.2.0/24", "192.0.2.9/32"]);
    }
}
