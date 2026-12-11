# Windows 打印机共享修复工具

[完整简体中文说明](README.md) · [简体中文离线手册](docs/documentation.zh-CN.html) · [English README](https://github.com/khairudinfahmi/WindowsPrinterSharingFix/blob/baee2660d6ffbba2bdf9f11ca4e47814f94e2f7f/README.md)

使用 PowerShell 诊断和修复 Windows 网络打印问题。你可以检查打印后台处理程序（Print Spooler）、SMB、RPC 和打印驱动程序配置，按错误代码选择修复模块，或扫描局域网内的共享打印机并映射 UNC 端口。原项目面向 Windows 10、Windows 11 和 Windows Server，包含 x64 和 ARM64 兼容处理。

## 2.4.5 新增功能

- Windows 10 连接 Windows 11 共享打印机时，如出现 `0x00000006` 或 `splwow64` 入口点错误，可从菜单 `2 → 10`、`7 → 6` 或模块 `96` 启动修复。命令行入口为 `-Fix0x006`，可通过 `-ServerIP`、`-ShareName`、`-PrinterName` 和 `-DriverName` 指定目标。
- 在共享主机上进入 `3 → 11` 可查看或切换本地账户的共享模式。「经典」使用各用户自己的凭据，「仅来宾」将网络登录映射为来宾身份。

## 快速开始

在 `chinese` 分支的仓库根目录打开 PowerShell，使用 Windows PowerShell 5.1 启动脚本。交互式操作和修复功能可能弹出 UAC 提权提示。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\WindowsPrinterSharingFix.ps1 -Language ZH-CN
```

在主菜单或子菜单中输入 `L` 并按回车，在英语 → 印度尼西亚语 → 简体中文之间循环切换。菜单中的选择会保存到 `HKCU:\Software\WindowsPrinterSharingFix\Language`。尚未保存语言偏好时，工具会自动使用简体中文。启动参数 `-Language ZH-CN`、`-Language EN` 和 `-Language ID` 可为本次运行指定语言。

在主菜单输入 `?` 查看快速帮助，输入 `? 86` 等查询模块，输入 `? all` 打开当前语言的 HTML 手册。子菜单输入 `B` 返回主菜单，主菜单输入 `0` 退出。确认提示接受 `Y` 或 `N`。

## 检查和修复流程

1. 在准备修复的电脑上先运行 `-Verify` 或 `-Analyze`。需要预览 ALLFIX 的调整时运行 `-Plan`。
2. 修复前在主菜单输入 `64`（菜单 `8 → 1`），备份打印和网络相关的注册表项。备份和报告保存在 `C:\WindowsPrinterSharingFixBackup`。需要恢复注册表备份时输入 `65`（菜单 `8 → 2`）。
3. 按错误代码或设备角色选择修复。共享打印机所在的电脑使用主机方案（`1 → 3`），通过网络连接打印机的电脑使用客户端方案（`1 → 4`）。ALLFIX 和部分模块会更改服务、共享、身份验证或安全策略。
4. 根据屏幕提示完成修复，重新连接共享打印机并打印测试页。需要核对配置时再次运行 `-Verify`。

| 情形 | 菜单或模块 |
| --- | --- |
| `0x0000011b`，RPC 身份验证相关错误 | `01` |
| `0x00000709` 或 `0x00000006`，连接或无效句柄 | `02`，也可查看 UNC 端口映射 `86` |
| `0x00000bc4`，找不到打印机 | `03` |
| `0x80070035`，找不到网络路径 | `04` |
| `0x000006d1`，客户端呈现相关错误 | `05` |
| `0x00000040`，指定的网络名不再可用 | `07` |
| 检查打印队列或后台处理程序 | 菜单 `4` |
| 扫描网络共享打印机 | `25`（菜单 `7 → 5`） |
| 将本地端口映射到 `\\主机\共享名` | `86`（菜单 `7 → 1`） |

主菜单 `1` 至 `9` 打开功能分类。运行个位数修复模块时，在主菜单输入 `01` 至 `09`。例如 `03` 运行修复模块，`3` 打开网络菜单。更多模块和排查方法见[中文离线手册](docs/documentation.zh-CN.html)。

## 命令行诊断

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\src\WindowsPrinterSharingFix.ps1 -Language ZH-CN -Verify -NoPause
```

将示例中的 `-Verify` 替换为所需模式。`-NoPause` 跳过执行后的常规暂停。

| 参数 | 用途 |
| --- | --- |
| `-Verify` | 核对工具预期的注册表、网络及服务配置。退出码 `0` 表示检查项通过，`1` 表示存在失败或缺失项。 |
| `-Plan` | 预览 ALLFIX 计划调整的设置。 |
| `-Analyze` | 查找配置差异并给出对应的模块建议。 |
| `-Audit` | 检查配置并将审计报告存为 `C:\WindowsPrinterSharingFixBackup\Audit_*.txt`。 |
| `-Diagnose` | 生成并打开 `C:\WindowsPrinterSharingFixBackup\Report.html`。 |
| `-AllFix` | 运行 ALLFIX 综合修复。 |
| `-ExtremePath` | 运行面向较新 Windows 11 版本的专项修复。 |
| `-Debug` | 从命令行单独使用时运行 ALLFIX，并详细输出注册表写入后的核验结果。使用 EXE 时请传入 `-VerboseMode`。 |
| `-SilentAllFix` 或 `-nuke` | 静默运行 ALLFIX，完成后自动重启电脑。 |

## 构建可执行文件和安装包

在仓库根目录运行以下命令。构建使用 `ps2exe`。如需生成安装包，请安装 Inno Setup 6.5.0 或更新版本。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\build\Compile-ToExe.ps1
```

构建产物位于 `release`。使用 `WindowsPrinterSharingFix.exe -Language ZH-CN` 可明确以简体中文启动。便携版的两份 HTML 手册随构建复制到 EXE 所在目录。生成安装包后，可以在安装向导中选择「简体中文」，并从开始菜单打开中文手册。

## 原项目和许可证

本分支基于 khairudinfahmi 的 Windows Printer Sharing Fix，沿用 [GPL-3.0 许可证](LICENSE)。更多信息见本仓库的[完整说明](README.md)和[上游仓库](https://github.com/khairudinfahmi/WindowsPrinterSharingFix)。
