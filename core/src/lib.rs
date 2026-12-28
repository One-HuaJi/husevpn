//! Verified protocol core for HUSE VPN (`com.huse.vpn` / 湘科院小助手).

use std::net::Ipv4Addr;

pub mod error;
#[cfg(target_os = "linux")]
pub mod gateway_linux;
#[cfg(windows)]
pub mod gateway_windows;
pub mod nc;
pub mod sac;
pub mod tls;

#[cfg(windows)]
pub mod tunnel;

#[cfg(target_os = "android")]
pub mod tunnel_android;

#[cfg(target_os = "linux")]
pub mod tunnel_linux;

#[cfg(target_os = "macos")]
pub mod tunnel_macos;

/// Shared Unix non-blocking descriptor helper and duplex TUN loop.
#[cfg(unix)]
pub mod tun_fd;

#[cfg(unix)]
pub mod tunnel_posix;

pub use error::{HuseVpnError, Result};

/// Campus hosts that need /32 routes even when the NC profile is empty.
pub const REQUIRED_TARGETS: [Ipv4Addr; 4] = [
    Ipv4Addr::new(172, 19, 0, 192),
    Ipv4Addr::new(172, 19, 0, 200),
    Ipv4Addr::new(172, 20, 63, 226),
    Ipv4Addr::new(222, 243, 204, 25),
];

/// Only fixed messages, numeric counters and sanitized error codes belong here.
#[macro_export]
macro_rules! vpn_debug {
    ($($arg:tt)*) => {{
        if cfg!(debug_assertions) {
            eprintln!($($arg)*);
        }
    }};
}

/// Extra packet counters require an explicit opt-in even in debug builds.
pub(crate) fn packet_trace_enabled() -> bool {
    cfg!(debug_assertions) && std::env::var("HUSE_VPN_PACKET_TRACE").as_deref() == Ok("1")
}
