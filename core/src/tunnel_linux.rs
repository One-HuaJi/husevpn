//! Linux `/dev/net/tun` interface creation, routing, split-DNS, and cleanup.
//!
//! Creates a non-persistent `IFF_TUN | IFF_NO_PI` interface so the kernel
//! automatically removes it and its attached routes even if the process exits
//! unexpectedly. Graceful shutdown also removes the anti-loop `/32` gateway
//! host route and restores DNS cleanly via `Drop`.

use crate::error::{HuseVpnError, Result};
use crate::gateway_linux::{net_command, LinuxGatewayRoute};
use crate::tls::RawTlsClient;
use crate::tunnel_posix::run_fd_tunnel;
use std::fs::{File, OpenOptions};
use std::net::Ipv4Addr;
use std::os::fd::{AsFd, AsRawFd};

// Linux's union includes pointer-sized fields. Use the platform ABI, not padding.
#[cfg(all(
    target_pointer_width = "64",
    any(target_arch = "x86_64", target_arch = "aarch64")
))]
const _: () = assert!(std::mem::size_of::<libc::ifreq>() == 40);

#[derive(Debug, Clone)]
pub struct LinuxTunnelConfig {
    pub if_name: String,
    pub local_ip: Ipv4Addr,
    pub prefix_len: u8,
    pub mtu: u16,
    pub routes: Vec<String>,
    pub dns_servers: Vec<Ipv4Addr>,
    pub dns_domains: Vec<String>,
}

impl Default for LinuxTunnelConfig {
    fn default() -> Self {
        Self {
            if_name: "huse-vpn0".into(),
            local_ip: Ipv4Addr::new(10, 8, 0, 2),
            prefix_len: 32,
            mtu: 1400,
            routes: Vec::new(),
            dns_servers: Vec::new(),
            dns_domains: vec!["~huse.cn".into()],
        }
    }
}

/// Guard object that removes installed routes and split-DNS on drop.
pub struct LinuxRouteGuard {
    if_name: String,
    routes: Vec<String>,
    gateway_route: Option<LinuxGatewayRoute>,
    dns_configured: bool,
}

impl LinuxRouteGuard {
    pub fn apply(
        config: &LinuxTunnelConfig,
        gateway_route: Option<LinuxGatewayRoute>,
    ) -> Result<Self> {
        let mut guard = Self {
            if_name: config.if_name.clone(),
            routes: Vec::new(),
            gateway_route,
            dns_configured: false,
        };
        if let Some(gw) = guard.gateway_route.as_mut() {
            gw.install_host_route()?;
        }

        let addr = format!("{}/{}", config.local_ip, config.prefix_len);
        run_ip(&[
            "-4",
            "addr",
            "add",
            &addr,
            "dev",
            &config.if_name,
            "noprefixroute",
        ])?;
        run_ip(&[
            "link",
            "set",
            "dev",
            &config.if_name,
            "mtu",
            &config.mtu.to_string(),
            "up",
        ])?;

        for cidr in &config.routes {
            if !valid_route(cidr) {
                return Err(HuseVpnError::Tunnel(
                    "refusing an invalid or default route on Linux TUN".into(),
                ));
            }
            run_ip(&["-4", "route", "add", cidr, "dev", &config.if_name])?;
            guard.routes.push(cidr.clone());
        }

        if !config.dns_servers.is_empty() {
            guard.dns_configured = configure_split_dns(config, run_resolvectl);
        }
        Ok(guard)
    }

    pub fn cleanup(&mut self) {
        if self.dns_configured {
            run_resolvectl("revert", &self.if_name, &[]);
            self.dns_configured = false;
        }
        for cidr in self.routes.drain(..) {
            let _ = net_command("ip")
                .args(["-4", "route", "del", &cidr, "dev", &self.if_name])
                .status();
        }
        // The non-persistent device disappears when its last descriptor closes.
        if let Some(gw) = self.gateway_route.as_mut() {
            gw.cleanup();
        }
    }
}

impl Drop for LinuxRouteGuard {
    fn drop(&mut self) {
        self.cleanup();
    }
}

fn valid_route(cidr: &str) -> bool {
    let Some((ip, prefix)) = cidr.split_once('/') else {
        return false;
    };
    let (Ok(ip), Ok(len @ 1..=32)) = (ip.parse::<Ipv4Addr>(), prefix.parse::<u8>()) else {
        return false;
    };
    prefix == len.to_string() && u32::from(ip).trailing_zeros() >= 32 - u32::from(len)
}

/// Create a fresh TUN; never attach to or reconfigure an existing device.
pub fn open_linux_tun(name: &str) -> Result<(File, String)> {
    if name.is_empty()
        || name.len() >= libc::IFNAMSIZ
        || name.starts_with('-')
        || !name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"._-".contains(&b))
    {
        return Err(HuseVpnError::Tunnel("invalid TUN interface name".into()));
    }
    let tun = OpenOptions::new()
        .read(true)
        .write(true)
        .open("/dev/net/tun")
        .map_err(|e| HuseVpnError::Tunnel(format!("failed to open /dev/net/tun: {e}")))?;
    // SAFETY: zero initializes the name terminator and the inactive union bytes.
    let mut req: libc::ifreq = unsafe { std::mem::zeroed() };
    for (dst, byte) in req.ifr_name.iter_mut().zip(name.bytes()) {
        *dst = byte as libc::c_char;
    }
    req.ifr_ifru.ifru_flags =
        (libc::IFF_TUN | libc::IFF_NO_PI | libc::IFF_TUN_EXCL) as libc::c_short;
    // SAFETY: tun is live and req has the kernel's full, aligned ifreq layout.
    if unsafe { libc::ioctl(tun.as_raw_fd(), libc::TUNSETIFF, &mut req) } < 0 {
        let err = std::io::Error::last_os_error();
        return Err(HuseVpnError::Tunnel(format!(
            "ioctl(TUNSETIFF) failed for {name}: {err}"
        )));
    }
    let actual = req
        .ifr_name
        .iter()
        .take_while(|&&b| b != 0)
        .map(|&b| b as u8 as char)
        .collect();
    Ok((tun, actual))
}

pub async fn run_linux_tunnel(
    tls: RawTlsClient,
    mut config: LinuxTunnelConfig,
    gateway_route: Option<LinuxGatewayRoute>,
) -> Result<()> {
    let (tun, actual_name) = open_linux_tun(&config.if_name)?;
    config.if_name = actual_name;
    // On cancellation the guard must revert DNS/routes while the link still exists.
    let _guard = LinuxRouteGuard::apply(&config, gateway_route)?;
    run_fd_tunnel(tls, tun.as_fd(), "Linux").await
}

fn run_ip(args: &[&str]) -> Result<()> {
    let status = net_command("ip")
        .args(args)
        .status()
        .map_err(|error| HuseVpnError::Tunnel(format!("failed to invoke `ip`: {error}")))?;
    if !status.success() {
        return Err(HuseVpnError::Tunnel(format!(
            "`ip {}` exited with {status}",
            args.join(" ")
        )));
    }
    Ok(())
}

fn valid_split_domain(domain: &str) -> bool {
    domain.strip_prefix('~').is_some_and(|suffix| {
        suffix.len() <= 253
            && suffix.split('.').all(|part| {
                (1..=63).contains(&part.len())
                    && !part.starts_with('-')
                    && !part.ends_with('-')
                    && part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
            })
    })
}

// A missing or inactive systemd-resolved must not abort routing or cleanup.
fn run_resolvectl(action: &str, name: &str, args: &[String]) -> bool {
    let ok = net_command("resolvectl")
        .args([action, name])
        .args(args)
        .output()
        .is_ok_and(|output| output.status.success());
    if !ok {
        eprintln!("warning: resolvectl {action} failed for split DNS; check systemd-resolved");
    }
    ok
}

fn configure_split_dns(
    config: &LinuxTunnelConfig,
    mut run: impl FnMut(&str, &str, &[String]) -> bool,
) -> bool {
    let name = &config.if_name;
    if config.dns_domains.is_empty() || !config.dns_domains.iter().all(|d| valid_split_domain(d)) {
        eprintln!("warning: split DNS unavailable; invalid DNS suffix");
        return false;
    }
    // Set scope before adding servers, so a partial failure never installs global DNS.
    if !run("default-route", name, &["no".into()]) {
        return false;
    }
    let servers: Vec<_> = config.dns_servers.iter().map(ToString::to_string).collect();
    if !run("domain", name, &config.dns_domains) || !run("dns", name, &servers) {
        run("revert", name, &[]);
        return false;
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_accepts_canonical_non_default_networks() {
        for route in ["10.0.0.0/8", "192.0.2.1/32", "128.0.0.0/1"] {
            assert!(valid_route(route));
        }
        for route in [
            "default",
            "::/0",
            "0.0.0.0/00",
            "0.0.0.0/0",
            "192.0.2.1/24",
            "10.0.0.0/33",
        ] {
            assert!(!valid_route(route));
        }
    }

    #[test]
    fn dns_is_never_global() {
        assert!(valid_split_domain("~huse.cn"));
        for domain in ["~.", "~", "~~.", "~a..b", "--help", "huse.cn"] {
            assert!(!valid_split_domain(domain));
        }
    }

    #[test]
    fn split_dns_failure_stops_setup_and_reverts_only_partial_changes() {
        let config = LinuxTunnelConfig {
            dns_servers: vec![Ipv4Addr::new(192, 0, 2, 53)],
            ..Default::default()
        };
        for (failed, expected) in [
            ("default-route", &["default-route"][..]),
            ("domain", &["default-route", "domain", "revert"]),
            ("dns", &["default-route", "domain", "dns", "revert"]),
        ] {
            let mut actions = Vec::new();
            let configured = configure_split_dns(&config, |action, _, _| {
                actions.push(action.to_owned());
                action != failed && action != "revert"
            });
            assert!(!configured);
            assert_eq!(actions, expected);
        }
    }
}
