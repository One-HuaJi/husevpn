//! macOS utun adapter for an already configured socket. Creating the device,
//! setting addresses, routes and DNS still require a native host.

use crate::error::Result;
use crate::tls::RawTlsClient;
use std::os::fd::{AsFd, OwnedFd};

pub async fn run_macos_utun(tls: RawTlsClient, tun: OwnedFd) -> Result<()> {
    crate::tunnel_posix::run_fd_tunnel(tls, tun.as_fd(), "macOS").await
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
}
