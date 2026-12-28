; ISCC.exe /DAppVersion=0.1.4 packaging\windows\huse_vpn.iss
#ifndef AppVersion
  #define AppVersion "0.1.4"
#endif

#define ReleaseDir "..\..\app\build\windows\x64\runner\Release"
#define HasFile(str Name) (FileSize(AddBackslash(SourcePath) + ReleaseDir + "\" + Name) > 0)
#if !HasFile("huse_vpn.exe") || !HasFile("flutter_windows.dll") || \
    !HasFile("data\app.so") || !HasFile("data\icudtl.dat") || \
    !HasFile("data\flutter_assets\AssetManifest.bin")
  #error Missing Flutter runtime files. Build the Windows x64 Release bundle first.
#endif
#if !HasFile("huse_vpn_ffi.dll") || !HasFile("wintun.dll")
  #error Place huse_vpn_ffi.dll and wintun.dll (both x64) next to huse_vpn.exe before packaging.
#endif

[Setup]
AppId=com.huse.vpn
AppName=湘科院小助手
AppVersion={#AppVersion}
VersionInfoTextVersion={#AppVersion}
VersionInfoProductTextVersion={#AppVersion}
DefaultDirName={autopf}\HuseVPN
PrivilegesRequired=admin
; The bundled Wintun driver requires native x64 Windows.
#if VER >= EncodeVer(6, 3, 0)
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
#else
ArchitecturesAllowed=x64
ArchitecturesInstallIn64BitMode=x64
#endif
DisableProgramGroupPage=yes
SetupIconFile=..\..\app\windows\runner\resources\app_icon.ico
Compression=lzma2/ultra64
SolidCompression=yes
OutputDir=Output
OutputBaseFilename=huse-vpn-setup-windows-x64
Uninstallable=yes
CreateUninstallRegKey=yes
UninstallDisplayIcon={app}\huse_vpn.exe

[Tasks]
Name: "desktopicon"; Description: "创建桌面快捷方式"; Flags: unchecked

[Files]
Source: "{#ReleaseDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\湘科院小助手"; Filename: "{app}\huse_vpn.exe"; WorkingDir: "{app}"
Name: "{autodesktop}\湘科院小助手"; Filename: "{app}\huse_vpn.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[UninstallDelete]
; Inno removes tracked files and shortcuts. Never delete unrelated user files.
Type: dirifempty; Name: "{app}"
