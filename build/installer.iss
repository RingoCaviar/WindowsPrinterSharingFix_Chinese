#ifndef MyAppVersion
#define MyAppVersion "2.4.3"
#endif

[Setup]
AppName=Windows Printer Sharing Fix
AppVersion={#MyAppVersion}
AppPublisher=khairudinfahmi
AppPublisherURL=https://github.com/khairudinfahmi/WindowsPrinterSharingFix
AppSupportURL=https://github.com/khairudinfahmi/WindowsPrinterSharingFix/issues
DefaultDirName={autopf}\Windows Printer Sharing Fix
DefaultGroupName=Windows Printer Sharing Fix
OutputDir=..\release
OutputBaseFilename=WindowsPrinterSharingFix_Installer
Compression=lzma
SolidCompression=yes
SetupIconFile=..\assets\icon.ico
UninstallDisplayIcon={app}\icon.ico
UninstallDisplayName=Windows Printer Sharing Fix
ArchitecturesInstallIn64BitMode=x64compatible
PrivilegesRequired=admin
DisableWelcomePage=no
VersionInfoCompany=khairudinfahmi
VersionInfoProductName=Windows Printer Sharing Fix
VersionInfoProductVersion={#MyAppVersion}.0
VersionInfoVersion={#MyAppVersion}.0
VersionInfoDescription=Windows Printer Sharing Fix Setup Installer

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "zhcn"; MessagesFile: "ChineseSimplified.isl"

[CustomMessages]
en.DocumentationShortcut=Windows Printer Sharing Fix Documentation
zhcn.DocumentationShortcut=Windows 打印机共享修复使用手册
en.InstallTrustedPublisher=Installing publisher certificate...
zhcn.InstallTrustedPublisher=正在安装发布者证书…
en.InstallTrustedRoot=Installing certificate to Trusted Root...
zhcn.InstallTrustedRoot=正在将证书安装到受信任的根证书颁发机构存储区…

[Files]
Source: "..\release\WindowsPrinterSharingFix.exe"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\assets\icon.ico"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\docs\documentation.html"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\docs\documentation.zh-CN.html"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\assets\publisher.cer"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{group}\Windows Printer Sharing Fix"; Filename: "{app}\WindowsPrinterSharingFix.exe"; IconFilename: "{app}\icon.ico"
Name: "{group}\{cm:DocumentationShortcut}"; Filename: "{app}\documentation.html"; Languages: en
Name: "{group}\{cm:DocumentationShortcut}"; Filename: "{app}\documentation.zh-CN.html"; Languages: zhcn
Name: "{autodesktop}\Windows Printer Sharing Fix"; Filename: "{app}\WindowsPrinterSharingFix.exe"; Tasks: desktopicon; IconFilename: "{app}\icon.ico"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Run]
Filename: "{sys}\certutil.exe"; Parameters: "-addstore TrustedPublisher ""{app}\publisher.cer"""; Flags: runhidden waituntilterminated; StatusMsg: "{cm:InstallTrustedPublisher}"
Filename: "{sys}\certutil.exe"; Parameters: "-addstore Root ""{app}\publisher.cer"""; Flags: runhidden waituntilterminated; StatusMsg: "{cm:InstallTrustedRoot}"

[UninstallRun]
Filename: "{sys}\certutil.exe"; Parameters: "-delstore TrustedPublisher ""khairudinfahmi"""; Flags: runhidden; RunOnceId: "DelTrustedPub"
Filename: "{sys}\certutil.exe"; Parameters: "-delstore Root ""khairudinfahmi"""; Flags: runhidden; RunOnceId: "DelRoot"
