# Rust resolves these instance methods by the full Java_com_huse_vpn_CampusVpnService_* name.
-keep class com.huse.vpn.CampusVpnService {
    native <methods>;
}
