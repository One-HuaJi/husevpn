//! Shared POSIX layer-3 forwarding loop for raw TUN file descriptors.
//!
//! Android `VpnService`, Linux `/dev/net/tun` (`IFF_TUN | IFF_NO_PI`), and
//! macOS `utun` (after stripping/prepending the 4-byte address-family header)
//! all converge on this single non-blocking `AsyncFd` + NC/TLS duplex loop.

use crate::error::{HuseVpnError, Result};
use crate::nc::{build_nc_data_frame, NcFrameAssembler};
use crate::tls::RawTlsClient;
use std::io;
use std::os::fd::{AsRawFd, BorrowedFd};
use tokio::io::unix::AsyncFd;

/// The caller owns the device so its cleanup guard can run before it closes.
/// A single registration supports concurrent, independent read/write readiness.
pub async fn run_fd_tunnel(tls: RawTlsClient, fd: BorrowedFd<'_>, label: &str) -> Result<()> {
    crate::tun_fd::set_nonblocking(fd.as_raw_fd()).map_err(|error| {
        HuseVpnError::Tunnel(format!("failed to make {label} TUN non-blocking: {error}"))
    })?;
    let tun = AsyncFd::new(fd)
        .map_err(|error| HuseVpnError::Tunnel(format!("failed to watch {label} TUN: {error}")))?;
    let (mut tls_reader, mut tls_writer) = tls.into_split();

    let uplink = async {
        let mut buffer = vec![0u8; u16::MAX as usize + 4];
        loop {
            let n = tun
                .async_io(tokio::io::Interest::READABLE, |fd| {
                    // SAFETY: the borrowed descriptor and buffer are live for the syscall.
                    let n = unsafe {
                        libc::read(fd.as_raw_fd(), buffer.as_mut_ptr().cast(), buffer.len())
                    };
                    syscall_len(n)
                })
                .await?;
            if n == 0 {
                return Err(HuseVpnError::Tunnel(format!("{label} TUN reader closed")));
            }
            let packet = &buffer[..n];
            #[cfg(target_os = "macos")]
            let Some(packet) = crate::tunnel_macos::strip_utun_header(packet) else {
                continue;
            };
            if validate_ip_packet(packet, label).is_err() {
                continue;
            }
            tls_writer.write(&build_nc_data_frame(packet)?).await?;
        }
    };

    let downlink = async {
        let mut assembler = NcFrameAssembler::new();
        loop {
            let record = tls_reader.read_record().await?;
            for packet in assembler.feed(&record)? {
                if validate_ip_packet(&packet, label).is_err() {
                    continue;
                }
                #[cfg(target_os = "macos")]
                let Some(packet) = crate::tunnel_macos::prepend_utun_header(&packet) else {
                    continue;
                };
                let n = tun
                    .async_io(tokio::io::Interest::WRITABLE, |fd| {
                        // SAFETY: the packet is readable for its full length.
                        syscall_len(unsafe {
                            libc::write(fd.as_raw_fd(), packet.as_ptr().cast(), packet.len())
                        })
                    })
                    .await?;
                // A second write would inject the tail as a separate packet.
                if n != packet.len() {
                    return Err(HuseVpnError::Tunnel(format!("short {label} TUN write")));
                }
            }
        }
    };

    tokio::select! {
        result = uplink => result,
        result = downlink => result,
    }
}

fn syscall_len(n: isize) -> io::Result<usize> {
    usize::try_from(n).map_err(|_| io::Error::last_os_error())
}

pub fn validate_ip_packet(packet: &[u8], label: &str) -> Result<()> {
    if packet.is_empty() || !matches!(packet[0] >> 4, 4 | 6) {
        return Err(HuseVpnError::Protocol(format!(
            "{label} TUN payload is not an IPv4 or IPv6 packet"
        )));
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn accepts_ip_version_headers_only() {
        assert!(validate_ip_packet(&[0x45], "Linux").is_ok());
        assert!(validate_ip_packet(&[0x60], "Linux").is_ok());
        assert!(validate_ip_packet(&[0x4f], "macOS").is_ok());
        assert!(validate_ip_packet(&[0x6f], "Android").is_ok());
    }

    #[test]
    fn rejects_non_ip_and_empty() {
        assert!(validate_ip_packet(&[], "Linux").is_err());
        for header in [0x00u8, 0x10, 0x30, 0x50, 0x70, 0x80, 0xf0] {
            let err = validate_ip_packet(&[header], "Linux").unwrap_err();
            assert!(matches!(err, HuseVpnError::Protocol(_)));
        }
    }
}
