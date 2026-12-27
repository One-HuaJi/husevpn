//! Verified protocol core for HUSE VPN (`com.huse.vpn` / 湘科院小助手).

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
