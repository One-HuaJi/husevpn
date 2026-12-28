//! Linux VPN client. Help and version are available on all build hosts.

#[cfg(any(target_os = "linux", test))]
use huse_vpn_core::{nc::ProfileRoute, REQUIRED_TARGETS};
use std::net::SocketAddrV4;
use std::process::ExitCode;
#[cfg(any(target_os = "linux", test))]
use std::{collections::BTreeSet, net::Ipv4Addr, time::Duration};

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
fn routes_to_cidrs(routes: &[ProfileRoute]) -> BTreeSet<String> {
    routes.iter().filter_map(ProfileRoute::cidr).collect()
}

#[cfg(any(target_os = "linux", test))]
fn campus_routes_and_dns(
    profile_routes: &[ProfileRoute],
    servers: &[String],
    gateway: Ipv4Addr,
) -> (Vec<String>, Vec<Ipv4Addr>) {
    // Keep the gateway's DNS order, but only route usable unicast endpoints.
    let mut seen = BTreeSet::new();
    let dns_servers: Vec<_> = servers
        .iter()
        .filter_map(|s| s.trim().parse::<Ipv4Addr>().ok())
        .filter(|ip| {
            matches!(ip.octets()[0], 1..=223)
                && !ip.is_loopback()
                && *ip != gateway
                && seen.insert(*ip)
        })
        .collect();
    let mut routes = routes_to_cidrs(profile_routes);
    routes.extend(
        REQUIRED_TARGETS
            .iter()
            .chain(&dns_servers)
            .map(|ip| format!("{ip}/32")),
    );
    // LinuxGatewayRoute pins this /32 to the original uplink, never the TUN.
    routes.remove(&format!("{gateway}/32"));
    (routes.into_iter().collect(), dns_servers)
}

#[cfg(any(target_os = "linux", test))]
fn heartbeat_delay(consecutive_failures: u32) -> Duration {
    Duration::from_secs(match consecutive_failures {
        0 => 60,
        1 => 10,
        2 => 20,
        _ => 30,
    })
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
    let (routes, dns_servers) = campus_routes_and_dns(
        &reply.profile_routes,
        &reply.dns_servers,
        *args.gateway.ip(),
    );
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
        dns_servers,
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
        let mut failures = 0;
        loop {
            tokio::time::sleep(heartbeat_delay(failures)).await;
            if let Err(e) = client.heartbeat(&login.ticket).await {
                failures = failures.saturating_add(1);
                eprintln!("warning: heartbeat failed: {e:?}");
            } else {
                failures = 0;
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
            Vec::from_iter(routes_to_cidrs(&routes)),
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
        assert_eq!(
            Vec::from_iter(routes_to_cidrs(&routes)),
            ["192.0.2.0/24", "192.0.2.9/32"]
        );
    }

    #[test]
    fn empty_profile_keeps_fixed_hosts_and_distinct_ipv4_dns_routes() {
        let gateway = Ipv4Addr::new(192, 0, 2, 1);
        let (fixed, _) = campus_routes_and_dns(&[], &[], gateway);
        assert_eq!(
            fixed,
            [
                "172.19.0.192/32",
                "172.19.0.200/32",
                "172.20.63.226/32",
                "222.243.204.25/32",
            ]
        );
        let servers = [
            "192.0.2.53",
            "172.19.0.192",
            "192.0.2.53",
            "2001:db8::1",
            "not-an-ip",
            "0.0.0.0",
            "127.0.0.1",
            "224.0.0.1",
            "255.255.255.255",
            "192.0.2.1",
        ]
        .map(String::from);
        let (routes, dns) = campus_routes_and_dns(&[], &servers, gateway);
        assert_eq!(dns, [Ipv4Addr::new(192, 0, 2, 53), REQUIRED_TARGETS[0]]);
        assert_eq!(routes.len(), 5);
        assert!(fixed.iter().all(|route| routes.contains(route)));
        assert!(routes.contains(&"192.0.2.53/32".to_owned()));
    }

    #[test]
    fn profile_hosts_overlap_fixed_and_dns_but_never_duplicate_the_gateway_pin() {
        let profile =
            ["172.19.0.200", "192.0.2.53", "192.0.2.1", "10.1.2.3"].map(|ip| ProfileRoute {
                address: ip.into(),
                netmask: "255.255.255.255".into(),
            });
        let (routes, _) = campus_routes_and_dns(
            &profile,
            &["192.0.2.53".into()],
            Ipv4Addr::new(192, 0, 2, 1),
        );
        assert_eq!(routes.len(), 6);
        assert!(routes.contains(&"10.1.2.3/32".to_owned()));
        assert!(!routes.contains(&"192.0.2.1/32".to_owned()));
    }

    #[test]
    fn heartbeat_retries_are_capped_and_success_restores_normal_delay() {
        assert_eq!(
            [0, 1, 2, 3, u32::MAX, 0].map(|n| heartbeat_delay(n).as_secs()),
            [60, 10, 20, 30, 30, 60]
        );
    }
}
