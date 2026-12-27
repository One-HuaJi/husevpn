# Android instantiates both manifest components by name.
-keep class com.huse.vpn.MainActivity {
    public <init>();
}

# JNI looks up the Rust exports by Java_com_huse_vpn_CampusVpnService_*.
-keep class com.huse.vpn.CampusVpnService {
    public <init>();
    native <methods>;
}
