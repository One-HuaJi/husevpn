//! Privileged macOS utun backend. The kernel owns the interface for the
//! lifetime of the control socket; no Network Extension or DNS changes.

use crate::error::{HuseVpnError, Result};
use crate::nc::{NcAuthReply, ProfileRoute};
use crate::tls::RawTlsClient;
use std::collections::BTreeSet;
use std::ffi::CStr;
use std::io;
use std::mem::size_of;
use std::net::Ipv4Addr;
use std::os::fd::{AsFd, AsRawFd, FromRawFd, OwnedFd};
use std::process::Command;

fn socket_error(operation: &str) -> HuseVpnError {
    let error = io::Error::last_os_error();
    HuseVpnError::Tunnel(format!("macOS utun {operation} failed: {error}"))
}

/// Request a fresh kernel-selected unit and read back its actual name.
pub fn open_macos_utun() -> Result<(OwnedFd, String)> {
    // SAFETY: socket takes only integer constants and returns a new descriptor.
    let raw = unsafe { libc::socket(libc::PF_SYSTEM, libc::SOCK_DGRAM, libc::SYSPROTO_CONTROL) };
    if raw < 0 {
        return Err(socket_error("socket"));
    }
    // SAFETY: take sole ownership immediately, including on setup errors.
    let fd = unsafe { OwnedFd::from_raw_fd(raw) };
    // SAFETY: F_SETFD takes an integer flag on this live descriptor.
    if unsafe { libc::fcntl(fd.as_raw_fd(), libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
        return Err(socket_error("F_SETFD"));
    }

    let mut info = libc::ctl_info {
        ctl_id: 0,
        ctl_name: [0; libc::MAX_KCTL_NAME],
    };
    for (dst, &byte) in info.ctl_name.iter_mut().zip(b"com.apple.net.utun_control") {
        *dst = byte as libc::c_char;
    }
    // SAFETY: info has the Darwin ABI, a NUL-terminated name and writable ID.
    if unsafe { libc::ioctl(fd.as_raw_fd(), libc::CTLIOCGINFO, &mut info) } < 0 {
        return Err(socket_error("CTLIOCGINFO"));
    }
    let addr = libc::sockaddr_ctl {
        sc_len: size_of::<libc::sockaddr_ctl>() as u8,
        sc_family: libc::AF_SYSTEM as u8,
        ss_sysaddr: libc::AF_SYS_CONTROL as u16,
        sc_id: info.ctl_id,
        sc_unit: 0,
        sc_reserved: [0; 5],
    };
    // SAFETY: the initialized control address lives through connect.
    if unsafe {
        libc::connect(
            fd.as_raw_fd(),
            std::ptr::from_ref(&addr).cast(),
            addr.sc_len.into(),
        )
    } < 0
    {
        return Err(socket_error("connect"));
    }

    let mut name = [0u8; libc::IFNAMSIZ];
    let mut len = name.len() as libc::socklen_t;
    // SAFETY: len describes the full writable buffer and is updated in place.
    if unsafe {
        libc::getsockopt(
            fd.as_raw_fd(),
            libc::SYSPROTO_CONTROL,
            libc::UTUN_OPT_IFNAME,
            name.as_mut_ptr().cast(),
            &mut len,
        )
    } < 0
    {
        return Err(socket_error("UTUN_OPT_IFNAME"));
    }
    let name = name
        .get(..len as usize)
        .and_then(|bytes| CStr::from_bytes_until_nul(bytes).ok())
        .and_then(|s| s.to_str().ok())
        .filter(|s| valid_utun_name(s))
        .ok_or_else(|| HuseVpnError::Tunnel("invalid UTUN_OPT_IFNAME response".into()))?;
    Ok((fd, name.to_owned()))
}

/// Configure and forward an authenticated NC session. The caller must keep
/// the gateway outside the supplied campus routes.
pub async fn run_macos_tunnel(tls: RawTlsClient, auth: &NcAuthReply, mtu: u16) -> Result<()> {
    let ip = auth.virtual_ip.parse().map_err(|_| {
        HuseVpnError::Tunnel("Gateway returned an invalid virtual IPv4 address".into())
    })?;
    let (fd, name) = open_macos_utun()?;
    // Borrow the socket so cancellation drops the guard before the interface.
    let _guard = MacosRouteGuard::apply(&name, ip, mtu, &auth.profile_routes)?;
    run_macos_utun_with_fd(tls, fd.as_fd()).await
}

/// Forward an already configured socket. The shared nonblocking AsyncFd loop
/// strips the family on upload and restores it after NC reassembly on download.
pub async fn run_macos_utun_with_fd(tls: RawTlsClient, fd: impl AsFd) -> Result<()> {
    crate::tunnel_posix::run_fd_tunnel(tls, fd.as_fd(), "macOS").await
}

/// Compatibility entry point for hosts that transfer socket ownership.
pub async fn run_macos_utun(tls: RawTlsClient, tun: OwnedFd) -> Result<()> {
    run_macos_utun_with_fd(tls, tun).await
}

/// Strip the 4-byte macOS `utun` address family header.
pub fn strip_utun_header(frame: &[u8]) -> Option<&[u8]> {
    if frame.len() <= 4 {
        return None;
    }
    let af = u32::from_be_bytes([frame[0], frame[1], frame[2], frame[3]]);
    if matches!(
        (af as i32, frame[4] >> 4),
        (libc::AF_INET, 4) | (libc::AF_INET6, 6)
    ) {
        Some(&frame[4..])
    } else {
        None
    }
}

/// Prepend the 4-byte macOS `utun` address family header for an IP packet.
pub fn prepend_utun_header(packet: &[u8]) -> Option<Vec<u8>> {
    let af: u32 = match packet.first()? >> 4 {
        4 => libc::AF_INET as u32,
        6 => libc::AF_INET6 as u32,
        _ => return None,
    };
    let mut out = Vec::with_capacity(4 + packet.len());
    out.extend_from_slice(&af.to_be_bytes());
    out.extend_from_slice(packet);
    Some(out)
}

fn valid_utun_name(name: &str) -> bool {
    name.len() < libc::IFNAMSIZ
        && name
            .strip_prefix("utun")
            .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
}

const IFCONFIG: &str = "/sbin/ifconfig";
const ROUTE: &str = "/sbin/route";
type RunCommand = fn(&str, &[&str]) -> Result<()>;

fn run_command(program: &str, args: &[&str]) -> Result<()> {
    let output = Command::new(program).env_clear().args(args).output()?;
    // Darwin route can warn on stderr yet exit 0 on a routing socket error
    // (notably EEXIST). Never claim or later delete a pre-existing route.
    if !output.status.success() || (program == ROUTE && !output.stderr.is_empty()) {
        return Err(HuseVpnError::Tunnel(format!(
            "{program} failed to configure macOS utun"
        )));
    }
    Ok(())
}

/// Tracks only successfully added routes. Drop before closing the utun socket.
#[must_use]
pub struct MacosRouteGuard {
    if_name: String,
    installed: Vec<String>,
    run: RunCommand,
}

impl MacosRouteGuard {
    pub fn apply(
        if_name: &str,
        local_ip: Ipv4Addr,
        mtu: u16,
        routes: &[ProfileRoute],
    ) -> Result<Self> {
        Self::apply_with(if_name, local_ip, mtu, routes, run_command)
    }

    fn apply_with(
        if_name: &str,
        local_ip: Ipv4Addr,
        mtu: u16,
        routes: &[ProfileRoute],
        run: RunCommand,
    ) -> Result<Self> {
        if !valid_utun_name(if_name) || mtu < 68 {
            return Err(HuseVpnError::Tunnel("invalid utun name or MTU".into()));
        }
        if local_ip.is_unspecified()
            || local_ip.is_multicast()
            || local_ip.is_broadcast()
            || local_ip.is_loopback()
        {
            return Err(HuseVpnError::Tunnel(
                "Gateway returned an invalid virtual IPv4 address".into(),
            ));
        }
        // Validate the entire profile before mutating the host network.
        let cidrs = routes
            .iter()
            .map(ProfileRoute::cidr)
            .collect::<Option<BTreeSet<_>>>()
            .filter(|set| !set.is_empty())
            .ok_or_else(|| HuseVpnError::Tunnel("missing, invalid or default utun route".into()))?;

        // NC supplies one address, not a peer. Use it at both ends of a /32
        // point-to-point link and direct each campus prefix to the interface.
        let ip = local_ip.to_string();
        run(
            IFCONFIG,
            &[
                if_name,
                "inet",
                &ip,
                &ip,
                "netmask",
                "255.255.255.255",
                "mtu",
                &mtu.to_string(),
                "up",
            ],
        )?;
        let mut guard = Self {
            if_name: if_name.to_owned(),
            installed: Vec::with_capacity(cidrs.len()),
            run,
        };
        for cidr in cidrs {
            guard.route("add", &cidr)?;
            guard.installed.push(cidr);
        }
        Ok(guard)
    }

    fn route(&self, action: &str, cidr: &str) -> Result<()> {
        (self.run)(
            ROUTE,
            &["-n", action, "-net", cidr, "-interface", &self.if_name],
        )
    }

    pub fn cleanup(&mut self) {
        while let Some(cidr) = self.installed.pop() {
            let _ = self.route("delete", &cidr);
        }
    }
}

impl Drop for MacosRouteGuard {
    fn drop(&mut self) {
        self.cleanup();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn utun_round_trip_checks_network_order_and_family() {
        for (version, family) in [(0x45, libc::AF_INET), (0x60, libc::AF_INET6)] {
            let packet = [version, 1, 2, 3];
            let mut frame = prepend_utun_header(&packet).unwrap();
            assert_eq!(frame[..4], family.to_be_bytes());
            assert_eq!(strip_utun_header(&frame), Some(packet.as_slice()));
            frame[4] = if version == 0x45 { 0x60 } else { 0x45 };
            assert!(strip_utun_header(&frame).is_none());
        }
        assert!(strip_utun_header(&[0; 4]).is_none());
        assert!(prepend_utun_header(&[]).is_none());
    }

    #[test]
    fn drops_truncated_unknown_and_wrong_endian_frames() {
        let frame = prepend_utun_header(&[0x45]).unwrap();
        for n in 0..=4 {
            assert!(strip_utun_header(&frame[..n]).is_none());
        }
        for family in [0, u32::MAX, (libc::AF_INET as u32).swap_bytes()] {
            let mut bad = frame.clone();
            bad[..4].copy_from_slice(&family.to_be_bytes());
            assert!(strip_utun_header(&bad).is_none());
        }
        assert!(prepend_utun_header(&[0x50]).is_none());
        assert!(strip_utun_header(&[0, 0, 0, 2, 0x50]).is_none());
    }

    fn route(address: &str, netmask: &str) -> ProfileRoute {
        ProfileRoute {
            address: address.into(),
            netmask: netmask.into(),
        }
    }

    const LOCAL: Ipv4Addr = Ipv4Addr::new(192, 0, 2, 1);

    #[test]
    fn rejects_invalid_configuration_before_running_commands() {
        let never: RunCommand = |_, _| panic!("unexpected command");
        let valid = route("10.0.0.0", "255.0.0.0");
        for bad in [
            route("0.0.0.0", "0.0.0.0"),
            route("192.0.2.1", "0.0.0.0"),
            route("10.0.0.1", "255.0.255.0"),
            route("10.0.0.1", "255.255.255.1"),
            route("default", "255.0.0.0"),
            route("10.0.0.1", "invalid"),
        ] {
            assert!(MacosRouteGuard::apply_with(
                "utun0",
                LOCAL,
                1400,
                &[valid.clone(), bad],
                never
            )
            .is_err());
        }
        assert!(MacosRouteGuard::apply_with("utun0", LOCAL, 1400, &[], never).is_err());
        let routes = &[valid];
        for name in ["utun", "en0", "-a", "utun3 up", "utun123456789012"] {
            assert!(MacosRouteGuard::apply_with(name, LOCAL, 1400, routes, never).is_err());
        }
        assert!(MacosRouteGuard::apply_with("utun0", LOCAL, 67, routes, never).is_err());
        assert!(
            MacosRouteGuard::apply_with("utun0", Ipv4Addr::UNSPECIFIED, 1400, routes, never)
                .is_err()
        );
    }

    #[test]
    fn cleans_only_successful_adds_once_even_on_partial_failure() {
        thread_local! {
            static LOG: std::cell::RefCell<Vec<String>> = const { std::cell::RefCell::new(Vec::new()) };
        }
        let record: RunCommand = |program, args| {
            LOG.with_borrow_mut(|log| log.push(format!("{program} {}", args.join(" "))));
            if args.get(3) == Some(&"203.0.113.1/32") {
                return Err(HuseVpnError::Tunnel("route exists".into()));
            }
            Ok(())
        };
        let routes = [
            route("10.2.3.4", "255.0.0.0"),
            route("10.1.1.1", "255.0.0.0"),
            route("203.0.113.1", "255.255.255.255"),
        ];
        let config =
            "/sbin/ifconfig utun3 inet 192.0.2.1 192.0.2.1 netmask 255.255.255.255 mtu 1400 up";
        let add = "/sbin/route -n add -net 10.0.0.0/8 -interface utun3";
        let delete = "/sbin/route -n delete -net 10.0.0.0/8 -interface utun3";
        let failed = "/sbin/route -n add -net 203.0.113.1/32 -interface utun3";
        assert!(MacosRouteGuard::apply_with("utun3", LOCAL, 1400, &routes, record).is_err());
        assert_eq!(LOG.take(), [config, add, failed, delete]);

        let mut guard =
            MacosRouteGuard::apply_with("utun3", LOCAL, 1400, &routes[..2], record).unwrap();
        guard.cleanup();
        guard.cleanup();
        drop(guard);
        assert_eq!(LOG.take(), [config, add, delete]);
    }
}
