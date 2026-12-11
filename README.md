# Windows 打印机共享修复工具

[下载中文版](https://github.com/RingoCaviar/WindowsPrinterSharingFix_Chinese/releases/tag/v2.4.5) · [中文离线手册](docs/documentation.zh-CN.html) · [English README](https://github.com/khairudinfahmi/WindowsPrinterSharingFix/blob/baee2660d6ffbba2bdf9f11ca4e47814f94e2f7f/README.md)

Windows Printer Sharing Fix 是一个 PowerShell 工具，用于诊断和修复 Windows 工作组或 Active Directory 网络中的打印机共享故障，包括 RPC、SMB 签名、打印后台处理程序（Print Spooler）和打印驱动程序问题。支持按错误代码修复、扫描局域网内的共享打印机、映射 UNC 本地端口，以及通过命令行进行诊断。

适用于 Windows 10、Windows 11（含 24H2 及更新版本）和 Windows Server 2016 / 2019 / 2022 / 2025，提供 x64 和 ARM64 兼容处理。运行脚本需要 PowerShell 5.1 或更新版本。本仓库是基于上游 v2.4.5 的简体中文版本。

[快速开始](#快速开始) · [错误代码速查](#错误代码速查) · [菜单与模块](#菜单与模块) · [命令行用法](#命令行用法) · [从源码构建](#从源码构建)

![Windows 打印机共享修复工具项目横幅](assets/social-banner.png)

## 快速开始

### 安装版

从本仓库的[中文版发布页](https://github.com/RingoCaviar/WindowsPrinterSharingFix_Chinese/releases/tag/v2.4.5)下载 `WindowsPrinterSharingFix_Installer.exe`，运行安装向导并选择简体中文。安装完成后，从开始菜单打开工具或中文离线手册。

### 便携版

从同一发布页下载 `WindowsPrinterSharingFix.exe` 并运行。需要显式指定简体中文时，可运行 `.\WindowsPrinterSharingFix.exe -Language ZH-CN`。v2.4.5 中文版发布页上的两个 EXE 均未签名。

当前发布包来自较早的 v2.4.5 源码快照。下文的模块 `96`、菜单 `2 → 10` / `7 → 6` 和参数 `-Fix0x006` 需使用 `chinese` 分支的脚本，或使用该分支重新构建的 EXE。

### PowerShell 脚本

从本仓库获取 `chinese` 分支源码。在仓库根目录打开 Windows PowerShell，运行以下命令。交互式操作和修复可能触发 UAC 提权。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\WindowsPrinterSharingFix.ps1 -Language ZH-CN
```

### 排查步骤

1. 先在故障电脑上运行 `-Verify` 或 `-Analyze` 检查配置。需要预览 ALLFIX 的改动时，运行 `-Plan`。
2. 修复前，在主菜单输入 `64` 或进入 `8 → 1` 备份打印和网络相关的注册表项。备份和诊断报告保存在 `C:\WindowsPrinterSharingFixBackup`。需要还原时，输入 `65` 或进入 `8 → 2`。
3. 按错误代码或设备角色选择模块。连接打印机并提供共享的电脑使用主机方案（`1 → 3`），通过网络使用共享打印机的电脑使用客户端方案（`1 → 4`）。部分修复会调整服务、防火墙、共享、身份验证或安全策略。
4. 按屏幕提示完成修复，重新连接打印机并打印测试页。需要核对配置时，再运行一次 `-Verify`。

## 主要功能

- **三语界面**。在主菜单或子菜单输入 `L` 并按回车，可在英语、印度尼西亚语和简体中文之间循环切换。`chinese` 分支在未保存语言偏好时默认使用简体中文。菜单选择会保存在 `HKCU:\Software\WindowsPrinterSharingFix` 的 `Language` 值中，也可用 `-Language ZH-CN`、`-Language EN` 或 `-Language ID` 指定本次运行的语言。
- **实时状态**。菜单顶部显示打印后台处理程序、网络配置文件、SMB 签名及密码保护共享的状态。主菜单提供模块编号 `1` 至 `96` 的直接入口，也支持按编号查询帮助。
- **主机与客户端方案**。主机方案配置远程打印 RPC 终结点、专用网络、共享和防火墙规则、打印处理器及服务故障恢复。客户端方案处理 RPC 命名管道、点和打印策略、SMB 签名、用户打印设置及失效的连接。
- **新版 Windows 11 和 ARM64 兼容处理**。可调整 RPC 命名管道、SMB 签名、点和打印及 NTLMv2 配置，修复 x64 与 ARM64 的 V4 打印类驱动程序，并按需恢复 `mscms.dll`。
- **Windows 10 连接 Windows 11 的专项修复**。处理 `0x00000006` 和 `splwow64` 入口点错误，恢复 Windows 10 驱动框架文件、清理缓存，并视情况处理针式打印机的 `winprint`、`RAW` 及厂商语言监视器。
- **开机重连与故障恢复**。可注册启动、登录和网络监控任务，处理冷启动后掉线、默认打印机被重置以及网络配置文件变回公用等问题。也可调整快速启动、网卡节能、USB 选择性暂停和 NetBIOS over TCP/IP。打印后台处理程序可使用服务控制管理器（SCM）在崩溃后重启，另有可选的定时监控任务。
- **保存凭据与扫描打印机**。可按 IP 地址和主机名将凭据写入当前用户和 `SYSTEM` 的凭据管理器。扫描器探测 SMB/RPC 端口，可复制选中的 UNC 路径、创建本地端口，并绑定已签名的本地驱动程序。
- **命令行与离线帮助**。支持无人值守修复、只读诊断及报告导出。菜单 `9 → 2` 打开当前语言的 HTML 手册。

## v2.4.5 更新

1. **新增 `0x00000006` 专项修复**。Windows 10 客户端连接 Windows 11 24H2 或更新版本的共享打印机时，若出现无效句柄或 `splwow64.exe` 入口点错误，可通过 `2 → 10`、`7 → 6`、模块 `96` 或 `-Fix0x006` 运行。可传入 `-ServerIP`、`-ShareName`、`-PrinterName` 和 `-DriverName`。
2. **按系统版本配置点和打印**。Windows 10（内部版本低于 `22000`）将 `PackagePointAndPrintOnly` 设为 `1`，以阻止通过非包感知的点和打印复制再次覆盖 Windows 10 的驱动框架文件。Windows 11（内部版本 `22000` 及以上）使用 `0`，保留 V3 驱动兼容性。
3. **完整恢复 UNIDRV/GDL 文件及清理缓存**。`Restore-Win10UnidrvCore` 从本地 DriverStore 中选取包含 `UNIDRV.DLL` 的 `ntprint.inf_amd64_*\Amd64` 目录，恢复 `UNIDRV.DLL`、`UNIDRVUI.DLL`、`UNIRES.DLL`、`UNIDRV.HLP`、`STDDTYPE.GDL`、`STDNAMES.GPD`、`STDSCHEM.GDL`、`STDSCHMX.GDL`、`PSCRIPT5.DLL` 和 `PS5UI.DLL`，并清理 `Old\` 目录及 `*.BUD` 缓存。登录任务也会检查相关 DLL 的内部版本及 GDL 文件是否缺失。
4. **改进本地驱动绑定及验证**。模块 `86` 和 `96` 检查驱动程序的 `InfPath`，必要时重新注册已签名的本地驱动程序，再通过 `Add-Printer` 或 `Set-Printer` 绑定，并使用 `Get-PrintConfiguration` 和 PrintService 管理日志检查结果。
5. **改进审计及验证**。`-Audit` 的 V3 文件筛选包含 DLL、EXE、GDL、GPD、BUD、HLP。`-Audit` 和 `-Analyze` 报告本地驱动的 `InfPath`。`-Verify` 会在 Windows 10 上额外检查 UNIDRV DLL 和 GDL 架构文件。
6. **检测和切换本机共享模式**。`-Analyze` 检查 `HKLM:\SYSTEM\CurrentControlSet\Control\Lsa` 下的 `ForceGuest`。在共享主机上用 `3 → 11` 可在「经典」（`0`，使用各自的本地账户）和「仅来宾」（`1`，网络登录映射为来宾）之间切换。切换前会备份 LSA，写入后回读核验。主机修复 `1 → 3` 检测到仅来宾会询问是否切换，ALLFIX 和静默模式只提示。仅执行过此模式切换时，回滚只还原 LSA。注册表备份保留原始的 `*.orig.reg` 快照。

## v2.4.4 更新

1. 客户端呈现（CSR）清理现在使用正确的 `HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider` 路径，设置 `RemovePrintersAtLogoff = 0`，并删除旧脚本可能留下的复数形式 `…Print Providers` 键。
2. 对 Epson、针式打印机和部分 POS 打印机的 V3 驱动清空 `Monitor`，并设置 `LastServicedBuild = 30000`，处理厂商语言监视器阻塞远程 RPC 作业的问题。
3. 重置打印后台处理程序、深度修复及登录任务可停止 `E_SM*`（Epson Status Monitor），释放被占用的队列和驱动文件。
4. `PrinterFixLogon.ps1` 在 Windows 10 登录时检查 UNIDRV 文件，必要时从 DriverStore 还原。
5. 上游英文 HTML 手册嵌入了 Base64 编码的脚本，可通过 `file://` 离线打开并下载脚本。

## 命令行用法

下列示例假设当前目录包含中文版便携 EXE。运行源码时，将 EXE 路径替换为 `.\src\WindowsPrinterSharingFix.ps1`。详细写入核验使用 `-VerboseMode`（EXE）或 `-Debug`（脚本）。

```powershell
# 无人值守运行 ALLFIX
.\WindowsPrinterSharingFix.exe -AllFix -NoPause

# 静默运行 ALLFIX，完成后自动重启。也可使用 -nuke
.\WindowsPrinterSharingFix.exe -SilentAllFix

# 新版 Windows 11 深度修复
.\WindowsPrinterSharingFix.exe -ExtremePath

# 只读核验，可用于 Nagios、Zabbix 或远程监控与管理（RMM）
.\WindowsPrinterSharingFix.exe -Verify -NoPause

# 预览 ALLFIX 的改动
.\WindowsPrinterSharingFix.exe -Plan

# 分析配置差异并给出修复建议
.\WindowsPrinterSharingFix.exe -Analyze

# 导出系统和打印配置审计
.\WindowsPrinterSharingFix.exe -Audit

# 运行 ALLFIX 并详细记录注册表写入的回读结果
.\WindowsPrinterSharingFix.exe -VerboseMode

# 生成并打开 HTML 诊断报告
.\WindowsPrinterSharingFix.exe -Diagnose

# 指定简体中文界面
.\WindowsPrinterSharingFix.exe -Language ZH-CN
```

若需对 Windows 10 客户端执行 `0x00000006` 专项修复，请在 `chinese` 分支的源码根目录运行。将示例中的地址、共享名和驱动名称替换为实际值。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\WindowsPrinterSharingFix.ps1 -Fix0x006 -ServerIP 192.168.11.26 -ShareName epsonlx310sri -DriverName "EPSON LX-310 ESC/P"
```

`-Verify` 返回 `0` 表示检查通过，`1` 表示存在失败或缺失项。`-NoPause` 跳过执行后的常规暂停。审计文件为 `C:\WindowsPrinterSharingFixBackup\Audit_*.txt`，HTML 诊断报告为 `C:\WindowsPrinterSharingFixBackup\Report.html`。

## 错误代码速查

| 现象或错误代码 | 可能原因 | 对应模块 |
| --- | --- | --- |
| `0x0000011b`，操作失败 | Windows 更新引入的 RPC 身份验证隐私级别要求（CVE-2021-1678） | `01` |
| `0x00000006`，句柄无效，或 `splwow64.exe` 提示找不到入口点 | Windows 10 连接 Windows 11 24H2 或更新版本的主机时，驱动框架文件可能被覆盖，或存在失效的 BUD/CSR 缓存、驱动程序签名问题 | `96` 或 `-Fix0x006` |
| `0x00000709` 或 `0x7c`，无法完成操作 | 点和打印提权策略、失效的连接句柄或 RPC 命名管道限制 | `02`、`56` 或 `86` |
| `0x00000bc4`，找不到打印机 | Windows 11 默认使用 RPC over TCP，目标可能需要 RPC 命名管道 | `03` |
| `0x00000040`，指定的网络名不再可用 | SMB 会话失效、空闲超时或 NetBIOS 已禁用 | `07` |
| 提示组织的安全策略阻止未经身份验证的来宾访问 | SMB 签名要求或来宾登录策略阻止连接 | `16` 调整签名要求，`12` 调整来宾访问 |
| `0x80070035`，找不到网络路径 | 功能发现或 SSDP 等发现服务未运行 | `04` 或 `20` |
| `0x000006d1`，Windows 无法连接到打印机 | 主机和客户端的 CSR 或 EMF 呈现设置不匹配 | `05` |
| `0x80070005`，拒绝访问 | `C:\Windows\System32\Spool\Printers` 的 NTFS 权限不足 | `06` |
| `0x00000002`，系统找不到指定的文件 | `CopyFilesPolicy` 阻止从主机复制驱动文件 | `08` |
| `0x0000007e`，找不到指定的模块 | `mscms.dll` 缺失或驱动程序的体系结构不匹配 | `09` |
| 共享主机报系统错误 `1326`，提示用户名或密码不正确 | 主机可能启用了「仅来宾」，将本地账户的网络登录映射为来宾 | 先运行 `-Analyze`。如需使用主机本地账户，进入主机的 `3 → 11`，选择「经典」 |
| 早上开机后打印机脱机 | 打印后台处理程序在 Wi‑Fi 连通或 DHCP 获取地址之前启动 | `84` 或 `-AllFix`，其中包含登录重连任务 |

## 菜单与模块

主菜单的 `1` 至 `9` 打开分类。直接运行个位数模块时，输入 `01` 至 `09`。例如，`03` 运行错误修复，`3` 打开网络菜单。输入 `?` 查看快速帮助，输入 `? 86` 或 `help 96` 查询模块，输入 `? all` 打开 HTML 手册。子菜单输入 `B` 返回，主菜单输入 `0` 退出。

![上游英文界面的主菜单预览](assets/console-preview.svg)

### 1. 快速与自动修复

| 选项 | 模块 | 功能 |
| --- | --- | --- |
| 1 | `84` | ALLFIX，运行涵盖注册表、组策略、RPC、SMB、防火墙和打印后台处理程序的 50 步综合修复 |
| 2 | `83` | 新版 Windows 11 深度修复，调整 RPC、SMB、NTLMv2 和 Windows 受保护的打印模式（WPP）相关配置 |
| 3 | 主机方案 | 配置远程打印 RPC 终结点、专用网络、共享与防火墙、`winprint` / `RAW` 及服务恢复 |
| 4 | 客户端方案 | 配置 RPC 命名管道和点和打印，处理 SMB 签名、V3 DLL 及 DNS 缓存 |
| 5 | `85` | 静默执行 ALLFIX 并立即重启 |
| 6 | `69` | 管理 Windows 更新，包括暂停更新、按 KB 卸载和切换更新服务 |
| 7 | `95` | 在调试模式下运行 ALLFIX，并回读核验注册表写入 |
| 8 | `94` | 以只读方式预览 ALLFIX 会更改或清理的项目 |

### 2. 修复特定错误代码

| 选项 | 模块 | 功能 |
| --- | --- | --- |
| 1 | `01` | `0x0000011b`，调整 `RpcAuthnLevelPrivacyEnabled` |
| 2 | `02` | `0x00000709` / `0x00000006`，配置 RPC 和点和打印、清理失效句柄、恢复 Windows 10 UNIDRV 文件 |
| 3 | `03` | `0x00000bc4`，调整 `RpcUseNamedPipeProtocol` 和 `RpcProtocols`，重启打印后台处理程序 |
| 4 | `04` | `0x80070035`，启动功能发现、SSDP 和 UPnP 相关服务 |
| 5 | `05` | `0x000006d1`，调整 `ForceCSREMFDespooling` 和 `RemovePrintersAtLogoff` |
| 6 | `06` | `0x80070005`，重设队列目录的 NTFS ACL，并授予 Everyone（`S-1-1-0`）完全控制权限 |
| 7 | `07` | `0x00000040`，调整 `KeepConn`、会话超时和 NetBIOS，并检查 `win32spl.dll` |
| 8 | `08` | `0x00000002`，调整 `CopyFilesPolicy` 和 `UseSharedSpooler` |
| 9 | `09` | `0x0000007e`，将缺失的 `mscms.dll` 恢复到 `x64\3` 或 `W32X86\3`，并配置跨体系结构兼容性 |
| 10 | `96` | 专项修复 `0x00000006` 和 `splwow64` 入口点错误，恢复驱动框架、清理缓存、绑定本地端口并验证 |

### 3. 网络、文件与打印机共享及防火墙

| 选项 | 模块 | 功能 |
| --- | --- | --- |
| 1 | `11` | 将活动网络从公用切换为专用 |
| 2 | `12` | 调整来宾访问、匿名共享及空密码限制 |
| 3 | `16` | 调整 SMB 客户端和服务器的强制签名要求 |
| 4 | `15`、`17` | 检查 SMB 2/3，按需切换旧版 SMB 1.0 |
| 5 | `14`、`21` | 启用文件和打印机共享与 WSD 所需的防火墙规则 |
| 6 | `20`、`30` | 启用网络设备自动发现，包括 mDNS、LLMNR 和 WSD |
| 7 | `18`、`23` | 调整网络提供程序顺序，处理 Hyper-V 或 WSL 虚拟网卡冲突 |
| 8 | `10`、`27` | 刷新 DNS 和 NetBIOS 缓存并清理失效 SMB 会话 |
| 9 | `19` | 在仅使用 IPv4 的网络中，按需禁用适配器的 IPv6 绑定 |
| 10 | `22`、`24` | 启用 Internet 打印客户端（IPP）或旧版 LPR/LPD 打印组件 |
| 11 | `3 → 11` | 查看或切换本机共享模式（经典 / 仅来宾） |

### 4. 打印后台处理程序与队列维护

| 选项 | 模块 | 功能 |
| --- | --- | --- |
| 1 | `31`、`37` | 停止打印相关服务与进程，清理卡住的 `.spl` / `.shd` 队列文件并重新启动服务 |
| 2 | `34` | 使用 SCM 配置打印后台处理程序在崩溃 2 秒后重启 |
| 3 | `36`、`90` | 部署或移除每 5 分钟运行的 `SpoolerWatchdog` 计划任务 |
| 4 | `35`、`38` | 恢复打印后台处理程序的 `RPCSS` 和 `http` 服务依赖 |
| 5 | `32` | 检查并启动 `RpcSs` 和 `DcomLaunch` |
| 6 | `33` | 通过 WinRM 或 DCOM 重启目标电脑上的打印后台处理程序 |

### 5. 驱动管理和打印机清理

| 选项 | 模块 | 功能 |
| --- | --- | --- |
| 1 | `44` | 终止占用驱动文件的打印相关进程 |
| 2 | `40` | 设置 `IsolationPolicy = 0` 以停用打印驱动程序隔离 |
| 3 | `43` | 使用 `pnputil` 清理未被已安装打印机使用的旧驱动包 |
| 4 | `45`、`46` | 清理重复的 USB 打印机及闲置虚拟 USB 端口 |
| 5 | `41`、`42` | 修复 x64 或 ARM64 的 V4 打印类驱动，切换 RAW、PCL 或 PostScript 模式 |
| 6 | `47`、`49` | 排查 Chrome、Edge 和 UWP 应用的打印预览卡顿 |
| 7 | `48` | 恢复 Microsoft Print to PDF 或 Microsoft XPS Document Writer |
| 8 | `50`、`51` | 固定默认打印机并配置 `LegacyDefaultPrinterMode` |
| 9 | `53` | 将共享名中的空格和不合法字符替换为连字符 |
| 10 | `39` | 用 `printui.exe /s2` 打开打印服务器属性 |
| 11 | `46` | 强制移除指定的问题打印机及其队列 |

### 6. 凭据、访问权限与安全

| 选项 | 模块 | 功能 |
| --- | --- | --- |
| 1 | `60` | 通过 `cmdkey`，按 IP 地址和主机名将打印凭据保存到当前用户和 `SYSTEM` 的凭据管理器 |
| 2 | `61` | 删除过期的共享主机凭据 |
| 3 | `63` | 将保存的打印凭据应用到本机的本地用户配置文件 |
| 4 | `57` | 调整工作组远程管理员访问的 UAC 令牌筛选策略 |
| 5 | `58` | 调整 `LmCompatibilityLevel` 以协调 NTLMv2 身份验证 |
| 6 | `54`、`55`、`62` | 按需调整 LSA 保护、智能应用控制和 Credential Guard |
| 7 | `59` | 管理 Windows 受保护的打印模式（WPP） |
| 8 | `56` | 调整点和打印限制及驱动程序安装策略 |
| 9 | `52` | 启用远程桌面（RDP）的本地打印机重定向 |

### 7. 端口映射与手动连接

![上游英文界面的网络打印机扫描和端口映射预览](assets/console-preview-submenu7.svg)

| 选项 | 模块 | 功能 |
| --- | --- | --- |
| 1 | `86` | 扫描主机或手动输入 `\\主机\共享名`，创建本地端口并选择已签名的本地驱动程序 |
| 2 | `87` | 移除已有的 UNC 本地端口 |
| 3 | `26` | 将 WSD 端口转换为标准 TCP/IP 端口（RAW，9100） |
| 4 | `29` | 根据指定 IP 地址手动创建标准 TCP/IP 打印端口（RAW，9100） |
| 5 | `25` | 探测 TCP 445/135，经 SMB 或 RPC 枚举共享打印机，复制 UNC 路径或开始映射 |
| 6 | `96` | 修复 Windows 10 连接 Windows 11 打印机时的 `0x00000006`，并绑定、验证本地端口打印机 |

### 8. 备份、诊断与恢复

| 选项 | 模块 | 功能 |
| --- | --- | --- |
| 1 | `64` | 备份 `Print`、`PrintersPolicy`、`LanmanWorkstation`、`LanmanServer` 和 `Lsa` 相关注册表项 |
| 2 | `65` | 还原注册表备份。完整回滚还会清除脚本添加的策略和计划任务 |
| 3 | `66` | 创建系统还原点 |
| 4 | `67` | 使用 `sfc /scannow` 与 `dism /online /cleanup-image /restorehealth` 检查和修复系统文件 |
| 5 | `74` | 测试目标主机的 ICMP 连通性及 TCP 445（SMB）和 135（RPC） |
| 6 | `76`、`78` | 读取 PrintService 日志并按事件 ID 匹配修复建议 |
| 7 | `79` | 生成 HTML 诊断报告，汇总系统、网络、驱动程序、服务和注册表信息 |
| 8 | `80` | 检查 Active Directory 域组策略是否覆盖本地共享配置 |
| 9 | `81` | 使用 `PrintBrm.exe` 迁移打印队列、驱动和端口 |
| 10 | `71` | 通过 CIM/WMI 清除打印机的 `WorkOffline` 标记 |
| 11 | `72` | 打开 Windows 服务管理控制台 `services.msc` |
| 12 | `75` | 在记事本中打开 `C:\WindowsPrinterSharingFixLog.txt` |
| 13 | `77` | 快速检查打印后台处理程序、网络配置、SMB 签名和密码保护共享 |
| 14 | `91` | 只读核验注册表、连接句柄、V3 DLL、服务和任务 |
| 15 | `92` | 只读分析 RPC、点和打印、驱动程序、SMB 及网络，并给出建议 |
| 16 | `93` | 导出系统版本、打印机、驱动程序 `InfPath`、V3 文件、注册表和近期打印错误 |
| 17 | `94` | 模拟 ALLFIX，显示 `[PLAN-OK]`、`[PLAN-CHANGE]` 和 `[PLAN-REMOVE]` |

### 9. 帮助与使用指南

| 选项 | 功能 |
| --- | --- |
| 1 | 在控制台显示常用排查步骤 |
| 2 | 在浏览器中打开当前语言的离线 HTML 手册 |
| 3（`73`） | 显示 Windows 版本、内部版本号及体系结构 |
| 4（`70`） | 尝试启动 Windows 内置打印机疑难解答（`msdt.exe`） |

## 重启后如何保留修复设置

ALLFIX 和深度修复会备份相关注册表项，并结合组策略刷新、服务恢复和计划任务处理重启或系统更新后的配置变化。完整备份保存在 `C:\WindowsPrinterSharingFixBackup`，原始快照文件名以 `.orig.reg` 结尾。

| 任务 | 作用 |
| --- | --- |
| `PrinterFixPostUpdate` | 开机时重新应用可能被 Windows 更新重置的 RPC、SMB 来宾访问和点和打印设置 |
| `PrinterFixLogonReconnect` | 登录时等待网络就绪，恢复专用网络配置和默认打印机设置，必要时释放 Epson 监视器占用和还原 Windows 10 驱动框架 |
| `PrinterFixNetworkWatchdog` | 每 15 分钟检查网络配置文件，可将变为公用的网络切回专用 |
| `SpoolerWatchdog` | 可选，每 5 分钟检查并在需要时重启打印后台处理程序，可从 `4 → 3` 切换，也可用模块 `36` 部署或用 `90` 移除 |

服务控制管理器也可在打印后台处理程序崩溃后 2 秒重启服务。修复过程中还会清理失效的 Kerberos 票据、DNS 条目和 NetBIOS 名称。

## 常见问题

**Windows 11 24H2 为什么连不上 Windows 10 或旧 NAS 共享的打印机？** SMB 强制签名和未经身份验证的来宾访问限制可能分别阻止连接。菜单 `3 → 3`（模块 `16`）用于调整签名要求，`3 → 2`（模块 `12`）用于调整来宾访问。应先检查错误提示和实际连接方式。

**Windows 10 为什么提示 `0x00000006` 或找不到 `RtlLogUnexpectedCodepath` 入口点？** 连接 Windows 11 24H2 或更新版本的共享打印机时，旧客户端的 V3 驱动框架 DLL 可能被新版文件覆盖。请在 Windows 10 客户端运行模块 `96` 或 `-Fix0x006`，恢复客户端原有文件、清理缓存，并用本地驱动绑定打印机。

**主机和客户端都要修吗？** 先根据故障所在的电脑和提示选择模块。直接连接并共享打印机的电脑使用 `1 → 3`，从局域网连接打印机的电脑使用 `1 → 4`。遇到 Windows 10 连接新版 Windows 11 的驱动问题时，在 Windows 10 客户端使用模块 `96`。

**Windows 更新后会丢失修复设置吗？** ALLFIX 注册的 `PrinterFixPostUpdate` 会在系统启动时重新应用选定的 RPC、SMB 和点和打印设置。

**相比早期 PrintNightmare 批处理脚本，覆盖哪些故障？** 除了 RPC 身份验证隐私级别，本工具还处理 SMB 签名、RPC 命名管道、Windows 10 的 UNIDRV 兼容问题、驱动文件复制、Epson 语言监视器和冷启动掉线，并提供只读诊断。

**为什么早上开机时打印机总显示脱机？** 冷启动时，打印后台处理程序可能早于 Wi‑Fi 或 DHCP 就绪。ALLFIX 可配置登录后重连、调整快速启动和网卡节能，并固定默认打印机。

## 从源码构建

准备 Windows 和 Windows PowerShell 5.1。构建脚本使用 `ps2exe`，缺少该模块时会尝试安装。需要生成安装包时，请安装 Inno Setup 6.5.0 或更新版本。在仓库根目录运行以下命令。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\build\Compile-ToExe.ps1
```

产物位于 `release`。脚本会生成 `WindowsPrinterSharingFix.exe`，并将两份离线 HTML 手册放在同一目录。检测到 Inno Setup 编译器时，也会生成 `WindowsPrinterSharingFix_Installer.exe`。构建脚本会尝试使用 Authenticode 对生成的 EXE 签名。

## 上游项目、反馈与许可证

本项目基于 khairudinfahmi 的 [Windows Printer Sharing Fix](https://github.com/khairudinfahmi/WindowsPrinterSharingFix)，采用 [GNU GPL v3.0 许可证](LICENSE)。使用、修改和分发须遵守许可证条款。

翻译改进可通过[本仓库的拉取请求](https://github.com/RingoCaviar/WindowsPrinterSharingFix_Chinese/pulls)提交。原工具的问题可在[上游 Issues](https://github.com/khairudinfahmi/WindowsPrinterSharingFix/issues)反馈。上游还提供[在线文档与模拟器](https://khairudinfahmi.github.io/WindowsPrinterSharingFix/)及[捐赠渠道](https://github.com/khairudinfahmi/WindowsPrinterSharingFix/blob/baee2660d6ffbba2bdf9f11ca4e47814f94e2f7f/README.md#support--donations)。
