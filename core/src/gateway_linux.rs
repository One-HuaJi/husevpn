//! Linux uplink discovery and anti-loop host route guard.
//!
//! Uses `ip route get <gateway>` to find the current uplink device and gateway
//! before campus routes are installed on the TUN interface. The selected uplink
//! may itself be a VPN. Never replace a pre-existing route.

use crate::error::{HuseVpnError, Result};
use std::net::Ipv4Addr;
use std::process::Command;

#[derive(Debug, PartialEq, Eq)]
pub struct LinuxGatewayRoute {
    pub gateway_ip: Ipv4Addr,
    pub via: Option<Ipv4Addr>,
    pub dev: String,
    installed: bool,
}

/// Network helpers run as root. Do not forward caller credentials or use an
/// untrusted PATH when selecting executables.
pub(crate) fn net_command(program: &str) -> Command {
    let mut command = Command::new(program);
    command
        .env_clear()
        .env("PATH", "/usr/sbin:/usr/bin:/sbin:/bin");
    command
}

impl LinuxGatewayRoute {
    /// Discover the current route to `gateway_ip` without altering
    /// the routing table.
    pub fn discover(gateway_ip: Ipv4Addr) -> Result<Self> {
        let output = net_command("ip")
            .args(["-4", "route", "get", &gateway_ip.to_string()])
            .output()
            .map_err(|error| {
                HuseVpnError::Tunnel(format!("failed to run `ip route get`: {error}"))
            })?;
        if !output.status.success() {
            return Err(HuseVpnError::Tunnel(
                "failed to query Linux uplink route for Gateway".into(),
            ));
        }
        let line = String::from_utf8_lossy(&output.stdout);
        parse_ip_route_get(gateway_ip, &line)
    }

    /// Pin `<gateway_ip>/32` to the discovered uplink. Rolled back on `Drop`.
    pub fn install_host_route(&mut self) -> Result<()> {
        if self.installed {
            return Ok(());
        }
        let dest = format!("{}/32", self.gateway_ip);
        let mut cmd = net_command("ip");
        cmd.args(["-4", "route", "add", &dest]);
        if let Some(via) = self.via {
            cmd.args(["via", &via.to_string()]);
        }
        cmd.args(["dev", &self.dev]);
        let status = cmd
            .status()
            .map_err(|error| HuseVpnError::Tunnel(format!("failed to add host route: {error}")))?;
        if !status.success() {
            return Err(HuseVpnError::Tunnel(
                "failed to install anti-loop /32 Gateway route (need root or CAP_NET_ADMIN)".into(),
            ));
        }
        self.installed = true;
        Ok(())
    }

    /// Remove the pinned `/32` host route if this instance installed it.
    pub fn cleanup(&mut self) {
        if !self.installed {
            return;
        }
        let dest = format!("{}/32", self.gateway_ip);
        let mut cmd = net_command("ip");
        cmd.args(["-4", "route", "del", &dest]);
        if let Some(via) = self.via {
            cmd.args(["via", &via.to_string()]);
        }
        cmd.args(["dev", &self.dev]);
        let _ = cmd.status();
        self.installed = false;
    }
}

impl Drop for LinuxGatewayRoute {
    fn drop(&mut self) {
        self.cleanup();
    }
}

pub fn parse_ip_route_get(gateway_ip: Ipv4Addr, output: &str) -> Result<LinuxGatewayRoute> {
    let tokens: Vec<&str> = output.split_whitespace().collect();
    let mut via = None;
    let mut dev = None;
    let mut i = 0;
    while i + 1 < tokens.len() {
        match tokens[i] {
            "via" => {
                via = Some(tokens[i + 1].parse::<Ipv4Addr>().map_err(|_| {
                    HuseVpnError::Tunnel("invalid next hop in Linux gateway route".into())
                })?);
                i += 2;
            }
            "dev" => {
                dev = Some(tokens[i + 1].to_owned());
                i += 2;
            }
            _ => i += 1,
        }
    }
    let dev = dev.ok_or_else(|| {
        HuseVpnError::Tunnel("could not parse uplink interface from `ip route get`".into())
    })?;
    Ok(LinuxGatewayRoute {
        gateway_ip,
        via,
        dev,
        installed: false,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_routed_gateway_output() {
        let gw = Ipv4Addr::new(192, 0, 2, 10);
        let line = "192.0.2.10 via 192.168.1.1 dev wlan0 src 192.168.1.25 uid 1000\n";
        let parsed = parse_ip_route_get(gw, line).expect("parse route");
        assert_eq!(parsed.via, Some(Ipv4Addr::new(192, 168, 1, 1)));
        assert_eq!(parsed.dev, "wlan0");
    }

    #[test]
    fn parses_on_link_gateway_output() {
        let gw = Ipv4Addr::new(10, 0, 0, 1);
        let line = "10.0.0.1 dev eth0 src 10.0.0.8 uid 0\n";
        let parsed = parse_ip_route_get(gw, line).expect("parse route");
        assert_eq!(parsed.via, None);
        assert_eq!(parsed.dev, "eth0");
    }

    #[test]
    fn rejects_invalid_next_hop() {
        let gw = Ipv4Addr::new(192, 0, 2, 10);
        assert!(parse_ip_route_get(gw, "192.0.2.10 via invalid dev wlan0").is_err());
    }

    #[test]
    fn rejects_output_without_dev() {
        let gw = Ipv4Addr::new(192, 0, 2, 10);
        assert!(parse_ip_route_get(gw, "unreachable").is_err());
    }
}
