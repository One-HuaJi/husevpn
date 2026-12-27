//! Forward a detached Android `VpnService` descriptor. The service installs
//! split routes and must keep the gateway outside the VPN.

use crate::error::Result;
use crate::tls::RawTlsClient;
use std::os::fd::{AsFd, OwnedFd};

pub async fn run_android_tunnel(tls: RawTlsClient, tun: OwnedFd) -> Result<()> {
    crate::tunnel_posix::run_fd_tunnel(tls, tun.as_fd(), "Android").await
}
