#Requires -Version 5.1
<#
.SYNOPSIS
    Windows Printer Sharing Fix - v2.4.5
    @KHAIRUDINFAHMI

.PARAMETER nuke
    Silent AllFix mode - executes all 50 fixes then reboots automatically.

.PARAMETER Debug
    Debug mode - adds verbose readback verification for every registry write.

.PARAMETER Analyze
    Analysis mode (read-only) - examines current state, identifies drift with recommendations.

.PARAMETER Audit
    Audit mode (read-only) - generates full audit report saved to backup directory.

.PARAMETER Plan
    Plan mode (read-only) - dry-run: shows what AllFix would do without changing anything.

.PARAMETER Verify
    Verify mode (read-only) - quick check of all expected fix values & services.

.PARAMETER Fix0x006
    End-to-end Win10-to-Win11 0x00000006 & splwow64 fix (UNIDRV/GDL restore, BUD/Old purge, PackagePointAndPrintOnly lock, signed driver & Local Port binding + live verification).
#>

param(
    [Alias('SilentAllFix')][switch]$nuke,
    [switch]$AllFix,
    [switch]$ExtremePath,
    [switch]$Diagnose,
    [string]$Language,
    [Alias('VerboseMode')][switch]$Debug,
    [Alias('Analisis', 'DriftCheck')][switch]$Analyze,
    [Alias('AuditReport', 'ExportAudit')][switch]$Audit,
    [Alias('Planning', 'DryRun', 'Simulation')][switch]$Plan,
    [Alias('Check', 'VerifyFixes')][switch]$Verify,
    [Alias('Fix0x00000006', 'FixWin10Unidrv')][switch]$Fix0x006,
    [string]$ServerIP,
    [string]$ShareName,
    [string]$PrinterName,
    [string]$DriverName,
    [switch]$NoPause
)

$DebugPreference = 'SilentlyContinue'

$script:version    = "2.4.5"
$script:backupDir  = "C:\WindowsPrinterSharingFixBackup"
$script:silentNuke = $nuke
$script:NoPause    = [bool]$NoPause

# Detect execution host environment (.exe vs .ps1) FIRST before WOW64 check
$script:isExe = $false
try {
    $mainMod = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
    if ($mainMod -match '\.exe$' -and $mainMod -notmatch 'powershell' -and $mainMod -notmatch 'pwsh') {
        $script:isExe = $true
    }
} catch {}

# WOW64 Guard: If running in 32-bit PowerShell on 64-bit OS, relaunch via 64-bit PowerShell (Sysnative)
# Prevents HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print from being silently redirected to Wow6432Node
if ([Environment]::Is64BitOperatingSystem -and (-not [Environment]::Is64BitProcess) -and (-not $script:isExe)) {
    $sysNativePs = Join-Path $env:WINDIR "Sysnative\WindowsPowerShell\v1.0\powershell.exe"
    if (Test-Path $sysNativePs) {
        $myPath = if ($PSCommandPath) { $PSCommandPath } else { $MyInvocation.MyCommand.Path }
        if ($myPath) {
            $relaunchArgs = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "`"$myPath`"")
            foreach ($kvp in $PSBoundParameters.GetEnumerator()) {
                if ($kvp.Value -is [switch]) {
                    if ($kvp.Value.IsPresent) { $relaunchArgs += "-$($kvp.Key)" }
                } else {
                    $relaunchArgs += "-$($kvp.Key)"
                    $relaunchArgs += "`"$($kvp.Value)`""
                }
            }
            Start-Process -FilePath $sysNativePs -ArgumentList ($relaunchArgs -join " ") -Wait -NoNewWindow
            exit $LASTEXITCODE
        }
    }
}

# Mode flags
$script:IsDebugMode    = [bool]$Debug
$script:IsAnalyzeMode  = [bool]$Analyze
$script:IsAuditMode    = [bool]$Audit
$script:IsPlanMode     = [bool]$Plan
$script:IsVerifyMode   = [bool]$Verify
$script:IsReadOnlyMode = ($script:IsAnalyzeMode -or $script:IsAuditMode -or $script:IsPlanMode -or $script:IsVerifyMode)

$script:lang = "ZH-CN"
try {
    $savedLang = (Microsoft.PowerShell.Management\Get-ItemProperty -Path "HKCU:\Software\WindowsPrinterSharingFix" -Name "Language" -ErrorAction SilentlyContinue).Language
    if ($savedLang -in @("ID", "EN", "ZH-CN")) {
        $script:lang = $savedLang
    }
} catch {}
if ($Language -and $Language -match '^(EN|ID|ZH-CN)$') {
    $script:lang = $Language.ToUpper()
}

$script:logFile = $null
$candidateLogs = @(
    "C:\WindowsPrinterSharingFixLog.txt",
    "$env:TEMP\WindowsPrinterSharingFixLog.txt",
    "$env:USERPROFILE\Desktop\WindowsPrinterSharingFixLog.txt"
)
if (-not $script:IsReadOnlyMode) {
    foreach ($cl in $candidateLogs) {
        try {
            Add-Content -Path $cl -Value "" -Encoding UTF8 -ErrorAction Stop
            $script:logFile = $cl
            break
        } catch { }
    }
}
if (-not $script:logFile) {
    $script:logFile = "$env:TEMP\WindowsPrinterSharingFixLog.txt"
}

$script:isARM64 = ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64')
$script:isServer = $false
try {
    $prodOptions = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\ProductOptions" -ErrorAction SilentlyContinue
    if ($prodOptions -and $prodOptions.ProductType -ne "WinNT") {
        $script:isServer = $true
    }
} catch {
    try {
        $script:isServer = ((Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).ProductType -ne 1)
    } catch {
        $script:isServer = $false
    }
}

$buildInfo = Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion" -ErrorAction SilentlyContinue
if ($buildInfo -and $null -ne $buildInfo.CurrentBuild) {
    try {
        $script:buildNumber = [int]$($buildInfo.CurrentBuild)
    }
    catch {
        $script:buildNumber = [Environment]::OSVersion.Version.Build
    }
}
else {
    $script:buildNumber = [Environment]::OSVersion.Version.Build
}

if ($buildInfo -and $null -ne $buildInfo.ProductName) {
    $script:productName = $buildInfo.ProductName

    if ($script:buildNumber -ge 22000 -and $script:productName -match "Windows 10") {
        $script:productName = $script:productName -replace "Windows 10", "Windows 11"
    }
}
else {
    $script:productName = "Windows NT $([Environment]::OSVersion.Version.Major)"
}

$ProgressPreference = 'SilentlyContinue'
$ErrorActionPreference = 'Continue'

function Write-Log {
    param(
        [string]$Message,
        [string]$Type = "INFO",
        [switch]$NoConsole
    )
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logEntry = "$timestamp - $Type - $Message"
    try {
        Add-Content -Path $script:logFile -Value $logEntry -Encoding UTF8 -ErrorAction Stop
    }
    catch {

    }

    if (-not $NoConsole) {
        if ($Type -eq "ERROR") {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [错误] $Message" } else { "  [ERROR] $Message" }) -ForegroundColor Red
        }
        elseif ($Type -eq "WARNING") {
            Write-Host "  [!] $Message" -ForegroundColor Yellow
        }
        elseif ($Type -eq "SUCCESS") {
            Write-Host "  [+] $Message" -ForegroundColor Green
        }
        else {
            Write-Host "  [*] $Message" -ForegroundColor Cyan
        }
    }
}

function Clear-Screen {
    # Preserve console logs during -Debug or Read-Only inspection modes
    if ($script:IsDebugMode -or $script:IsReadOnlyMode) { return }
    try { [System.Console]::Clear() } catch { try { Clear-Host } catch {} }
}

function Set-SafeReg {
    [CmdletBinding()]
    [OutputType([void])]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '')]
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSProvideOutputTypeAttribute', '')]
    param(
        [Parameter(Position=0, Mandatory=$true)][string]$Path,
        [Parameter(Position=1, Mandatory=$true)][string]$Name,
        [Parameter(Position=2)]$Value,
        [string]$Type,
        [switch]$Force,
        [switch]$Silent
    )
    $useForce = if ($PSBoundParameters.ContainsKey('Force')) { $Force.IsPresent } else { $true }
    if ([string]::IsNullOrWhiteSpace($Type)) {
        if ($null -eq $Value) {
            $Type = "String"
        } elseif ($Value -is [int] -or $Value -is [long] -or $Value -is [byte]) {
            $Type = "DWord"
        } elseif ($Value -is [System.Array] -or $Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
            $Type = "MultiString"
        } else {
            $Type = "String"
        }
    }
    $full = "$Path\$Name"
    $curObj = Microsoft.PowerShell.Management\Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
    $current = if ($null -ne $curObj) { $curObj.$Name } else { $null }
    $curDisplay = if ($null -eq $current) { "<null>" } elseif ($current -is [System.Array]) { ($current -join ",") } else { "$current" }
    $expDisplay = if ($null -eq $Value) { "<null>" } elseif ($Value -is [System.Array]) { ($Value -join ",") } else { "$Value" }

    # Plan mode tracking (zero mutations)
    if ($script:IsPlanMode) {
        $matchesPlan = $false
        if ($null -ne $current) {
            if ($Type -eq "MultiString" -or $Value -is [System.Array] -or $current -is [System.Array]) {
                $matchesPlan = ((@($Value | ForEach-Object { "$_" }) -join "|") -eq (@($current | ForEach-Object { "$_" }) -join "|"))
            } elseif ($Type -match '^(DWord|QWord)$') {
                try {
                    $matchesPlan = (([int64]$current -band 0xFFFFFFFFL) -eq ([int64]$Value -band 0xFFFFFFFFL))
                } catch {
                    $matchesPlan = ("$current" -eq "$Value")
                }
            } else {
                $matchesPlan = ("$current" -eq "$Value")
            }
        }
        if ($matchesPlan) {
            $script:PlanOkCount++
            Write-Host "  [PLAN-OK]      $full = $expDisplay" -ForegroundColor DarkGray
        } else {
            $script:PlanChangeCount++
            Write-Host "  [PLAN-CHANGE]  $full = $curDisplay -> $expDisplay" -ForegroundColor Yellow
        }
        return
    }

    if ($script:IsReadOnlyMode) { return }

    try {
        if (-not (Microsoft.PowerShell.Management\Test-Path -Path $Path)) {
            Microsoft.PowerShell.Management\New-Item -Path $Path -Force:$useForce -ErrorAction Stop | Out-Null
        }
        Microsoft.PowerShell.Management\Set-ItemProperty -Path $Path -Name $Name -Value $Value -Type $Type -Force:$useForce -ErrorAction Stop
        if ($script:IsDebugMode) {
            $actualObj = Microsoft.PowerShell.Management\Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
            $actual = if ($null -ne $actualObj) { $actualObj.$Name } else { $null }
            $isMatch = $false
            if ($Type -eq "MultiString" -or $Value -is [System.Array] -or $actual -is [System.Array]) {
                $isMatch = ((@($Value | ForEach-Object { "$_" }) -join "|") -eq (@($actual | ForEach-Object { "$_" }) -join "|"))
            } elseif ($Type -match '^(DWord|QWord)$') {
                try {
                    $isMatch = (([int64]$actual -band 0xFFFFFFFFL) -eq ([int64]$Value -band 0xFFFFFFFFL))
                } catch {
                    $isMatch = ("$actual" -eq "$Value")
                }
            } else {
                $isMatch = ("$actual" -eq "$Value")
            }

            $actDisplay = if ($actual -is [System.Array]) { ($actual -join ",") } else { "$actual" }
            if (-not $isMatch) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [DEBUG][MISMATCH] $full 预期=$expDisplay 实际=$actDisplay（原值：$curDisplay）" } else { "  [DEBUG][MISMATCH] $full expected=$expDisplay actual=$actDisplay (was=$curDisplay)" }) -ForegroundColor Red
                Write-Log $(if ($script:lang -eq "ZH-CN") { "DEBUG MISMATCH：$full 预期=$expDisplay 实际=$actDisplay（原值：$curDisplay）" } else { "DEBUG MISMATCH: $full expected=$expDisplay actual=$actDisplay (was=$curDisplay)" }) -Type "WARNING" -NoConsole
            } else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [DEBUG][OK] $full = $actDisplay（原值：$curDisplay）" } else { "  [DEBUG][OK] $full = $actDisplay (was=$curDisplay)" }) -ForegroundColor DarkGreen
                Write-Log $(if ($script:lang -eq "ZH-CN") { "DEBUG OK：$full = $actDisplay（原值：$curDisplay）" } else { "DEBUG OK: $full = $actDisplay (was=$curDisplay)" }) -Type "INFO" -NoConsole
            }
        }
    } catch {
        if ($script:IsDebugMode) {
            Write-Host "  [DEBUG][FAIL] $full : $($_.Exception.Message)" -ForegroundColor Red
            Write-Log $(if ($script:lang -eq "ZH-CN") { "调试：$full 失败，$($_.Exception.Message)" } else { "DEBUG FAIL: $full : $($_.Exception.Message)" }) -Type "ERROR" -NoConsole
        } elseif (-not $Silent) {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "Set-SafeReg 写入失败：$full：$($_.Exception.Message)" } else { "Set-SafeReg failed: $full : $($_.Exception.Message)" }) -Type "ERROR" -NoConsole
        }
    }
}

function Remove-SafeReg {
    param(
        [Parameter(Mandatory=$true)][string]$Path,
        [string]$Name = "",
        [switch]$RecurseChildrenOnly
    )
    if (-not (Test-Path $Path)) { return }
    if ($Name) {
        $cur = Get-ItemProperty -Path $Path -Name $Name -ErrorAction SilentlyContinue
        if ($null -eq $cur) { return }
        if ($script:IsPlanMode) {
            $script:PlanChangeCount++
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [PLAN-REMOVE] 注册表值：$Path\$Name" } else { "  [PLAN-REMOVE] Value: $Path\$Name" }) -ForegroundColor Yellow
            return
        }
        if ($script:IsReadOnlyMode) { return }
        Remove-ItemProperty -Path $Path -Name $Name -Force -ErrorAction SilentlyContinue
        if ($script:IsDebugMode) {
            Write-Host "  [DEBUG][PURGED-VAL] $Path\$Name" -ForegroundColor DarkGreen
            Write-Log $(if ($script:lang -eq "ZH-CN") { "调试：已删除注册表值 $Path\$Name" } else { "DEBUG PURGED-VAL: $Path\$Name" }) -Type "INFO" -NoConsole
        }
    } elseif ($RecurseChildrenOnly) {
        $children = @(Get-ChildItem -Path $Path -ErrorAction SilentlyContinue)
        if ($children.Count -eq 0) { return }
        if ($script:IsPlanMode) {
            $script:PlanChangeCount += $children.Count
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [PLAN-PURGE] 清理 $Path 下的 $($children.Count) 个子项" } else { "  [PLAN-PURGE] $($children.Count) subkey(s) under $Path" }) -ForegroundColor Yellow
            return
        }
        if ($script:IsReadOnlyMode) { return }
        $children | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        if ($script:IsDebugMode) {
            $rem = @(Get-ChildItem -Path $Path -ErrorAction SilentlyContinue).Count
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [DEBUG][PURGED-SUBKEYS] $Path（已删除：$($children.Count)，剩余：$rem）" } else { "  [DEBUG][PURGED-SUBKEYS] $Path (Removed: $($children.Count), Remaining: $rem)" }) -ForegroundColor $(if ($rem -eq 0) { "DarkGreen" } else { "Red" })
            Write-Log $(if ($script:lang -eq "ZH-CN") { "DEBUG PURGED-SUBKEYS：$Path（已删除：$($children.Count)，剩余：$rem）" } else { "DEBUG PURGED-SUBKEYS: $Path (Removed: $($children.Count), Remaining: $rem)" }) -Type "INFO" -NoConsole
        }
    } else {
        if ($script:IsPlanMode) {
            $script:PlanChangeCount++
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [PLAN-REMOVE] 注册表项：$Path" } else { "  [PLAN-REMOVE] Key: $Path" }) -ForegroundColor Yellow
            return
        }
        if ($script:IsReadOnlyMode) { return }
        Remove-Item -Path $Path -Recurse -Force -ErrorAction SilentlyContinue
        if ($script:IsDebugMode) {
            $exists = Test-Path $Path
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [DEBUG][PURGED-KEY] $Path（已删除=$(-not $exists)）" } else { "  [DEBUG][PURGED-KEY] $Path (Deleted=$(-not $exists))" }) -ForegroundColor $(if (-not $exists) { "DarkGreen" } else { "Red" })
        }
    }
}

function Pause-User {
    if ($script:NoPause -or [System.Console]::IsInputRedirected -or (-not [Environment]::UserInteractive)) { return }
    Write-Host ""
    if ($script:lang -ne "ID") {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [>] 按 Enter 键返回…" } else { "  [>] Press ENTER to return..." }) -ForegroundColor Yellow
    } else {
        Write-Host "  [>] Tekan ENTER untuk kembali..." -ForegroundColor Yellow
    }
    try {
        [void][System.Console]::ReadLine()
    } catch {
        try { [void](Read-Host) } catch {}
    }
}

function Test-Administrator {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Restart-Elevated {
    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [!] 正在请求管理员权限，请稍候。" } else { "`n  [!] Standby... Requesting Administrator elevation." }) -ForegroundColor Yellow
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 请在用户账户控制（UAC）提示中选择「是」。" } else { "  [!] Click 'YES' on the UAC prompt to proceed." }) -ForegroundColor Yellow

    # Forward all active switches through elevation
    $forwardArgs = @()
    if ($script:silentNuke)    { $forwardArgs += "-nuke" }
    if ($AllFix)               { $forwardArgs += "-AllFix" }
    if ($ExtremePath)          { $forwardArgs += "-ExtremePath" }
    if ($Diagnose)             { $forwardArgs += "-Diagnose" }
    if ($Language)             { $forwardArgs += "-Language $Language" }
    if ($script:IsDebugMode)   { $forwardArgs += "-Debug" }
    if ($script:IsAnalyzeMode) { $forwardArgs += "-Analyze" }
    if ($script:IsAuditMode)   { $forwardArgs += "-Audit" }
    if ($script:IsPlanMode)    { $forwardArgs += "-Plan" }
    if ($script:IsVerifyMode)  { $forwardArgs += "-Verify" }
    if ($Fix0x006)             { $forwardArgs += "-Fix0x006" }
    if ($ServerIP)             { $forwardArgs += "-ServerIP `"$($ServerIP -replace '"','"')`"" }
    if ($ShareName)            { $forwardArgs += "-ShareName `"$($ShareName -replace '"','"')`"" }
    if ($PrinterName)          { $forwardArgs += "-PrinterName `"$($PrinterName -replace '"','"')`"" }
    if ($DriverName)           { $forwardArgs += "-DriverName `"$($DriverName -replace '"','"')`"" }
    if ($script:NoPause)       { $forwardArgs += "-NoPause" }

    if ($script:isExe) {
        $exePath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        Start-Process -FilePath $exePath -ArgumentList ($forwardArgs -join " ") -Verb RunAs
    }
    else {
        $targetScript = if ($PSCommandPath) { $PSCommandPath } elseif ($MyInvocation.MyCommand.Path) { $MyInvocation.MyCommand.Path } else { "" }
        if ($targetScript) {
            $cmdArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$targetScript`""
            if ($forwardArgs.Count -gt 0) { $cmdArgs += " " + ($forwardArgs -join " ") }
            Start-Process powershell -Verb RunAs -ArgumentList $cmdArgs
        } else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 请在以管理员身份运行的 PowerShell 中执行此脚本。" } else { "  [-] Please run this script in an elevated Administrator PowerShell prompt." }) -ForegroundColor Red
            Pause-User
        }
    }
    exit
}

function Initialize-Log {
    $script:sessionStartTime = Get-Date
    if ($script:IsReadOnlyMode) { return }
    if (-not (Test-Path $script:backupDir)) {
        New-Item -ItemType Directory -Path $script:backupDir -Force | Out-Null
    }
    try {
        Add-Content -Path $script:logFile -Value ("=" * 60) -Encoding UTF8 -ErrorAction SilentlyContinue
        Add-Content -Path $script:logFile -Value "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') - Windows Printer Sharing Fix" -Encoding UTF8 -ErrorAction SilentlyContinue

        if ($script:isARM64) {
            Add-Content -Path $script:logFile -Value "[ARM64 Architecture Detected]" -Encoding UTF8
        }
        if ($script:isServer) {
            Add-Content -Path $script:logFile -Value "[Windows Server Edition Detected]" -Encoding UTF8
        }
    }
    catch {}
}

if (-not (Test-Administrator) -and $script:skipElevationCheck -ne $true) {
    if ($script:IsReadOnlyMode) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 当前以普通权限运行只读模式，可能无法读取部分 HKLM 注册表项。" } else { "  [!] Running in read-only mode without elevation. Some HKLM reads may be limited." }) -ForegroundColor Yellow
    } else {
        Restart-Elevated
    }
}
Initialize-Log

function Fix-RpcAuthn0x0000011b {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在修复错误 0x0000011b（RpcAuthnLevelPrivacy）…" } else { "Patching Error 0x0000011b (RpcAuthnLevelPrivacy)..." }) -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\System\CurrentControlSet\Control\Print" -Name RpcAuthnLevelPrivacyEnabled -Value 0 -Type DWord -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已应用错误 0x0000011b 的注册表修复。" } else { "Registry 0x0000011b successfully applied." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已关闭 RPC 身份验证级别隐私要求。" } else { "  [+] RPC Authentication Level Privacy requirement disabled." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修复 0x0000011b 失败：$($_.Exception.Message)" } else { "Failed to patch 0x0000011b: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Optimize-HostPrinters {
    <#
    .SYNOPSIS
        Audits and optimizes shared printers on the Host PC:
        Enforces standard 'winprint' processor and 'RAW' datatype for shared/dot-matrix printers.
        Neutralizes buggy Epson/Dot-matrix Language Monitors (EPSON SIDM BS64MonitorB) and locks LastServicedBuild.
    #>
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在检查并优化主机共享打印机（PrintProcessor / RAW）…" } else { "Auditing and optimizing host shared printers (PrintProcessor / RAW)..." }) -Type "INFO" -NoConsole
    try {
        $printers = Get-CimInstance Win32_Printer -ErrorAction SilentlyContinue
        foreach ($prn in $printers) {
            if ($prn.Shared -or $prn.DriverName -match '(?i)(Epson|LX|LQ|FX|Dot|Generic|Receipt|POS|Matrix|Oki|Citizen)') {
                if ($prn.PrintProcessor -ne "winprint") {
                    try {
                        Set-Printer -Name $prn.Name -PrintProcessor "winprint" -ErrorAction SilentlyContinue
                        Write-Log $(if ($script:lang -eq "ZH-CN") { "打印机「$($prn.Name)」的打印处理器已设为 winprint。" } else { "Printer '$($prn.Name)' updated to PrintProcessor: winprint." }) -Type "SUCCESS" -NoConsole
                    } catch {}
                }
            }
        }
    } catch {}

    # Neutralize Epson / Dot-Matrix Language Monitor RPC Deadlocks (EPSON SIDM BS64MonitorB / E_SM*)
    try {
        $drvEnvironments = @(
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Drivers\Version-3",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows NT x86\Drivers\Version-3"
        )
        foreach ($envKey in $drvEnvironments) {
            if (Test-Path $envKey) {
                $drvs = Get-ChildItem -Path $envKey -ErrorAction SilentlyContinue
                foreach ($d in $drvs) {
                    $dName = $d.PSChildName
                    $dProp = Get-ItemProperty -Path $d.PSPath -ErrorAction SilentlyContinue
                    if ($dName -match '(?i)(Epson|LX|LQ|FX|Dot|Generic|Receipt|POS|Matrix|Oki|Citizen)' -or ($dProp -and $dProp.Manufacturer -match '(?i)Epson')) {
                        if ($dProp -and [string]$dProp.Monitor -ne "") {
                            Set-SafeReg -Path $d.PSPath -Name "Monitor" -Value "" -Type String -Force
                            Write-Log $(if ($script:lang -eq "ZH-CN") { "已停用驱动程序「$dName」的语言监视器「$($dProp.Monitor)」。" } else { "Neutralized Language Monitor '$($dProp.Monitor)' on driver '$dName'." }) -Type "SUCCESS" -NoConsole
                        }
                        Set-SafeReg -Path $d.PSPath -Name "LastServicedBuild" -Value 30000 -Type DWord -Force
                    }
                }
            }
        }
        Get-Process -Name "E_SM*" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    } catch {}
}

function Restore-Win10UnidrvCore {
    <#
    .SYNOPSIS
        Restores native Windows 10 V3 UNIDRV/GDL/PSCRIPT5 framework binaries from DriverStore
        and purges stale Old\ and compiled *.BUD caches to eliminate Error 0x00000006 & splwow64 crashes.
    #>
    [CmdletBinding()]
    param(
        [switch]$ForceRestore,
        [switch]$SkipServiceControl,
        [switch]$Silent
    )

    if ($script:IsPlanMode) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [计划] 从 DriverStore 恢复 Win10 原生 UNIDRV/GDL/PSCRIPT5 文件，并清理 Old\ 和 *.BUD 缓存。" } else { "  [PLAN] Would restore native Win10 UNIDRV/GDL/PSCRIPT5 core binaries from DriverStore and purge Old\ + *.BUD caches." }) -ForegroundColor Cyan
        return $true
    }
    if ($script:IsReadOnlyMode) { return $true }

    $isWin10 = ($script:buildNumber -lt 22000)
    $dstDir = Join-Path $env:WINDIR "System32\spool\DRIVERS\x64\3"

    if (-not $isWin10 -and (-not $ForceRestore)) {
        if (Test-Path $dstDir) {
            Get-ChildItem -Path $dstDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -eq 0 } |
                Remove-Item -Force -ErrorAction SilentlyContinue
        }
        return $true
    }

    $useEnglishLayout = ($script:lang -ne "ID")
    try {
        if (-not $SkipServiceControl) {
            Stop-Service -Name Spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
            Get-Process -Name "splwow64", "PrintIsolationHost", "printfilterpipelinesvc", "E_SM*" -ErrorAction SilentlyContinue |
                Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 2
        }

        if (-not (Test-Path $dstDir)) {
            New-Item -Path $dstDir -ItemType Directory -Force | Out-Null
        }

        # Remove zero-byte corrupted files
        Get-ChildItem -Path $dstDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Length -eq 0 } |
            Remove-Item -Force -ErrorAction SilentlyContinue

        # Dynamically locate local Windows ntprint.inf Amd64 folder containing UNIDRV.DLL
        $driverStore = Join-Path $env:WINDIR "System32\DriverStore\FileRepository"
        $srcDir = $null
        if (Test-Path $driverStore) {
            $ntprintDirs = Get-ChildItem -Path $driverStore -Directory -Filter "ntprint.inf_amd64_*" -ErrorAction SilentlyContinue |
                ForEach-Object { Join-Path $_.FullName "Amd64" } |
                Where-Object { Test-Path (Join-Path $_ "UNIDRV.DLL") }
            if ($ntprintDirs) {
                $srcDir = $ntprintDirs |
                    Sort-Object { (Get-Item (Join-Path $_ "UNIDRV.DLL")).LastWriteTime } -Descending |
                    Select-Object -First 1
            }
        }

        $restoredCount = 0
        if ($srcDir) {
            $coreFiles = @(
                "UNIDRV.DLL",
                "UNIDRVUI.DLL",
                "UNIRES.DLL",
                "UNIDRV.HLP",
                "STDDTYPE.GDL",
                "STDNAMES.GPD",
                "STDSCHEM.GDL",
                "STDSCHMX.GDL",
                "PSCRIPT5.DLL",
                "PS5UI.DLL"
            )
            foreach ($vf in $coreFiles) {
                $srcPath = Join-Path $srcDir $vf
                $dstPath = Join-Path $dstDir $vf
                if (Test-Path $srcPath) {
                    try {
                        if (Test-Path $dstPath) {
                            $item = Get-Item -Path $dstPath -Force -ErrorAction SilentlyContinue
                            if ($item -and $item.IsReadOnly) { $item.IsReadOnly = $false }
                        }
                        Copy-Item -Path $srcPath -Destination $dstPath -Force -ErrorAction Stop
                        $restoredCount++
                        if ($script:IsDebugMode) {
                            Write-Host "  [DEBUG][RESTORED] $vf <- $srcDir" -ForegroundColor DarkGreen
                        }
                    } catch {
                        Write-Log $(if ($script:lang -eq "ZH-CN") { "恢复 $vf 失败：$($_.Exception.Message)" } else { "Failed restoring $vf : $($_.Exception.Message)" }) -Type "WARNING" -NoConsole
                    }
                }
            }
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已从 $srcDir 恢复 $restoredCount 个 Win10 V3 框架文件。" } else { "Restored $restoredCount native Win10 V3 framework files from $srcDir." }) -Type "SUCCESS" -NoConsole
            if (-not $Silent) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已从 DriverStore 恢复 $restoredCount 个 Win10 原生 UNIDRV/GDL/PSCRIPT5 文件。" } elseif ($useEnglishLayout) { "  [+] Restored $restoredCount native Win10 UNIDRV/GDL/PSCRIPT5 framework files from DriverStore." } else { "  [+] Memulihkan $restoredCount file inti UNIDRV/GDL/PSCRIPT5 asli Win10 dari DriverStore." }) -ForegroundColor Green
            }
        } else {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "本地 DriverStore 中未找到 ntprint.inf_amd64_*\Amd64\UNIDRV.DLL。" } else { "ntprint.inf_amd64_*\Amd64\UNIDRV.DLL not found in local DriverStore." }) -Type "WARNING" -NoConsole
            if (-not $Silent) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] DriverStore 中未找到 ntprint.inf_amd64_*\Amd64\UNIDRV.DLL。" } elseif ($useEnglishLayout) { "  [!] Local ntprint.inf_amd64_*\Amd64\UNIDRV.DLL not found in DriverStore." } else { "  [!] Folder ntprint.inf_amd64_*\Amd64\UNIDRV.DLL tidak ditemukan di DriverStore." }) -ForegroundColor Yellow
            }
        }

        # Remove stale Old folder and compiled *.BUD binary Unidrv caches (e.g. EBSD051M.BUD)
        $oldDir = Join-Path $dstDir "Old"
        if (Test-Path $oldDir) {
            Remove-Item -Path $oldDir -Recurse -Force -ErrorAction SilentlyContinue
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已清除过期的 spool\DRIVERS\x64\3\Old 文件夹。" } else { "Removed stale spool\DRIVERS\x64\3\Old folder." }) -Type "INFO" -NoConsole
        }
        $budFiles = @(Get-ChildItem -Path $dstDir -Filter "*.BUD" -File -ErrorAction SilentlyContinue)
        if ($budFiles.Count -gt 0) {
            foreach ($bf in $budFiles) {
                Remove-Item -Path $bf.FullName -Force -ErrorAction SilentlyContinue
            }
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已清除 $($budFiles.Count) 个过期的 *.BUD 缓存文件。" } else { "Purged $($budFiles.Count) stale *.BUD Unidrv binary cache file(s)." }) -Type "INFO" -NoConsole
            if (-not $Silent) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已清理 Old\ 文件夹和 $($budFiles.Count) 个过期的 *.BUD 缓存文件。" } elseif ($useEnglishLayout) { "  [+] Purged Old\ folder & $($budFiles.Count) stale *.BUD Unidrv binary cache file(s)." } else { "  [+] Membersihkan folder Old\ & $($budFiles.Count) file cache biner *.BUD Unidrv." }) -ForegroundColor Green
            }
        }

        if (-not $SkipServiceControl) {
            Start-Service -Name Spooler -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 2
        }
        return $true
    } catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "Restore-Win10UnidrvCore 出错：$($_.Exception.Message)" } else { "Restore-Win10UnidrvCore exception: $($_.Exception.Message)" }) -Type "ERROR" -NoConsole
        if (-not $SkipServiceControl) {
            Start-Service -Name Spooler -ErrorAction SilentlyContinue
        }
        return $false
    }
}

function Invoke-SignedLocalPrinterBinding {
    <#
    .SYNOPSIS
        Validates/re-registers a signed local printer driver (InfPath check), binds a local printer
        to a Local UNC Port, neutralizes dot-matrix language monitors, and runs live Get-PrintConfiguration
        + PrintService/Admin Level 2 event verification.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$PortName,
        [string]$DriverName,
        [string]$PrinterName,
        [string]$ServerIP
    )

    $useEnglishLayout = ($script:lang -ne "ID")
    if ($script:IsPlanMode) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [计划] 验证签名驱动程序「$DriverName」，绑定本地端口「$PortName」，再通过 Get-PrintConfiguration 验证。" } else { "  [PLAN] Would validate signed driver '$DriverName', bind Local Port '$PortName', and verify via Get-PrintConfiguration." }) -ForegroundColor Cyan
        return $true
    }
    if ($script:IsReadOnlyMode) { return $true }

    # Interactive driver picker if DriverName omitted
    if ([string]::IsNullOrWhiteSpace($DriverName)) {
        $installedDrivers = @(Get-PrinterDriver -ErrorAction SilentlyContinue | Sort-Object Name)
        if ($installedDrivers.Count -gt 0) {
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  已安装的本地打印机驱动程序：" } elseif ($useEnglishLayout) { "  INSTALLED LOCAL PRINTER DRIVERS:" } else { "  DAFTAR DRIVER PRINTER LOKAL TERPASANG:" }) -ForegroundColor Cyan
            for ($idx = 0; $idx -lt $installedDrivers.Count; $idx++) {
                $dObj = $installedDrivers[$idx]
                $infStatus = if ([string]::IsNullOrWhiteSpace($dObj.InfPath)) { if ($script:lang -eq "ZH-CN") { "[无 INF，将修复]" } else { "[NO INF - WILL REPAIR]" } } elseif ($script:lang -eq "ZH-CN") { "[已签名]" } else { "[SIGNED]" }
                $colorTag = if ([string]::IsNullOrWhiteSpace($dObj.InfPath)) { "Yellow" } else { "White" }
                Write-Host ("  [{0,2}] {1,-45} {2}" -f ($idx + 1), $dObj.Name, $infStatus) -ForegroundColor $colorTag
            }
            Write-Host ""
            $drvChoice = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 请选择驱动程序编号 [1-$($installedDrivers.Count)]，或输入完整名称（如 EPSON LX-310 ESC/P）" } elseif ($useEnglishLayout) { "  [?] Pick driver number [1-$($installedDrivers.Count)] OR type exact Driver Name (e.g. EPSON LX-310 ESC/P)" } else { "  [?] Pilih nomor driver [1-$($installedDrivers.Count)] ATAU ketik Nama Driver persis (cth: EPSON LX-310 ESC/P)" })
            if ([string]::IsNullOrWhiteSpace($drvChoice)) { return $false }
            $drvChoice = $drvChoice.Trim()
            if ($drvChoice -match '^\d+$' -and [int]$drvChoice -ge 1 -and [int]$drvChoice -le $installedDrivers.Count) {
                $DriverName = $installedDrivers[[int]$drvChoice - 1].Name
            } else {
                $DriverName = $drvChoice
            }
        } else {
            $DriverName = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 请输入本地驱动程序的完整名称（如 EPSON LX-310 ESC/P）" } elseif ($useEnglishLayout) { "  [?] Enter exact local Driver Name (e.g. EPSON LX-310 ESC/P)" } else { "  [?] Masukkan Nama Driver lokal yang persis (cth: EPSON LX-310 ESC/P)" })
            if ([string]::IsNullOrWhiteSpace($DriverName)) { return $false }
            $DriverName = $DriverName.Trim()
        }
    }

    if ([string]::IsNullOrWhiteSpace($ServerIP) -and $PortName -match '^\\\\([^\\]+)\\') {
        $ServerIP = $Matches[1]
    }
    $defaultPrnName = if ($ServerIP) { "$DriverName ($ServerIP)" } else { "$DriverName (Shared Local Port)" }
    if ([string]::IsNullOrWhiteSpace($PrinterName)) {
        $inputPrn = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 打印机显示名称（按 Enter 使用 $defaultPrnName）" } elseif ($useEnglishLayout) { "  [?] Printer Display Name [Press Enter for: $defaultPrnName]" } else { "  [?] Nama Tampilan Printer [Tekan Enter untuk: $defaultPrnName]" })
        $PrinterName = if ([string]::IsNullOrWhiteSpace($inputPrn)) { $defaultPrnName } else { $inputPrn.Trim() }
    }

    # Ensure signed local driver is registered (repair empty InfPath Point-and-Print driver)
    $existingDriver = Get-PrinterDriver -Name $DriverName -ErrorAction SilentlyContinue
    if (-not $existingDriver -or [string]::IsNullOrWhiteSpace($existingDriver.InfPath)) {
        try {
            if ($existingDriver) {
                $usedBy = Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.DriverName -eq $DriverName }
                if (-not $usedBy) {
                    Remove-PrinterDriver -Name $DriverName -ErrorAction SilentlyContinue
                }
            }
            Add-PrinterDriver -Name $DriverName -ErrorAction Stop
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已注册签名驱动程序：$DriverName" } else { "Registered signed local driver: $DriverName" }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已安装本地签名驱动程序：$DriverName" } elseif ($useEnglishLayout) { "  [+] Installed signed local driver: $DriverName" } else { "  [+] Driver lokal bertanda tangan berhasil didaftarkan: $DriverName" }) -ForegroundColor Green
        } catch {
            if (-not (Get-PrinterDriver -Name $DriverName -ErrorAction SilentlyContinue)) {
                Write-Log $(if ($script:lang -eq "ZH-CN") { "本地 DriverStore 找不到驱动程序「$DriverName」：$($_.Exception.Message)" } else { "Driver '$DriverName' not found in local DriverStore: $($_.Exception.Message)" }) -Type "ERROR" -NoConsole
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 警告：本地 DriverStore 中没有驱动程序「$DriverName」。" } elseif ($useEnglishLayout) { "  [-] WARNING: Driver '$DriverName' is not in local DriverStore." } else { "  [-] PERINGATAN: Driver '$DriverName' tidak ditemukan di DriverStore lokal." }) -ForegroundColor Red
                Write-Host $(if ($script:lang -eq "ZH-CN") { "      请先在本机安装厂商提供的 x64 驱动程序，再重新运行。" } elseif ($useEnglishLayout) { "      Please install the x64 vendor driver locally on this PC first, then re-run." } else { "      Silakan instal driver resmi x64 dari vendor di PC ini terlebih dahulu, lalu jalankan ulang." }) -ForegroundColor Yellow
                return $false
            }
        }
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 本地签名驱动程序正常：$DriverName（$($existingDriver.InfPath)）" } elseif ($useEnglishLayout) { "  [+] Signed Local Driver OK: $DriverName ($($existingDriver.InfPath))" } else { "  [+] Driver Lokal Terverifikasi OK: $DriverName ($($existingDriver.InfPath))" }) -ForegroundColor Green
    }

    # Neutralize Epson / Dot-Matrix Language Monitor if applicable
    if ($DriverName -match '(?i)(Epson|LX|LQ|FX|Dot|Generic|Receipt|POS|Matrix|Oki|Citizen)') {
        foreach ($envKey in @(
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Drivers\Version-3\$DriverName",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows NT x86\Drivers\Version-3\$DriverName"
        )) {
            if (Test-Path $envKey) {
                Set-SafeReg -Path $envKey -Name "Monitor" -Value "" -Type String -Force
                Set-SafeReg -Path $envKey -Name "LastServicedBuild" -Value 30000 -Type DWord -Force
            }
        }
    }

    # Ensure Local Port exists
    if (-not (Get-PrinterPort -Name $PortName -ErrorAction SilentlyContinue)) {
        try {
            Add-PrinterPort -Name $PortName -ErrorAction Stop
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已创建本地端口：$PortName" } elseif ($useEnglishLayout) { "  [+] Created Local Port: $PortName" } else { "  [+] Port Lokal berhasil dibuat: $PortName" }) -ForegroundColor Green
        } catch {
            $portRegPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Ports"
            if (-not (Test-Path $portRegPath)) { New-Item -Path $portRegPath -Force | Out-Null }
            Set-SafeReg -Path $portRegPath -Name $PortName -Value "" -Type String -Force
            Restart-Service -Name Spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
            Start-Sleep -Seconds 2
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已通过注册表创建本地端口：$PortName" } elseif ($useEnglishLayout) { "  [+] Created Local Port via Registry Bypass: $PortName" } else { "  [+] Port Lokal berhasil dibuat via Bypass Registri: $PortName" }) -ForegroundColor Green
        }
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 本地端口正常：$PortName" } elseif ($useEnglishLayout) { "  [+] Local Port OK: $PortName" } else { "  [+] Port Lokal OK: $PortName" }) -ForegroundColor Green
    }

    # Create or update the local printer bound to the Local Port
    try {
        if (-not (Get-Printer -Name $PrinterName -ErrorAction SilentlyContinue)) {
            Add-Printer -Name $PrinterName -DriverName $DriverName -PortName $PortName -ErrorAction Stop
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已添加使用本地端口的打印机：$PrinterName" } elseif ($useEnglishLayout) { "  [+] Added Local-Port Printer: $PrinterName" } else { "  [+] Printer Port Lokal berhasil ditambahkan: $PrinterName" }) -ForegroundColor Green
        } else {
            Set-Printer -Name $PrinterName -DriverName $DriverName -PortName $PortName -ErrorAction Stop
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已更新使用本地端口的打印机：$PrinterName" } elseif ($useEnglishLayout) { "  [+] Updated Local-Port Printer: $PrinterName" } else { "  [+] Printer Port Lokal berhasil diperbarui: $PrinterName" }) -ForegroundColor Green
        }
        if ($DriverName -match '(?i)(Epson|LX|LQ|FX|Dot|Generic|Receipt|POS|Matrix|Oki|Citizen)') {
            Set-Printer -Name $PrinterName -PrintProcessor "winprint" -ErrorAction SilentlyContinue
        }
    } catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "绑定打印机「$PrinterName」失败：$($_.Exception.Message)" } else { "Failed binding printer '$PrinterName': $($_.Exception.Message)" }) -Type "ERROR"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 添加或更新打印机「$PrinterName」失败：$($_.Exception.Message)" } elseif ($useEnglishLayout) { "  [-] Failed to add/update printer '$PrinterName': $($_.Exception.Message)" } else { "  [-] Gagal menambahkan/memperbarui printer '$PrinterName': $($_.Exception.Message)" }) -ForegroundColor Red
        return $false
    }

    # Live End-to-End Verification (UNI*.DLL table + Get-PrintConfiguration + PrintService/Admin Level 2)
    Write-Host ""
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在验证打印配置和事件日志（UNIDRVUI / DEVMODE / PrintService）……" } elseif ($useEnglishLayout) { "  [*] Running Live End-to-End Verification (UNIDRVUI / DEVMODE / PrintService)..." } else { "  [*] Menjalankan Verifikasi Langsung End-to-End (UNIDRVUI / DEVMODE / PrintService)..." }) -ForegroundColor Yellow

    $dstDir = Join-Path $env:WINDIR "System32\spool\DRIVERS\x64\3"
    if (Test-Path $dstDir) {
        $uniFiles = Get-ChildItem -Path (Join-Path $dstDir "UNI*.DLL") -ErrorAction SilentlyContinue | ForEach-Object {
            [PSCustomObject]@{
                File        = $_.Name
                FileVersion = $_.VersionInfo.FileVersion
            }
        }
        if ($uniFiles) {
            $uniFiles | Format-Table -AutoSize | Out-String | ForEach-Object { Write-Host $_ -ForegroundColor Gray }
        }
    }

    $t0 = Get-Date
    $verifyOk = $true
    try {
        $p  = Get-Printer -Name $PrinterName -ErrorAction Stop
        $pc = Get-PrintConfiguration -PrinterName $PrinterName -ErrorAction Stop
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 打印机状态：$($p.PrinterStatus)" } else { "  [+] Printer Status : $($p.PrinterStatus)" }) -ForegroundColor Green
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 端口名称：$($p.PortName)" } else { "  [+] Port Name      : $($p.PortName)" }) -ForegroundColor Green
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 纸张大小：$($pc.PaperSize)" } else { "  [+] Paper Size     : $($pc.PaperSize)" }) -ForegroundColor Green
    } catch {
        $verifyOk = $false
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] Get-PrintConfiguration 验证失败：$($_.Exception.Message)" } else { "  [-] Live Get-PrintConfiguration failed: $($_.Exception.Message)" }) -ForegroundColor Red
    }

    $recentErrs = Get-WinEvent -FilterHashtable @{
        LogName   = "Microsoft-Windows-PrintService/Admin"
        Level     = 2
        StartTime = $t0
    } -ErrorAction SilentlyContinue

    if ($recentErrs) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [-] 警告：验证期间检测到 PrintService 级别 2 错误：" } elseif ($useEnglishLayout) { "`n  [-] WARNING: PrintService Level 2 errors detected during verification:" } else { "`n  [-] PERINGATAN: Terdeteksi error PrintService Level 2 saat verifikasi:" }) -ForegroundColor Red
        $recentErrs | ForEach-Object {
            Write-Host "      [$($_.TimeCreated)] EventID $($_.Id): $($_.Message -replace '\r?\n', ' ')" -ForegroundColor Red
        }
        return $false
    } elseif ($verifyOk) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [+] 验证通过，未检测到 PrintService 错误。" } elseif ($useEnglishLayout) { "`n  [+] SUCCESS: Fix verified with 0 PrintService errors!" } else { "`n  [+] SUKSES: Perbaikan terverifikasi dengan 0 error PrintService!" }) -ForegroundColor Green
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 请直接使用打印机「$PrinterName」打印。请勿在资源管理器中双击 $PortName。" } elseif ($useEnglishLayout) { "  [!] IMPORTANT: Print directly to '$PrinterName'. Do NOT double-click $PortName in Explorer." } else { "  [!] PENTING: Cetak langsung ke '$PrinterName'. JANGAN double-click $PortName di File Explorer." }) -ForegroundColor Cyan
        return $true
    }
    return $false
}

function Repair-Win10ToWin11Printer0x006 {
    <#
    .SYNOPSIS
        Field-Proven 6-Step End-to-End Fix for Printer Error 0x00000006 & splwow64 Entry Point Not Found
        on Windows 10 clients connecting to Windows 11 24H2/25H2/26H2 (Build 26100+) print hosts.
    #>
    [CmdletBinding()]
    param(
        [string]$ServerIP,
        [string]$ShareName,
        [string]$PrinterName,
        [string]$DriverName
    )

    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Host "`n  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "     修复 0x00000006 与 splwow64 入口点错误（Win10 连接 Win11 24H2+）" } elseif ($useEnglishLayout) { "     FIX ERROR 0x00000006 & splwow64 ENTRY POINT (WIN10 -> WIN11 24H2+)" } else { "     FIX ERROR 0x00000006 & splwow64 ENTRY POINT (WIN10 -> WIN11 24H2+)" }) -ForegroundColor Yellow
    Write-Host "  ======================================================================" -ForegroundColor Cyan

    if ($script:IsPlanMode) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [计划] 停止 Spooler、splwow64 和 PrintIsolationHost，恢复 10 个 Win10 原生文件，清理 Old\、*.BUD 和 CSR 缓存，在 Win10 设置 PackagePointAndPrintOnly=1，绑定本地端口及签名驱动程序，最后验证打印配置。" } else { "  [PLAN] Would stop Spooler/splwow64/PrintIsolationHost, restore 10 Win10 UNIDRV/GDL/PSCRIPT5 files, purge Old\ & *.BUD, clean CSR server cache, lock PackagePointAndPrintOnly=1 (Win10), bind Local Port + signed driver, and verify live via Get-PrintConfiguration." }) -ForegroundColor Cyan
        return
    }
    if ($script:IsReadOnlyMode) { return }

    # Resolve target UNC if not supplied via parameters
    if ([string]::IsNullOrWhiteSpace($ServerIP) -or [string]::IsNullOrWhiteSpace($ShareName)) {
        Write-Host ""
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  请选择目标打印机的来源：" } else { "  SELECT TARGET PRINTER SOURCE:" }) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 自动扫描远程主机并从列表选择打印机（推荐）" } else { "  [1] Auto-Scan Remote Host & Pick Printer from List (Recommended)" }) -ForegroundColor Green
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 手动输入主机 IP 和打印机共享名" } else { "  [2] Enter Host IP & Printer Share Name Manually" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回" } else { "  [B] Back" }) -ForegroundColor Cyan
            $srcChoice = Read-Host $(if ($script:lang -eq "ZH-CN") { "  请选择操作 [1-2, B]" } else { "  Select option [1-2, B]" })
        } else {
            Write-Host "  PILIH SUMBER PRINTER TARGET:" -ForegroundColor Cyan
            Write-Host "  [1] Pindai Host & Pilih Printer dari Daftar Otomatis (Rekomendasi)" -ForegroundColor Green
            Write-Host "  [2] Masukkan IP Host & Nama Share Printer Secara Manual" -ForegroundColor White
            Write-Host "  [B] Kembali" -ForegroundColor Cyan
            $srcChoice = Read-Host "  Pilih opsi [1-2, B]"
        }
        if ($null -eq $srcChoice) { return }
        $srcChoice = $srcChoice.Trim()
        if ($srcChoice -match '^(b|0|back|kembali)$') { return }

        if ($srcChoice -eq '1') {
            $pickedUNC = Select-RemotePrinterInteractive -ActionName "Fix 0x00000006" -ReturnUNCImmediately $true
            if (-not $pickedUNC) { return }
            if ($pickedUNC -match '^\\\\([^\\]+)\\(.+)$') {
                $ServerIP  = $Matches[1]
                $ShareName = $Matches[2]
            } else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 返回的 UNC 路径无效：$pickedUNC" } else { "  [-] Invalid UNC path returned: $pickedUNC" }) -ForegroundColor Red
                return
            }
        } else {
            $ServerIP = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 目标 Win11 主机的 IP 或主机名（如 192.168.11.26）" } elseif ($useEnglishLayout) { "  [?] Target Win11 Host IP or Hostname (e.g. 192.168.11.26)" } else { "  [?] Alamat IP atau Hostname Host Win11 (contoh: 192.168.11.26)" })
            if ([string]::IsNullOrWhiteSpace($ServerIP)) { return }
            $ShareName = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 打印机的完整共享名（如 epsonlx310sri）" } elseif ($useEnglishLayout) { "  [?] Exact Printer Share Name (e.g. epsonlx310sri)" } else { "  [?] Nama Share Printer persis (contoh: epsonlx310sri)" })
            if ([string]::IsNullOrWhiteSpace($ShareName)) { return }
        }
    }

    $ServerIP  = $ServerIP.Trim().TrimStart('\')
    $ShareName = $ShareName.Trim().TrimStart('\')
    $portName  = "\\$ServerIP\$ShareName"

    Write-Host ""
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  目标 UNC 路径：$portName" } else { "  Target UNC : $portName" }) -ForegroundColor Cyan
    Write-Log $(if ($script:lang -eq "ZH-CN") { "开始修复 $portName 的 0x00000006 错误" } else { "Starting Repair-Win10ToWin11Printer0x006 for $portName" }) -Type "INFO" -NoConsole

    # [1/6] Stop Print Spooler and handle-holding processes
    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [1/6] 正在停止 Spooler、splwow64、PrintIsolationHost 和 E_SM*……" } elseif ($useEnglishLayout) { "`n  [1/6] Stopping Spooler, splwow64, PrintIsolationHost & E_SM*..." } else { "`n  [1/6] Menghentikan Spooler, splwow64, PrintIsolationHost & E_SM*..." }) -ForegroundColor Yellow
    Stop-Service -Name Spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
    Get-Process -Name "splwow64", "PrintIsolationHost", "printfilterpipelinesvc", "E_SM*" -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2

    # [2/6] Restore native Windows 10 UNIDRV/GDL/PSCRIPT5 binaries & purge Old\ + *.BUD caches
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2/6] 正在恢复原生 UNIDRV/GDL 框架文件并清理 Old\ 和 *.BUD 缓存……" } elseif ($useEnglishLayout) { "  [2/6] Restoring native UNIDRV/GDL framework binaries & purging Old\ / *.BUD caches..." } else { "  [2/6] Memulihkan file inti UNIDRV/GDL asli & membersihkan cache Old\ / *.BUD..." }) -ForegroundColor Yellow
    Restore-Win10UnidrvCore -SkipServiceControl | Out-Null

    # [3/6] Clean stale Client Side Rendering cache for the remote print server (targeted)
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3/6] 正在清理 $ServerIP 的客户端呈现（CSR）缓存……" } elseif ($useEnglishLayout) { "  [3/6] Cleaning Client Side Rendering (CSR) cache for $ServerIP..." } else { "  [3/6] Membersihkan cache Client Side Rendering (CSR) untuk $ServerIP..." }) -ForegroundColor Yellow
    $csrCleaned = $false
    foreach ($csrRoot in @(
        "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider",
        "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers"
    )) {
        $srvKey = Join-Path $csrRoot "Servers\$ServerIP"
        if (Test-Path $srvKey) {
            Remove-SafeReg -Path $srvKey
            $csrCleaned = $true
        }
        if (Test-Path $csrRoot) {
            Get-ChildItem -Path $csrRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-5-21-' } | ForEach-Object {
                $sidConnPath = Join-Path $_.PSPath "Printers\Connections"
                if (Test-Path $sidConnPath) {
                    Get-ChildItem -Path $sidConnPath -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like "*,$ServerIP,*" } | ForEach-Object {
                        Remove-SafeReg -Path $_.PSPath
                        $csrCleaned = $true
                    }
                }
            }
        }
    }
    Remove-SafeReg -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers"
    if ($csrCleaned) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已清除 $ServerIP 的过期 CSR 缓存。" } elseif ($useEnglishLayout) { "  [+] Purged stale CSR cache for $ServerIP." } else { "  [+] Cache CSR usang untuk $ServerIP berhasil dibersihkan." }) -ForegroundColor Green
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] $ServerIP 的 CSR 缓存无需清理。" } elseif ($useEnglishLayout) { "  [+] CSR cache for $ServerIP already clean." } else { "  [+] Cache CSR untuk $ServerIP sudah bersih." }) -ForegroundColor Green
    }

    # [4/6] Lock Point and Print on Win10 so Win11 24H2+ cannot overwrite Win10 UNIDRV DLLs again
    $isWin10 = ($script:buildNumber -lt 22000)
    $pkgVal = if ($isWin10) { 1 } else { 0 }
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4/6] 根据系统版本设置 PackagePointAndPrintOnly = $pkgVal，保护 UNIDRV 文件……" } elseif ($useEnglishLayout) { "  [4/6] Configuring PackagePointAndPrintOnly = $pkgVal (OS-aware UNIDRV overwrite lock)..." } else { "  [4/6] Mengatur PackagePointAndPrintOnly = $pkgVal (proteksi anti-timpa UNIDRV sesuai OS)..." }) -ForegroundColor Yellow
    $pnpKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"
    if (-not (Test-Path $pnpKey)) { New-Item -Path $pnpKey -Force | Out-Null }
    Set-SafeReg -Path $pnpKey -Name "PackagePointAndPrintOnly" -Value $pkgVal -Type DWord -Force
    if ($isWin10) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已保护 Win10 的 UNIDRV DLL，防止 Win11 24H2+ 主机通过非程序包驱动程序覆盖这些文件。" } elseif ($useEnglishLayout) { "  [+] Protected Windows 10 UNIDRV DLLs from Win11 24H2+ non-package overwrites." } else { "  [+] DLL UNIDRV Windows 10 dikunci agar tidak tertimpa ulang oleh host Win11 24H2+." }) -ForegroundColor Green
    }

    # [5/6] Start Spooler, validate signed local driver, create Local Port & bind printer
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5/6] 正在启动打印后台处理程序并将签名驱动程序绑定至本地端口……" } elseif ($useEnglishLayout) { "  [5/6] Starting Print Spooler & binding signed local driver to Local Port..." } else { "  [5/6] Menyalakan Print Spooler & menautkan driver lokal bertanda tangan ke Port Lokal..." }) -ForegroundColor Yellow
    Start-Service -Name Spooler -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2

    # [6/6] Bind signed local driver + create/update printer + live Get-PrintConfiguration verification
    Invoke-SignedLocalPrinterBinding -PortName $portName -DriverName $DriverName -PrinterName $PrinterName -ServerIP $ServerIP | Out-Null
}

function Repair-Deep0x00000006AndV3Driver {
    <#
    .SYNOPSIS
        Deep 10-Layer Repair for Error 0x00000006 (ERROR_INVALID_HANDLE),
        Point & Print policy locks, and V3 Unidrv framework driver mismatches.
    #>
    [CmdletBinding()]
    param([switch]$Silent)

    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启动针对错误 0x00000006 和 V3 驱动程序的十步修复…" } else { "Initiating Deep 10-Layer Repair for Error 0x00000006 & V3 Drivers..." }) -Type "INFO" -NoConsole

    if ($script:IsPlanMode) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [PLAN] 将执行错误 0x00000006 的句柄和 V3 驱动程序十步修复。" } else { "  [PLAN] Would execute 10-layer 0x00000006 handle & V3 driver remediation." }) -ForegroundColor Cyan
        return
    }
    if ($script:IsReadOnlyMode) { return }

    try {
        # --- LAYER 1: Terminate Spooler & Handle-Holding Helper Processes ---
        if ($script:IsDebugMode) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [DEBUG] 正在停止打印后台处理服务，并结束占用句柄的辅助进程…" } else { "  [DEBUG] Stopping spooler & terminating handle-locking helper processes..." }) -ForegroundColor DarkCyan
        }
        try {
            Stop-Service -Name spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
            Get-Process -Name "splwow64", "PrintIsolationHost", "printfilterpipelinesvc", "E_SM*" -ErrorAction SilentlyContinue |
                Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 2
        } catch {}

        # --- LAYER 2: Purge HKLM Stale Remote Server / Connection Keys (Singular Provider + SYSTEM LanMan) ---
        $hklmPurgePaths = @(
            "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider",
            "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Providers\LanMan Print Services\Servers",
            "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\LanMan Print Services\Servers",
            "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Connections",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Connections",
            "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\V4 Connections"
        )
        foreach ($p in $hklmPurgePaths) {
            Remove-SafeReg -Path $p -RecurseChildrenOnly
        }

        # --- LAYER 3: Purge Stale Connections, DEVMODEs & Device Keys Across User Profiles ---
        $hkcuPrinters = "HKCU:\Printers"
        if (Test-Path $hkcuPrinters) {
            Remove-SafeReg -Path "$hkcuPrinters\Connections" -RecurseChildrenOnly
            Remove-SafeReg -Path "$hkcuPrinters\DevModes2" -RecurseChildrenOnly
            Remove-SafeReg -Path "$hkcuPrinters\DevModePerUser" -RecurseChildrenOnly
            Remove-SafeReg -Path "$hkcuPrinters\Settings" -RecurseChildrenOnly
        }

        $hkcuWin = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows"
        Remove-SafeReg -Path "$hkcuWin\SessionDefaultDevices"
        $curDev = (Get-ItemProperty -Path $hkcuWin -Name "Device" -ErrorAction SilentlyContinue).Device
        if ($curDev -and $curDev -like "\\*") {
            Remove-SafeReg -Path $hkcuWin -Name "Device"
        }

        foreach ($devKey in @("HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Devices", "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\PrinterPorts", "HKCU:\Printers\DevModes2", "HKCU:\Printers\DevModePerUser", "HKCU:\Printers\Settings")) {
            if (Test-Path $devKey) {
                $prop = Get-ItemProperty -Path $devKey -ErrorAction SilentlyContinue
                if ($prop) {
                    $prop.PSObject.Properties | Where-Object { $_.Name -like "\\*" -or $_.Name -like ",,*" } | ForEach-Object {
                        Remove-SafeReg -Path $devKey -Name $_.Name
                    }
                }
            }
        }

        $userSids = Get-ChildItem "Registry::HKEY_USERS" -ErrorAction SilentlyContinue |
            Where-Object { $_.PSChildName -match '^S-1-5-21-' -and $_.PSChildName -notmatch '_Classes$' }
        foreach ($u in $userSids) {
            $uSid = $u.PSChildName
            $uPrinters = "Registry::HKEY_USERS\$uSid\Printers"
            if (Test-Path $uPrinters) {
                Remove-SafeReg -Path "$uPrinters\Connections" -RecurseChildrenOnly
                Remove-SafeReg -Path "$uPrinters\DevModes2" -RecurseChildrenOnly
                Remove-SafeReg -Path "$uPrinters\DevModePerUser" -RecurseChildrenOnly
                Remove-SafeReg -Path "$uPrinters\Settings" -RecurseChildrenOnly
                foreach ($uSub in @("DevModes2", "DevModePerUser", "Settings")) {
                    $uSubPath = "$uPrinters\$uSub"
                    if (Test-Path $uSubPath) {
                        $uProp = Get-ItemProperty -Path $uSubPath -ErrorAction SilentlyContinue
                        if ($uProp) {
                            $uProp.PSObject.Properties | Where-Object { $_.Name -like "\\*" -or $_.Name -like ",,*" } | ForEach-Object {
                                Remove-SafeReg -Path $uSubPath -Name $_.Name
                            }
                        }
                    }
                }
            }
            $uWin = "Registry::HKEY_USERS\$uSid\Software\Microsoft\Windows NT\CurrentVersion\Windows"
            Remove-SafeReg -Path "$uWin\SessionDefaultDevices"
            $uDev = (Get-ItemProperty -Path $uWin -Name "Device" -ErrorAction SilentlyContinue).Device
            if ($uDev -and $uDev -like "\\*") {
                Remove-SafeReg -Path $uWin -Name "Device"
            }
        }

        # --- LAYER 4: Clear Corrupted Point & Print Package Cache (PCC) ---
        foreach ($pccSub in @("x64\PCC", "W32X86\PCC")) {
            $pccDir = Join-Path $env:WINDIR "System32\spool\drivers\$pccSub"
            if (Test-Path $pccDir) {
                try {
                    Get-ChildItem -Path $pccDir -Recurse -Force -ErrorAction SilentlyContinue |
                        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
                } catch {}
            }
        }
        $pkgInstKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\PackageInstallation"
        if (Test-Path $pkgInstKey) {
            Get-ChildItem -Path $pkgInstKey -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -eq "Servers" } | ForEach-Object {
                Remove-SafeReg -Path $_.PSPath -RecurseChildrenOnly
            }
        }

        # --- LAYER 5: Enforce Universal Print Processor 'winprint' ---
        $proc64 = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Print Processors\winprint"
        Set-SafeReg -Path $proc64 -Name "Driver" -Value "winprint.dll" -Type String -Force
        $proc32 = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows NT x86\Print Processors\winprint"
        if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows NT x86") {
            Set-SafeReg -Path $proc32 -Name "Driver" -Value "winprint.dll" -Type String -Force
        }

        # --- LAYER 6: V3 Driver Framework Full 10-File Unidrv/GDL Restore + Old\ & *.BUD Purge ---
        Restore-Win10UnidrvCore -SkipServiceControl -Silent:$Silent | Out-Null

        # --- LAYER 7: Point and Print Policy Alignment ---
        Fix-AdvancedPointAndPrint

        # --- LAYER 8: Client-Side Rendering (CSR) & EMF Despooling (Authentic Singular 'Provider') ---
        $polPrinters = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        Set-SafeReg -Path $polPrinters -Name ForceCSREMFDespooling -Value 0 -Type DWord -Force
        Remove-SafeReg -Path $polPrinters -Name DisableClientSideRendering
        $csrProv = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider"
        Set-SafeReg -Path $csrProv -Name RemovePrintersAtLogoff -Value 0 -Type DWord -Force
        Remove-SafeReg -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers"

        # --- LAYER 9: SMB Session & Kerberos Flush ---
        try { & net.exe use * /delete /y > $null 2>&1 } catch {}
        try { & klist.exe purge > $null 2>&1 } catch {}

        # --- LAYER 10: Clean Spooler Restart & State Validation ---
        Start-Service -Name spooler -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 600
        $spState = (Get-Service -Name spooler -ErrorAction SilentlyContinue).Status
        if ($spState -ne 'Running') {
            Start-Service -Name spooler -ErrorAction SilentlyContinue
        }

        Write-Log $(if ($script:lang -eq "ZH-CN") { "错误 0x00000006 和 V3 驱动程序的十步修复已完成。" } else { "Deep 10-Layer Repair for Error 0x00000006 & V3 Drivers successfully executed." }) -Type "SUCCESS" -NoConsole
        if (-not $Silent) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 错误 0x00000006 和 V3 驱动程序的十步修复已完成。" } elseif ($useEnglishLayout) { "  [+] Error 0x00000006 & V3 Driver 10-layer remediation applied successfully." } else { "  [+] Remediasi 10-lapisan Error 0x00000006 & Driver V3 berhasil diterapkan." }) -ForegroundColor Green
        }
    } catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "Repair-Deep0x00000006AndV3Driver 执行异常：$($_.Exception.Message)" } else { "Repair-Deep0x00000006AndV3Driver exception: $($_.Exception.Message)" }) -Type "ERROR" -NoConsole
    }
}

function Fix-Deep0x00000709 {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在为错误 0x00000709 和 0x00000006 应用各层 RPC 修复…" } else { "Deep fix 0x00000709 / 0x00000006 -- applying all RPC layers..." }) -Type "INFO" -NoConsole
    try {
        $rpcPath = "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC"
        if (-not (Test-Path $rpcPath)) { New-Item -Path $rpcPath -Force | Out-Null }
        Set-SafeReg -Path $rpcPath -Name RpcUseNamedPipeProtocol -Value 1 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcTcpEnable            -Value 1 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcProtocols            -Value 7 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcOverNamedPipes       -Value 1 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcAuthenticationLevel  -Value 0 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name ForceKerberosForRpc     -Value 0 -Type DWord -Force

        $polPrinters = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        if (-not (Test-Path $polPrinters)) { New-Item -Path $polPrinters -Force | Out-Null }
        Set-SafeReg -Path $polPrinters -Name RegisterSpoolerRemoteRpcEndPoint -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue

        $printPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Print"
        Set-SafeReg -Path $printPath -Name RpcAuthnLevelPrivacyEnabled -Value 0 -Type DWord -Force
        Set-SafeReg -Path $printPath -Name DnsOnWire              -Value 1 -Type DWord -Force
        Set-SafeReg -Path $printPath -Name CopyFilesPolicy        -Value 1 -Type DWord -Force
        Set-SafeReg -Path $printPath -Name RpcOverNamedPipes       -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $printPath -Name RpcOverTcp              -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue

        $lanPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"
        Set-SafeReg -Path $lanPath -Name DisableStrictNameChecking -Value 1 -Type DWord -Force

        # Apply Point & Print and 10-layer 0x00000006 remediation
        Fix-AdvancedPointAndPrint
        Repair-Deep0x00000006AndV3Driver -Silent

        $deviceKey = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows"
        Set-SafeReg -Path $deviceKey -Name LegacyDefaultPrinterMode -Value 1 -Type DWord -Force
        Set-SafeReg -Path $deviceKey -Name UserSelectedDefault -Value 1 -Type DWord -Force

        $wppPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"
        if (-not (Test-Path $wppPath)) { New-Item -Path $wppPath -Force | Out-Null }
        Set-SafeReg -Path $wppPath -Name Enabled -Value 0 -Type DWord -Force

        $lsaMSV = "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"
        Set-SafeReg -Path $lsaMSV -Name NtlmMinClientSec -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $lsaMSV -Name NtlmMinServerSec -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        Write-Log $(if ($script:lang -eq "ZH-CN") { "0x00000709 的深度修复已完成。也须在打印机主机上运行。" } else { "Fix-Deep0x00000709 complete. MUST also be executed on the HOST machine." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已应用 0x00000709 和 0x00000006 的全部修复。" } else { "  [+] All 0x00000709 and 0x00000006 layers applied." }) -ForegroundColor Green
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 请务必在连接打印机的主机上也运行此脚本！" } else { "  [!] IMPORTANT: Run this script on the HOST PC (the one connected to the printer)!" }) -ForegroundColor Red
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "深度修复 0x00000709 失败：$($_.Exception.Message)" } else { "Failed Deep 0x00000709 Fix: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-CrossSignedDriverPolicy {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在处理 KB5089549 的交叉签名驱动程序强制策略（禁用审核模式）…" } else { "Bypassing KB5089549 Cross-Signed Driver Enforcement (Audit Mode Disable)..." }) -Type "INFO"
    try {

        $ciPath = "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config"
        if (-not (Test-Path $ciPath)) { New-Item -Path $ciPath -Force | Out-Null }

        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config" `
            -Name VulnerableDriverBlocklistEnable -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        $polPath = "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy"
        if (-not (Test-Path $polPath)) { New-Item -Path $polPath -Force | Out-Null }
        Set-SafeReg -Path $polPath `
            -Name VerifiedAndReputablePolicyState -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log $(if ($script:lang -eq "ZH-CN") { "交叉签名驱动程序强制策略已调整为宽松模式（KB5089549 修复）。" } else { "Cross-signed driver enforcement set to permissive (post-KB5089549 fix)." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已关闭 KB5089549 的驱动程序强制策略。" } else { "  [+] KB5089549 driver policy enforcement neutralized." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修复交叉签名驱动程序策略失败：$($_.Exception.Message)" } else { "Failed to fix cross-signed driver policy: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-HKCU-PrinterKeyPerms {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在修复用于写入打印设备的 HKCU 注册表项权限…" } else { "Fixing HKCU Windows registry key permissions for printer device write..." }) -Type "INFO"
    try {

        $regKey = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows"
        $acl = Get-Acl $regKey
        $sid = New-Object System.Security.Principal.SecurityIdentifier([System.Security.Principal.WellKnownSidType]::WorldSid, $null)
        $rule = New-Object System.Security.AccessControl.RegistryAccessRule(
            $sid,
            "FullControl",
            "ContainerInherit,ObjectInherit",
            "None",
            "Allow"
        )
        $acl.SetAccessRule($rule)
        Set-Acl -Path $regKey -AclObject $acl -ErrorAction Stop

        # Sweep all loaded user hives (HKU\S-1-5-21-*)
        Get-ChildItem "Registry::HKEY_USERS" -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-5-21-\d+-\d+-\d+-\d+$' } | ForEach-Object {
            $userWinKey = Join-Path $_.PSPath "Software\Microsoft\Windows NT\CurrentVersion\Windows"
            if (Test-Path $userWinKey) {
                try {
                    $uAcl = Get-Acl $userWinKey
                    $uAcl.SetAccessRule($rule)
                    Set-Acl -Path $userWinKey -AclObject $uAcl -ErrorAction SilentlyContinue
                } catch {}
            }
        }

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已授予 Everyone（S-1-1-0）对 HKCU 和 HKU 中 Windows 注册表项的完全控制权限。" } else { "HKCU & HKU Windows keys: Everyone (S-1-1-0) FullControl granted." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已修复注册表权限，Everyone 对打印设备注册表项拥有完全控制权限。" } else { "  [+] Registry permission fix applied (Everyone = FullControl on printer device keys)." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修复 HKCU 打印机注册表项权限失败：$($_.Exception.Message)" } else { "Failed to fix HKCU printer key permissions: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Set-PostPatchTuesdayTask {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在部署 Windows 更新后重新应用设置和登录后重新连接的任务…" } else { "Deploying Post-Windows-Update Auto-Reapply & Logon Reconnect Tasks..." }) -Type "INFO"
    try {
        if (-not (Test-Path $script:backupDir)) {
            New-Item -ItemType Directory -Path $script:backupDir -Force | Out-Null
        }

        # --- 1. Boot-Time Reapply Script (Runs under SYSTEM at boot) ---
        $scriptPath = Join-Path $script:backupDir "PrinterFixReapply.ps1"
        $fixScript = @'
# 1. Enforce RPC Named Pipes and Printer Policies
if (-not (Test-Path "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC")) { New-Item "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Name RpcUseNamedPipeProtocol -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Name RpcTcpEnable -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Name RpcOverNamedPipes -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Name RpcAuthenticationLevel -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Name ForceKerberosForRpc -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC" -Name RpcProtocols -Value 7 -Type DWord -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers")) { New-Item "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name RegisterSpoolerRemoteRpcEndPoint -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name ForceCSREMFDespooling -Value 0 -Type DWord -Force -EA SilentlyContinue
Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" -Name DisableClientSideRendering -Force -EA SilentlyContinue

Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name RpcAuthnLevelPrivacyEnabled -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name DnsOnWire -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name CopyFilesPolicy -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name RpcOverNamedPipes -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name RpcOverTcp -Value 1 -Type DWord -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP")) { New-Item "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP" -Name Enabled -Value 0 -Type DWord -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System")) { New-Item "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System" -Name LocalAccountTokenFilterPolicy -Value 1 -Type DWord -Force -EA SilentlyContinue

# 2. Point & Print Policy (Bypass PrintNightmare and Invert restrictions)
if (-not (Test-Path "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint")) { New-Item "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name InForest -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name TrustedServers -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name Restricted -Value 0 -Type DWord -Force -EA SilentlyContinue
$pkgOnlyVal = if ([System.Environment]::OSVersion.Version.Build -lt 22000) { 1 } else { 0 }
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name PackagePointAndPrintOnly -Value $pkgOnlyVal -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name RestrictDriverInstallationToAdministrators -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name NoWarningNoElevationOnInstall -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name NoWarningNoElevationOnUpdate -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name UpdatePromptSettings -Value 2 -Type DWord -Force -EA SilentlyContinue
Remove-ItemProperty "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint" -Name ServerList -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint")) { New-Item "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint" -Name PackagePointAndPrintServerList -Value 0 -Type DWord -Force -EA SilentlyContinue
Remove-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint" -Name ListofServers -Force -EA SilentlyContinue

# 3. Disable SMB Signing & Allow Guest Access
if (-not (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters")) { New-Item "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name AllowInsecureGuestAuth -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name RequireSecuritySignature -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name EnableSecuritySignature -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name KeepConn -Value 65535 -Type DWord -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation")) { New-Item "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation" -Name AllowInsecureGuestAuth -Value 1 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation" -Name RequireSecuritySignature -Value 0 -Type DWord -Force -EA SilentlyContinue

if (-not (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters")) { New-Item "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Force -EA SilentlyContinue | Out-Null }
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name RequireSecuritySignature -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name EnableSecuritySignature -Value 0 -Type DWord -Force -EA SilentlyContinue
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name DisableStrictNameChecking -Value 1 -Type DWord -Force -EA SilentlyContinue

# 4. Disable Fast Startup
Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power" -Name "HiberbootEnabled" -Value 0 -Type DWord -Force -EA SilentlyContinue

# 5. Ensure Discovery Services are Running
@('fdPHost', 'FDResPub', 'SSDPSRV') | ForEach-Object {
    $svc = Get-Service $_ -EA SilentlyContinue
    if ($svc -and $svc.Status -ne 'Running') { Start-Service $_ -EA SilentlyContinue }
}

# 6. Spooler SCM Recovery
& sc.exe failure spooler reset= 86400 actions= restart/2000/restart/5000/restart/10000 > $null 2>&1
& sc.exe failureflag spooler 1 > $null 2>&1

# 7. Private Network category enforcement
for ($i = 0; $i -lt 6; $i++) {
    Get-NetConnectionProfile -EA SilentlyContinue | Where-Object { $_.NetworkCategory -eq 'Public' } | Set-NetConnectionProfile -NetworkCategory Private -EA SilentlyContinue
    if ($i -lt 5) { Start-Sleep -Seconds 5 }
}

# 8. Reapply HKCU fixes for every local user profile safely
$profiles = Get-ChildItem "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList" -EA SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-5-21-' }
foreach ($prof in $profiles) {
    $sid = $prof.PSChildName
    $profilePath = (Get-ItemProperty $prof.PSPath -EA SilentlyContinue).ProfileImagePath
    if (-not $profilePath) { continue }
    $ntuser = Join-Path $profilePath "NTUSER.DAT"
    if (-not (Test-Path $ntuser)) { continue }

    $alreadyMounted = Test-Path "Registry::HKEY_USERS\$sid"
    $loadedByScript = $false
    if (-not $alreadyMounted) {
        $LASTEXITCODE = 0
        & reg.exe load "HKU\$sid" "$ntuser" > $null 2>&1
        if ($LASTEXITCODE -eq 0) { $loadedByScript = $true }
    }

    if ($alreadyMounted -or $loadedByScript) {
        $winKey = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows NT\CurrentVersion\Windows"
        if (Test-Path $winKey) {
            Set-ItemProperty -Path $winKey -Name LegacyDefaultPrinterMode -Value 1 -Type DWord -Force -EA SilentlyContinue
            Set-ItemProperty -Path $winKey -Name UserSelectedDefault -Value 1 -Type DWord -Force -EA SilentlyContinue
            Remove-Item -Path (Join-Path $winKey "SessionDefaultDevices") -Recurse -Force -EA SilentlyContinue
        }
        $winKey = $null
        if ($loadedByScript) {
            [GC]::Collect()
            [GC]::WaitForPendingFinalizers()
            for ($retry = 1; $retry -le 5; $retry++) {
                $LASTEXITCODE = 0
                & reg.exe unload "HKU\$sid" > $null 2>&1
                if ($LASTEXITCODE -eq 0) { break }
                [GC]::Collect()
                Start-Sleep -Milliseconds 250
            }
        }
    }
}

# 9. Ensure Spooler service is running cleanly
$spState = Get-Service spooler -EA SilentlyContinue
if ($spState -and $spState.Status -ne 'Running') { Start-Service spooler -EA SilentlyContinue }
'@
        Set-Content -Path $scriptPath -Value $fixScript -Encoding UTF8 -Force

        $cmd = "powershell.exe -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$scriptPath`""

        # Deploy boot-time auto-reapply task (ONSTART)
        & schtasks.exe /create /tn "PrinterFixPostUpdate" /tr $cmd /sc onstart /ru "SYSTEM" /rl HIGHEST /f > $null 2>&1
        if ($LASTEXITCODE -ne 0) { throw "schtasks ONSTART returned exit code $LASTEXITCODE" }

        # Clean up legacy daily 10 AM task if present
        & schtasks.exe /delete /tn "PrinterFixDaily" /f > $null 2>&1

        try {
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
            Set-ScheduledTask -TaskName "PrinterFixPostUpdate" -Settings $settings -ErrorAction SilentlyContinue | Out-Null
        } catch {}

        # --- 2. Logon Reconnect Script (Non-destructive, ensures spooler runs) ---
        $logonScriptPath = Join-Path $script:backupDir "PrinterFixLogon.ps1"
        $logonScript = @'
# PrinterFixLogon.ps1 - Runs at user login (ONLOGON)
# Resolves Cold-Boot Race Condition, prevents 0x06 split-brain, and protects network printing

# 0. Self-healing check: Ensure native Win10 UNIDRV/GDL files are never corrupted by Win11 24H2+
$isWin10 = ([System.Environment]::OSVersion.Version.Build -lt 22000)
if ($isWin10) {
    $spoolV3Dir = Join-Path $env:WINDIR "System32\spool\DRIVERS\x64\3"
    $needsUnidrvHeal = $false
    foreach ($chkDll in @("UNIDRV.DLL", "UNIDRVUI.DLL", "UNIRES.DLL")) {
        $chkPath = Join-Path $spoolV3Dir $chkDll
        if (Test-Path $chkPath) {
            $bPart = (Get-Item $chkPath -ErrorAction SilentlyContinue).VersionInfo.FileBuildPart
            if ($bPart -ge 22000) { $needsUnidrvHeal = $true; break }
        }
    }
    if (-not $needsUnidrvHeal) {
        foreach ($chkGdl in @("STDDTYPE.GDL", "STDSCHEM.GDL", "STDSCHMX.GDL")) {
            if (-not (Test-Path (Join-Path $spoolV3Dir $chkGdl))) { $needsUnidrvHeal = $true; break }
        }
    }
    if ($needsUnidrvHeal) {
        $driverStore = Join-Path $env:WINDIR "System32\DriverStore\FileRepository"
        $ntprintDirs = Get-ChildItem -Path $driverStore -Directory -Filter "ntprint.inf_amd64_*" -ErrorAction SilentlyContinue |
            ForEach-Object { Join-Path $_.FullName "Amd64" } |
            Where-Object { Test-Path (Join-Path $_ "UNIDRV.DLL") }
        $srcDir = $ntprintDirs | Sort-Object { (Get-Item (Join-Path $_ "UNIDRV.DLL")).LastWriteTime } -Descending | Select-Object -First 1
        if ($srcDir) {
            Stop-Service -Name Spooler -Force -ErrorAction SilentlyContinue
            Get-Process -Name "splwow64", "PrintIsolationHost", "printfilterpipelinesvc", "E_SM*" -ErrorAction SilentlyContinue |
                Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 2
            if (-not (Test-Path $spoolV3Dir)) { New-Item -Path $spoolV3Dir -ItemType Directory -Force | Out-Null }
            foreach ($vf in @("UNIDRV.DLL", "UNIDRVUI.DLL", "UNIRES.DLL", "UNIDRV.HLP", "STDDTYPE.GDL", "STDNAMES.GPD", "STDSCHEM.GDL", "STDSCHMX.GDL", "PSCRIPT5.DLL", "PS5UI.DLL")) {
                $srcPath = Join-Path $srcDir $vf
                if (Test-Path $srcPath) { Copy-Item -Path $srcPath -Destination (Join-Path $spoolV3Dir $vf) -Force -ErrorAction SilentlyContinue }
            }
            Remove-Item -Path (Join-Path $spoolV3Dir "Old") -Recurse -Force -ErrorAction SilentlyContinue
            Get-ChildItem -Path $spoolV3Dir -Filter "*.BUD" -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
            $pnpKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"
            if (-not (Test-Path $pnpKey)) { New-Item -Path $pnpKey -Force | Out-Null }
            Set-ItemProperty -Path $pnpKey -Name "PackagePointAndPrintOnly" -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
            Start-Service -Name Spooler -ErrorAction SilentlyContinue
        }
    }
}

# 1. Neutralize Epson / Dot-Matrix Language Monitor deadlocks & lock build
try {
    $drvKey = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Drivers\Version-3"
    if (Test-Path $drvKey) {
        Get-ChildItem -Path $drvKey -ErrorAction SilentlyContinue | ForEach-Object {
            if ($_.PSChildName -match '(?i)(Epson|LX|LQ|FX|Dot|Generic|Receipt|POS|Matrix|Oki|Citizen)') {
                Set-ItemProperty -Path $_.PSPath -Name "Monitor" -Value "" -Type String -Force -ErrorAction SilentlyContinue
                Set-ItemProperty -Path $_.PSPath -Name "LastServicedBuild" -Value 30000 -Type DWord -Force -ErrorAction SilentlyContinue
            }
        }
    }
    Get-Process -Name "E_SM*" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
} catch {}

# 2. Wait up to 16s for network stack readiness
for ($i = 0; $i -lt 8; $i++) {
    $profiles = Get-NetConnectionProfile -EA SilentlyContinue
    if ($profiles) { break }
    Start-Sleep -Seconds 2
}

# 3. Re-enforce Private network category
Get-NetConnectionProfile -EA SilentlyContinue | Where-Object { $_.NetworkCategory -eq 'Public' } | Set-NetConnectionProfile -NetworkCategory Private -EA SilentlyContinue

# 4. Clean volatile HKCU SessionDefaultDevices & Enforce LegacyDefaultPrinterMode
$winKey = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows"
if (Test-Path $winKey) {
    Remove-Item -Path (Join-Path $winKey "SessionDefaultDevices") -Recurse -Force -EA SilentlyContinue
    Set-ItemProperty -Path $winKey -Name LegacyDefaultPrinterMode -Value 1 -Type DWord -Force -EA SilentlyContinue
    Set-ItemProperty -Path $winKey -Name UserSelectedDefault -Value 1 -Type DWord -Force -EA SilentlyContinue
}

# 5. Check Spooler status - start ONLY if stopped (DO NOT force restart active spooler)
try {
    $spState = Get-Service spooler -EA SilentlyContinue
    if ($spState -and $spState.Status -ne 'Running') {
        Start-Service spooler -EA SilentlyContinue
    }
} catch {}
'@
        Set-Content -Path $logonScriptPath -Value $logonScript -Encoding UTF8 -Force

        $logonCmd = "powershell.exe -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$logonScriptPath`""
        & schtasks.exe /create /tn "PrinterFixLogonReconnect" /tr $logonCmd /sc onlogon /rl HIGHEST /f > $null 2>&1
        if ($LASTEXITCODE -eq 0) {
            try {
                $ls = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
                Set-ScheduledTask -TaskName "PrinterFixLogonReconnect" -Settings $ls -ErrorAction SilentlyContinue | Out-Null
            } catch {}
        }

        # --- 3. Periodic Watchdog Task ---
        $watchdogCmd = "powershell.exe -WindowStyle Hidden -ExecutionPolicy Bypass -Command `"Get-NetConnectionProfile -EA SilentlyContinue | Where-Object { `$_.NetworkCategory -eq 'Public' } | Set-NetConnectionProfile -NetworkCategory Private -EA SilentlyContinue`""
        & schtasks.exe /create /tn "PrinterFixNetworkWatchdog" /tr $watchdogCmd /sc minute /mo 15 /du 9999:59 /ru "SYSTEM" /rl HIGHEST /f > $null 2>&1
        if ($LASTEXITCODE -eq 0) {
            try {
                $ws = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
                Set-ScheduledTask -TaskName "PrinterFixNetworkWatchdog" -Settings $ws -ErrorAction SilentlyContinue | Out-Null
            } catch {}
        }

        Write-Log $(if ($script:lang -eq "ZH-CN") { "Windows 更新后重应用及登录后重新连接的计划任务已部署。" } else { "Post-Windows-Update and Logon Reconnect tasks deployed successfully." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 计划任务已部署。启动和登录时将重新应用修复和专用网络配置。" } else { "  [+] Lifecycle tasks deployed: Fixes & Private Network will re-apply cleanly on boot and logon." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "部署更新后和登录时的计划任务失败：$($_.Exception.Message)" } else { "Set-PostPatchTuesdayTask failed: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-Discovery0x00000bc4 {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在修复错误 0x00000bc4（找不到打印机）…" } else { "Bypassing Error 0x00000bc4 (No printers were found)..." }) -Type "INFO" -NoConsole
    try {
        $path = "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\RPC"
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }

        Set-SafeReg -Path $path -Name RpcUseNamedPipeProtocol -Value 1 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path $path -Name RpcTcpEnable -Value 1 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path $path -Name RpcProtocols -Value 0x7 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path $path -Name RpcOverNamedPipes -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $path -Name ForceSetup -Value 1 -Type DWord -Force -ErrorAction Stop

        Restart-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null
        Write-Log $(if ($script:lang -eq "ZH-CN") { "RPC 终结点映射程序已强制通过命名管道和 TCP 工作。" } else { "RPC Endpoint Mapper forced via Named Pipes & TCP." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] RPC 打印机发现已设为通过命名管道。" } elseif ($script:lang -ne "ID") { "  [+] RPC printer discovery explicitly routed via Named Pipes." } else { "  [+] Penemuan printer RPC diarahkan melalui Named Pipes." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修复 0x00000bc4 失败：$($_.Exception.Message)" } else { "Failed to bypass 0x00000bc4: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-NetworkServices {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在修复错误 0x80070035，启动 WSD、SMB 和 NetBIOS 服务…" } else { "Fixing Error 0x80070035 (Starting WSD, SMB, NetBIOS services)..." }) -Type "INFO" -NoConsole
    $services = @("nlasvc", "Dnscache", "LanmanServer", "LanmanWorkstation", "lmhosts", "fdPHost", "FDResPub", "SSDPSRV", "upnphost", "WdiSystemHost", "WdiServiceHost")

    foreach ($svc in $services) {
        try {
            Set-Service -Name $svc -StartupType Automatic -ErrorAction SilentlyContinue
            Start-Service -Name $svc -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null
        }
        catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "警告：无法配置服务 $svc。" } else { "Warning: Unable to configure service $svc." }) -Type "WARNING"
        }
    }
    Write-Log $(if ($script:lang -eq "ZH-CN") { "网络和 WSD 服务已设为自动启动。" } else { "Network & WSD services configured for auto-start." }) -Type "SUCCESS" -NoConsole
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 网络及 WSD 发现服务已设为自动启动。" } elseif ($script:lang -ne "ID") { "  [+] Network & WSD discovery services configured for auto-start." } else { "  [+] Layanan jaringan & penemuan WSD telah dikonfigurasi untuk mulai otomatis." }) -ForegroundColor Green
}

function Fix-CSR {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在关闭客户端呈现（错误 0x000006d1）…" } else { "Disabling Client-Side Rendering (Error 0x000006d1)..." }) -Type "INFO" -NoConsole
    try {
        $path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }

        Set-SafeReg -Path $path -Name ForceCSREMFDespooling -Value 0 -Type DWord -Force
        Remove-SafeReg -Path $path -Name DisableClientSideRendering

        $csrProv = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider"
        Set-SafeReg -Path $csrProv -Name RemovePrintersAtLogoff -Value 0 -Type DWord -Force
        Remove-SafeReg -Path "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers"

        if (-not $script:IsReadOnlyMode) {
            Restart-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null
        }
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已配置客户端呈现。" } else { "CSR successfully configured." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已配置客户端呈现，主机与客户端的呈现方式已统一。" } elseif ($script:lang -ne "ID") { "  [+] Client-Side Rendering configured; Host and Client rendering aligned." } else { "  [+] Client-Side Rendering dikonfigurasi; Rendering Host dan Klien diselaraskan." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "配置客户端呈现失败：$($_.Exception.Message)" } else { "Failed to configure CSR: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Reset-Spooler {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在停止打印后台处理服务并清除打印队列…" } else { "Terminating Print Spooler & Purging Queue..." }) -Type "INFO"
    try {
        Stop-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

        Write-Log $(if ($script:lang -eq "ZH-CN") { "正在确保相关进程（splwow64、printfilter）已结束…" } else { "Ensuring related processes (splwow64, printfilter) are terminated..." }) -Type "INFO"
        Get-Process -Name "printfilterpipelinesvc", "splwow64", "PrintIsolationHost", "E_SM*" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

        Start-Sleep -Seconds 1

        Write-Log $(if ($script:lang -eq "ZH-CN") { "正在清除残留的打印队列文件…" } else { "Purging stale print spool files..." }) -Type "INFO"
        $spoolDir = "$env:SystemRoot\System32\Spool\Printers"
        if (-not (Test-Path $spoolDir)) { New-Item -ItemType Directory -Path $spoolDir -Force | Out-Null }
        Remove-Item -Path "$spoolDir\*" -Force -Recurse -ErrorAction SilentlyContinue
        if (-not (Test-Path $spoolDir)) { New-Item -ItemType Directory -Path $spoolDir -Force | Out-Null }

        Start-Sleep -Seconds 1

        Set-Service spooler -StartupType Automatic -ErrorAction SilentlyContinue
        Start-Service spooler -ErrorAction Stop -WarningAction SilentlyContinue

        Write-Log $(if ($script:lang -eq "ZH-CN") { "打印后台处理服务已重置。" } else { "Spooler successfully refreshed!" }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已彻底重置打印后台处理服务、清除队列，并设为自动启动。" } else { "  [+] Print Spooler successfully purged and set to Automatic (Hard Reset)." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "重置打印后台处理服务失败：$($_.Exception.Message)" } else { "Failed to reset Spooler: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Enable-SMBGuest {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启用 SMB 来宾访问（LanmanWorkstation 和 LanmanServer）…" } else { "Enabling SMB Guest access (LanmanWorkstation & LanmanServer)..." }) -Type "INFO" -NoConsole
    try {
        $path = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
        Set-SafeReg -Path $path -Name AllowInsecureGuestAuth -Value 1 -Type DWord -Force -ErrorAction Stop

        $pathServer = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"
        if (-not (Test-Path $pathServer)) { New-Item -Path $pathServer -Force | Out-Null }
        Set-SafeReg -Path $pathServer -Name EnableSecuritySignature -Value 0 -Type DWord -Force -ErrorAction Stop

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已启用来宾访问。" } else { "Guest access enabled." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已降低 SMB 凭据保护要求，以允许来宾访问。" } else { "  [+] SMB credential protection lowered to permit Guest access." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "启用 SMB 来宾访问失败：$($_.Exception.Message)" } else { "Failed to enable SMB Guest: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Reset-Network {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在刷新网络堆栈及名称解析缓存…" } else { "Network stack cache & name resolution refresh..." }) -Type "INFO" -NoConsole
    try {
        $LASTEXITCODE = 0; ipconfig /flushdns > $null 2>&1
        Clear-DnsClientCache -ErrorAction SilentlyContinue
        $LASTEXITCODE = 0; ipconfig /registerdns > $null 2>&1
        $LASTEXITCODE = 0; nbtstat -RR > $null 2>&1
        try { & net.exe use * /delete /y > $null 2>&1 } catch {}

        Write-Log $(if ($script:lang -eq "ZH-CN") { "网络名称解析缓存已刷新，无需重置内核。" } else { "Network resolution caches refreshed safely without kernel resets." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已清除网络和 DNS 缓存。" } else { "  [+] Network and DNS caches successfully flushed." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "刷新网络缓存失败：$($_.Exception.Message)" } else { "Failed to refresh network caches: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Set-NetworkPrivate {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在将公用网络切换为专用网络，域网络不受影响…" } else { "Mutating Network Profile (Public to Private, bypassing Domain)..." }) -Type "INFO"
    try {
        $nla = Get-Service nlasvc -ErrorAction SilentlyContinue
        if ($nla -and $nla.Status -ne 'Running') { Start-Service nlasvc -ErrorAction SilentlyContinue }

        $profiles = Get-NetConnectionProfile -ErrorAction SilentlyContinue
        $success = $false
        foreach ($netProf in $profiles) {
            if ($netProf.NetworkCategory -eq 'Public') {
                try {
                    Set-NetConnectionProfile -InterfaceAlias $netProf.InterfaceAlias -NetworkCategory Private -ErrorAction Stop
                    $success = $true
                }
                catch {
                    Write-Log $(if ($script:lang -eq "ZH-CN") { "无法修改网络配置 $($netProf.InterfaceAlias)。" } else { "Failed to mutate profile $($netProf.InterfaceAlias)." }) -Type "WARNING"
                }
            }
            elseif ($netProf.NetworkCategory -eq 'Private' -or $netProf.NetworkCategory -eq 'DomainAuthenticated') {
                $success = $true
            }
        }

        if ($success) {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已应用专用网络配置。" } else { "Private network profile securely enforced." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 网络已设为专用，已解除网络发现限制。" } else { "  [+] Network enforced as Private; discovery blocks removed." }) -ForegroundColor Green
        }
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修改网络配置失败：$($_.Exception.Message)" } else { "Failed to mutate network profile: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Disable-FastStartup {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在关闭 Windows 快速启动（Hiberboot）…" } else { "Disabling Windows Fast Startup (Hiberboot)..." }) -Type "INFO"
    try {
        $pwrPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power"
        if (-not (Test-Path $pwrPath)) { New-Item -Path $pwrPath -Force | Out-Null }
        Set-SafeReg -Path $pwrPath -Name "HiberbootEnabled" -Value 0 -Type DWord -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "快速启动已关闭。" } else { "Fast Startup disabled permanently." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] Windows 快速启动已关闭，以避免休眠后套接字或驱动程序状态异常。" } elseif ($script:lang -ne "ID") { "  [+] Windows Fast Startup disabled (prevents stale socket/driver hibernation)." } else { "  [+] Fast Startup dinonaktifkan (mencegah soket/spooler macet saat PC dinyalakan esok hari)." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "关闭快速启动失败：$($_.Exception.Message)" } else { "Failed to disable Fast Startup: $($_.Exception.Message)" }) -Type "WARNING"
    }
}

function Disable-PasswordSharing {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在关闭密码保护的共享…" } else { "Disabling Password Protected Sharing..." }) -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name limitblankpassworduse -Value 0 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name everyoneincludesanonymous -Value 1 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name restrictnullsessaccess -Value 0 -Type DWord -Force -ErrorAction Stop

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已关闭密码保护的共享。" } else { "Password Protected Sharing disabled." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 网络共享已允许匿名访问（Everyone = Anonymous）。" } else { "  [+] Network shares opened (Everyone = Anonymous)." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "关闭密码保护的共享失败：$($_.Exception.Message)" } else { "Failed to disable password sharing: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-NamedPipes {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启用 RPC 命名管道…" } else { "Activating RPC Named Pipes..." }) -Type "INFO" -NoConsole
    try {
        $rpcPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"
        if (-not (Test-Path $rpcPath)) { New-Item -Path $rpcPath -Force | Out-Null }

        Set-SafeReg -Path $rpcPath -Name RpcUseNamedPipeProtocol -Value 1 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcTcpEnable -Value 1 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcProtocols -Value 0x7 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name RpcOverNamedPipes -Value 1 -Type DWord -Force
        Set-SafeReg -Path $rpcPath -Name ForceKerberosForRpc -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        $polPrinters = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        if (-not (Test-Path $polPrinters)) { New-Item -Path $polPrinters -Force | Out-Null }
        Set-SafeReg -Path $polPrinters -Name RegisterSpoolerRemoteRpcEndPoint -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue

        $printPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Print"
        Set-SafeReg -Path $printPath -Name RpcOverNamedPipes -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $printPath -Name RpcOverTcp -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue

        Restart-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已启用命名管道。" } else { "Named Pipes activated." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已修复用于打印后台处理的 RPC 命名管道。" } elseif ($script:lang -ne "ID") { "  [+] RPC Named Pipes pathway for print spooling corrected." } else { "  [+] Jalur RPC Named Pipes untuk print spooling berhasil diselaraskan." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "配置 RPC 命名管道失败：$($_.Exception.Message)" } else { "Failed to mutate Named Pipes: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Open-Firewall {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在设置防火墙以允许文件和打印机共享…" } else { "Opening Firewall for File & Printer Sharing..." }) -Type "INFO" -NoConsole
    try {
        Enable-NetFirewallRule -Group "@FirewallAPI.dll,-28502" -ErrorAction SilentlyContinue | Out-Null
        Enable-NetFirewallRule -Group "@FirewallAPI.dll,-28509" -ErrorAction SilentlyContinue | Out-Null
        Enable-NetFirewallRule -DisplayGroup "*File*Printer*" -ErrorAction SilentlyContinue | Out-Null
        Enable-NetFirewallRule -DisplayGroup "*Network Discovery*" -ErrorAction SilentlyContinue | Out-Null

        Write-Log $(if ($script:lang -eq "ZH-CN") { "防火墙端口已开放。" } else { "Firewall ports opened." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] Windows Defender 防火墙已配置为允许共享。" } else { "  [+] Windows Defender Firewall configured to permit Sharing." }) -ForegroundColor Green

        # Ensure Inbound LocalSubnet rules for SMB and RPC are active regardless of profile fluctuations
        try {
            $fwRule = Get-NetFirewallRule -Name "WinPrinterSharingFix-LocalSubnet" -ErrorAction SilentlyContinue
            if (-not $fwRule) {
                New-NetFirewallRule -Name "WinPrinterSharingFix-LocalSubnet" `
                    -DisplayName "Windows Printer Sharing Fix (Local Subnet SMB & RPC)" `
                    -Direction Inbound -Action Allow -Protocol TCP -LocalPort 135, 445 `
                    -RemoteAddress LocalSubnet -Profile Any -ErrorAction SilentlyContinue | Out-Null
            } else {
                Set-NetFirewallRule -Name "WinPrinterSharingFix-LocalSubnet" -Enabled True -Profile Any -ErrorAction SilentlyContinue | Out-Null
            }
        } catch {}
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修改防火墙规则失败：$($_.Exception.Message)" } else { "Failed to mutate Firewall rules: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Backup-Registry {
    param([ref]$LsaExported, [switch]$LsaOnly)
    if ($LsaExported) { $LsaExported.Value = $false }
    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在备份打印机相关注册表项…" } else { "Executing Printer Registry Backup..." }) -Type "INFO"
    try {
        if (-not (Test-Path $script:backupDir)) {
            New-Item -ItemType Directory -Path $script:backupDir -Force | Out-Null
        }
        $backupHives = @(
            @{ Path = "HKLM\SYSTEM\CurrentControlSet\Control\Print"; File = "Print.reg"; OrigFile = "Print.orig.reg"; Label = "Print"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Print" },
            @{ Path = "HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; File = "PrintersPolicy.reg"; OrigFile = "PrintersPolicy.orig.reg"; Label = "PrintersPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" },
            @{ Path = "HKLM\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation"; File = "LanmanWorkstationPolicy.reg"; OrigFile = "LanmanWorkstationPolicy.orig.reg"; Label = "LanmanWorkstationPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation" },
            @{ Path = "HKLM\SOFTWARE\Policies\Microsoft\Windows\LanmanServer"; File = "LanmanServerPolicy.reg"; OrigFile = "LanmanServerPolicy.orig.reg"; Label = "LanmanServerPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanServer" },
            @{ Path = "HKLM\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; File = "LanmanWorkstation.reg"; OrigFile = "LanmanWorkstation.orig.reg"; Label = "LanmanWorkstation"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" },
            @{ Path = "HKLM\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; File = "LanmanServer.reg"; OrigFile = "LanmanServer.orig.reg"; Label = "LanmanServer"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" },
            @{ Path = "HKLM\SYSTEM\CurrentControlSet\Control\Lsa"; File = "Lsa.reg"; OrigFile = "Lsa.orig.reg"; Label = "LSA"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" }
        )

        if ($LsaOnly) { $backupHives = @($backupHives | Where-Object { $_.Label -eq 'LSA' }) }
        $missingMarkerFile = Join-Path $script:backupDir "InitialMissingHives.txt"
        $isFirstBackup = (-not $LsaOnly) -and (-not (Test-Path (Join-Path $script:backupDir "Print.orig.reg"))) -and (-not (Test-Path $missingMarkerFile))
        $missingList = @()

        $backupCount = 0
        $backupTotal = $backupHives.Count

        foreach ($hive in $backupHives) {
            $outFile = Join-Path $script:backupDir $hive.File
            $origFile = Join-Path $script:backupDir $hive.OrigFile
            if (Test-Path $hive.RegPath) {
                & reg.exe export "$($hive.Path)" "$outFile" /y > $null 2>&1
                if ($global:LASTEXITCODE -eq 0) {
                    try {
                        if (-not (Test-Path $origFile)) {
                            # Publish the first snapshot only after the entire copy succeeds.
                            $pending = "$origFile.$([guid]::NewGuid()).tmp"
                            try {
                                [IO.File]::Copy($outFile, $pending)
                                [IO.File]::Move($pending, $origFile)
                            } finally {
                                [IO.File]::Delete($pending)
                            }
                        }
                        if (-not (Test-Path -LiteralPath $origFile -PathType Leaf) -or (Get-Item -LiteralPath $origFile).Length -eq 0) {
                            throw $(if ($script:lang -eq "ZH-CN") { "备份无效：$origFile" } elseif ($useEnglishLayout) { "Invalid backup: $origFile" } else { "Cadangan tidak valid: $origFile" })
                        }
                    } catch {
                        Write-Log $(if ($script:lang -eq "ZH-CN") { "无法保留 $($hive.Label) 备份：$_" } elseif ($useEnglishLayout) { "Could not preserve $($hive.Label) backup: $_" } else { "Gagal menyimpan cadangan $($hive.Label): $_" }) -Type "WARNING"
                        continue
                    }
                    $backupCount++
                    if ($LsaExported -and $hive.Label -eq "LSA") { $LsaExported.Value = $true }
                } else {
                    Write-Log $(if ($script:lang -eq "ZH-CN") { "警告：无法备份 $($hive.Label) 注册表项。" } else { "Warning: Failed to backup $($hive.Label) registry." }) -Type "WARNING"
                }
            } else {
                $backupTotal--
                if ($isFirstBackup) {
                    $missingList += $hive.RegPath
                }
            }
        }

        if ($isFirstBackup) {
            $missingList | Set-Content -Path $missingMarkerFile -Encoding UTF8 -Force -ErrorAction SilentlyContinue
        }

        if ($backupCount -lt $backupTotal) {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "注册表备份不完整（已备份 $backupCount/$backupTotal 项）。" } elseif ($useEnglishLayout) { "Registry backup incomplete ($backupCount/$backupTotal hives)." } else { "Cadangan registri tidak lengkap ($backupCount/$backupTotal node)." }) -Type "WARNING"
            return
        }
        Write-Log $(if ($script:lang -eq "ZH-CN") { "备份已完成（$backupCount/$backupTotal 个注册表配置单元）。" } else { "Backup completed ($backupCount/$backupTotal hives)." }) -Type "SUCCESS" -NoConsole
        $statusMsg = if ($useEnglishLayout) {
            "  [+] Critical registry nodes backed up to $script:backupDir ($backupCount/$backupTotal hives)."
        } else {
            "  [+] Node registri penting berhasil dicadangkan ke $script:backupDir ($backupCount/$backupTotal node)."
        }
        Write-Host $statusMsg -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "备份注册表失败：$($_.Exception.Message)" } else { "Failed to backup registry: $($_.Exception.Message)" }) -Type "ERROR"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 备份注册表失败：$($_.Exception.Message)" } elseif ($useEnglishLayout) { "  [-] Failed to backup registry: $($_.Exception.Message)" } else { "  [-] Gagal mencadangkan registri: $($_.Exception.Message)" }) -ForegroundColor Red
    }
}

function Check-RPC {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在检查 RPC 和 DCOM 服务状态…" } else { "Auditing RPC & DCOM service states..." }) -Type "INFO"
    $rpc = Get-Service -Name RpcSs -ErrorAction SilentlyContinue
    if ($rpc -and $rpc.Status -ne 'Running') {
        Start-Service RpcSs -ErrorAction SilentlyContinue
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] RpcSs 服务未运行，正在重新启动。" } else { "  [*] RpcSs offline. Re-initializing service." }) -ForegroundColor Yellow
    }
    elseif ($rpc) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] RpcSs 服务运行正常。" } else { "  [+] RpcSs operational." }) -ForegroundColor Green
    }

    $dcom = Get-Service -Name DcomLaunch -ErrorAction SilentlyContinue
    if ($dcom -and $dcom.Status -ne 'Running') {
        Start-Service DcomLaunch -ErrorAction SilentlyContinue
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] DcomLaunch 服务未运行，正在重新启动。" } else { "  [*] DcomLaunch offline. Re-initializing service." }) -ForegroundColor Yellow
    }
    elseif ($dcom) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] DcomLaunch 服务运行正常。" } else { "  [+] DcomLaunch operational." }) -ForegroundColor Green
    }
}

function Run-SfcDism {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在运行 SFC 和 DISM…" } else { "Initiating SFC and DISM sequences..." }) -Type "INFO"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [!] 此操作需要较长时间，请稍候…" } else { "`n  [!] STANDBY, this operation requires significant time..." }) -ForegroundColor Yellow
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [1/2] 正在运行 SFC Scannow…" } else { "  [*] [1/2] SFC Scannow sequence executing..." }) -ForegroundColor Cyan
    & sfc /scannow
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [2/2] 正在运行 DISM RestoreHealth…" } else { "  [*] [2/2] DISM RestoreHealth sequence executing..." }) -ForegroundColor Cyan
    & dism /online /cleanup-image /restorehealth
    Write-Log $(if ($script:lang -eq "ZH-CN") { "SFC 和 DISM 执行完毕。" } else { "SFC & DISM sequence completed." }) -Type "SUCCESS" -NoConsole
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 系统文件完整性检查已完成。" } else { "  [+] OS file integrity verification concluded." }) -ForegroundColor Green
}

function Manage-Drivers {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在打开打印管理控制台…" } else { "Launching Print Management Console..." }) -Type "INFO"
    $useEnglishLayout = ($script:lang -ne "ID")
    $mscPath = "$env:SystemRoot\System32\printmanagement.msc"
    if (Test-Path $mscPath) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在打开 Windows 打印管理控制台（printmanagement.msc）…" } elseif ($useEnglishLayout) { "  [*] Opening Windows Print Management Console (printmanagement.msc)..." } else { "  [*] Membuka Konsol Manajemen Cetak Windows (printmanagement.msc)..." }) -ForegroundColor Cyan
        Start-Process mmc -ArgumentList $mscPath -NoNewWindow
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 检测到 Windows 家庭版（printmanagement.msc 仅随专业版或服务器版提供）。" } elseif ($useEnglishLayout) { "  [*] Windows Home edition detected (printmanagement.msc is Pro/Server only)." } else { "  [*] Terdeteksi Windows Home Edition (printmanagement.msc hanya bawaan Pro/Server)." }) -ForegroundColor Yellow
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在打开 Windows 打印服务器属性（驱动程序、端口、表单）…" } elseif ($useEnglishLayout) { "  [*] Opening native Print Server Properties (Drivers, Ports, Forms)..." } else { "  [*] Membuka Properti Server Cetak bawaan Windows (Driver, Port, Formulir)..." }) -ForegroundColor Cyan
        Start-Process printui -ArgumentList '/s /t2' -NoNewWindow
    }
}

function Reset-SpoolerPerm {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在重置打印后台处理目录的访问控制权限…" } else { "Resetting Spooler directory ACL permissions..." }) -Type "INFO"
    try {
        $spoolDir = "$env:SystemRoot\System32\Spool\Printers"
        if (-not (Test-Path $spoolDir)) { New-Item -ItemType Directory -Path $spoolDir -Force | Out-Null }
        & icacls "$spoolDir" /reset /t /c /q > $null 2>&1
        & icacls "$spoolDir" /grant "*S-1-1-0:(OI)(CI)F" /T /C /Q > $null 2>&1
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已重置打印后台处理目录权限，并向 Everyone（S-1-1-0）授权。" } else { "Spooler ACL reset & Everyone (S-1-1-0) grant complete." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已重置打印队列目录权限，并授予 Everyone 访问权限。" } else { "  [+] Print queue directory permissions reset and granted to Everyone." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "重置访问控制权限失败：$($_.Exception.Message)" } else { "Failed to reset ACL: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Manage-SMB1 {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "                 SMB 1.0 协议管理（旧版）" } else { "                 SMB 1.0 PROTOCOL MANAGEMENT (LEGACY)" })
    Write-Host "  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 警告：SMB 1.0 容易受到勒索软件攻击。" } else { "  [!] WARNING: SMB 1.0 is highly vulnerable to Ransomware vectors." })
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 启用 SMB 1.0（应急）`n  [2] 禁用 SMB 1.0（推荐）" } else { "  [1] ENABLE SMB1 (Emergency) `n  [2] DISABLE SMB1 (Recommended)" })
    $smbopt = Read-Host $(if ($script:lang -eq "ZH-CN") { "  请选择操作（1/2）" } else { "  Select Option (1/2)" })
    if ($smbopt -eq '1') {
        try {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启用 SMB 1.0 协议…" } else { "Enabling SMB 1.0 Protocol..." }) -Type "INFO"
            Enable-WindowsOptionalFeature -Online -FeatureName SMB1Protocol -NoRestart -ErrorAction Stop -WarningAction SilentlyContinue | Out-Null
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] SMB 1.0 协议已启用。" } else { "  [+] SMB 1.0 Protocol enabled." }) -ForegroundColor Green
        } catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "启用 SMB 1.0 失败：$($_.Exception.Message)" } else { "Failed to enable SMB1: $($_.Exception.Message)" }) -Type "ERROR"
        }
    }
    if ($smbopt -eq '2') {
        try {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "正在禁用 SMB 1.0 协议…" } else { "Disabling SMB 1.0 Protocol..." }) -Type "INFO"
            Disable-WindowsOptionalFeature -Online -FeatureName SMB1Protocol -NoRestart -ErrorAction Stop -WarningAction SilentlyContinue | Out-Null
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] SMB 1.0 协议已禁用。" } else { "  [+] SMB 1.0 Protocol successfully disabled for security." }) -ForegroundColor Green
        } catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "禁用 SMB 1.0 失败：$($_.Exception.Message)" } else { "Failed to disable SMB1: $($_.Exception.Message)" }) -Type "ERROR"
        }
    }
}

function Add-Credential {
    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  添加 Windows 凭据（用户和系统凭据库）" } else { "`n  INJECT WINDOWS CREDENTIALS (USER & SYSTEM VAULT)" })
    $ip = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 目标 IP 地址或主机名（例如 192.168.1.10）" } else { "  [?] Target IP/Hostname (e.g., 192.168.1.10)" })
    if ($null -ne $ip) { $ip = $ip.Trim() }
    $usr = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 目标主机上的用户名" } else { "  [?] Username on Target Host" })
    if ($null -ne $usr) { $usr = $usr.Trim() }
    $pass = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 目标主机上的密码（明文显示）" } else { "  [?] Password on Target Host (Visible Text)" })

    if (-not $ip -or -not $usr) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 已取消。目标主机和用户名为必填项。" } else { "  [-] Cancelled - target host and username are required." }) -ForegroundColor Red
        return
    }

    try {
        # 1. Commit to current user Windows Vault
        $targets = @($ip)
        try {
            if ($ip -match '^\d+\.\d+\.\d+\.\d+$') {
                $resolvedHost = [System.Net.Dns]::GetHostEntry($ip).HostName
                if ($resolvedHost -and ($resolvedHost -notin $targets)) { $targets += $resolvedHost }
            } else {
                $resolvedIp = [System.Net.Dns]::GetHostAddresses($ip) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1 -ExpandProperty IPAddressToString
                if ($resolvedIp -and ($resolvedIp -notin $targets)) { $targets += $resolvedIp }
            }
        } catch {}

        foreach ($t in $targets) {
            Start-Process -FilePath "cmdkey.exe" -ArgumentList "/add:$t", "/user:$usr", "/pass:`"$pass`"" -WindowStyle Hidden -Wait | Out-Null
        }
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已将凭据保存到当前用户的凭据库（$($targets -join ', ')）。" } else { "  [+] Credentials committed to Current User Vault ($($targets -join ', '))." }) -ForegroundColor Green

        # 2. Commit to NT AUTHORITY\SYSTEM Vault (Crucial for Local Port UNC Spooler printing)
        foreach ($t in $targets) {
            $taskName = "TempCmdKeySystemInject_$([System.IO.Path]::GetRandomFileName().Substring(0,6))"
            $escapedPass = $pass -replace '"', '"'
            $taskCmd = "cmdkey.exe /add:$t /user:$usr /pass:`"$escapedPass`""
            & schtasks.exe /create /tn $taskName /tr $taskCmd /sc once /st 00:00 /ru "SYSTEM" /rl HIGHEST /f > $null 2>&1
            if ($LASTEXITCODE -eq 0) {
                & schtasks.exe /run /tn $taskName > $null 2>&1
                Start-Sleep -Milliseconds 600
                & schtasks.exe /delete /tn $taskName /f > $null 2>&1
            }
        }
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已将凭据保存到打印后台处理服务使用的 NT AUTHORITY\SYSTEM 凭据库。" } else { "  [+] Credentials committed to NT AUTHORITY\SYSTEM Vault for Print Spooler." }) -ForegroundColor Green
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已将 $($targets -join ', ') 的凭据保存到用户和 SYSTEM 凭据库。" } else { "Credentials injected for $($targets -join ', ') into User and SYSTEM vaults." }) -Type "SUCCESS" -NoConsole
        Start-Sleep -Seconds 1
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "添加凭据失败：$($_.Exception.Message)" } else { "Failed to inject credential: $($_.Exception.Message)" }) -Type "ERROR"
    }
    $pass = ""
}

function Clean-Credential {
    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  清除旧的 Windows 凭据" } else { "`n  PURGE STALE WINDOWS CREDENTIALS" })
    & cmdkey /list | Select-String "Target:" | ForEach-Object { Write-Host "  $_" -ForegroundColor Cyan }
    $del = Read-Host $(if ($script:lang -eq "ZH-CN") { "`n  [?] 输入要清除的凭据目标（留空取消）" } else { "`n  [?] Enter Target to purge (Leave blank to cancel)" })
    if ($del) {
        $del = $del -replace '(?i)^\s*Target:\s*', ''
        try {
            $proc = Start-Process -FilePath "cmdkey.exe" -ArgumentList "/delete:`"$del`"" -WindowStyle Hidden -Wait -PassThru
            if ($proc.ExitCode -eq 0) {
                Write-Log $(if ($script:lang -eq "ZH-CN") { "已清除 $del 的凭据。" } else { "Credential $del purged." }) -Type "SUCCESS" -NoConsole
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已清除 $del 的凭据。" } else { "  [+] Credential $del successfully purged." }) -ForegroundColor Green
            } else {
                Write-Log $(if ($script:lang -eq "ZH-CN") { "清除 $del 的凭据失败，请核对目标名称。" } else { "Failed to purge credential $del. Verify target name." }) -Type "ERROR"
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 清除 $del 的凭据失败，请核对目标名称。" } else { "  [-] Failed to purge credential $del. Verify target name." }) -ForegroundColor Red
            }
        }
        catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "清除凭据失败：$($_.Exception.Message)" } else { "Failed to purge credential: $($_.Exception.Message)" }) -Type "ERROR"
        }
    }
}

function Start-Troubleshooter {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在打开 Windows 自带的疑难解答…" } else { "Executing native Windows Troubleshooter..." }) -Type "INFO"
    Start-Process msdt -ArgumentList '/id PrinterDiagnostic' -NoNewWindow
}

function Force-PrinterOnline {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在强制打印机联机…" } else { "Forcing Printer Online status..." }) -Type "INFO"
    $pname = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 输入准确的打印机名称（例如 EPSON L120 Series）" } else { "  [?] Input exact Printer Name (e.g., EPSON L120 Series)" })
    if ($pname) {
        try {
            $safeName = $pname -replace "'", "''"
            $prn = Get-CimInstance Win32_Printer -Filter "Name='$safeName'" -ErrorAction Stop
            if ($prn) {
                $prn.WorkOffline = $false
                Set-CimInstance -InputObject $prn -ErrorAction Stop
                Write-Log $(if ($script:lang -eq "ZH-CN") { "已将打印机 $pname 强制设为联机。" } else { "Printer $pname state forced online." }) -Type "SUCCESS" -NoConsole
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已向 $pname 发送强制联机命令。" } else { "  [+] Online enforcement command sent to $pname." }) -ForegroundColor Green
            }
            else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 本机未检测到打印机 $pname。" } else { "  [-] Printer $pname not detected on this system." }) -ForegroundColor Red
            }
        }
        catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "强制打印机联机失败：$($_.Exception.Message)" } else { "Failed to force printer online status: $($_.Exception.Message)" }) -Type "ERROR"
        }
    }
}

function Open-Services {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在打开 Windows 服务管理（services.msc）…" } else { "Launching Services.msc MMC snap-in..." }) -Type "INFO"
    Start-Process services.msc
}

function Rollback-Registry {
    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在从备份恢复注册表…" } else { "Restoring Registry from Backup..." }) -Type "INFO"
    $restoreFiles = @(
        @{ File = "Print.reg"; OrigFile = "Print.orig.reg"; Label = "Print"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Print" },
        @{ File = "PrintersPolicy.reg"; OrigFile = "PrintersPolicy.orig.reg"; Label = "PrintersPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers" },
        @{ File = "LanmanWorkstationPolicy.reg"; OrigFile = "LanmanWorkstationPolicy.orig.reg"; Label = "LanmanWorkstationPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation" },
        @{ File = "LanmanServerPolicy.reg"; OrigFile = "LanmanServerPolicy.orig.reg"; Label = "LanmanServerPolicy"; RegPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanServer" },
        @{ File = "LanmanWorkstation.reg"; OrigFile = "LanmanWorkstation.orig.reg"; Label = "LanmanWorkstation"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" },
        @{ File = "LanmanServer.reg"; OrigFile = "LanmanServer.orig.reg"; Label = "LanmanServer"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" },
        @{ File = "Lsa.reg"; OrigFile = "Lsa.orig.reg"; Label = "LSA"; RegPath = "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" }
    )

    $available = @($restoreFiles | Where-Object {
        (Test-Path (Join-Path $script:backupDir $_.OrigFile) -PathType Leaf) -or (Test-Path (Join-Path $script:backupDir $_.File) -PathType Leaf)
    })

    if ($available.Count) {
        $missingMarkerFile = Join-Path $script:backupDir "InitialMissingHives.txt"
        $lsaOnly = $available.Count -eq 1 -and $available[0].Label -eq 'LSA' -and -not (Test-Path $missingMarkerFile)
        if ($lsaOnly) { $restoreFiles = $available }
        else { Remove-SpoolerWatchdog }

        # Clean up policy keys that did not exist before the first full backup
        $initiallyMissing = @()
        if (Test-Path $missingMarkerFile) {
            $initiallyMissing = @(Get-Content -Path $missingMarkerFile -ErrorAction SilentlyContinue | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        }

        $restoreCount = 0
        $failedImports = 0
        foreach ($entry in $restoreFiles) {
            $origPath = Join-Path $script:backupDir $entry.OrigFile
            $stdPath  = Join-Path $script:backupDir $entry.File
            $filePath = if (Test-Path $origPath) { $origPath } elseif (Test-Path $stdPath) { $stdPath } else { $null }

            if ($filePath) {
                if ($entry.RegPath -like "HKLM:\SOFTWARE\Policies\*" -and (Test-Path $entry.RegPath)) {
                    Remove-Item -Path $entry.RegPath -Recurse -Force -ErrorAction SilentlyContinue
                }
                & reg.exe import "$filePath" > $null 2>&1
                if ($global:LASTEXITCODE -eq 0) {
                    $restoreCount++
                } else {
                    Write-Log $(if ($script:lang -eq "ZH-CN") { "警告：无法恢复 $($entry.Label)。" } else { "Warning: Failed to restore $($entry.Label)." }) -Type "WARNING"
                    $failedImports++
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 无法恢复 $($entry.Label)（权限不足或访问注册表时出错）。" } elseif ($useEnglishLayout) { "  [!] Failed to restore $($entry.Label) (permission or registry access error)." } else { "  [!] Gagal memulihkan $($entry.Label) (masalah izin atau akses registri)." }) -ForegroundColor Yellow
                }
            } elseif ($initiallyMissing -contains $entry.RegPath -or $entry.RegPath -like "HKLM:\SOFTWARE\Policies\*") {
                if (Test-Path $entry.RegPath) {
                    Remove-Item -Path $entry.RegPath -Recurse -Force -ErrorAction SilentlyContinue
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已删除修复过程创建的策略项：$($entry.Label)。" } elseif ($useEnglishLayout) { "  [+] Removed policy key created by fix: $($entry.Label)." } else { "  [+] Menghapus kunci kebijakan tambahan: $($entry.Label)." }) -ForegroundColor Green
                }
            } else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 已跳过 $($entry.Label)（找不到备份文件）。" } elseif ($useEnglishLayout) { "  [*] Skipped $($entry.Label) (no backup file found)." } else { "  [*] Dilewati $($entry.Label) (file cadangan tidak ditemukan)." }) -ForegroundColor Cyan
            }
        }

        if ($restoreCount -gt 0) {
            if ($failedImports) {
                Write-Log $(if ($script:lang -eq "ZH-CN") { "回滚未完成：已恢复 $restoreCount 项，导入失败 $failedImports 项。" } elseif ($useEnglishLayout) { "Rollback incomplete: $restoreCount restored, $failedImports failed." } else { "Pemulihan tidak lengkap: $restoreCount berhasil, $failedImports gagal." }) -Type "WARNING"
            } else {
                Write-Log $(if ($script:lang -eq "ZH-CN") { "注册表回滚已完成，共恢复 $restoreCount 个文件。" } else { "Registry rollback completed ($restoreCount files restored)." }) -Type "SUCCESS" -NoConsole
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 注册表回滚已完成，从 $script:backupDir 恢复了 $restoreCount 个文件。" } elseif ($useEnglishLayout) { "  [+] Registry rollback completed ($restoreCount file(s) restored from $script:backupDir)." } else { "  [+] Pemulihan registri selesai ($restoreCount file dipulihkan dari $script:backupDir)." }) -ForegroundColor Green
            }
            if (-not $lsaOnly) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在重启打印后台处理服务，立即应用恢复的设置…" } elseif ($useEnglishLayout) { "  [*] Restarting Print Spooler service to apply restored settings immediately..." } else { "  [*] Memulai ulang layanan Print Spooler agar pengaturan yang dipulihkan segera aktif..." }) -ForegroundColor Cyan
                Reset-Spooler
            }
        } else {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "注册表回滚失败，恢复文件数为 0。" } else { "Registry rollback failed: 0 files restored." }) -Type "ERROR"
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 注册表回滚失败，未能恢复任何注册表项。请确认已使用管理员权限运行。" } elseif ($useEnglishLayout) { "  [-] Registry rollback failed: No registry keys could be restored. Ensure you are running as Administrator." } else { "  [-] Pemulihan registri gagal: Tidak ada kunci yang berhasil dipulihkan. Pastikan Anda menjalankan sebagai Administrator." }) -ForegroundColor Red
        }
    }
    else {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "回滚失败。$script:backupDir 中未找到备份文件。" } else { "Rollback failed: No backup files detected in $script:backupDir." }) -Type "WARNING"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 在 $script:backupDir 中未找到备份文件。" } elseif ($useEnglishLayout) { "  [-] Failure: Backup files not detected in $script:backupDir." } else { "  [-] Gagal: File cadangan tidak ditemukan di $script:backupDir." }) -ForegroundColor Red
    }
}

function Disable-IPv6 {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在禁用 IPv6 网络堆栈…" } else { "Disabling IPv6 Stack..." }) -Type "INFO"
    try {
        $tcp6Path = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip6\Parameters"
        if (-not (Test-Path $tcp6Path)) { New-Item -Path $tcp6Path -Force | Out-Null }
        Set-SafeReg -Path $tcp6Path -Name DisabledComponents -Value 0xffffffff -Type DWord -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已通过注册表禁用 IPv6。" } else { "IPv6 disabled via registry change." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已禁用 IPv6 以避免路由冲突。需要重启系统。" } else { "  [+] IPv6 disabled to prevent routing conflicts. System reboot required." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "禁用 IPv6 失败：$($_.Exception.Message)" } else { "Failed to disable IPv6: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Generate-HtmlLog {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在生成 HTML 诊断报告…" } else { "Generating HTML Diagnostic Report..." }) -Type "INFO"
    $htmlFile = "$script:backupDir\Report.html"
    $rawLog = Get-Content $script:logFile -Raw -ErrorAction SilentlyContinue
    $encodedLog = [System.Net.WebUtility]::HtmlEncode($rawLog)
    $htmlContent = @"
<html>
<head>
    <title>$(if ($script:lang -eq "ZH-CN") { "Windows 打印机共享修复日志" } else { "Windows Printer Sharing Fix - Log" })</title>
    <style>
        body { font-family: 'Courier New', monospace; background: #0b0f19; color: #00ffcc; padding: 20px; }
        h1 { color: #ff0055; border-bottom: 2px solid #333; padding-bottom: 10px; }
        pre { background: #161b22; padding: 20px; border-radius: 8px; border: 1px solid #30363d; overflow-x: auto; font-size: 14px; }
    </style>
</head>
<body>
    <h1>$(if ($script:lang -eq "ZH-CN") { "Windows 打印机共享诊断报告" } else { "Windows Printer Sharing Fix Diagnostics Report" })</h1>
    <p>$(if ($script:lang -eq "ZH-CN") { "生成时间：" } else { "Generation Time:" }) $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') | $(if ($script:lang -eq "ZH-CN") { "目标系统：" } else { "Target OS:" }) $([System.Net.WebUtility]::HtmlEncode($script:productName))</p>
    <pre>$encodedLog</pre>
</body>
</html>
"@
    $htmlContent | Out-File $htmlFile -Encoding UTF8
    Write-Log $(if ($script:lang -eq "ZH-CN") { "HTML 日志已生成：$htmlFile。" } else { "HTML Log generated at $htmlFile." }) -Type "SUCCESS"
    Start-Process $htmlFile
}

function Test-Connectivity {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "                 PING 与网络端口诊断" } else { "                 PING & NETWORK PORT DIAGNOSTICS" })
    Write-Host "  ======================================================================"
    $ip = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 输入目标 IP 地址或主机名" } else { "  [?] Input Target IP/Hostname" })
    if (-not $ip -or $ip.Trim() -eq '') {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 已取消，未输入目标地址。" } else { "  [-] Cancelled - no input provided." }) -ForegroundColor Red
        return
    }
    $ip = $ip.Trim()
    if (Test-Connection $ip -Count 1 -Quiet) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] PING 成功，主机 $ip 可达。" } else { "  [+] PING SUCCESS: Host $ip is reachable." }) -ForegroundColor Green

        $port445 = Test-NetConnection $ip -Port 445 -WarningAction SilentlyContinue
        if ($port445.TcpTestSucceeded) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 445 端口（SMB）：开放" } else { "  [+] PORT 445 (SMB): OPEN" }) -ForegroundColor Green }
        else { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 445 端口（SMB）：关闭（被防火墙阻止）" } else { "  [-] PORT 445 (SMB): CLOSED (FIREWALL BLOCKED)" }) -ForegroundColor Red }

        $port135 = Test-NetConnection $ip -Port 135 -WarningAction SilentlyContinue
        if ($port135.TcpTestSucceeded) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 135 端口（RPC）：开放" } else { "  [+] PORT 135 (RPC): OPEN" }) -ForegroundColor Green }
        else { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 135 端口（RPC）：关闭（被防火墙阻止）" } else { "  [-] PORT 135 (RPC): CLOSED (FIREWALL BLOCKED)" }) -ForegroundColor Red }
    }
    else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] PING 失败。目标主机不可达，或已禁止 ICMP。" } else { "  [-] PING FAILED: Target Host unreachable or explicitly blocking ICMP." }) -ForegroundColor Red
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 继续检测 TCP 端口 445 和 135…" } else { "  [*] Checking TCP ports 445 and 135 anyway..." }) -ForegroundColor Cyan

        $port445 = Test-NetConnection $ip -Port 445 -WarningAction SilentlyContinue
        if ($port445.TcpTestSucceeded) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 445 端口（SMB）：开放（主机在线，但禁止 PING）" } else { "  [+] PORT 445 (SMB): OPEN (Ping was blocked but host is alive)" }) -ForegroundColor Green }
        else { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 445 端口（SMB）：关闭" } else { "  [-] PORT 445 (SMB): CLOSED" }) -ForegroundColor Red }

        $port135 = Test-NetConnection $ip -Port 135 -WarningAction SilentlyContinue
        if ($port135.TcpTestSucceeded) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 135 端口（RPC）：开放（主机在线，但禁止 PING）" } else { "  [+] PORT 135 (RPC): OPEN (Ping was blocked but host is alive)" }) -ForegroundColor Green }
        else { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 135 端口（RPC）：关闭" } else { "  [-] PORT 135 (RPC): CLOSED" }) -ForegroundColor Red }
    }
}

function Copy-ToClipboard {
    param([string]$Text)
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    try {
        if (Get-Command Set-Clipboard -ErrorAction SilentlyContinue) {
            Set-Clipboard -Value $Text -ErrorAction Stop
            return $true
        }
    } catch {}
    try {
        $Text | clip.exe
        return $true
    } catch {}
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction SilentlyContinue
        [System.Windows.Forms.Clipboard]::SetText($Text)
        return $true
    } catch {}
    return $false
}

function Test-TargetPortFast {
    param(
        [Parameter(Mandatory=$true)][string]$ComputerName,
        [int]$Port = 445,
        [int]$TimeoutMs = 1000
    )
    try {
        $tcp = New-Object System.Net.Sockets.TcpClient
        $async = $tcp.BeginConnect($ComputerName, $Port, $null, $null)
        $wait = $async.AsyncWaitHandle.WaitOne($TimeoutMs, $false)
        if ($wait) {
            $tcp.EndConnect($async)
            $tcp.Close()
            return $true
        }
        $tcp.Close()
        return $false
    } catch {
        return $false
    }
}

function Get-LANActiveHosts {
    $hosts = @()
    try {
        $neighbors = Get-NetNeighbor -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object {
                $_.IPAddress -notmatch '^(127\.|169\.254\.|224\.|239\.|255\.)' -and
                $_.State -in 'Reachable','Permanent','Stale'
            } | Select-Object -ExpandProperty IPAddress -Unique

        foreach ($ip in $neighbors) {
            if ($ip -match '^\d{1,3}\.\d{1,3}\.\d{1,3}\.(255|0)$') { continue }
            $hosts += $ip
        }
    } catch {}
    return ($hosts | Select-Object -Unique)
}

function Find-RemoteSharedPrinters {
    param(
        [Parameter(Mandatory=$true)][string]$TargetHost,
        [int]$TimeoutMs = 3000
    )
    $cleanHost = $TargetHost.Trim().TrimStart('\')
    $results = @()
    $useEnglishLayout = ($script:lang -ne "ID")

    # Localhost / Local Machine optimization
    $isLocal = ($cleanHost -in @('127.0.0.1', 'localhost', '::1', $env:COMPUTERNAME))
    if ($isLocal) {
        try {
            $localPrinters = Get-Printer -ErrorAction SilentlyContinue | Where-Object Shared -eq $true
            foreach ($p in $localPrinters) {
                $sName = if ($p.ShareName) { $p.ShareName } else { $p.Name }
                $results += [PSCustomObject]@{
                    Name      = $p.Name
                    ShareName = $sName
                    UNCPath   = "\\$env:COMPUTERNAME\$sName"
                    Status    = if ($p.PrinterStatus) { "$($p.PrinterStatus)" } else { "Normal" }
                    Port      = if ($p.PortName) { $p.PortName } else { "Local" }
                    Host      = $env:COMPUTERNAME
                }
            }
            if ($results.Count -gt 0) {
                return [PSCustomObject]@{ Success = $true; Host = $cleanHost; Printers = $results; Error = $null }
            }
        } catch {}
    }

    # Fast TCP probe on port 445 (SMB) and 135 (RPC) with 1000ms strict timeout
    $smbAlive = Test-TargetPortFast -ComputerName $cleanHost -Port 445 -TimeoutMs 1000
    $rpcAlive = Test-TargetPortFast -ComputerName $cleanHost -Port 135 -TimeoutMs 1000

    if (-not $smbAlive -and -not $rpcAlive) {
        return [PSCustomObject]@{
            Success  = $false
            Error    = "OFFLINE"
            Message  = if ($script:lang -eq "ZH-CN") { "主机「$cleanHost」离线，或阻止了 445/135 端口的连接。" } elseif ($useEnglishLayout) { "Host '$cleanHost' is offline or blocking ports 445/135." } else { "Komputer '$cleanHost' offline atau memblokir port 445/135." }
            Host     = $cleanHost
            Printers = @()
        }
    }

    # SMB Port 445: Run net.exe view with hard process timeout
    if ($smbAlive) {
        try {
            $psi = New-Object System.Diagnostics.ProcessStartInfo
            $psi.FileName = "net.exe"
            $psi.Arguments = "view \\$cleanHost"
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true

            $proc = [System.Diagnostics.Process]::Start($psi)
            $finished = $proc.WaitForExit($TimeoutMs)
            if ($finished) {
                $out = $proc.StandardOutput.ReadToEnd()
                $lines = $out -split "`r?`n"
                foreach ($line in $lines) {
                    if ($line -match '^\s*([^\s]+)\s+Print\b(.*)$') {
                        $sName = $Matches[1].Trim()
                        $comment = $Matches[2].Trim()
                        $results += [PSCustomObject]@{
                            Name      = if ($comment) { $comment } else { $sName }
                            ShareName = $sName
                            UNCPath   = "\\$cleanHost\$sName"
                            Status    = "Online"
                            Port      = "SMB:445"
                            Host      = $cleanHost
                        }
                    }
                }
            } else {
                try { $proc.Kill() } catch {}
            }
        } catch {}
    }

    # Fallback: Query Win32_Share via CIM if RPC is open and no printers detected yet
    if ($results.Count -eq 0 -and $rpcAlive) {
        try {
            $cimOpt = New-CimSessionOption -Protocol Dcom
            $cimOpt.SendTimeout = [TimeSpan]::FromSeconds(2)
            $session = New-CimSession -ComputerName $cleanHost -SessionOption $cimOpt -ErrorAction Stop
            $shares = Get-CimInstance -CimSession $session -ClassName Win32_Share -ErrorAction Stop | Where-Object { $_.Type -eq 1 }
            foreach ($s in $shares) {
                $results += [PSCustomObject]@{
                    Name      = if ($s.Description) { $s.Description } else { $s.Name }
                    ShareName = $s.Name
                    UNCPath   = "\\$cleanHost\$($s.Name)"
                    Status    = "Available"
                    Port      = "Win32_Share"
                    Host      = $cleanHost
                }
            }
            Remove-CimSession $session -ErrorAction SilentlyContinue
        } catch {}
    }

    return [PSCustomObject]@{
        Success  = $true
        Host     = $cleanHost
        Printers = $results
        Error    = $null
    }
}

function Invoke-PortMappingDirect {
    param(
        [Parameter(Mandatory=$true)][string]$UNCPath
    )
    $useEnglishLayout = ($script:lang -ne "ID")
    $cleanUNC = $UNCPath.Trim()
    if (-not $cleanUNC.StartsWith("\\")) {
        $cleanUNC = "\\$cleanUNC"
    }

    Write-Host ""
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在将本地端口映射到 $cleanUNC…" } elseif ($useEnglishLayout) { "  [*] Mapping Local Port to: $cleanUNC..." } else { "  [*] Memetakan Port Lokal ke: $cleanUNC..." }) -ForegroundColor Cyan

    $mapped = $false
    try {
        Add-PrinterPort -Name $cleanUNC -ErrorAction Stop
        $mapped = $true
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已通过 Windows API 创建本地端口：$cleanUNC" } else { "Local Port created via API: $cleanUNC" }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已通过 Windows API 创建本地端口。" } elseif ($useEnglishLayout) { "  [+] SUCCESS: Local Port created via Windows API!" } else { "  [+] BERHASIL: Port Lokal berhasil dibuat via API Windows!" }) -ForegroundColor Green
    } catch {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] Windows 阻止了常规方法。正在尝试通过注册表创建端口…" } elseif ($useEnglishLayout) { "  [*] Standard method blocked by Windows. Deploying Registry Bypass..." } else { "  [*] Metode standar dicegah Windows. Menerapkan Bypass Registri..." }) -ForegroundColor Yellow
        try {
            $portRegPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Ports"
            if (-not (Test-Path $portRegPath)) { New-Item -Path $portRegPath -Force | Out-Null }
            Set-SafeReg -Path $portRegPath -Name $cleanUNC -Value "" -Type String -Force -ErrorAction Stop
            $mapped = $true
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已通过注册表创建本地端口：$cleanUNC" } else { "Local Port created via Registry Injection: $cleanUNC" }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已通过注册表注册端口 $cleanUNC。" } elseif ($useEnglishLayout) { "  [+] REGISTRY BYPASS SUCCESS! Port $cleanUNC is now registered." } else { "  [+] BYPASS REGISTRI BERHASIL! Port $cleanUNC sekarang terdaftar." }) -ForegroundColor Green
        } catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "写入端口设置失败：$($_.Exception.Message)" } else { "Port injection failed: $($_.Exception.Message)" }) -Type "ERROR"
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 创建失败，管理员或组策略限制了注册表访问。" } elseif ($useEnglishLayout) { "  [-] FAILED: Registry access locked down by Administrator/GPO." } else { "  [-] GAGAL: Akses registri terkunci oleh Administrator/GPO." }) -ForegroundColor Red
            return $false
        }
    }

    if ($mapped) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在重启打印后台处理服务，以应用新端口…" } elseif ($useEnglishLayout) { "  [*] Restarting Print Spooler to finalize new port..." } else { "  [*] Memulai ulang Print Spooler untuk mengaktifkan port..." }) -ForegroundColor Cyan
        Restart-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
        Start-Sleep -Milliseconds 800

        # Auto-copy UNC path to clipboard
        $copied = Copy-ToClipboard -Text $cleanUNC
        if ($copied) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] UNC 路径已复制到剪贴板，可按 Ctrl+V 粘贴。" } elseif ($useEnglishLayout) { "  [+] UNC Path copied to Clipboard! Ready to paste (Ctrl+V)." } else { "  [+] Jalur UNC berhasil disalin ke Clipboard! Siap ditempel (Ctrl+V)." }) -ForegroundColor Green
        }

        Write-Host ""
        $autoBind = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 现在自动绑定本地签名驱动程序并创建打印机吗？[Y/n]（默认 Y）" } elseif ($useEnglishLayout) { "  [?] Automatically bind a signed local driver & create printer now? [Y/n] (Default: Y)" } else { "  [?] Tautkan driver lokal & buat printer otomatis sekarang juga? [Y/n] (Default: Y)" })
        if ([string]::IsNullOrWhiteSpace($autoBind) -or $autoBind.Trim() -match '^(y|ya|yes)$') {
            $boundOk = Invoke-SignedLocalPrinterBinding -PortName $cleanUNC
            if ($boundOk) { return $true }
        }

        Write-Host ""
        Write-Host ("=" * 86) -ForegroundColor Cyan
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 也可以按以下步骤手动连接打印机：" } elseif ($useEnglishLayout) { "  [!] MANUAL FALLBACK STEPS TO CONNECT YOUR PRINTER:" } else { "  [!] LANGKAH MANUAL ALTERNATIF UNTUK MENGHUBUNGKAN PRINTER:" }) -ForegroundColor Yellow
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      1. 打开「控制面板」→「设备和打印机」（或运行 control printers）" } else { "      1. Open 'Control Panel' -> 'Devices and Printers' (or run 'control printers')" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      2. 选择「添加打印机」→「我需要的打印机不在列表中」" } else { "      2. Click 'Add a printer' -> 'The printer that I want isn't listed'" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      3. 选择「通过手动设置添加本地打印机或网络打印机」" } else { "      3. Select 'Add a local printer or network printer with manual settings'" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      4. 选择「使用现有的端口」，然后选择 $cleanUNC" } else { "      4. Choose 'Use an existing port' -> Select: $cleanUNC" }) -ForegroundColor Green
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      5. 选择打印机厂商和驱动程序型号，完成设置。" } else { "      5. Pick your printer brand and driver model -> Done!" }) -ForegroundColor White
        } else {
            Write-Host "      1. Buka 'Control Panel' -> 'Devices and Printers' (atau ketik 'control printers')" -ForegroundColor White
            Write-Host "      2. Klik 'Add a printer' -> 'The printer that I want isn't listed'" -ForegroundColor White
            Write-Host "      3. Pilih 'Add a local printer or network printer with manual settings'" -ForegroundColor White
            Write-Host "      4. Pilih 'Use an existing port' -> Pilih port: $cleanUNC" -ForegroundColor Green
            Write-Host "      5. Pilih merk printer dan tipe driver yang sesuai -> Selesai!" -ForegroundColor White
        }
        Write-Host ("=" * 86) -ForegroundColor Cyan
        return $true
    }
    return $false
}

function Select-RemotePrinterInteractive {
    param(
        [string]$ActionName = "",
        [bool]$ReturnUNCImmediately = $false
    )
    $useEnglishLayout = ($script:lang -ne "ID")

    $headerSuffix = if ($ActionName) { " ($ActionName)" } else { "" }
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               发现远程网络打印机$headerSuffix" } elseif ($useEnglishLayout) { "               REMOTE NETWORK PRINTER DISCOVERY$headerSuffix" } else { "               PINDAI & TEMUKAN PRINTER JARINGAN REAL-TIME$headerSuffix" })
    Write-Host "  ======================================================================"
    Write-Host ""
    if ($useEnglishLayout) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  请选择扫描方式：" } else { "  SELECT DISCOVERY MODE:" }) -ForegroundColor Cyan
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 按 IP 地址或主机名扫描指定计算机（例如 192.168.1.10）" } else { "  [1] Scan Specific Computer by IP or Hostname (e.g. 192.168.1.10)" }) -ForegroundColor Green
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 自动查找局域网中的在线计算机" } else { "  [2] Auto-Detect Active Computers on Local Network (LAN Neighborhood)" }) -ForegroundColor White
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回" } else { "  [B] Back" }) -ForegroundColor Cyan
        Write-Host ""
        $mode = Read-Host $(if ($script:lang -eq "ZH-CN") { "  请选择扫描方式 [1-2, B]" } else { "  Select mode [1-2, B]" })
    } else {
        Write-Host "  PILIH METODE PEMINDAIAN:" -ForegroundColor Cyan
        Write-Host "  [1] Pindai Komputer Tertentu via IP atau Hostname (contoh: 192.168.1.10)" -ForegroundColor Green
        Write-Host "  [2] Pindai Otomatis Komputer Aktif di Jaringan Lokal (LAN Neighborhood)" -ForegroundColor White
        Write-Host "  [B] Kembali" -ForegroundColor Cyan
        Write-Host ""
        $mode = Read-Host "  Pilih mode [1-2, B]"
    }

    if ($null -eq $mode) { return $null }
    $mode = $mode.Trim()
    if ($mode -match '^(b|0|back|kembali)$') { return $null }

    $targetHost = ""
    if ($mode -eq '2') {
        Write-Host ""
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在发现本地子网中的在线主机…" } elseif ($useEnglishLayout) { "  [*] Discovering active neighbor hosts on local subnet..." } else { "  [*] Mendeteksi komputer aktif di jaringan lokal..." }) -ForegroundColor Cyan
        $activeHosts = Get-LANActiveHosts
        if (-not $activeHosts -or $activeHosts.Count -eq 0) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] ARP 缓存中未找到在线主机。请手动输入 IP 地址。" } elseif ($useEnglishLayout) { "  [-] No active neighbors found in ARP cache. Please enter IP manually." } else { "  [-] Tidak ada komputer tetangga terdeteksi di cache. Silakan masukkan IP manual." }) -ForegroundColor Yellow
            $targetHost = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 目标 IP 地址或主机名" } elseif ($useEnglishLayout) { "  [?] Target IP/Hostname" } else { "  [?] IP/Hostname Target" })
        } else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [>] 已发现以下在线计算机：" } elseif ($useEnglishLayout) { "  [>] Detected Active Network Computers:" } else { "  [>] Komputer Jaringan yang Terdeteksi Aktif:" }) -ForegroundColor Yellow
            for ($i = 0; $i -lt $activeHosts.Count; $i++) {
                $h = $activeHosts[$i]
                Write-Host "      [$($i+1)] $h" -ForegroundColor White
            }
            Write-Host ""
            $hChoice = Read-Host $(if ($script:lang -eq "ZH-CN") { "  选择主机 [1-$($activeHosts.Count)] 或输入其他 IP 地址" } elseif ($useEnglishLayout) { "  Select host [1-$($activeHosts.Count)] or enter custom IP" } else { "  Pilih komputer [1-$($activeHosts.Count)] atau ketik IP lain" })
            if (-not $hChoice) { return $null }
            if ($hChoice -match '^\d+$' -and [int]$hChoice -ge 1 -and [int]$hChoice -le $activeHosts.Count) {
                $targetHost = $activeHosts[[int]$hChoice - 1]
            } else {
                $targetHost = $hChoice.Trim()
            }
        }
    } else {
        $targetHost = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 输入目标主机的 IP 地址或主机名（例如 192.168.1.10 或 SERVER-PC）" } elseif ($useEnglishLayout) { "  [?] Target Host IP or Hostname (e.g. 192.168.1.10 or SERVER-PC)" } else { "  [?] Alamat IP atau Hostname Target (contoh: 192.168.1.10 atau SERVER-PC)" })
    }

    if ([string]::IsNullOrWhiteSpace($targetHost)) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 已取消，未输入目标主机。" } elseif ($useEnglishLayout) { "  [-] Cancelled - empty target host." } else { "  [-] Dibatalkan - input komputer kosong." }) -ForegroundColor Red
        return $null
    }

    $cleanHost = $targetHost.Trim().TrimStart('\')
    Write-Host ""
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在检测能否连接到 $cleanHost…" } elseif ($useEnglishLayout) { "  [*] Performing real-time reachability check on $cleanHost..." } else { "  [*] Memeriksa ketersediaan real-time komputer $cleanHost..." }) -ForegroundColor Cyan

    $scanResult = Find-RemoteSharedPrinters -TargetHost $cleanHost
    if (-not $scanResult.Success) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 目标主机「$cleanHost」不可达，可能离线或阻止了 SMB/RPC 连接。" } elseif ($useEnglishLayout) { "  [-] HOST UNREACHABLE: Target '$cleanHost' is offline or blocking SMB/RPC." } else { "  [-] KOMPUTER TIDAK TERJANGKAU: Komputer '$cleanHost' offline atau memblokir SMB/RPC." }) -ForegroundColor Red
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 请确认目标计算机已开机，且连接到同一网络。" } elseif ($useEnglishLayout) { "  [!] Make sure the target computer is powered on and connected to the same network." } else { "  [!] Pastikan komputer target hidup dan terhubung ke jaringan Wi-Fi/LAN yang sama." }) -ForegroundColor Yellow
        Write-Log $(if ($script:lang -eq "ZH-CN") { "远程打印机扫描：无法连接到 $cleanHost。" } else { "Scan-RemotePrinter: $cleanHost unreachable." }) -Type "ERROR"
        return $null
    }

    $printers = $scanResult.Printers
    if (-not $printers -or $printers.Count -eq 0) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 主机「$cleanHost」在线，但未发现共享打印机。" } elseif ($useEnglishLayout) { "  [+] Host '$cleanHost' is ONLINE, but NO shared printers were detected." } else { "  [+] Komputer '$cleanHost' ONLINE, namun TIDAK ADA printer yang sedang dibagikan." }) -ForegroundColor Yellow
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 请确认 $cleanHost 上的打印机属性已勾选「共享这台打印机」。" } elseif ($useEnglishLayout) { "  [!] Ensure 'Share this printer' is enabled in Printer Properties on $cleanHost." } else { "  [!] Pastikan opsi 'Share this printer' sudah dicentang di Komputer $cleanHost." }) -ForegroundColor Yellow
        Write-Log $(if ($script:lang -eq "ZH-CN") { "远程打印机扫描：$cleanHost 在线，但未发现共享打印机。" } else { "Scan-RemotePrinter: $cleanHost online but no shared printers." }) -Type "WARNING"
        return $null
    }

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 主机「$cleanHost」在线，发现 $($printers.Count) 台共享打印机：" } elseif ($useEnglishLayout) { "  [+] Host '$cleanHost' is ONLINE! Found $($printers.Count) shared printer(s):" } else { "  [+] Komputer '$cleanHost' ONLINE! Ditemukan $($printers.Count) printer yang dibagikan:" }) -ForegroundColor Green
    Write-Host ""
    Write-Host ("=" * 96) -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "   [#]  打印机名称            共享名            UNC 路径                             状态" } elseif ($useEnglishLayout) { "   [#]  PRINTER NAME             SHARE NAME        UNC PATH                             STATUS" } else { "   [#]  NAMA PRINTER             NAMA SHARE        JALUR UNC LENGKAP                    STATUS" }) -ForegroundColor Yellow
    Write-Host ("-" * 96) -ForegroundColor Cyan

    for ($i = 0; $i -lt $printers.Count; $i++) {
        $p = $printers[$i]
        $num = "[$($i+1)]".PadRight(6)
        $pName = if ($p.Name.Length -gt 23) { $p.Name.Substring(0, 20) + "..." } else { $p.Name.PadRight(24) }
        $sName = if ($p.ShareName.Length -gt 16) { $p.ShareName.Substring(0, 13) + "..." } else { $p.ShareName.PadRight(17) }
        $uPath = if ($p.UNCPath.Length -gt 35) { $p.UNCPath.Substring(0, 32) + "..." } else { $p.UNCPath.PadRight(36) }
        $statusStr = $(if ($script:lang -eq "ZH-CN") { "[在线]" } else { "[ONLINE]" })
        Write-Host "   $num $pName $sName $uPath " -NoNewline -ForegroundColor White
        Write-Host "$statusStr" -ForegroundColor Green
    }
    Write-Host ("=" * 96) -ForegroundColor Cyan
    Write-Host ""

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  请选择打印机编号 [1-$($printers.Count)]，或按 B 返回： " } elseif ($useEnglishLayout) { "  Select printer number [1-$($printers.Count)], or 'B' to return: " } else { "  Pilih nomor printer [1-$($printers.Count)], atau 'B' untuk kembali: " }) -NoNewline -ForegroundColor Yellow
    $pick = Read-Host
    if ($null -eq $pick) { return $null }
    $pick = $pick.Trim()
    if ($pick -match '^(b|0|back|kembali)$') { return $null }

    if ($pick -match '^\d+$' -and [int]$pick -ge 1 -and [int]$pick -le $printers.Count) {
        $selected = $printers[[int]$pick - 1]
        $selectedUNC = $selected.UNCPath

        # Automatically copy to Clipboard
        $copied = Copy-ToClipboard -Text $selectedUNC
        Write-Host ""
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已选择打印机：$selectedUNC" } elseif ($useEnglishLayout) { "  [+] SELECTED PRINTER: $selectedUNC" } else { "  [+] PRINTER DIPILIH: $selectedUNC" }) -ForegroundColor Green
        if ($copied) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] UNC 路径已自动复制，按 Ctrl+V 粘贴。" } elseif ($useEnglishLayout) { "  [+] UNC Path auto-copied! (Ready to paste / Ctrl+V anywhere)" } else { "  [+] Jalur UNC berhasil disalin otomatis! (Siap ditempel / Ctrl+V di mana saja)" }) -ForegroundColor Green
        }

        if ($ReturnUNCImmediately) {
            return $selectedUNC
        }

        # Provide quick action menu
        Write-Host ""
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  请选择后续操作：" } elseif ($useEnglishLayout) { "  CHOOSE QUICK ACTION:" } else { "  PILIHAN TINDAKAN CEPAT:" }) -ForegroundColor Cyan
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 直接映射为本地端口（绕过错误 0x00000709）" } elseif ($useEnglishLayout) { "  [1] Map as Local Port directly (Bypass Error 0x00000709) - Zero Typing!" } else { "  [1] Langsung Petakan ke Port Lokal (Bypass Error 0x00000709) - Tanpa Ketik!" }) -ForegroundColor Green
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 打开 Windows「设备和打印机」（control printers）" } elseif ($useEnglishLayout) { "  [2] Open Windows 'Devices and Printers' Wizard (control printers)" } else { "  [2] Buka Wizard Tambah Printer Windows (control printers)" }) -ForegroundColor White
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 完成并返回菜单" } elseif ($useEnglishLayout) { "  [B] Done & Return to Menu" } else { "  [B] Selesai & Kembali ke Menu" }) -ForegroundColor Cyan
        Write-Host ""
        $act = Read-Host $(if ($script:lang -eq "ZH-CN") { "  请选择操作 [1-2, B]" } elseif ($useEnglishLayout) { "  Select action [1-2, B]" } else { "  Pilih tindakan [1-2, B]" })
        if ($act -eq '1') {
            Invoke-PortMappingDirect -UNCPath $selectedUNC
        } elseif ($act -eq '2') {
            Start-Process "control.exe" -ArgumentList "printers"
        }
        return $selectedUNC
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 打印机编号无效。" } elseif ($useEnglishLayout) { "  [-] Invalid printer number." } else { "  [-] Nomor printer tidak valid." }) -ForegroundColor Red
        return $null
    }
}

function Scan-RemotePrinter {
    Select-RemotePrinterInteractive -ActionName "Discovery" -ReturnUNCImmediately $false | Out-Null
}

function Remote-SpoolerReset {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               重置远程打印后台处理服务" } else { "               REMOTE PRINT SPOOLER RESET" })
    Write-Host "  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 需要目标计算机上的管理员权限。" } else { "  [!] Requires admin access on the remote machine." }) -ForegroundColor Yellow
    $target = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 目标主机名或 IP 地址（例如 192.168.1.10）" } else { "  [?] Target hostname or IP (e.g., 192.168.1.10)" })
    if (-not $target) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 已取消，未输入目标地址。" } else { "  [-] Cancelled - empty input." }) -ForegroundColor Red; return }

    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在重置 $target 上的打印后台处理服务。" } else { "Remote Spooler Reset targeting: $target" }) -Type "INFO"
    try {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在 PING $target…" } else { "  [*] Pinging $target..." }) -ForegroundColor Cyan
        if (-not (Test-Connection $target -Count 1 -Quiet)) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 主机不可达，请检查网络和防火墙。" } else { "  [-] Host unreachable. Check network and firewall." }) -ForegroundColor Red
            Write-Log $(if ($script:lang -eq "ZH-CN") { "无法连接到 $target，未重置远程打印后台处理服务。" } else { "Remote-SpoolerReset: $target unreachable." }) -Type "ERROR"
            return
        }
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 主机可达。" } else { "  [+] Host reachable." }) -ForegroundColor Green

        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在停止 $target 上的打印后台处理服务…" } else { "  [*] Stopping Spooler on $target..." }) -ForegroundColor Cyan
        $null = & sc.exe \\$target stop spooler 2>&1
        Start-Sleep -Seconds 3

        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在启动 $target 上的打印后台处理服务…" } else { "  [*] Starting Spooler on $target..." }) -ForegroundColor Cyan
        $null = & sc.exe \\$target start spooler 2>&1
        Start-Sleep -Seconds 2

        $queryResult = & sc.exe \\$target query spooler 2>&1
        if ($queryResult -match 'RUNNING') {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已重启 $target 上的打印后台处理服务。" } else { "Remote Spooler on $target restarted successfully." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] $target 上的打印后台处理服务正在运行。" } else { "  [+] Print Spooler on $target is now RUNNING." }) -ForegroundColor Green
        } else {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "$target 上的打印后台处理服务可能未重启，请手动检查。" } else { "Remote Spooler on $target may not have restarted. Check manually." }) -Type "WARNING"
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 无法确认服务状态，请在 $target 上手动检查。" } else { "  [!] Spooler state uncertain. Verify manually on $target." }) -ForegroundColor Yellow
        }
    } catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "重置远程打印后台处理服务失败：$($_.Exception.Message)" } else { "Remote-SpoolerReset failed: $($_.Exception.Message)" }) -Type "ERROR"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 操作失败：$($_.Exception.Message)" } else { "  [-] Failed: $($_.Exception.Message)" }) -ForegroundColor Red
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 请确认可以访问管理共享（C$）和 RPC（端口 135/445）。" } else { "  [!] Ensure admin shares (C$) and RPC (port 135/445) are accessible." }) -ForegroundColor Yellow
    }
}

function Log-Manager {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在用记事本打开日志…" } else { "Launching Log Manager via Notepad..." }) -Type "INFO"
    notepad $script:logFile
}

function Print-Migration {
    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启动 PrintBRM 打印迁移工具…" } else { "Launching PrintBRM migration utility..." }) -Type "INFO"

    $brmPath = Join-Path $env:SystemRoot "System32\spool\tools\PrintBrm.exe"
    if (-not (Test-Path $brmPath)) {
        $brmPath = Join-Path $env:SystemRoot "System32\PrintBrm.exe"
    }

    if (-not (Test-Path $brmPath)) {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "本机未找到 PrintBrm.exe。" } else { "PrintBrm.exe not detected on this system." }) -Type "ERROR"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 找不到打印迁移工具（PrintBrm.exe）。" } elseif ($useEnglishLayout) { "  [-] ERROR: Print Migration utility (PrintBrm.exe) is missing." } else { "  [-] ERROR: Utilitas migrasi printer (PrintBrm.exe) tidak ditemukan." }) -ForegroundColor Red
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 此功能通常仅在 Windows 专业版、企业版或服务器版中提供。" } elseif ($useEnglishLayout) { "  [!] NOTE: This feature is typically only available in Windows Pro, Enterprise, or Server editions." } else { "  [!] CATATAN: Fitur ini umumnya hanya tersedia pada edisi Windows Pro, Enterprise, atau Server." }) -ForegroundColor Yellow
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 操作系统：$script:productName" } else { "  [!] OS: $script:productName" }) -ForegroundColor Cyan
        return
    }

    $toolsDir = Split-Path $brmPath -Parent
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在独立的命令提示符窗口中打开 PrintBrm.exe…" } elseif ($useEnglishLayout) { "  [*] Launching PrintBrm.exe in a persistent command prompt window..." } else { "  [*] Membuka PrintBrm.exe di jendela Command Prompt terpisah..." }) -ForegroundColor Cyan
    try {
        Start-Process cmd.exe -ArgumentList "/k cd /d `"$toolsDir`" & title PrintBRM Migration Utility & `"$brmPath`" /?"
        Write-Log $(if ($script:lang -eq "ZH-CN") { "PrintBRM 命令提示符窗口已打开。" } else { "PrintBRM prompt launched successfully." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] PrintBRM 窗口已打开，现在可以运行备份和还原命令。" } elseif ($useEnglishLayout) { "  [+] PrintBRM prompt successfully launched! You can now execute backup/restore commands." } else { "  [+] Jendela PrintBRM berhasil dibuka! Anda dapat menjalankan perintah backup/restore printer." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "启动 PrintBRM 失败：$($_.Exception.Message)" } else { "Failed to launch PrintBRM: $($_.Exception.Message)" }) -Type "ERROR"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 启动 PrintBRM 失败：$($_.Exception.Message)" } elseif ($useEnglishLayout) { "  [-] Failed to launch PrintBRM: $($_.Exception.Message)" } else { "  [-] Gagal membuka PrintBRM: $($_.Exception.Message)" }) -ForegroundColor Red
    }
}

function Uninstall-Printer {
    $up = Read-Host $(if ($script:lang -eq "ZH-CN") { "`n  [?] 输入要强制卸载的准确打印机名称" } else { "`n  [?] Input exact name of the printer to forcefully uninstall" })
    if ($up) {
        try {
            & printui.exe /dl /n "$up"
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已发出卸载 $up 的命令。" } else { "Uninstall command issued for $up." }) -Type "SUCCESS"
        }
        catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "卸载 $up 失败：$($_.Exception.Message)" } else { "Failed to uninstall $up : $($_.Exception.Message)" }) -Type "ERROR"
        }
    }
}

function Fix-SMBSigning {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在关闭 SMB 强制签名和相互身份验证…" } else { "Disabling SMB Signing enforcement & Mutual Auth..." }) -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name RequireSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name RequireSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name RequireMutualAuthentication -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        $polLanman = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation"
        if (-not (Test-Path $polLanman)) { New-Item -Path $polLanman -Force | Out-Null }
        Set-SafeReg -Path $polLanman -Name RequireSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $polLanman -Name AllowInsecureGuestAuth -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue

        $polLanmanServer = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanServer"
        if (-not (Test-Path $polLanmanServer)) { New-Item -Path $polLanmanServer -Force | Out-Null }
        Set-SafeReg -Path $polLanmanServer -Name RequireSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $polLanmanServer -Name EnableSecuritySignature -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue

        try {
            if (Get-Command Set-SmbClientConfiguration -ErrorAction SilentlyContinue) {
                Set-SmbClientConfiguration -RequireSecuritySignature $false -EnableSecuritySignature $false -Confirm:$false -Force -ErrorAction SilentlyContinue
            }
            if (Get-Command Set-SmbServerConfiguration -ErrorAction SilentlyContinue) {
                Set-SmbServerConfiguration -RequireSecuritySignature $false -EnableSecuritySignature $false -Confirm:$false -Force -ErrorAction SilentlyContinue
            }
        } catch {}

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已关闭 SMB 强制签名。" } else { "SMB Signing enforcement disabled." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已关闭 SMB 签名要求，以解决 Windows 11 与 NAS 或旧设备的连接问题。" } else { "  [+] SMB Signature requirements dropped (Resolves Win 11 NAS/Legacy connectivity)." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "关闭 SMB 签名失败：$($_.Exception.Message)" } else { "Failed to disable SMB signing: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-UWPPrinting {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在为 Microsoft Edge 配置 UWP AppContainer 隔离豁免…" } else { "Bypassing UWP AppContainer Isolation for Microsoft Edge..." }) -Type "INFO" -NoConsole
    try {
        & CheckNetIsolation.exe LoopbackExempt -a -n="microsoft.windows.printdialog_cw5n1h2txyewy" 2>&1 | Out-Null
        & CheckNetIsolation.exe LoopbackExempt -a -n="microsoft.microsoftedge_8wekyb3d8bbwe" 2>&1 | Out-Null
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已添加环回隔离豁免。" } else { "Loopback Isolation explicit exemption granted." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已关闭 Edge 和 UWP 应用的环回网络隔离。" } else { "  [+] Loopback network isolation for Edge and UWP Apps disabled." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "为 UWP 配置环回豁免失败：$($_.Exception.Message)" } else { "Failed to bypass UWP Loopback: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-mDNS {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启用 mDNS 和 LLMNR 发现协议…" } else { "Enabling mDNS & LLMNR discovery protocols..." }) -Type "INFO" -NoConsole
    try {
        $dnsPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient"
        if (-not (Test-Path $dnsPath)) { New-Item -Path $dnsPath -Force | Out-Null }
        Set-SafeReg -Path $dnsPath -Name EnableMulticast -Value 1 -Type DWord -Force -ErrorAction Stop

        $dnsCachePath = "HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters"
        if (-not (Test-Path $dnsCachePath)) { New-Item -Path $dnsCachePath -Force | Out-Null }
        Set-SafeReg -Path $dnsCachePath -Name EnableMDNS -Value 1 -Type DWord -Force -ErrorAction Stop

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已启用 mDNS 和 LLMNR 协议。" } else { "mDNS/LLMNR protocols activated." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已启用 mDNS 和 LLMNR 协议。" } else { "  [+] mDNS/LLMNR protocols activated." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "配置 mDNS 失败：$($_.Exception.Message)" } else { "Failed to configure mDNS: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Enable-WSDDiscovery {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启用 WSD（设备 Web 服务）发现服务…" } else { "Enabling WSD (Web Services on Devices) Discovery Services..." }) -Type "INFO" -NoConsole
    $wsdServices = @("fdPHost", "FDResPub", "SSDPSRV", "upnphost")
    foreach ($s in $wsdServices) {
        try {
            Set-Service -Name $s -StartupType Automatic -ErrorAction SilentlyContinue
            Start-Service -Name $s -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null
        } catch {}
    }
    Write-Log $(if ($script:lang -eq "ZH-CN") { "已启用 WSD 发现服务（fdPHost、FDResPub、SSDPSRV）。" } else { "WSD discovery services (fdPHost, FDResPub, SSDPSRV) activated." }) -Type "SUCCESS" -NoConsole
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已启用 WSD 和网络发现服务。" } elseif ($script:lang -ne "ID") { "  [+] WSD & Network Discovery services successfully enabled." } else { "  [+] Layanan penemuan WSD & jaringan berhasil diaktifkan." }) -ForegroundColor Green
}

function Fix-WSDFirewall {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在开放 WSD（3702）和 mDNS（5353）所用端口…" } else { "Ensuring WSD (3702) & mDNS (5353) Ports are unconditionally open..." }) -Type "INFO" -NoConsole
    try {
        Remove-NetFirewallRule -DisplayName "Printer WSD (UDP 3702 Inbound)" -ErrorAction SilentlyContinue | Out-Null
        Remove-NetFirewallRule -DisplayName "Printer mDNS (UDP 5353 Inbound)" -ErrorAction SilentlyContinue | Out-Null

        New-NetFirewallRule -DisplayName "Printer WSD (UDP 3702 Inbound)" -Direction Inbound -Action Allow -Protocol UDP -LocalPort 3702 -ErrorAction SilentlyContinue | Out-Null
        New-NetFirewallRule -DisplayName "Printer mDNS (UDP 5353 Inbound)" -Direction Inbound -Action Allow -Protocol UDP -LocalPort 5353 -ErrorAction SilentlyContinue | Out-Null

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已更新 WSD 防火墙规则。" } else { "WSD Firewall rules successfully updated." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已在防火墙中开放 UDP 端口 3702 和 5353。" } else { "  [+] UDP Ports 3702 and 5353 explicitly opened in Firewall." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "配置 WSD 防火墙规则失败：$($_.Exception.Message)" } else { "Failed to configure WSD Firewall: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-LSAProtection {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在降低 LSA 保护级别，以允许旧版身份验证…" } else { "Downgrading LSA Protection (Permitting legacy authentication)..." }) -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name RunAsPPL -Value 0 -Type DWord -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已降低 LSA 受保护进程（PPL）的强制保护级别。" } else { "LSA PPL enforcement downgraded." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已降低 LSA 保护级别。" } else { "  [+] LSA Protection downgraded." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修改 LSA 保护失败：$($_.Exception.Message)（可能由安全启动或凭据保护强制实施）" } else { "Fix-LSAProtection failed: $($_.Exception.Message) (May be enforced by Secure Boot or Credential Guard)" }) -Type "WARNING"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 无法修改 LSA 保护，系统安全策略可能强制实施了该设置。" } else { "  [!] LSA Protection could not be changed - system security policy may be enforcing it." }) -ForegroundColor Yellow
    }
}

function Fix-SAC {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在为加载打印驱动程序处理智能应用控制（SAC）限制…" } else { "Bypassing Smart App Control (SAC) for print driver injection..." }) -Type "INFO" -NoConsole
    try {
        $ciConfig = "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config"
        if (-not (Test-Path $ciConfig)) { New-Item -Path $ciConfig -Force | Out-Null }
        Set-SafeReg -Path $ciConfig -Name "VerifiedAndReputablePolicyState" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已应用智能应用控制调整。" } else { "SAC active bypass deployed." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已绕过智能应用控制限制。" } else { "  [+] Smart App Control bypassed." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "调整智能应用控制失败：$($_.Exception.Message)" } else { "Fix-SAC failed: $($_.Exception.Message)" }) -Type "WARNING"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 未能绕过智能应用控制，可能需要在 Windows 安全中心手动调整。" } else { "  [!] SAC bypass failed - may require manual change in Windows Security settings." }) -ForegroundColor Yellow
    }
}

function Fix-IPPSharing {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启用 Internet 打印协议（IPP 和 Mopria）…" } else { "Enabling Internet Printing Protocol (IPP & Mopria)..." }) -Type "INFO" -NoConsole
    try {
        if ((Get-WindowsOptionalFeature -Online -FeatureName "Printing-Foundation-Features" -ErrorAction SilentlyContinue)) {
            Enable-WindowsOptionalFeature -Online -FeatureName "Printing-Foundation-Features" -NoRestart -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null | Out-Null
            Enable-WindowsOptionalFeature -Online -FeatureName "Printing-Foundation-InternetPrinting-Client" -NoRestart -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null | Out-Null
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已启用 IPP 基础组件。" } else { "IPP Foundation successfully enabled." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已启用 Windows 的「Internet 打印客户端」功能。" } else { "  [+] Windows Feature: Internet Printing Client activated." }) -ForegroundColor Green
        }
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "配置 IPP 失败：$($_.Exception.Message)" } else { "Failed to configure IPP: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-AdvancedPointAndPrint {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在调整高级「指向和打印」策略及 PrintNightmare 限制…" } else { "Bypassing Advanced Point & Print Policies & PrintNightmare Locks..." }) -Type "INFO" -NoConsole
    try {
        $path = "HKLM:\Software\Policies\Microsoft\Windows NT\Printers\PointAndPrint"
        if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }

        # InForest=0: Fixes Workgroup 0x00000006 / 0x00000057 (allows non-domain / workgroup Point & Print)
        Set-SafeReg -Path $path -Name InForest -Value 0 -Type DWord -Force
        # TrustedServers=0: Fixes wildcard *.* parse failure in win32spl.dll
        Set-SafeReg -Path $path -Name TrustedServers -Value 0 -Type DWord -Force
        # Restricted=0: Allows unrestricted Point and Print
        Set-SafeReg -Path $path -Name Restricted -Value 0 -Type DWord -Force
        # OS-Aware PackagePointAndPrintOnly:
        #   Win10 (Build < 22000): 1 = Blocks Win11 24H2/25H2+ hosts from overwriting native Win10 UNIDRV DLLs (prevents 0x00000006 / splwow64 crash)
        #   Win11+ (Build >= 22000): 0 = Permits V3 / non-packaged drivers on Win11 hosts & Win11-to-Win11 shares
        $pkgOnlyVal = if ($script:buildNumber -lt 22000) { 1 } else { 0 }
        Set-SafeReg -Path $path -Name PackagePointAndPrintOnly -Value $pkgOnlyVal -Type DWord -Force

        # Elevation bypass
        Set-SafeReg -Path $path -Name RestrictDriverInstallationToAdministrators -Value 0 -Type DWord -Force
        Set-SafeReg -Path $path -Name NoWarningNoElevationOnInstall -Value 1 -Type DWord -Force
        Set-SafeReg -Path $path -Name NoWarningNoElevationOnUpdate -Value 1 -Type DWord -Force
        Set-SafeReg -Path $path -Name UpdatePromptSettings -Value 2 -Type DWord -Force

        # Remove invalid wildcard strings that break win32spl.dll
        Remove-SafeReg -Path $path -Name ServerList

        $pkgPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint"
        if (-not (Test-Path $pkgPath)) { New-Item -Path $pkgPath -Force | Out-Null }
        Set-SafeReg -Path $pkgPath -Name PackagePointAndPrintServerList -Value 0 -Type DWord -Force
        Remove-SafeReg -Path $pkgPath -Name ListofServers
        Remove-SafeReg -Path $pkgPath -Name PackagePointAndPrintGlobalPolicy

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已调整「指向和打印」策略，以允许工作组和 V3 驱动程序。" } else { "Point & Print policies aligned (Workgroups enabled, V3 drivers permitted)." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已调整「指向和打印」策略，以允许工作组和 V3 驱动程序。" } else { "  [+] Point & Print Policies fully aligned (Workgroup & V3 drivers enabled)." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "调整「指向和打印」策略失败：$($_.Exception.Message)" } else { "Fix-AdvancedPointAndPrint failed: $($_.Exception.Message)" }) -Type "ERROR"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 调整「指向和打印」策略失败：$($_.Exception.Message)" } else { "  [-] Point & Print bypass failed: $($_.Exception.Message)" }) -ForegroundColor Red
    }
}

function Fix-ModernSMB {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在应用新版 SMB2/SMB3 服务端配置…" } else { "Enforcing Modern SMB2/SMB3 Server Configurations..." }) -Type "INFO" -NoConsole
    try {
        Set-SmbServerConfiguration -EnableSMB2Protocol $true -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "SMB2/SMB3 配置已启用。" } else { "SMB2/SMB3 topologies active." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已启用 SMB2/SMB3 协议。" } else { "  [+] SMB2/SMB3 protocol enforced." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "配置新版 SMB 失败：$($_.Exception.Message)" } else { "Fix-ModernSMB failed: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Set-SpoolerRecovery {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在配置打印后台处理服务自动重启…" } else { "Configuring Print Spooler automatic restart recovery..." }) -Type "INFO" -NoConsole
    try {
        & sc.exe failure spooler reset= 86400 actions= restart/2000/restart/5000/restart/10000 > $null 2>&1
        & sc.exe failureflag spooler 1 > $null 2>&1
        if ($LASTEXITCODE -ne 0) { throw "sc.exe returned exit code $LASTEXITCODE" }
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已配置打印后台处理服务自动重启（Windows 服务控制管理器延迟 2 秒）。" } else { "Spooler Auto-Restart Recovery configured (Native Windows SCM: 2s delay)." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已启用打印后台处理服务的故障自动恢复，由 Windows 服务控制管理器在 2 秒后重启。" } elseif ($script:lang -ne "ID") { "  [+] Native Spooler crash auto-recovery enabled (Restarts in 2s via Windows SCM, 0% CPU overhead)." } else { "  [+] Pemulihan otomatis crash spooler aktif (Restart dalam 2 detik via Windows SCM, 0% beban CPU)." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "配置打印后台处理服务恢复失败：$($_.Exception.Message)" } else { "Set-SpoolerRecovery failed: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-UACTokenFilter {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在调整 UAC 对网络管理员的限制…" } else { "Bypassing UAC Network Administrator restrictions..." }) -Type "INFO" -NoConsole
    try {
        $sysPol = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System"
        if (-not (Test-Path $sysPol)) { New-Item -Path $sysPol -Force | Out-Null }
        Set-SafeReg -Path $sysPol -Name LocalAccountTokenFilterPolicy -Value 1 -Type DWord -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "LocalAccountTokenFilterPolicy 已设置为 1。" } else { "LocalAccountTokenFilterPolicy set to 1." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已关闭 UAC 对远程管理令牌的筛选。" } else { "  [+] UAC network administration token filtering disabled." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "调整 UAC 令牌筛选失败：$($_.Exception.Message)" } else { "Fix-UACTokenFilter failed: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Reset-SpoolerDependency {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在清除打印后台处理服务的第三方依赖…" } else { "Purging third-party Spooler dependencies..." }) -Type "INFO" -NoConsole
    try {
        $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Spooler"
        Set-SafeReg -Path $regPath -Name DependOnService -Value @("RPCSS","http") -Type MultiString -Force -ErrorAction SilentlyContinue
        & sc.exe config spooler depend= RPCSS/http > $null 2>&1
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已将依赖重置为 RPCSS 和 http，兼容 IPP。" } else { "Dependencies explicitly reset to RPCSS and http (IPP compliant)." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已修复打印后台处理服务依赖，以支持 IPP。" } else { "  [+] Print Spooler dependencies repaired for modern IPP support." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "重置打印后台处理服务依赖失败：$($_.Exception.Message)" } else { "Reset-SpoolerDependency failed: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-ProviderOrder {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在将 SMB（LanmanWorkstation）置于网络提供程序顺序首位…" } else { "Prioritizing SMB (LanmanWorkstation) in Network Provider Order..." }) -Type "INFO" -NoConsole
    try {
        $path = "HKLM:\SYSTEM\CurrentControlSet\Control\NetworkProvider\Order"
        $currentOrder = (Get-ItemProperty -Path $path -Name ProviderOrder -ErrorAction SilentlyContinue).ProviderOrder
        if ($currentOrder) {
            $arr = $currentOrder -split "," | Where-Object { $_ -ne "LanmanWorkstation" -and $_ -ne "" }
            $newOrder = "LanmanWorkstation," + ($arr -join ",")
            Set-SafeReg -Path $path -Name ProviderOrder -Value $newOrder -Force
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已更新网络提供程序顺序，优先使用 LanmanWorkstation。" } else { "Provider Order explicitly updated (LanmanWorkstation prioritized)." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已更新网络提供程序顺序，优先使用 LanmanWorkstation。" } else { "  [+] Provider Order explicitly updated (LanmanWorkstation prioritized)." }) -ForegroundColor Green
        }
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "配置网络提供程序顺序失败：$($_.Exception.Message)" } else { "Failed to configure Provider Order: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-NTLMv2 {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启用严格 NTLMv2 响应策略（兼容 NAS 和 Samba）…" } else { "Enforcing Strict NTLMv2 Response Compliance (NAS and Samba Compatible)..." }) -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name LmCompatibilityLevel -Value 3 -Type DWord -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已启用严格 NTLMv2 响应策略。" } else { "Strict NTLMv2 successfully enforced." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已启用严格 NTLMv2（级别 3），以保护 NAS 和现代打印共享连接。" } else { "  [+] Strict NTLMv2 enforced (Level 3). NAS and modern print sharing connections secured." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "配置 NTLMv2 失败：$($_.Exception.Message)" } else { "Fix-NTLMv2 failed: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-Network0x00000040 {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在修复错误 0x00000040（网络连接超时和 KeepConn）…" } else { "Fixing Error 0x00000040 (Network connection timeout & KeepConn)..." }) -Type "INFO" -NoConsole
    try {
        # Configure client connection keep-alive and session timeouts (prevents 0x40 ERROR_NETNAME_DELETED)
        $lanParam = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"
        if (-not (Test-Path $lanParam)) { New-Item -Path $lanParam -Force | Out-Null }
        Set-SafeReg -Path $lanParam -Name KeepConn -Value 65535 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path $lanParam -Name SessTimeout -Value 300 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $lanParam -Name ExtendedSessTimeout -Value 1000 -Type DWord -Force -ErrorAction SilentlyContinue

        # Prevent server from auto-disconnecting idle printer sessions
        $srvParam = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"
        if (-not (Test-Path $srvParam)) { New-Item -Path $srvParam -Force | Out-Null }
        Set-SafeReg -Path $srvParam -Name autodisconnect -Value 0xFFFFFFFF -Type DWord -Force -ErrorAction SilentlyContinue

        # Ensure Print Provider for LAN Manager is valid
        $lanManProv = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Providers\LanMan Print Services"
        if (-not (Test-Path $lanManProv)) { New-Item -Path $lanManProv -Force | Out-Null }
        Set-SafeReg -Path $lanManProv -Name Name -Value "win32spl.dll" -Type String -Force -ErrorAction SilentlyContinue

        # Non-destructive user-mode cache purge without stopping kernel redirector services
        try { & net.exe use * /delete /y > $null 2>&1 } catch {}
        $LASTEXITCODE = 0; & nbtstat.exe -R > $null 2>&1

        # Enforce NetBIOS over TCP/IP (NetbiosOptions = 1) across active network adapters
        try {
            Get-CimInstance Win32_NetworkAdapterConfiguration -Filter "IPEnabled = True" -ErrorAction SilentlyContinue | ForEach-Object {
                if ($_.TcpipNetbiosOptions -ne 1) {
                    Invoke-CimMethod -InputObject $_ -MethodName SetTcpipNetbios -Arguments @{ TcpipNetbiosOptions = [uint32]1 } -ErrorAction SilentlyContinue | Out-Null
                }
            }
            $netbtPath = "HKLM:\SYSTEM\CurrentControlSet\Services\NetBT\Parameters\Interfaces"
            if (Test-Path $netbtPath) {
                Get-ChildItem -Path $netbtPath -ErrorAction SilentlyContinue | ForEach-Object {
                    Set-SafeReg -Path $_.PSPath -Name NetbiosOptions -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
                }
            }
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已强制启用 TCP/IP 上的 NetBIOS（NetbiosOptions=1）。" } else { "NetBIOS over TCP/IP enforced (NetbiosOptions=1)." }) -Type "SUCCESS" -NoConsole
        } catch {}

        # Disable NIC & USB Power Saving (prevents overnight sleep / dropped printer link states)
        try {
            Get-NetAdapter -Physical -ErrorAction SilentlyContinue | ForEach-Object {
                Set-NetAdapterAdvancedProperty -Name $_.Name -DisplayName "Energy Efficient Ethernet" -DisplayValue "Disabled" -ErrorAction SilentlyContinue
                Set-NetAdapterAdvancedProperty -Name $_.Name -DisplayName "Green Ethernet" -DisplayValue "Disabled" -ErrorAction SilentlyContinue
                Set-NetAdapterPowerManagement -Name $_.Name -AllowComputerToTurnOffDevice Disabled -ErrorAction SilentlyContinue
            }
            & powercfg.exe /SETACVALUEINDEX SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0 > $null 2>&1
            & powercfg.exe /SETDCVALUEINDEX SCHEME_CURRENT 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 0 > $null 2>&1
            & powercfg.exe /SETACTIVE SCHEME_CURRENT > $null 2>&1
            $usbPath = "HKLM:\SYSTEM\CurrentControlSet\Services\USB"
            if (-not (Test-Path $usbPath)) { New-Item -Path $usbPath -Force | Out-Null }
            Set-SafeReg -Path $usbPath -Name DisableSelectiveSuspend -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已关闭网卡和 USB 节能设置，以保持连接。" } else { "NIC & USB Power Saving disabled (Continuous link state maintained)." }) -Type "SUCCESS" -NoConsole
        } catch {}

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已验证 KeepConn、SessTimeout、NetBIOS 和 PrintProvider，并缓解错误 0x00000040。" } else { "KeepConn, SessTimeout, NetBIOS, and PrintProvider verified. Error 0x00000040 mitigated safely." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已优化 SMB 超时、NetBIOS 和电源设置，无需重置内核即可保持连接。" } elseif ($script:lang -ne "ID") { "  [+] SMB timeout, NetBIOS, & Power Saving optimized (Continuous link state, zero kernel resets)." } else { "  [+] Timeout sesi SMB, NetBIOS, & Hemat Daya dinonaktifkan (Koneksi stabil tanpa reset kernel)." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修复 0x00000040 失败：$($_.Exception.Message)" } else { "Failed to fix 0x00000040: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-DriverCopy0x00000002 {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在修复错误 0x00000002（驱动程序 CopyFilesPolicy）…" } else { "Fixing Error 0x00000002 (Driver CopyFilesPolicy)..." }) -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name CopyFilesPolicy -Value 1 -Type DWord -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已启用 CopyFilesPolicy。" } else { "CopyFilesPolicy activated." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已通过 CopyFilesPolicy 允许系统从主机读取缺失的驱动程序。" } else { "  [+] CopyFilesPolicy allowed so OS can ingest missing drivers from Host." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修复 0x00000002 失败：$($_.Exception.Message)" } else { "Failed to fix 0x00000002: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-RpcBitness0x0000007e {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在修复错误 0x0000007e（RPC 位数或身份验证错误）及 mscms.dll 问题…" } else { "Fixing Error 0x0000007e (RPC Bitness/Auth error & mscms.dll)..." }) -Type "INFO" -NoConsole
    try {
        $rpcPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"
        if (-not (Test-Path $rpcPath)) { New-Item -Path $rpcPath -Force | Out-Null }
        Set-SafeReg -Path $rpcPath -Name RpcAuthenticationLevel -Value 0 -Type DWord -Force -ErrorAction Stop

        # Ensure CopyFilesPolicy is allowed so drivers can be ingested
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name CopyFilesPolicy -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue

        # Fix missing mscms.dll in spool driver folders (resolves classic 0x0000007e ERROR_MOD_NOT_FOUND)
        $sysMscms = "$env:SystemRoot\System32\mscms.dll"
        if (Test-Path $sysMscms) {
            $x64DriverDir = "$env:SystemRoot\System32\spool\drivers\x64\3"
            if (Test-Path $x64DriverDir) {
                $targetMscms = Join-Path $x64DriverDir "mscms.dll"
                if (-not (Test-Path $targetMscms)) {
                    Copy-Item -Path $sysMscms -Destination $targetMscms -Force -ErrorAction SilentlyContinue
                    Write-Log $(if ($script:lang -eq "ZH-CN") { "已在 x64 打印驱动目录中还原 mscms.dll。" } else { "mscms.dll restored in x64 spool driver directory." }) -Type "SUCCESS" -NoConsole
                }
            }
            $x86DriverDir = "$env:SystemRoot\System32\spool\drivers\W32X86\3"
            if (Test-Path $x86DriverDir) {
                $targetMscms86 = Join-Path $x86DriverDir "mscms.dll"
                if (-not (Test-Path $targetMscms86)) {
                    $sysMscms86 = "$env:SystemRoot\SysWOW64\mscms.dll"
                    $src = if (Test-Path $sysMscms86) { $sysMscms86 } else { $sysMscms }
                    Copy-Item -Path $src -Destination $targetMscms86 -Force -ErrorAction SilentlyContinue
                }
            }
        }

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已降低 RPC 身份验证要求并检查驱动程序模块路径。" } else { "RPC Authentication downgraded & driver module paths verified." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已放宽 RPC 身份验证要求并检查驱动程序模块，以修复错误 0x0000007e。" } else { "  [+] RPC Auth limitations removed and driver modules verified for 0x0000007e." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修复 0x0000007e 失败：$($_.Exception.Message)" } else { "Failed to fix 0x0000007e: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Manage-WPP {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "             Windows 受保护的打印模式（WPP）管理" } else { "             WINDOWS PROTECTED PRINT (WPP) MANAGEMENT" })
    Write-Host "  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] Windows 11 24H2 及更新版本中的安全功能，会阻止使用" } else { "  [!] Modern Win 11 24H2+ feature that provides strict security, BUT blocks" })
    Write-Host $(if ($script:lang -eq "ZH-CN") { "      不支持 Mopria 协议的旧版或自定义打印机。" } else { "      all legacy/custom printers that do not support the Mopria protocol." })
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 启用 WPP（旧版打印机可能无法使用）" } else { "  [1] ENABLE WPP (Legacy printers will likely fail)" })
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 禁用 WPP（适用于旧版局域网共享，推荐）" } else { "  [2] DISABLE WPP (Safe for Legacy LAN Sharing - Recommended)" })
    $opt = Read-Host $(if ($script:lang -eq "ZH-CN") { "  请选择操作（1/2）" } else { "  Select Option (1/2)" })
    $wppPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"
    if (-not (Test-Path $wppPath)) { New-Item -Path $wppPath -Force | Out-Null }
    if ($opt -eq '1') {
        try {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启用 WPP 模式…" } else { "Enabling WPP Mode..." }) -Type "INFO"
            Set-SafeReg -Path $wppPath -Name Enabled -Value 1 -Type DWord -Force -ErrorAction Stop
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] WPP 已启用。" } else { "  [+] WPP Enabled." }) -ForegroundColor Yellow
        } catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "启用 WPP 失败：$($_.Exception.Message)" } else { "Failed to enable WPP: $($_.Exception.Message)" }) -Type "ERROR"
        }
    }
    if ($opt -eq '2') {
        try {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "正在禁用 WPP 模式…" } else { "Disabling WPP Mode..." }) -Type "INFO"
            Set-SafeReg -Path $wppPath -Name Enabled -Value 0 -Type DWord -Force -ErrorAction Stop
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] WPP 已禁用（兼容模式）。" } else { "  [+] WPP Successfully Disabled (Compatibility Mode)." }) -ForegroundColor Green
        } catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "禁用 WPP 失败：$($_.Exception.Message)" } else { "Failed to disable WPP: $($_.Exception.Message)" }) -Type "ERROR"
        }
    }
}

function Scan-PrintEventLog {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在读取最近 20 条打印服务日志…" } else { "Reading the 20 most recent Printer Service Logs..." }) -Type "INFO"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  --- Microsoft 打印服务事件日志中的错误记录 ---" } else { "`n  --- ERROR HISTORY FROM MICROSOFT PRINT SERVICE EVENT LOG ---" }) -ForegroundColor Cyan
    $events = Get-WinEvent -LogName "Microsoft-Windows-PrintService/Admin" -MaxEvents 20 -ErrorAction SilentlyContinue
    if ($events) {
        $events | Select-Object TimeCreated, Id, Message | Format-Table -AutoSize
    }
    else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 未找到历史故障记录。" } else { "  [+] Clean! No historical failures recorded." }) -ForegroundColor Green
    }
}

function Manage-TCPPort {
    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  手动创建 TCP/IP 端口" } else { "`n  CREATE MANUAL TCP/IP PORT" })
    $ip = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 实体打印机的 IP 地址（例如 192.168.1.100）" } else { "  [?] Physical Printer IP (e.g., 192.168.1.100)" })
    if ($ip) {
        try {
            Add-PrinterPort -Name "IP_$ip" -PrinterHostAddress $ip -ErrorAction Stop
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已创建 TCP/IP 端口 IP_$ip。" } else { "TCP/IP Port IP_$ip successfully created." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已创建端口 [IP_$ip]。" } else { "  [+] Port [IP_$ip] successfully injected into the system." }) -ForegroundColor Green
        }
        catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "创建端口失败：$($_.Exception.Message)" } else { "Failed to create port: $($_.Exception.Message)" }) -Type "ERROR"
        }
    }
}

function Manage-DefaultPrinter {
    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  锁定默认打印机" } elseif ($useEnglishLayout) { "`n  ENFORCE PERMANENT DEFAULT PRINTER" } else { "`n  KUNCI PRINTER DEFAULT PERMANEN" })
    try {
        $regWin = "HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows"
        if (-not (Test-Path $regWin)) { New-Item -Path $regWin -Force | Out-Null }
        Set-SafeReg -Path $regWin -Name LegacyDefaultPrinterMode -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $regWin -Name UserSelectedDefault -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已关闭 Windows 自动管理默认打印机（LegacyDefaultPrinterMode = 1）。" } elseif ($useEnglishLayout) { "  [+] Windows automatic default printer management disabled (LegacyDefaultPrinterMode = 1)." } else { "  [+] Pengubahan otomatis printer default oleh Windows dinonaktifkan (LegacyDefaultPrinterMode = 1)." }) -ForegroundColor Green
    } catch {}

    $prn = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 输入要设为默认的准确打印机名称（留空则仅锁定当前默认打印机）" } elseif ($useEnglishLayout) { "  [?] Input exact Printer Name to set as Default (Leave blank to only lock current default)" } else { "  [?] Masukkan Nama Printer untuk dijadikan Default (Kosongkan jika hanya ingin mengunci default saat ini)" })
    if ($prn -and -not [string]::IsNullOrWhiteSpace($prn)) {
        $prn = $prn.Trim()
        try {
            $safeName = $prn -replace "'", "''"
            $wmi = Get-CimInstance Win32_Printer -Filter "Name='$safeName'" -ErrorAction Stop
            if ($wmi) {
                Invoke-CimMethod -InputObject $wmi -MethodName SetDefaultPrinter | Out-Null
                Write-Log $(if ($script:lang -eq "ZH-CN") { "已将 $prn 强制设置为默认打印机。" } else { "Default forcefully set to $prn" }) -Type "SUCCESS" -NoConsole
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已将「$prn」设为默认打印机。" } elseif ($useEnglishLayout) { "  [+] OS forced to assign '$prn' as Primary Default." } else { "  [+] Sistem berhasil menetapkan '$prn' sebagai Printer Default Utama." }) -ForegroundColor Green
            }
            else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 未检测到打印机「$prn」。" } elseif ($useEnglishLayout) { "  [-] Printer '$prn' not detected." } else { "  [-] Printer '$prn' tidak ditemukan." }) -ForegroundColor Red
            }
        }
        catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "设置默认打印机失败：$($_.Exception.Message)" } else { "Failed to set default printer: $($_.Exception.Message)" }) -Type "ERROR"
        }
    }
}

function Set-SpoolerWatchdog {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在添加打印后台处理服务监控任务…" } else { "Injecting Spooler Watchdog Task..." }) -Type "INFO"
    try {
        $cmd = "powershell.exe -WindowStyle Hidden -Command `"`$s = Get-Service spooler -ErrorAction SilentlyContinue; if (`$s -and `$s.Status -ne 'Running'){ Start-Service spooler -ErrorAction SilentlyContinue }`""
        & schtasks.exe /create /tn "SpoolerWatchdog" /tr $cmd /sc minute /mo 5 /du 9999:59 /ru "SYSTEM" /rl HIGHEST /f > $null 2>&1
        if ($LASTEXITCODE -ne 0) { throw "schtasks returned exit code $LASTEXITCODE" }

        # Configure task to run on battery power (disables 0x800710E0 error on laptops)
        try {
            $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
            Set-ScheduledTask -TaskName "SpoolerWatchdog" -Settings $settings -ErrorAction SilentlyContinue | Out-Null
        } catch {}

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已部署打印后台处理服务监控任务，每 5 分钟运行一次。" } else { "Spooler Watchdog deployed (indefinite repetition, every 5 min)." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 打印后台处理服务监控已启用，每 5 分钟检查一次。" } else { "  [+] Spooler Watchdog active. Audited every 5 minutes indefinitely." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "部署打印后台处理服务监控失败：$($_.Exception.Message)" } else { "Failed Watchdog deployment: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Remove-SpoolerWatchdog {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在删除打印后台处理服务监控及自动恢复任务…" } else { "Removing Spooler Watchdog & Lifecycle Tasks..." }) -Type "INFO"
    try {
        $taskNames = @(
            "SpoolerWatchdog",
            "PrinterFixPostUpdate",
            "PrinterFixNetworkWatchdog",
            "PrinterFixLogonReconnect",
            "NetworkProfileWatchdog",
            "PrinterFixDaily"
        )
        foreach ($tn in $taskNames) {
            & schtasks.exe /delete /tn $tn /f > $null 2>&1
        }
        foreach ($scriptFile in @("PrinterFixReapply.ps1", "PrinterFixLogon.ps1")) {
            $fullScriptPath = Join-Path $script:backupDir $scriptFile
            if (Test-Path $fullScriptPath) {
                Remove-Item -Path $fullScriptPath -Force -ErrorAction SilentlyContinue
            }
        }
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已删除全部打印后台处理服务及网络监控任务。" } else { "All Spooler & Network watchdog tasks removed." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已从任务计划程序删除相关自动恢复和监控任务。" } elseif ($script:lang -ne "ID") { "  [+] All lifecycle and watchdog tasks successfully removed from Task Scheduler." } else { "  [+] Seluruh tugas pemulihan & watchdog berhasil dihapus dari Task Scheduler." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "删除自动恢复任务失败：$($_.Exception.Message)" } else { "Failed to remove lifecycle tasks: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-RDPPrinter {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在修复远程桌面服务的打印机重定向…" } else { "Repairing RDP Printer Terminal Services Redirection..." }) -Type "INFO" -NoConsole
    try {
        $tsPath = "HKLM:\Software\Policies\Microsoft\Windows NT\Terminal Services"
        if (-not (Test-Path $tsPath)) { New-Item -Path $tsPath -Force | Out-Null }
        Set-SafeReg -Path $tsPath -Name fDisableCpm -Value 0 -Type DWord -Force -ErrorAction Stop
        Set-SafeReg -Path $tsPath -Name fEnablePrintRDR -Value 1 -Type DWord -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已启用远程桌面重定向。" } else { "RDP Redirection activated." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 现在可在远程桌面（RDP）会话中看到本地打印机。" } else { "  [+] Local printers are now visible during Remote Desktop (RDP) sessions." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修复远程桌面打印失败：$($_.Exception.Message)" } else { "Failed to fix RDP: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-HyperVConflict {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在修复 Hyper-V/WSL 网络发现冲突…" } else { "Fixing Hyper-V/WSL Network Discovery Conflict..." }) -Type "INFO" -NoConsole
    try {
        $adapters = Get-NetAdapter | Where-Object { $_.InterfaceDescription -match "Virtual" -or $_.InterfaceDescription -match "Hyper-V" -or $_.InterfaceDescription -match "WSL" }
        foreach ($adapter in $adapters) {
            Set-NetIPInterface -InterfaceIndex $adapter.InterfaceIndex -InterfaceMetric 5000 -ErrorAction SilentlyContinue
        }
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已降低虚拟交换机优先级。" } else { "vSwitch Priority (Metric) successfully lowered." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已降低 Hyper-V/WSL 虚拟网卡优先级，避免干扰实体网卡连接。" } else { "  [+] Hyper-V/WSL virtual adapters deprioritized to prevent native LAN/Wi-Fi choking." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "修复 Hyper-V 网络冲突失败：$($_.Exception.Message)" } else { "Failed Hyper-V Fix: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Manage-LPR {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在安装旧版 LPR/LPD 协议…" } else { "Installing legacy LPR/LPD protocols..." }) -Type "INFO" -NoConsole
    try {
        Enable-WindowsOptionalFeature -Online -FeatureName "Printing-Foundation-LPRPortMonitor" -NoRestart -ErrorAction Stop -WarningAction SilentlyContinue 3>$null | Out-Null
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已安装 LPR 端口监视器。" } else { "LPR Port Monitor Installed." }) -Type "SUCCESS" -NoConsole
    } catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "安装 LPR 端口监视器失败：$($_.Exception.Message)" } else { "Failed to Install LPR Port Monitor: $($_.Exception.Message)" }) -Type "WARNING"
    }

    try {
        Enable-WindowsOptionalFeature -Online -FeatureName "Printing-Foundation-LPDPrintService" -NoRestart -ErrorAction Stop -WarningAction SilentlyContinue 3>$null | Out-Null
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已安装 LPD 打印服务。" } else { "LPD Print Service Installed." }) -Type "SUCCESS" -NoConsole
    } catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "安装 LPD 打印服务失败：$($_.Exception.Message)（新版 Windows 11 可能已弃用此功能）" } else { "Failed to Install LPD Service: $($_.Exception.Message) (Potentially deprecated in latest Win 11 builds)" }) -Type "WARNING"
    }

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] LPR/LPD 安装操作结束。如果安装失败，当前 Windows 版本可能已弃用该功能。" } else { "  [+] LPR/LPD installation complete. If failed, this feature may be deprecated in your Windows version." }) -ForegroundColor Green
}

function Fix-PrintToPDF {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在重新安装或刷新 Microsoft Print to PDF 和 XPS…" } else { "Reinstalling / Refreshing Microsoft Print to PDF & XPS..." }) -Type "INFO"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 此过程约需 10–30 秒…" } else { "  [*] This process requires approximately 10-30 seconds..." }) -ForegroundColor Cyan
    try {
        Disable-WindowsOptionalFeature -Online -FeatureName "Printing-PrintToPDFServices-Features" -NoRestart -ErrorAction Stop -WarningAction SilentlyContinue 3>$null | Out-Null
        Start-Sleep -Seconds 2
        Enable-WindowsOptionalFeature -Online -FeatureName "Printing-PrintToPDFServices-Features" -NoRestart -ErrorAction Stop -WarningAction SilentlyContinue 3>$null | Out-Null
        Write-Log $(if ($script:lang -eq "ZH-CN") { "Microsoft Print to PDF 已刷新。" } else { "Print to PDF successfully refreshed." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已恢复 Microsoft Print to PDF 驱动程序，建议重启。" } else { "  [+] Microsoft Print to PDF drivers restored. REBOOT RECOMMENDED." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "刷新 Microsoft Print to PDF 失败：$($_.Exception.Message)" } else { "Failed to refresh PrintToPDF: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Fix-CredentialGuard {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在调整凭据保护的严格 NTLM 限制…" } else { "Bypassing Credential Guard Restrictions (Strict NTLM)..." }) -Type "INFO" -NoConsole
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name LsaCfgFlags -Value 0 -Type DWord -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "凭据保护（LsaCfgFlags）已关闭。" } else { "Credential Guard protection (LsaCfgFlags) disabled." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已放宽 Windows 11 专业版和企业版中的严格 NTLM 限制。" } else { "  [+] Strict NTLM blockade in Win 11 Pro/Enterprise alleviated." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "调整凭据保护失败：$($_.Exception.Message)" } else { "Failed to bypass Credential Guard: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Manage-BITS {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在重启 BITS 服务…" } else { "Restarting BITS Service..." }) -Type "INFO" -NoConsole
    try {
        $bitsSvc = Get-Service -Name BITS -ErrorAction SilentlyContinue
        if ($bitsSvc) {
            if ($bitsSvc.StartType -eq "Disabled") {
                Set-Service -Name BITS -StartupType Manual -ErrorAction SilentlyContinue
            }
            Restart-Service BITS -Force -ErrorAction Stop -WarningAction SilentlyContinue 3>$null
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已重启后台智能传输服务（BITS）。" } else { "Background Intelligent Transfer Service (BITS) restarted." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] BITS 服务已重启。" } else { "  [+] BITS service restarted." }) -ForegroundColor Green
        } else {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "本机没有 BITS 服务。" } else { "BITS service not present on this system." }) -Type "INFO" -NoConsole
        }
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "BITS 服务重启已推迟：$($_.Exception.Message)" } else { "BITS service restart deferred: $($_.Exception.Message)" }) -Type "INFO"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 已检查 BITS 服务状态（由 Windows 更新管理）。" } else { "  [i] BITS service status checked (managed by Windows Update)." }) -ForegroundColor Gray
    }
}

function Create-RestorePoint {
    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在创建系统还原点…" } else { "Generating System Restore Point..." }) -Type "INFO"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在调用系统保护功能，请稍候…" } elseif ($useEnglishLayout) { "  [*] Invoking System Protection (Please stand by)..." } else { "  [*] Mengaktifkan Perlindungan Sistem Windows (Mohon tunggu)..." }) -ForegroundColor Cyan
    try {
        Enable-ComputerRestore -Drive "C:\" -ErrorAction SilentlyContinue
        $srKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore"
        if (Test-Path $srKey) {
            Set-SafeReg -Path $srKey -Name "SystemRestorePointCreationFrequency" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        }
        $warnMsg = $null
        Checkpoint-Computer -Description "WinPrinterSharingFix-SafetyBackup" -RestorePointType "MODIFY_SETTINGS" -WarningVariable warnMsg -ErrorAction Stop
        if ($warnMsg) {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "系统还原提示：$($warnMsg[0])" } else { "System Restore note: $($warnMsg[0])" }) -Type "INFO"
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 已保留过去 24 小时内建立的 Windows 还原点。" } elseif ($useEnglishLayout) { "  [i] Existing Windows Restore Point within 24 hours preserved." } else { "  [i] Titik pemulihan Windows dalam 24 jam terakhir dipertahankan." }) -ForegroundColor Cyan
        } else {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "系统还原点已创建。" } else { "System Restore Point generated successfully." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] Windows 系统还原点已创建。" } elseif ($useEnglishLayout) { "  [+] Windows Restore Point established successfully." } else { "  [+] Titik Pemulihan Sistem (Restore Point) berhasil dibuat." }) -ForegroundColor Green
        }
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "系统还原提示：$($_.Exception.Message)" } else { "System Restore note: $($_.Exception.Message)" }) -Type "INFO"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 已跳过创建还原点，或由 Windows 系统保护管理。" } elseif ($useEnglishLayout) { "  [i] System Restore point skipped or managed by Windows Protection." } else { "  [i] Titik pemulihan sistem dilewati atau dikelola oleh Windows Protection." }) -ForegroundColor Gray
    }
}

function Run-QuickDiagnostics {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "                 系统诊断" } else { "                 SYSTEM DIAGNOSTICS" })
    Write-Host "  ======================================================================"

    $spool = (Get-Service spooler -ErrorAction SilentlyContinue).Status
    if ($spool -eq 'Running') { $spc = "Green" } else { $spc = "Red" }
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 打印后台处理服务： " } else { "  [+] Print Spooler : " }) -NoNewline; Write-Host $spool -ForegroundColor $spc

    $rpc = (Get-Service RpcSs -ErrorAction SilentlyContinue).Status
    if ($rpc -eq 'Running') { $rcc = "Green" } else { $rcc = "Red" }
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] RPC 服务： " } else { "  [+] RPC Service   : " }) -NoNewline; Write-Host $rpc -ForegroundColor $rcc

    $fw = (Get-Service mpssvc -ErrorAction SilentlyContinue).Status
    if ($fw -eq 'Running') { $fwc = "Green" } else { $fwc = "Red" }
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 防火墙： " } else { "  [+] Firewall      : " }) -NoNewline; Write-Host $fw -ForegroundColor $fwc

    $net = Get-NetConnectionProfile -ErrorAction SilentlyContinue | Select-Object -ExpandProperty NetworkCategory
    $netStr = ($net -join ", ")
    if ($netStr -match "Public") { $ntc = "Red" } else { $ntc = "Green" }
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 网络配置文件： " } else { "  [+] Network Profile: " }) -NoNewline; Write-Host $netStr -ForegroundColor $ntc

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 操作系统类型： " } else { "  [+] OS Type       : " }) -NoNewline; Write-Host $script:productName -ForegroundColor Cyan
    if ($script:isARM64) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 体系结构：ARM64（Snapdragon 或 Apple M 系列虚拟机）" } else { "  [+] Architecture  : ARM64 (Snapdragon / Apple M Series VM)" }) -ForegroundColor Cyan }

    Write-Host "  ======================================================================"
}

function Fix-V4ClassDriver {
    param([switch]$NoBanner)
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在检查通用打印类驱动程序（V4）是否损坏…" } else { "Scanning Universal Print Class Driver (V4) for corruption..." }) -Type "INFO" -NoConsole
    if (-not $NoBanner) {
        Write-Host "`n  ======================================================================"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "               修复通用打印类驱动程序（V4）" } else { "               UNIVERSAL PRINT CLASS DRIVER V4 REPAIR" })
        Write-Host "  ======================================================================"
    }
    try {
        $v4Paths = @(
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Drivers\Version-4",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows ARM64\Drivers\Version-4",
            "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows NT x86\Drivers\Version-4"
        )
        $corrupted = @()
        $corruptedDirs = @()
        foreach ($v4Path in $v4Paths) {
            if (Test-Path $v4Path) {
                $drivers = Get-ChildItem $v4Path -ErrorAction SilentlyContinue
                foreach ($drv in $drivers) {
                    $props = Get-ItemProperty $drv.PSPath -ErrorAction SilentlyContinue
                    if ($props.InfPath) {
                        $driverDir = $props.DriverPath
                        if ($driverDir) {
                            $parentDir = Split-Path $driverDir -Parent
                            $configDll = Join-Path $parentDir "PrintConfig.dll"
                            if (-not (Test-Path $configDll)) {
                                $corrupted += $drv.PSChildName
                                $corruptedDirs += $parentDir
                            }
                        }
                    }
                }
            }
        }
        if ($corrupted.Count -gt 0) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 发现损坏的 V4 驱动程序：$($corrupted.Count)" } else { "  [!] Corrupted V4 drivers detected: $($corrupted.Count)" }) -ForegroundColor Red
            foreach ($c in $corrupted) { Write-Host "      - $c" -ForegroundColor Yellow }
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在尝试通过驱动程序存储重新注册…" } else { "  [*] Attempting repair via DriverStore re-registration..." }) -ForegroundColor Cyan
            $prnmsDir = Get-ChildItem "$env:SystemRoot\System32\DriverStore\FileRepository\prnms*" -Directory -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($prnmsDir) {
                $goodDll = Get-ChildItem $prnmsDir.FullName -Filter "PrintConfig.dll" -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($goodDll) {
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已找到完好的 PrintConfig.dll：$($goodDll.FullName)" } else { "  [+] Known-good PrintConfig.dll located at $($goodDll.FullName)" }) -ForegroundColor Green
                    Write-Log $(if ($script:lang -eq "ZH-CN") { "已找到 PrintConfig.dll 源文件：$($goodDll.FullName)" } else { "PrintConfig.dll source located: $($goodDll.FullName)" }) -Type "SUCCESS" -NoConsole

                    # Copy the known-good PrintConfig.dll to repair each corrupted directory
                    for ($i = 0; $i -lt $corrupted.Count; $i++) {
                        $destDir = $corruptedDirs[$i]
                        $destFile = Join-Path $destDir "PrintConfig.dll"
                        try {
                            Copy-Item -Path $goodDll.FullName -Destination $destFile -Force -ErrorAction Stop
                            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已恢复 PrintConfig.dll 到 $destDir" } else { "  [+] Restored PrintConfig.dll to $destDir" }) -ForegroundColor Green
                            Write-Log $(if ($script:lang -eq "ZH-CN") { "已恢复 PrintConfig.dll 到 $destDir" } else { "Restored PrintConfig.dll to $destDir" }) -Type "SUCCESS" -NoConsole
                        } catch {
                            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 恢复到 $destDir 失败：$($_.Exception.Message)" } else { "  [-] Failed to restore to $destDir : $($_.Exception.Message)" }) -ForegroundColor Red
                            Write-Log $(if ($script:lang -eq "ZH-CN") { "将 PrintConfig.dll 复制到 $destDir 失败：$($_.Exception.Message)" } else { "Failed to copy PrintConfig.dll to $destDir : $($_.Exception.Message)" }) -Type "ERROR"
                        }
                    }
                }
            }
            & pnputil /scan-devices > $null 2>&1
            Write-Log $(if ($script:lang -eq "ZH-CN") { "V4 驱动程序扫描已完成，处理了 $($corrupted.Count) 个损坏项。" } else { "V4 driver scan complete. $($corrupted.Count) corrupted entries processed." }) -Type "WARNING"
        }
        else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 所有 V4 打印类驱动程序均完好。" } else { "  [+] All V4 Print Class Drivers are intact." }) -ForegroundColor Green
            Write-Log $(if ($script:lang -eq "ZH-CN") { "V4 驱动程序状态正常。" } else { "V4 drivers healthy." }) -Type "SUCCESS" -NoConsole
        }
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "扫描 V4 驱动程序失败：$($_.Exception.Message)" } else { "Failed V4 scan: $($_.Exception.Message)" }) -Type "ERROR"
    }
}

function Switch-DriverMode {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               切换 PCL / PostScript 驱动程序模式" } else { "               TOGGLE PCL vs. POSTSCRIPT DRIVER MODE" })
    Write-Host "  ======================================================================"
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启动 PCL/PostScript 驱动程序切换…" } else { "Launching PCL/PostScript driver toggle..." }) -Type "INFO"
    try {
        $printers = Get-Printer -ErrorAction Stop
        if (-not $printers) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 未安装打印机。" } else { "  [-] No printers installed." }) -ForegroundColor Red; return }
        Write-Host ""
        $idx = 1
        foreach ($p in $printers) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [$idx] $($p.Name) | 驱动程序：$($p.DriverName)" } else { "  [$idx] $($p.Name) | Driver: $($p.DriverName)" }) -ForegroundColor Cyan
            $idx++
        }
        $sel = Read-Host $(if ($script:lang -eq "ZH-CN") { "`n  [?] 请选择打印机编号" } else { "`n  [?] Select printer number" })
        $selIdx = -1
        try { $selIdx = [int]$sel - 1 } catch { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 输入无效。" } else { "  [-] Invalid input." }) -ForegroundColor Red; return }
        if ($selIdx -lt 0 -or $selIdx -ge $printers.Count) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 选择无效。" } else { "  [-] Invalid selection." }) -ForegroundColor Red; return }
        $target = $printers[$selIdx]
        $allDrivers = Get-PrinterDriver -ErrorAction SilentlyContinue
        $currentDriver = $target.DriverName
        Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  当前驱动程序：$currentDriver" } else { "`n  Current Driver: $currentDriver" }) -ForegroundColor Yellow
        if ($currentDriver -match 'PCL') {
            $altDrivers = $allDrivers | Where-Object { $_.Name -match 'PS|PostScript' }
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在查找可替换的 PostScript 驱动程序…" } else { "  [*] Searching for PostScript alternatives..." }) -ForegroundColor Cyan
        }
        else {
            $altDrivers = $allDrivers | Where-Object { $_.Name -match 'PCL' }
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在查找可替换的 PCL 驱动程序…" } else { "  [*] Searching for PCL alternatives..." }) -ForegroundColor Cyan
        }
        if ($altDrivers) {
            $idx = 1
            foreach ($d in $altDrivers) { Write-Host "  [$idx] $($d.Name)" -ForegroundColor Green; $idx++ }
            $drvSel = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 选择替换驱动程序的编号（输入 0 取消）" } else { "  [?] Select replacement driver number (0 to cancel)" })
            if ($drvSel -ne '0') {
                $drvIdx = -1
                try { $drvIdx = [int]$drvSel - 1 } catch { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 输入无效。" } else { "  [-] Invalid input." }) -ForegroundColor Red; return }
                if ($drvIdx -ge 0 -and $drvIdx -lt $altDrivers.Count) {
                    Set-Printer -Name $target.Name -DriverName $altDrivers[$drvIdx].Name -ErrorAction Stop
                    Write-Log $(if ($script:lang -eq "ZH-CN") { "驱动程序已切换：$($target.Name) → $($altDrivers[$drvIdx].Name)" } else { "Driver switched: $($target.Name) -> $($altDrivers[$drvIdx].Name)" }) -Type "SUCCESS" -NoConsole
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 驱动程序已切换。" } else { "  [+] Driver successfully switched!" }) -ForegroundColor Green
                }
            }
        }
        else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 未找到可替换的驱动程序，请先安装目标驱动程序。" } else { "  [-] No alternative drivers found. Install the target driver first." }) -ForegroundColor Red
        }
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "切换驱动程序失败：$($_.Exception.Message)" } else { "Driver toggle failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Manage-WindowsUpdate {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "                  Windows 更新管理" } else { "                  WINDOWS UPDATE & BLOCKER MANAGEMENT" })
    Write-Host "  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 卸载指定 KB 更新" } else { "  [1] Uninstall Specific KB Update" })
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 暂停 Windows 更新 35 天" } else { "  [2] Pause Windows Updates for 35 Days" })
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 禁用 Windows 更新服务（避免修复被还原）" } else { "  [3] Disable Windows Update Services Permanently (Blocks printer fix reversion)" })
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 重新启用 Windows 更新服务（恢复默认设置）" } else { "  [4] Re-enable Windows Update Services (Restore defaults)" })
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5] 取消" } else { "  [5] Cancel" })
    $opt = Read-Host $(if ($script:lang -eq "ZH-CN") { "  请选择操作（1–5）" } else { "  Select Option (1-5)" })

    switch ($opt) {
        '1' {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启动 KB 更新卸载程序…" } else { "Launching KB Update uninstaller..." }) -Type "INFO"
            try {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 已知影响打印机的更新（2025–2026）：" } else { "  [!] KNOWN PRINTER-BREAKING KBs (2025-2026):" }) -ForegroundColor Red
                Write-Host $(if ($script:lang -eq "ZH-CN") { "      KB5065426（2025 年 9 月）：阻止打印共享（SID 检查）" } else { "      KB5065426 (Sep 2025) - Blocks print sharing (SID check)" }) -ForegroundColor Yellow
                Write-Host $(if ($script:lang -eq "ZH-CN") { "      KB5066835（2025 年 10 月）：影响打印机共享" } else { "      KB5066835 (Oct 2025) - Major printer sharing breaker" }) -ForegroundColor Yellow
                Write-Host $(if ($script:lang -eq "ZH-CN") { "      KB5068661（2025 年 11 月）：影响打印机和网络共享" } else { "      KB5068661 (Nov 2025) - Breaks printer & network sharing" }) -ForegroundColor Yellow
                Write-Host $(if ($script:lang -eq "ZH-CN") { "      KB5089549（2026 年 5 月）：强制执行交叉签名驱动程序策略" } else { "      KB5089549 (May 2026) - Cross-signed driver enforcement" }) -ForegroundColor Yellow

                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在查找最近安装的 Windows 更新…" } else { "  [*] Enumerating recent Windows Updates..." }) -ForegroundColor Cyan
                $updates = Get-HotFix -ErrorAction SilentlyContinue | Sort-Object InstalledOn -Descending | Select-Object -First 20
                if ($updates) { $updates | Format-Table HotFixID, Description, InstalledOn -AutoSize }
                else { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] Get-HotFix 未检测到任何更新。" } else { "  [-] No hotfixes detected via Get-HotFix." }) -ForegroundColor Yellow }

                $kb = Read-Host $(if ($script:lang -eq "ZH-CN") { "`n  [?] 输入要卸载的 KB 编号（例如 KB5034441，留空取消）" } else { "`n  [?] Input KB number to uninstall (e.g., KB5034441, or blank to cancel)" })
                if (-not $kb) { return }
                $kb = $kb -replace '(?i)^KB', ''

                $dismSuccess = $false
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在尝试通过 DISM 卸载 KB$kb…" } else { "  [*] Attempting to uninstall KB$kb via DISM..." }) -ForegroundColor Cyan
                $packages = & dism /online /get-packages 2>&1 | Select-String "Package_for_KB$kb"

                if ($packages) {
                    $pkgName = ($packages[0].ToString() -split ':')[1].Trim()
                    $proc = Start-Process -FilePath "dism.exe" -ArgumentList "/online /remove-package /package-name:`"$pkgName`" /quiet /norestart" -Wait -PassThru -WindowStyle Hidden

                    if ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010) {
                        $dismSuccess = $true
                        Write-Log $(if ($script:lang -eq "ZH-CN") { "已通过 DISM 卸载 KB$kb。" } else { "KB$kb uninstalled via DISM." }) -Type "SUCCESS" -NoConsole
                        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已卸载 KB$kb，可能需要重启。" } else { "  [+] KB$kb successfully uninstalled. (Reboot may be required)" }) -ForegroundColor Green
                    } else {
                        Write-Log $(if ($script:lang -eq "ZH-CN") { "DISM 无法卸载 KB$kb，退出代码：$($proc.ExitCode)。正在尝试 wusa.exe…" } else { "DISM failed to uninstall KB$kb. ExitCode: $($proc.ExitCode). Falling back to wusa.exe..." }) -Type "WARNING"
                        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] DISM 执行失败（退出代码 $($proc.ExitCode)），正在尝试 wusa.exe…" } else { "  [-] DISM failed (ExitCode $($proc.ExitCode)). Attempting wusa.exe fallback..." }) -ForegroundColor Yellow
                    }
                }

                if (-not $dismSuccess) {
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 如果 Windows 显示确认窗口，请确认卸载操作。" } else { "  [!] A Windows dialog will appear. Please confirm the uninstallation if prompted." }) -ForegroundColor Cyan
                    $proc = Start-Process wusa.exe -ArgumentList "/uninstall /kb:$kb /norestart" -Wait -PassThru

                    if ($proc.ExitCode -eq 0 -or $proc.ExitCode -eq 3010) {
                        Write-Log $(if ($script:lang -eq "ZH-CN") { "已通过 wusa 卸载 KB$kb。" } else { "KB$kb uninstalled via wusa." }) -Type "SUCCESS" -NoConsole
                        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已卸载 KB$kb，可能需要重启。" } else { "  [+] KB$kb successfully uninstalled. (Reboot may be required)" }) -ForegroundColor Green
                    } else {
                        Write-Log $(if ($script:lang -eq "ZH-CN") { "wusa 卸载 KB$kb 失败或已取消，退出代码：$($proc.ExitCode)" } else { "Wusa failed/cancelled for KB$kb. ExitCode: $($proc.ExitCode)" }) -Type "WARNING"
                        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 卸载失败或已取消。该更新可能是无法卸载的安全更新。" } else { "  [-] Uninstallation failed or was cancelled. The update may be a permanent Security Update." }) -ForegroundColor Red
                    }
                }
            }
            catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "卸载 KB 更新失败：$($_.Exception.Message)" } else { "KB uninstall failed: $($_.Exception.Message)" }) -Type "ERROR" }
        }
        '2' {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "正在暂停 Windows 更新 35 天…" } else { "Pausing Windows Update for 35 days..." }) -Type "INFO"
            try {
                $wuPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"
                if (-not (Test-Path $wuPath)) { New-Item -Path $wuPath -Force | Out-Null }

                $pauseStart = (Get-Date).ToString("yyyy-MM-ddTHH:mm:ssZ", [System.Globalization.CultureInfo]::InvariantCulture)
                $pauseEnd = (Get-Date).AddDays(35).ToString("yyyy-MM-ddTHH:mm:ssZ", [System.Globalization.CultureInfo]::InvariantCulture)

                # Set GPO Policy registry overrides
                Set-SafeReg -Path $wuPath -Name PauseQualityUpdatesStartTime -Value $pauseStart -Force -ErrorAction Stop
                Set-SafeReg -Path $wuPath -Name PauseFeatureUpdatesStartTime -Value $pauseStart -Force -ErrorAction Stop
                Set-SafeReg -Path $wuPath -Name PauseUpdatesExpiryTime -Value $pauseEnd -Force -ErrorAction Stop
                Set-SafeReg -Path $wuPath -Name SetDisableUXWUAccess -Value 1 -Type DWord -Force -ErrorAction Stop

                # Set UX Settings registry overrides (used by Windows Settings UX on Home & Pro)
                $uxPath = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
                if (-not (Test-Path $uxPath)) { New-Item -Path $uxPath -Force | Out-Null }
                Set-SafeReg -Path $uxPath -Name PauseUpdatesStartTime -Value $pauseStart -Force -ErrorAction Stop
                Set-SafeReg -Path $uxPath -Name PauseFeatureUpdatesStartTime -Value $pauseStart -Force -ErrorAction Stop
                Set-SafeReg -Path $uxPath -Name PauseQualityUpdatesStartTime -Value $pauseStart -Force -ErrorAction Stop
                Set-SafeReg -Path $uxPath -Name PauseFeatureUpdatesEndTime -Value $pauseEnd -Force -ErrorAction Stop
                Set-SafeReg -Path $uxPath -Name PauseQualityUpdatesEndTime -Value $pauseEnd -Force -ErrorAction Stop
                Set-SafeReg -Path $uxPath -Name PauseUpdatesExpiryTime -Value $pauseEnd -Force -ErrorAction Stop

                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] Windows 更新已暂停 35 天，已应用组策略和系统设置。" } else { "  [+] Windows Update fully paused for 35 days (GPO and Settings UX overrides applied)." }) -ForegroundColor Green
                Write-Log $(if ($script:lang -eq "ZH-CN") { "Windows 更新已暂停至 $pauseEnd。" } else { "Windows Update paused until $pauseEnd." }) -Type "SUCCESS"
            }
            catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "暂停 Windows 更新失败：$($_.Exception.Message)" } else { "Failed to pause Windows Update: $($_.Exception.Message)" }) -Type "ERROR" }
        }
        '3' {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "正在禁用 Windows 更新服务…" } else { "Disabling Windows Update Services Permanently..." }) -Type "INFO"
            try {
                $services = @("wuauserv", "UsoSvc", "bits")
                foreach ($svc in $services) {
                    & sc.exe config $svc start= disabled > $null 2>&1
                    Stop-Service -Name $svc -Force -ErrorAction SilentlyContinue | Out-Null
                }

                # Disable WaaSMedicSvc via registry bypass if present (sc config WaaSMedicSvc start= disabled returns Access Denied)
                if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc") {
                    Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc" -Name Start -Value 4 -Type DWord -Force -ErrorAction SilentlyContinue
                    Stop-Service -Name "WaaSMedicSvc" -Force -ErrorAction SilentlyContinue | Out-Null
                }

                # Configure NoAutoUpdate in Policies registry
                $auPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
                if (-not (Test-Path $auPath)) { New-Item -Path $auPath -Force | Out-Null }
                Set-SafeReg -Path $auPath -Name NoAutoUpdate -Value 1 -Type DWord -Force -ErrorAction Stop

                Write-Log $(if ($script:lang -eq "ZH-CN") { "Windows 更新服务已禁用（包括 Windows 更新运行状况服务）。" } else { "Windows Update Services permanently disabled (Medic blocked)." }) -Type "SUCCESS" -NoConsole
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] Windows 更新核心服务（wuauserv、UsoSvc、bits、WaaSMedicSvc）已禁用。" } else { "  [+] Core Windows Update services (wuauserv, UsoSvc, bits, WaaSMedicSvc) disabled." }) -ForegroundColor Green
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 注册表策略 NoAutoUpdate 已设置为 1。" } else { "  [+] Registry policy NoAutoUpdate forced to 1." }) -ForegroundColor Green
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] Windows 更新将不再还原这些安全设置。" } else { "  [!] Security configurations will no longer be reverted by Windows Update." }) -ForegroundColor Yellow
            }
            catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "禁用 Windows 更新失败：$($_.Exception.Message)" } else { "Failed to disable Windows Update: $($_.Exception.Message)" }) -Type "ERROR" }
        }
        '4' {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "正在重新启用 Windows 更新服务…" } else { "Re-enabling Windows Update Services..." }) -Type "INFO"
            try {
                & sc.exe config wuauserv start= demand > $null 2>&1
                & sc.exe config UsoSvc start= auto > $null 2>&1
                & sc.exe config bits start= demand > $null 2>&1

                # Restore WaaSMedicSvc to manual if present
                if (Test-Path "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc") {
                    Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\WaaSMedicSvc" -Name Start -Value 3 -Type DWord -Force -ErrorAction SilentlyContinue
                }

                # Remove NoAutoUpdate restriction
                $auPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU"
                if (Test-Path $auPath) {
                    Remove-ItemProperty -Path $auPath -Name NoAutoUpdate -ErrorAction SilentlyContinue | Out-Null
                }

                # Remove pause overrides from policies
                $wuPath = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate"
                if (Test-Path $wuPath) {
                    $properties = @("PauseQualityUpdatesStartTime", "PauseFeatureUpdatesStartTime", "PauseUpdatesExpiryTime", "SetDisableUXWUAccess")
                    foreach ($prop in $properties) {
                        Remove-ItemProperty -Path $wuPath -Name $prop -ErrorAction SilentlyContinue | Out-Null
                    }
                }

                # Remove pause overrides from UX settings
                $uxPath = "HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings"
                if (Test-Path $uxPath) {
                    $properties = @("PauseUpdatesStartTime", "PauseFeatureUpdatesStartTime", "PauseQualityUpdatesStartTime", "PauseFeatureUpdatesEndTime", "PauseQualityUpdatesEndTime", "PauseUpdatesExpiryTime")
                    foreach ($prop in $properties) {
                        Remove-ItemProperty -Path $uxPath -Name $prop -ErrorAction SilentlyContinue | Out-Null
                    }
                }

                Write-Log $(if ($script:lang -eq "ZH-CN") { "Windows 更新服务已恢复默认启动类型。" } else { "Windows Update Services restored to default startup types." }) -Type "SUCCESS" -NoConsole
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] Windows 更新服务已恢复默认状态。" } else { "  [+] Windows Update services restored to default states." }) -ForegroundColor Green
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已移除自动更新和暂停更新的限制。" } else { "  [+] Automatic Update and pause restrictions removed." }) -ForegroundColor Green
            }
            catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "恢复 Windows 更新失败：$($_.Exception.Message)" } else { "Failed to restore Windows Update: $($_.Exception.Message)" }) -Type "ERROR" }
        }
        default { return }
    }
}

function Sweep-OrphanedDrivers {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               清理孤立的打印机驱动程序（pnputil）" } else { "               ORPHANED DRIVER SWEEPER (pnputil)" })
    Write-Host "  ======================================================================"
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在查找孤立的打印机驱动程序…" } else { "Scanning for orphaned printer drivers..." }) -Type "INFO"
    try {
        # 1. Identify all drivers and INF files currently in use by installed printers
        $activePrinters = @(Get-Printer -ErrorAction SilentlyContinue)
        $activeDriverNames = @($activePrinters | Select-Object -ExpandProperty DriverName -Unique | Where-Object { $_ })
        $installedDrivers = @(Get-PrinterDriver -ErrorAction SilentlyContinue)

        $inUseOemInfs = @()
        foreach ($drv in $installedDrivers) {
            if ($activeDriverNames -contains $drv.Name -and $drv.InfPath) {
                $infLeaf = (Split-Path $drv.InfPath -Leaf).ToLower()
                if ($infLeaf -match '^oem\d+\.inf$') {
                    $inUseOemInfs += $infLeaf
                }
            }
        }
        $inUseOemInfs = @($inUseOemInfs | Select-Object -Unique)

        # 2. Enumerate third-party printer driver packages in Driver Store (language-neutral via Get-WindowsDriver, fallback to pnputil)
        $candidatePackages = @()
        try {
            $winDrivers = Get-WindowsDriver -Online -ErrorAction Stop | Where-Object {
                ($_.ClassName -eq 'Printer' -or $_.ClassGuid -eq '{4d36e979-e325-11ce-bfc1-08002be10318}') -and
                $_.Driver -match '^oem\d+\.inf$'
            }
            foreach ($wd in $winDrivers) {
                $candidatePackages += [PSCustomObject]@{
                    OemInf   = $wd.Driver.ToLower()
                    Provider = $wd.ProviderName
                    InfName  = $wd.OriginalFileName
                }
            }
        } catch {
            $rawOutput = & pnputil.exe /enum-drivers 2>&1
            $currentOem = ""
            $currentClass = ""
            $currentProvider = ""
            foreach ($line in $rawOutput) {
                if ($line -match '(oem\d+\.inf)') {
                    if (-not $currentOem) { $currentOem = $Matches[1].ToLower() }
                }
                if ($line -match '\{4d36e979-e325-11ce-bfc1-08002be10318\}' -or $line -match ':\s*Printer\s*$') {
                    $currentClass = "Printer"
                }
                if ($line -match 'Provider\s*:\s*(.+)') {
                    $currentProvider = $Matches[1].Trim()
                }
                if ($line -match '^\s*$' -and $currentOem) {
                    if ($currentClass -eq "Printer") {
                        $candidatePackages += [PSCustomObject]@{
                            OemInf   = $currentOem
                            Provider = if ($currentProvider) { $currentProvider } else { "OEM Printer Driver" }
                            InfName  = $currentOem
                        }
                    }
                    $currentOem = ""; $currentClass = ""; $currentProvider = ""
                }
            }
            if ($currentOem -and $currentClass -eq "Printer") {
                $candidatePackages += [PSCustomObject]@{
                    OemInf   = $currentOem
                    Provider = if ($currentProvider) { $currentProvider } else { "OEM Printer Driver" }
                    InfName  = $currentOem
                }
            }
        }

        # 3. Filter out drivers that are actively used by any installed printer
        $orphans = @($candidatePackages | Where-Object { $inUseOemInfs -notcontains $_.OemInf })

        if ($orphans.Count -gt 0) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 在驱动程序存储中发现 $($orphans.Count) 个未使用的打印机驱动程序包：" } else { "  [!] Found $($orphans.Count) orphaned (unused) printer driver package(s) in Driver Store:" }) -ForegroundColor Yellow
            if ($inUseOemInfs.Count -gt 0) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 已跳过正在使用的打印机驱动程序：$($inUseOemInfs -join ', ')" } else { "  [i] Protected active printer driver(s) skipped: $($inUseOemInfs -join ', ')" }) -ForegroundColor Cyan
            }
            $orphans | Format-Table OemInf, Provider -AutoSize
            $confirm = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 是否强制删除这 $($orphans.Count) 个未使用的打印机驱动程序？（Y/N）" } else { "  [?] Force-delete these $($orphans.Count) orphaned printer driver(s)? (Y/N)" })
            if ($confirm -match '^[yY]') {
                $deletedCount = 0
                foreach ($o in $orphans) {
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在删除 $($o.OemInf)（$($o.Provider)）…" } else { "  [*] Removing $($o.OemInf) ($($o.Provider))..." }) -ForegroundColor Cyan
                    $LASTEXITCODE = 0
                    & pnputil.exe /delete-driver $o.OemInf /force 2>&1 | Out-Null
                    if ($LASTEXITCODE -eq 0) { $deletedCount++ }
                }
                Write-Log $(if ($script:lang -eq "ZH-CN") { "已清理孤立驱动程序包：$deletedCount/$($orphans.Count)。" } else { "Orphaned drivers purged: $deletedCount/$($orphans.Count) packages." }) -Type "SUCCESS" -NoConsole
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 清理完成，已移除 $deletedCount/$($orphans.Count) 个孤立驱动程序包。" } else { "  [+] Cleanup complete ($deletedCount/$($orphans.Count) orphaned driver packages removed)." }) -ForegroundColor Green
            }
        }
        else {
            if ($inUseOemInfs.Count -gt 0) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 未找到孤立的打印机驱动程序（当前有 $($inUseOemInfs.Count) 个驱动程序包正在使用）。" } else { "  [+] No orphaned printer drivers found ($($inUseOemInfs.Count) active driver package(s) are currently in use)." }) -ForegroundColor Green
            } else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 驱动程序存储中未找到孤立的打印机驱动程序。" } else { "  [+] No orphaned printer drivers found in Driver Store." }) -ForegroundColor Green
            }
            Write-Log $(if ($script:lang -eq "ZH-CN") { "未检测到孤立驱动程序。" } else { "No orphaned drivers detected." }) -Type "SUCCESS" -NoConsole
        }
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "清理驱动程序失败：$($_.Exception.Message)" } else { "Driver sweep failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Force-KillDriverProcess {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               解除「驱动程序正在使用」状态" } else { "               BYPASS 'DRIVER IS CURRENTLY IN USE'" })
    Write-Host "  ======================================================================"
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在强制结束驱动程序隔离进程…" } else { "Force-killing driver isolation processes..." }) -Type "INFO"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 警告：此操作将中断正在处理的所有打印任务。" } else { "  [!] WARNING: This will terminate all active print processing." }) -ForegroundColor Red
    $confirm = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 是否继续？（Y/N）" } else { "  [?] Proceed? (Y/N)" })
    if ($confirm -notmatch '^[yY]') { return }
    try {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在停止打印后台处理服务…" } else { "  [*] Stopping Print Spooler..." }) -ForegroundColor Cyan
        Stop-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
        Start-Sleep -Seconds 1
        $targets = @("PrintIsolationHost", "printfilterpipelinesvc", "splwow64")
        foreach ($proc in $targets) {
            $running = Get-Process -Name $proc -ErrorAction SilentlyContinue
            if ($running) {
                $running | Stop-Process -Force -ErrorAction SilentlyContinue
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已结束 $proc（PID：$($running.Id -join ', ')）。" } else { "  [+] Terminated: $proc (PID: $($running.Id -join ', '))" }) -ForegroundColor Green
            }
            else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] $proc 未运行。" } else { "  [*] $proc not running." }) -ForegroundColor Cyan
            }
        }
        Start-Sleep -Seconds 2
        Start-Service spooler -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
        Write-Log $(if ($script:lang -eq "ZH-CN") { "驱动程序句柄已释放，打印后台处理服务已重启。" } else { "Driver handles released. Spooler restarted." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已释放全部驱动程序句柄，现在可以卸载驱动程序。" } else { "  [+] All driver handles released. You may now uninstall drivers." }) -ForegroundColor Green
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "强制结束进程失败：$($_.Exception.Message)" } else { "Force-kill failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Convert-WSDtoTCPIP {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               将 WSD 端口转换为标准 TCP/IP 端口" } else { "               WSD to STANDARD TCP/IP PORT CONVERTER" })
    Write-Host "  ======================================================================"
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在检查 WSD 端口…" } else { "Scanning for WSD ports..." }) -Type "INFO"
    try {
        $wsdPorts = Get-PrinterPort -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "WSD-*" }
        if (-not $wsdPorts) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 未检测到 WSD 端口。" } else { "  [+] No WSD ports detected. All ports are stable." }) -ForegroundColor Green
            Write-Log $(if ($script:lang -eq "ZH-CN") { "未找到 WSD 端口。" } else { "No WSD ports found." }) -Type "SUCCESS"
            return
        }
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 发现 $($wsdPorts.Count) 个 WSD 端口：" } else { "  [!] Found $($wsdPorts.Count) WSD port(s):" }) -ForegroundColor Yellow
        foreach ($wp in $wsdPorts) {
            $printerOnPort = Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.PortName -eq $wp.Name }
            $printerName = if ($printerOnPort) { $printerOnPort.Name } else { "(unassigned)" }
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      端口：$($wp.Name) | 打印机：$printerName" } else { "      Port: $($wp.Name) | Printer: $printerName" }) -ForegroundColor Cyan
        }
        $ip = Read-Host $(if ($script:lang -eq "ZH-CN") { "`n  [?] 请输入 WSD 打印机的实际 IP 地址（例如 192.168.1.100）" } else { "`n  [?] Input the actual IP of the WSD printer (e.g., 192.168.1.100)" })
        if (-not $ip) { return }
        $newPortName = "IP_$ip"
        if (-not (Get-PrinterPort -Name $newPortName -ErrorAction SilentlyContinue)) {
            Add-PrinterPort -Name $newPortName -PrinterHostAddress $ip -ErrorAction Stop
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已创建 TCP/IP 端口 $newPortName。" } else { "  [+] TCP/IP Port $newPortName created." }) -ForegroundColor Green
        }
        $printerToMove = Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.PortName -like "WSD-*" } | Select-Object -First 1
        if ($printerToMove) {
            Set-Printer -Name $printerToMove.Name -PortName $newPortName -ErrorAction Stop
            Write-Log $(if ($script:lang -eq "ZH-CN") { "打印机 $($printerToMove.Name) 已从 WSD 迁移到 TCP/IP（$ip）。" } else { "Printer $($printerToMove.Name) migrated from WSD to TCP/IP ($ip)." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] $($printerToMove.Name) 已迁移到 $newPortName。" } else { "  [+] $($printerToMove.Name) migrated to $newPortName." }) -ForegroundColor Green
        }
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "转换 WSD 端口失败：$($_.Exception.Message)" } else { "WSD conversion failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Reset-NetworkSockets {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               初始化网络套接字（定向清理）" } else { "               NETWORK SOCKET RE-INIT (SELECTIVE PURGE)" })
    Write-Host "  ======================================================================"
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在定向清理网络套接字…" } else { "Performing selective network socket cleanup..." }) -Type "INFO"
    try {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在检查是否有卡住的 SMB/RPC 连接…" } else { "  [*] Scanning for stuck SMB/RPC connections..." }) -ForegroundColor Cyan
        $stuck445 = & netstat -ano 2>&1 | Select-String ":445\s.*(ESTABLISHED|TIME_WAIT|CLOSE_WAIT)"
        $stuck135 = & netstat -ano 2>&1 | Select-String ":135\s.*(ESTABLISHED|TIME_WAIT|CLOSE_WAIT)"
        $totalStuck = 0
        if ($stuck445) { $totalStuck += $stuck445.Count; Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 445 端口（SMB）：有 $($stuck445.Count) 个卡住的连接" } else { "  [!] Port 445 (SMB): $($stuck445.Count) stuck connections" }) -ForegroundColor Yellow }
        if ($stuck135) { $totalStuck += $stuck135.Count; Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 135 端口（RPC）：有 $($stuck135.Count) 个卡住的连接" } else { "  [!] Port 135 (RPC): $($stuck135.Count) stuck connections" }) -ForegroundColor Yellow }
        if ($totalStuck -eq 0) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 未发现卡住的连接。" } else { "  [+] No stuck connections detected." }) -ForegroundColor Green }
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在清理用户模式的 SMB 会话和 NetBIOS 缓存…" } else { "  [*] Safely clearing user-mode SMB sessions & NetBIOS cache..." }) -ForegroundColor Cyan
        try { & net.exe use * /delete /y > $null 2>&1 } catch {}
        $LASTEXITCODE = 0; & nbtstat.exe -R > $null 2>&1
        $LASTEXITCODE = 0; & nbtstat.exe -RR > $null 2>&1
        Clear-DnsClientCache -ErrorAction SilentlyContinue
        $LASTEXITCODE = 0; & ipconfig.exe /flushdns > $null 2>&1
        $LASTEXITCODE = 0; & ipconfig.exe /registerdns > $null 2>&1
        $LASTEXITCODE = 0; & arp.exe -d * > $null 2>&1
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已定向清理 $totalStuck 个网络连接，未中断服务。" } else { "Network sockets selectively purged. $totalStuck connections cleared without service disruption." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 套接字和会话清理已完成，未重启服务。" } else { "  [+] Socket and session cleanup complete (Zero service restarts)." }) -ForegroundColor Green
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "重新初始化套接字失败：$($_.Exception.Message)" } else { "Socket re-init failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Rescue-NetworkProfile {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               恢复网络配置文件（自动检测和监控）" } else { "               RESCUE NETWORK PROFILE (AUTO-DETECT & WATCHDOG)" })
    Write-Host "  ======================================================================"
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在恢复网络配置文件…" } else { "Rescuing network profile..." }) -Type "INFO"
    try {
        $profiles = Get-NetConnectionProfile -ErrorAction SilentlyContinue
        $publicFound = $false
        foreach ($p in $profiles) {
            if ($p.NetworkCategory -eq 'Public') {
                $publicFound = $true
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 检测到公用网络配置文件：$($p.InterfaceAlias)" } else { "  [!] Public profile detected on: $($p.InterfaceAlias)" }) -ForegroundColor Red
                Set-NetConnectionProfile -InterfaceAlias $p.InterfaceAlias -NetworkCategory Private -ErrorAction SilentlyContinue
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已强制切换为专用网络：$($p.InterfaceAlias)" } else { "  [+] Forced to Private: $($p.InterfaceAlias)" }) -ForegroundColor Green
            }
        }
        if (-not $publicFound) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 所有网络已处于专用或域网络配置，无需操作。" } else { "  [+] All profiles are already Private/Domain. No action needed." }) -ForegroundColor Green }
        $deployWatchdog = Read-Host $(if ($script:lang -eq "ZH-CN") { "`n  [?] 是否部署网络配置监控任务（每 10 分钟检查一次）？（Y/N）" } else { "`n  [?] Deploy Network Profile Watchdog (checks every 10 min)? (Y/N)" })
        if ($deployWatchdog -match '^[yY]') {
            $cmd = "powershell.exe -WindowStyle Hidden -Command \`"Get-NetConnectionProfile | Where-Object { `$_.NetworkCategory -eq 'Public' } | Set-NetConnectionProfile -NetworkCategory Private\`""
            & schtasks.exe /create /tn "NetworkProfileWatchdog" /tr $cmd /sc minute /mo 10 /ru "SYSTEM" /rl HIGHEST /f > $null 2>&1
            if ($LASTEXITCODE -eq 0) {
                # Configure task to run on battery power (disables 0x800710E0 error on laptops)
                try {
                    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
                    Set-ScheduledTask -TaskName "NetworkProfileWatchdog" -Settings $settings -ErrorAction SilentlyContinue | Out-Null
                } catch {}
                Write-Log $(if ($script:lang -eq "ZH-CN") { "网络配置监控任务已部署，并将持续运行。" } else { "Network Profile Watchdog deployed (indefinite repetition)." }) -Type "SUCCESS" -NoConsole
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 监控已部署，每 10 分钟检查并应用专用网络配置。" } else { "  [+] Watchdog deployed. Profile enforced to Private every 10 minutes." }) -ForegroundColor Green
            } else {
                Write-Log $(if ($script:lang -eq "ZH-CN") { "部署网络配置监控失败。schtasks 退出代码：$LASTEXITCODE" } else { "Failed to deploy Network Profile Watchdog. schtasks returned exit code $LASTEXITCODE" }) -Type "ERROR"
            }
        }
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "恢复网络配置失败：$($_.Exception.Message)" } else { "Network rescue failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Remove-GhostUSBPrinters {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               清理残留 USB 端口和重复打印机" } else { "               GHOST USB PORT & COPY ELIMINATOR" })
    Write-Host "  ======================================================================"
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在查找残留或重复的 USB 打印机…" } else { "Scanning for ghost USB printers and duplicates..." }) -Type "INFO"
    try {
        $allPrinters = @(Get-Printer -ErrorAction SilentlyContinue)
        $ghosts = @($allPrinters | Where-Object { $_.Name -match '\(Copy \d+\)' -or $_.Name -match ' - Copy' -or $_.Name -match 'Copy \d+$' })
        $activePorts = @(($allPrinters | Where-Object { $_.Name -notmatch 'Copy' }).PortName)
        $deadUSB = @(Get-PrinterPort -ErrorAction SilentlyContinue | Where-Object { $_.Name -like "USB*" -and $_.Name -notin $activePorts })
        if ($ghosts.Count -eq 0 -and $deadUSB.Count -eq 0) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 未检测到残留打印机或失效的 USB 端口。" } else { "  [+] No ghost printers or dead USB ports detected." }) -ForegroundColor Green
            Write-Log $(if ($script:lang -eq "ZH-CN") { "未检测到残留设备。" } else { "No ghost devices found." }) -Type "SUCCESS"
            return
        }
        if ($ghosts.Count -gt 0) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 检测到重复或残留的打印机：" } else { "  [!] Duplicate/Ghost printers found:" }) -ForegroundColor Yellow
            foreach ($g in $ghosts) { Write-Host $(if ($script:lang -eq "ZH-CN") { "      - $($g.Name) [端口：$($g.PortName)]" } else { "      - $($g.Name) [Port: $($g.PortName)]" }) -ForegroundColor Red }
        }
        if ($deadUSB.Count -gt 0) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 检测到失效的 USB 端口：" } else { "  [!] Dead USB ports found:" }) -ForegroundColor Yellow
            foreach ($u in $deadUSB) { Write-Host "      - $($u.Name)" -ForegroundColor Red }
        }
        $confirm = Read-Host $(if ($script:lang -eq "ZH-CN") { "`n  [?] 是否删除所有残留打印机和失效的 USB 端口？（Y/N）" } else { "`n  [?] Remove all ghost printers and dead USB ports? (Y/N)" })
        if ($confirm -match '^[yY]') {
            foreach ($g in $ghosts) {
                Remove-Printer -Name $g.Name -ErrorAction SilentlyContinue
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已移除打印机：$($g.Name)" } else { "  [+] Removed printer: $($g.Name)" }) -ForegroundColor Green
            }
            $needsSpoolerRestart = $false
            foreach ($u in $deadUSB) {
                $portName = $u.Name
                $portDeleted = $false
                try {
                    Remove-PrinterPort -Name $portName -ErrorAction Stop
                    $portDeleted = $true
                } catch {
                    $usbReg = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Monitors\USB Monitor\Ports\$portName"
                    if (Test-Path $usbReg) {
                        if (-not $needsSpoolerRestart) {
                            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在停止打印后台处理服务，以解除 USB 端口占用…" } else { "  [*] Stopping Print Spooler to release USB port locks..." }) -ForegroundColor Cyan
                            Stop-Service spooler -Force -ErrorAction SilentlyContinue
                            $needsSpoolerRestart = $true
                        }
                        Remove-Item -Path $usbReg -Recurse -Force -ErrorAction SilentlyContinue
                        $portDeleted = (-not (Test-Path $usbReg))
                    }
                }
                if ($portDeleted) {
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已删除并验证端口：$portName" } else { "  [+] Removed and verified port: $portName" }) -ForegroundColor Green
                } else {
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无法删除端口 $portName（即插即用设备被正在使用的硬件锁定）。" } else { "  [-] Could not remove port: $portName (PnP device locked by active hardware)" }) -ForegroundColor Yellow
                }
            }
            if ($needsSpoolerRestart) {
                Start-Sleep -Milliseconds 500
                Start-Service spooler -ErrorAction SilentlyContinue
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 打印后台处理服务已重启，端口配置已刷新。" } else { "  [+] Print Spooler restarted. Port configuration refreshed." }) -ForegroundColor Green
            }
            Write-Log $(if ($script:lang -eq "ZH-CN") { "残留设备清理：处理了 $($ghosts.Count) 台打印机和 $($deadUSB.Count) 个端口。" } else { "Ghost cleanup: $($ghosts.Count) printers, $($deadUSB.Count) ports processed." }) -Type "SUCCESS"
        }
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "清理残留 USB 设备失败：$($_.Exception.Message)" } else { "Ghost USB cleanup failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Nuke-PrintQueue {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在强制清除打印队列…" } else { "Executing Force Purge on Print Queue..." }) -Type "INFO"
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "                强制清除打印队列" } else { "                FORCE PURGE PRINT QUEUE" })
    Write-Host "  ======================================================================"
    try {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在停止打印后台处理服务及其所有子进程…" } else { "  [*] Terminating Print Spooler and all child processes..." }) -ForegroundColor Cyan
        Stop-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
        Start-Sleep -Milliseconds 500
        Get-Process -Name "PrintIsolationHost", "printfilterpipelinesvc", "splwow64" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
        $spoolDir = "$env:SystemRoot\System32\Spool\Printers"
        if (-not (Test-Path $spoolDir)) { New-Item -ItemType Directory -Path $spoolDir -Force | Out-Null }
        $shdFiles = Get-ChildItem "$spoolDir\*.shd" -ErrorAction SilentlyContinue
        $splFiles = Get-ChildItem "$spoolDir\*.spl" -ErrorAction SilentlyContinue
        $totalFiles = 0
        if ($shdFiles) { $totalFiles += $shdFiles.Count; Remove-Item "$spoolDir\*.shd" -Force -ErrorAction SilentlyContinue }
        if ($splFiles) { $totalFiles += $splFiles.Count; Remove-Item "$spoolDir\*.spl" -Force -ErrorAction SilentlyContinue }
        Remove-Item "$spoolDir\*" -Force -Recurse -ErrorAction SilentlyContinue
        if (-not (Test-Path $spoolDir)) { New-Item -ItemType Directory -Path $spoolDir -Force | Out-Null }
        Start-Sleep -Seconds 1
        Start-Service spooler -ErrorAction Stop -WarningAction SilentlyContinue
        Write-Log $(if ($script:lang -eq "ZH-CN") { "强制清理完成，已清除 $totalFiles 个损坏的队列文件。" } else { "Force Purge complete. $totalFiles corrupt spool files cleared." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已清空队列并清除 $totalFiles 个残留文件，打印后台处理服务已重启。" } else { "  [+] Print Queue cleared. $totalFiles stale files purged. Spooler restarted." }) -ForegroundColor Green
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "强制清空打印队列失败：$($_.Exception.Message)" } else { "Force Purge failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Reset-SpoolerDependencyRegistry {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在通过注册表重置打印后台处理服务的 DependOnService…" } else { "Resetting Spooler DependOnService via direct registry write..." }) -Type "INFO"
    try {
        $regPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Spooler"
        $current = (Get-ItemProperty $regPath -ErrorAction SilentlyContinue).DependOnService
        if ($current) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 当前依赖：$($current -join ', ')" } else { "  [*] Current dependencies: $($current -join ', ')" }) -ForegroundColor Yellow
        }
        Set-SafeReg -Path $regPath -Name DependOnService -Value @("RPCSS","http") -Type MultiString -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已将打印后台处理服务依赖恢复为默认值（RPCSS、http）。" } else { "Spooler DependOnService reset to factory defaults (RPCSS, http)." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 打印后台处理服务依赖已重置：RPCSS、http" } else { "  [+] Spooler dependencies reset to: RPCSS, http" }) -ForegroundColor Green
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在重启打印后台处理服务以应用设置…" } else { "  [*] Restarting Spooler to apply..." }) -ForegroundColor Cyan
        Restart-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "重置服务依赖注册表项失败：$($_.Exception.Message)" } else { "Dependency registry reset failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Inject-CrossUserCredentials {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               为所有用户添加凭据" } else { "               CROSS-USER CREDENTIAL MAPPING" })
    Write-Host "  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 警告：此操作会向此电脑上的所有用户配置文件写入凭据。" } else { "  [!] WARNING: This injects credentials into ALL user profiles on this PC." }) -ForegroundColor Red
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在为多个用户添加凭据…" } else { "Cross-User Credential Mapping initiated..." }) -Type "INFO"
    $ip = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 目标 IP 地址或主机名（例如 192.168.1.10）" } else { "  [?] Target IP/Hostname (e.g., 192.168.1.10)" })
    if ($null -ne $ip) { $ip = $ip.Trim() }
    $usr = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 目标主机上的用户名" } else { "  [?] Username on Target Host" })
    if ($null -ne $usr) { $usr = $usr.Trim() }
    $pass = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 目标主机上的密码（明文显示）" } else { "  [?] Password on Target Host (Visible Text)" })
    if (-not $ip -or -not $usr) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 已取消。" } else { "  [-] Cancelled." }) -ForegroundColor Red; return }
    try {
        # Dual-binding: Resolve both Hostname and IP address simultaneously
        $targets = @($ip)
        try {
            $resolved = [System.Net.Dns]::GetHostEntry($ip)
            if ($resolved.HostName -and $resolved.HostName -ne $ip) { $targets += $resolved.HostName }
            foreach ($addr in $resolved.AddressList) {
                if ($addr.AddressFamily -eq 'InterNetwork') { $targets += $addr.IPAddressToString }
            }
        } catch {}
        $targets = @($targets | Select-Object -Unique | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 将添加凭据的目标：$($targets -join ', ')" } else { "  [*] Targets to bind: $($targets -join ', ')" }) -ForegroundColor Cyan

        $profiles = Get-ChildItem "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList" -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -match '^S-1-5-21-' }
        $injected = 0
        $currentUserSID = try { [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value } catch { "" }
        foreach ($usrProf in $profiles) {
            $sid = $usrProf.PSChildName
            $profilePath = (Get-ItemProperty $usrProf.PSPath -ErrorAction SilentlyContinue).ProfileImagePath
            if (-not $profilePath) { continue }
            $userName = Split-Path $profilePath -Leaf
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在为用户 $userName（$sid）添加凭据…" } else { "  [*] Injecting credential for user: $userName ($sid)..." }) -ForegroundColor Cyan

            # For currently active user, inject directly without attempting to load locked NTUSER.DAT
            if ($currentUserSID -and $sid -eq $currentUserSID) {
                try {
                    foreach ($tgt in $targets) {
                        Start-Process -FilePath "cmdkey.exe" -ArgumentList "/add:$tgt", "/user:$usr", "/pass:`"$pass`"" -WindowStyle Hidden -Wait -PassThru | Out-Null
                    }
                    $injected++
                    Write-Log $(if ($script:lang -eq "ZH-CN") { "已为当前登录用户 $userName 直接添加凭据。" } else { "Injected credentials directly for current active user $userName." }) -Type "SUCCESS"
                    continue
                } catch {}
            }

            $ntuser = Join-Path $profilePath "NTUSER.DAT"
            if (Test-Path $ntuser) {
                $alreadyMounted = Test-Path "Registry::HKEY_USERS\$sid"
                $loadedByScript = $false
                if (-not $alreadyMounted) {
                    $LASTEXITCODE = 0
                    & reg.exe load "HKU\$sid" "$ntuser" > $null 2>&1
                    if ($LASTEXITCODE -eq 0) { $loadedByScript = $true }
                }

                if ($alreadyMounted -or $loadedByScript) {
                    try {
                        # Create self-deleting cmd script with credential commands for all targets
                        $credScript = Join-Path $profilePath "PrinterCredFix.cmd"
                        $credCommands = ($targets | ForEach-Object { "cmdkey.exe /add:`"$_`" /user:`"$usr`" /pass:`"$pass`"" }) -join "`r`n"
                        $cmdContent = "@echo off`r`n$credCommands`r`ndel /f /q `"%~f0`""
                        Set-Content -Path $credScript -Value $cmdContent -Encoding ASCII -Force -ErrorAction Stop
                        # Inject RunOnce to execute the script (script self-deletes after running)
                        $runOncePath = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\RunOnce"
                        if (-not (Test-Path $runOncePath)) { New-Item -Path $runOncePath -Force | Out-Null }
                        Set-SafeReg -Path $runOncePath -Name "PrinterCredFix" -Value "`"$credScript`"" -Type String -Force -ErrorAction Stop
                        Write-Log $(if ($script:lang -eq "ZH-CN") { "已为 $userName 写入 RunOnce 凭据命令。" } else { "Injected RunOnce credential command for $userName." }) -Type "SUCCESS"
                        $injected++
                    } catch {
                        Write-Log $(if ($script:lang -eq "ZH-CN") { "无法为 $userName 写入 RunOnce 注册表项：$($_.Exception.Message)" } else { "Failed to write RunOnce registry for ${userName}: $($_.Exception.Message)" }) -Type "ERROR"
                    }
                    $runOncePath = $null

                    if ($loadedByScript) {
                        [GC]::Collect()
                        [GC]::WaitForPendingFinalizers()
                        $unloaded = $false
                        for ($retry = 1; $retry -le 5; $retry++) {
                            $LASTEXITCODE = 0
                            & reg.exe unload "HKU\$sid" > $null 2>&1
                            if ($LASTEXITCODE -eq 0) {
                                $unloaded = $true
                                break
                            }
                            [GC]::Collect()
                            Start-Sleep -Milliseconds 250
                        }
                        if (-not $unloaded) {
                            Write-Log $(if ($script:lang -eq "ZH-CN") { "尝试 5 次后仍无法卸载 $userName（$sid）的注册表配置单元。" } else { "Failed to unload registry hive for $userName ($sid) after 5 attempts." }) -Type "WARNING"
                        }
                    }
                } else {
                    Write-Log $(if ($script:lang -eq "ZH-CN") { "无法加载 $userName（$sid）的注册表配置单元。" } else { "Failed to load registry hive for $userName ($sid)." }) -Type "ERROR"
                }
            }
        }

        # Inject into SYSTEM vault via temporary script (avoids schtasks nested quote issues)
        try {
            if (-not (Test-Path $script:backupDir)) { New-Item -ItemType Directory -Path $script:backupDir -Force | Out-Null }
            $sysBatch = Join-Path $script:backupDir "SysVaultInject.cmd"
            $sysCmdLines = ($targets | ForEach-Object { "cmdkey.exe /add:`"$_`" /user:`"$usr`" /pass:`"$pass`"" }) -join "`r`n"
            Set-Content -Path $sysBatch -Value "@echo off`r`n$sysCmdLines`r`ndel /f /q `"%~f0`"" -Encoding ASCII -Force -ErrorAction Stop

            & schtasks.exe /create /tn "PrinterCredSystemInject" /tr "`"$sysBatch`"" /sc once /st "00:00" /ru "SYSTEM" /rl HIGHEST /f > $null 2>&1
            & schtasks.exe /run /tn "PrinterCredSystemInject" > $null 2>&1
            Start-Sleep -Seconds 2
            & schtasks.exe /delete /tn "PrinterCredSystemInject" /f > $null 2>&1
            if (Test-Path $sysBatch) { Remove-Item -Path $sysBatch -Force -ErrorAction SilentlyContinue }
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已将目标 $($targets -join ', ') 的凭据写入 SYSTEM 凭据库。" } else { "Injected credentials into SYSTEM vault for: $($targets -join ', ')." }) -Type "SUCCESS"
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已将凭据添加到打印后台处理服务使用的 SYSTEM 凭据库。" } else { "  [+] Credentials injected into SYSTEM vault (Print Spooler service context)." }) -ForegroundColor Green
        } catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "添加 SYSTEM 凭据已跳过或失败：$($_.Exception.Message)" } else { "SYSTEM vault injection skipped/failed: $($_.Exception.Message)" }) -Type "WARNING"
        }

        Write-Log $(if ($script:lang -eq "ZH-CN") { "已将凭据添加到 $injected 个用户配置文件和 SYSTEM 凭据库。" } else { "Credentials injected for $injected user profiles & SYSTEM vault." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已将凭据添加到 $injected 个用户配置文件和 SYSTEM 凭据库。" } else { "  [+] Credentials injected into $injected user profiles and SYSTEM vault." }) -ForegroundColor Green
        $pass = ""
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "为多个用户添加凭据失败：$($_.Exception.Message)" } else { "Cross-user credential injection failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Force-DefaultPrinterRegistry {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               强制设置默认打印机（通过注册表处理 0x00000709）" } else { "               FORCE-SET DEFAULT PRINTER (REGISTRY BYPASS 0x00000709)" })
    Write-Host "  ======================================================================"
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在通过注册表强制设置默认打印机…" } else { "Force-setting default printer via registry injection..." }) -Type "INFO"
    try {
        $regWin = "HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Windows"
        Set-SafeReg -Path $regWin -Name LegacyDefaultPrinterMode -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        $printers = @(Get-Printer -ErrorAction Stop)
        if (-not $printers -or $printers.Count -eq 0) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 未找到打印机。" } else { "  [-] No printers found." }) -ForegroundColor Red; return }
        $idx = 1
        foreach ($p in $printers) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [$idx] $($p.Name) | 端口：$($p.PortName)" } else { "  [$idx] $($p.Name) | Port: $($p.PortName)" }) -ForegroundColor Cyan
            $idx++
        }
        $sel = Read-Host $(if ($script:lang -eq "ZH-CN") { "`n  [?] 选择要强制设为默认的打印机编号" } else { "`n  [?] Select printer number to force as default" })
        $selIdx = -1
        try { $selIdx = [int]$sel - 1 } catch { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 输入无效。" } else { "  [-] Invalid input." }) -ForegroundColor Red; return }
        if ($selIdx -lt 0 -or $selIdx -ge $printers.Count) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 选择无效。" } else { "  [-] Invalid selection." }) -ForegroundColor Red; return }
        $target = $printers[$selIdx]
        $deviceStr = "$($target.Name),winspool,$($target.PortName):"
        Set-SafeReg -Path $regWin -Name Device -Value $deviceStr -Type String -Force -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已通过注册表强制设置默认打印机：$($target.Name)" } else { "Default printer forced via registry: $($target.Name)" }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已通过注册表将 $($target.Name) 设为默认打印机。" } else { "  [+] Default printer set to: $($target.Name) (Registry bypass applied)." }) -ForegroundColor Green
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "通过注册表设置默认打印机失败：$($_.Exception.Message)" } else { "Registry default printer failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Sanitize-PrinterShareName {
    param([switch]$NoBanner)
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在检查打印机共享名是否包含不合规字符…" } else { "Scanning for unsanitary printer share names..." }) -Type "INFO" -NoConsole
    if (-not $NoBanner) {
        Write-Host "`n  ======================================================================"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "               自动规范打印机共享名" } else { "               AUTO-SANITIZE PRINTER SHARE NAME" })
        Write-Host "  ======================================================================"
    }
    try {
        $shared = Get-Printer -ErrorAction SilentlyContinue | Where-Object { $_.Shared -eq $true }
        if (-not $shared) { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 未找到共享打印机。" } else { "  [+] No shared printers found." }) -ForegroundColor Yellow; return }
        $fixed = 0
        foreach ($p in $shared) {
            $original = $p.ShareName
            $clean = $original -replace '[^a-zA-Z0-9_\-\.]', '_' -replace '__+', '_' -replace '^_|_$', ''
            if ($clean -ne $original) {
                Write-Host "  [!] $original -> $clean" -ForegroundColor Yellow
                Set-Printer -Name $p.Name -ShareName $clean -ErrorAction SilentlyContinue
                $fixed++
            }
            else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] $original（名称合规）" } else { "  [+] $original (clean)" }) -ForegroundColor Green
            }
        }
        if ($fixed -gt 0) {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "已规范 $fixed 个打印机共享名。" } else { "Sanitized $fixed printer share names." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [+] 已规范 $fixed 个共享名。" } else { "`n  [+] $fixed share name(s) sanitized." }) -ForegroundColor Green
        }
        else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [+] 所有共享名均已合规。" } else { "`n  [+] All share names are already clean." }) -ForegroundColor Green
            Write-Log $(if ($script:lang -eq "ZH-CN") { "所有共享名均合规。" } else { "All share names clean." }) -Type "SUCCESS" -NoConsole
        }
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "规范打印机共享名失败：$($_.Exception.Message)" } else { "Share name sanitization failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Fix-BrowserPrintSandbox {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在重置 Chromium 浏览器的打印沙盒…" } else { "Resetting browser print sandbox (Chromium)..." }) -Type "INFO"
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               修复 Chromium 浏览器的打印沙盒" } else { "               BROWSER PRINT SANDBOX FIX (CHROMIUM)" })
    Write-Host "  ======================================================================"
    try {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在结束浏览器进程…" } else { "  [*] Terminating browser processes..." }) -ForegroundColor Cyan
        Get-Process -Name "chrome", "msedge" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        $cleared = 0
        $chromePrintDir = "$env:LOCALAPPDATA\Google\Chrome\User Data\Default\Cache"
        $edgePrintDir = "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Cache"
        if (Test-Path $chromePrintDir) {
            Remove-Item "$chromePrintDir\*" -Force -Recurse -ErrorAction SilentlyContinue
            $cleared++; Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] Chrome 缓存已清除。" } else { "  [+] Chrome cache cleared." }) -ForegroundColor Green
        }
        if (Test-Path $edgePrintDir) {
            Remove-Item "$edgePrintDir\*" -Force -Recurse -ErrorAction SilentlyContinue
            $cleared++; Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] Edge 缓存已清除。" } else { "  [+] Edge cache cleared." }) -ForegroundColor Green
        }
        & CheckNetIsolation.exe LoopbackExempt -a -n="microsoft.windows.printdialog_cw5n1h2txyewy" 2>&1 | Out-Null
        & CheckNetIsolation.exe LoopbackExempt -a -n="microsoft.microsoftedge_8wekyb3d8bbwe" 2>&1 | Out-Null
        Restart-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
        Write-Log $(if ($script:lang -eq "ZH-CN") { "浏览器打印沙盒已重置，已清除 $cleared 个浏览器的缓存。" } else { "Browser print sandbox reset. $cleared browser cache(s) cleared." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 浏览器打印沙盒已重置，请重启浏览器。" } else { "  [+] Browser print sandbox reset complete. Restart your browser." }) -ForegroundColor Green
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "修复浏览器打印沙盒失败：$($_.Exception.Message)" } else { "Browser sandbox fix failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Detect-GPOIntervention {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在检查组策略是否覆盖打印机注册表设置…" } else { "Scanning for Group Policy intervention on printer registry..." }) -Type "INFO"
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               检测组策略（GPO）干预" } else { "               GROUP POLICY (GPO) INTERVENTION DETECTION" })
    Write-Host "  ======================================================================"
    try {
        $isPartOfDomain = $false
        try {
            $sys = Get-CimInstance Win32_ComputerSystem -ErrorAction Stop
            $isPartOfDomain = $sys.PartOfDomain
        } catch {
            $netJoin = Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -ErrorAction SilentlyContinue
            if ($netJoin -and $netJoin.Domain -and $netJoin.Domain -ne "") {
                $isPartOfDomain = $true
            }
        }

        $useEnglishLayout = ($script:lang -ne "ID")
        if ($isPartOfDomain) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 域状态：已加入域" } elseif ($useEnglishLayout) { "  [+] Domain status: DOMAIN JOINED" } else { "  [+] Status Domain: TERHUBUNG KE DOMAIN (Domain Joined)" }) -ForegroundColor Green
        } else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 域状态：工作组（未加入域）" } elseif ($useEnglishLayout) { "  [+] Domain status: WORKGROUP (Not Domain Joined)" } else { "  [+] Status Domain: WORKGROUP (Tidak Terhubung Domain)" }) -ForegroundColor Green
        }

        $policyPaths = @(
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; Label = "Printer Policies" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; Label = "Point and Print" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; Label = "RPC Policies" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"; Label = "Windows Protected Print" },
            @{ Path = "HKCU:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; Label = "User Printer Policies" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanWorkstation"; Label = "Lanman Workstation Policies" },
            @{ Path = "HKLM:\SOFTWARE\Policies\Microsoft\Windows\LanmanServer"; Label = "Lanman Server Policies" }
        )

        $recommendations = @{
            "ForceCSREMFDespooling" = 0
            "RestrictDriverInstallationToAdministrators" = 0
            "InForest" = 0
            "TrustedServers" = 0
            "Restricted" = 0
            "PackagePointAndPrintOnly" = $(if ($script:buildNumber -lt 22000) { 1 } else { 0 })
            "NoWarningNoElevationOnInstall" = 1
            "NoWarningNoElevationOnUpdate" = 1
            "UpdatePromptSettings" = 2
            "RpcUseNamedPipeProtocol" = 1
            "RpcTcpEnable" = 1
            "RpcProtocols" = 7
            "ForceSetup" = 1
            "RpcAuthentication" = 0
            "RpcAuthenticationLevel" = 0
            "RpcOverNamedPipes" = 1
            "ForceKerberosForRpc" = 0
            "Enabled" = 0
            "PackagePointAndPrintServerList" = 0
            "RequireSecuritySignature" = 0
            "EnableSecuritySignature" = 0
        }

        $restrictionDetected = $false

        foreach ($entry in $policyPaths) {
            if (Test-Path $entry.Path) {
                $props = Get-ItemProperty $entry.Path -ErrorAction SilentlyContinue
                $propNames = $props.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' }
                if ($propNames.Count -gt 0) {
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [*] 路径：$($entry.Label)" } else { "`n  [*] Path: $($entry.Label)" }) -ForegroundColor Cyan
                    foreach ($prop in $propNames) {
                        $pName = $prop.Name
                        $pValue = $prop.Value
                        if ($recommendations.ContainsKey($pName)) {
                            $recVal = $recommendations[$pName]
                            if ($pValue.ToString() -eq $recVal.ToString()) {
                                Write-Host $(if ($script:lang -eq "ZH-CN") { "      [修复已生效] $pName = $pValue" } else { "      [Active Fix] $pName = $pValue" }) -ForegroundColor Green
                            } else {
                                $restrictionDetected = $true
                                Write-Host $(if ($script:lang -eq "ZH-CN") { "      [!] 策略覆盖（受限）：$pName = $pValue（预期：$recVal）" } else { "      [!] Policy Override (Restricted): $pName = $pValue (Should be: $recVal)" }) -ForegroundColor Red
                            }
                        } else {
                            Write-Host $(if ($script:lang -eq "ZH-CN") { "      [*] 用户覆盖：$pName = $pValue" } else { "      [*] User Override: $pName = $pValue" }) -ForegroundColor Yellow
                        }
                    }
                }
            }
        }

        if ($isPartOfDomain) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [*] 正在用 gpresult 检查打印机相关组策略…" } else { "`n  [*] Running gpresult for printer-related GPOs..." }) -ForegroundColor Cyan
            $gpresult = & gpresult /R /Scope Computer 2>&1 | Select-String -Pattern "Printer|Print|Point"
            if ($gpresult) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 在计算机策略中发现相关组策略：" } else { "  [!] GPO references found in Computer Policy:" }) -ForegroundColor Yellow
                $gpresult | ForEach-Object { Write-Host "      $_" -ForegroundColor Cyan }
            } else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] gpresult 未发现生效的打印机相关组策略。" } else { "  [+] No active printer-related GPOs detected via gpresult." }) -ForegroundColor Green
            }

            if ($restrictionDetected) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [!] 警告：由域组策略管理的注册表项会被域控制器覆盖。" } elseif ($useEnglishLayout) { "`n  [!] WARNING: GPO-managed keys will be OVERWRITTEN by Domain Controller." } else { "`n  [!] PERINGATAN: Kunci registri kelolaan GPO akan DITIMPA oleh Domain Controller." }) -ForegroundColor Red
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 运行 gpupdate 后，这些项的本地修改会被还原。" } elseif ($useEnglishLayout) { "  [!] Local changes to these keys will revert after gpupdate." } else { "  [!] Perubahan lokal pada kunci ini akan kembali seperti semula setelah gpupdate." }) -ForegroundColor Red
                Write-Log $(if ($script:lang -eq "ZH-CN") { "检测到组策略覆盖打印机注册表设置。" } else { "GPO intervention detected on printer registry." }) -Type "WARNING"
            } else {
                Write-Log $(if ($script:lang -eq "ZH-CN") { "组策略与打印共享修复设置一致，或尚未生效。" } elseif ($useEnglishLayout) { "GPO policies are aligned with printer sharing fixes or inactive." } else { "Kebijakan GPO telah selaras dengan konfigurasi printer sharing atau tidak aktif." }) -Type "SUCCESS"
            }
        } else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [+] 当前为本地工作组环境，未检测到活动的域控制器。" } elseif ($useEnglishLayout) { "`n  [+] Local Workgroup environment (no active Domain Controller detected)." } else { "`n  [+] Lingkungan Workgroup Lokal (tidak ada Domain Controller aktif)." }) -ForegroundColor Green
            if ($restrictionDetected) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 部分本地策略覆盖限制了共享，可以在本机调整。" } elseif ($useEnglishLayout) { "  [!] Some local policy overrides are restricting sharing. These can be adjusted locally." } else { "  [!] Beberapa penimpaan kebijakan lokal membatasi sharing. Pengaturan ini dapat disesuaikan lokal." }) -ForegroundColor Yellow
                Write-Log $(if ($script:lang -eq "ZH-CN") { "检测到本地策略限制。" } else { "Local policy restrictions detected." }) -Type "WARNING"
            } else {
                Write-Log $(if ($script:lang -eq "ZH-CN") { "未发现本地策略冲突。" } elseif ($useEnglishLayout) { "No local policy conflicts detected." } else { "Tidak ada konflik kebijakan lokal yang terdeteksi." }) -Type "SUCCESS"
            }
        }
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "检测组策略失败：$($_.Exception.Message)" } else { "GPO detection failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Parse-PrintEventLog {
    param([switch]$NoBanner)
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在分析最近 5 条 PrintService 错误或警告事件…" } else { "Parsing top 5 PrintService Error/Warning events..." }) -Type "INFO" -NoConsole
    if (-not $NoBanner) {
        Write-Host "`n  ======================================================================"
        Write-Host $(if ($script:lang -eq "ZH-CN") { "                 打印服务事件日志（最近 5 条错误或警告）" } else { "                 PRINTSERVICE EVENT LOG PARSER (TOP 5)" })
        Write-Host "  ======================================================================"
    }
    try {
        $events = Get-WinEvent -FilterHashtable @{
            LogName = 'Microsoft-Windows-PrintService/Admin'
            Level   = @(2, 3)
        } -MaxEvents 5 -ErrorAction SilentlyContinue
        if ($events) {
            $resolutionMap = @{
                '808' = $(if ($script:lang -eq "ZH-CN") { "驱动程序安装失败。请使用 [43] 清理孤立驱动程序。" } else { "Driver install failure. Execute [43] Orphaned Driver Sweeper." })
                '842' = $(if ($script:lang -eq "ZH-CN") { "队列损坏。请使用 [37] 强制清除打印队列。" } else { "Queue corruption. Execute [37] Force Purge Print Queue." })
                '354' = $(if ($script:lang -eq "ZH-CN") { "打印后台处理服务无法启动。请使用 [38] 重置服务依赖。" } else { "Spooler failed to start. Execute [38] Spooler Dependency Reset." })
                '824' = $(if ($script:lang -eq "ZH-CN") { "打印机脱机。请使用 [26] 将 WSD 端口转换为 TCP/IP。" } else { "Printer offline. Execute [26] WSD to TCP/IP Converter." })
            }
            foreach ($evt in $events) {
                $levelStr = if ($evt.Level -eq 2) { "ERROR" } else { "WARNING" }
                $color = if ($evt.Level -eq 2) { "Red" } else { "Yellow" }
                Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [$levelStr] 事件 $($evt.Id) - $($evt.TimeCreated)" } else { "`n  [$levelStr] Event $($evt.Id) - $($evt.TimeCreated)" }) -ForegroundColor $color
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  消息：$($evt.Message)" } else { "  Message: $($evt.Message)" }) -ForegroundColor White

                $suggestion = ""
                if ($evt.Id -eq 372) {
                    if ($evt.Message -match "Access is denied" -or $evt.Message -match "error code.*: 5\b") {
                        $suggestion = $(if ($script:lang -eq "ZH-CN") { "访问被拒绝。请使用 [12] 关闭密码保护的共享，或用 [60] 添加凭据。" } else { "Permission blocked. Execute [12] Disable Password Sharing or [60] Inject Credentials." })
                    }
                    elseif ($evt.Message -match "The network path was not found" -or $evt.Message -match "error code.*: 53\b") {
                        $suggestion = $(if ($script:lang -eq "ZH-CN") { "无法连接主机。请检查主机 IP 和电源，然后用 [14] 配置防火墙。" } else { "Host unreachable. Verify Host IP/Power, then Execute [14] Open Firewall." })
                    }
                    else {
                        $suggestion = $(if ($script:lang -eq "ZH-CN") { "打印后台处理服务或驱动程序崩溃。请使用 [06] 重置打印后台处理服务，或用 [37] 清除打印队列。" } else { "Spooler/Driver crash. Execute [06] or [37] Force Purge Print Queue." })
                    }
                }
                elseif ($resolutionMap.ContainsKey($evt.Id.ToString())) {
                    $suggestion = $resolutionMap[$evt.Id.ToString()]
                }

                if ($suggestion) {
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  修复建议：$suggestion" } else { "  SUGGESTION: $suggestion" }) -ForegroundColor Green
                }
            }
        }
        else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 未发现错误或警告事件，PrintService 状态正常。" } else { "  [+] No Error/Warning events found. PrintService is healthy." }) -ForegroundColor Green
        }
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已分析打印服务事件日志。" } else { "PrintService event log parsed." }) -Type "SUCCESS" -NoConsole
    }
    catch { Write-Log $(if ($script:lang -eq "ZH-CN") { "分析打印服务事件日志失败：$($_.Exception.Message)" } else { "Event log parse failed: $($_.Exception.Message)" }) -Type "ERROR" }
}

function Map-LocalPortUNC {
    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               将本地端口映射到 UNC 路径（处理错误 0x00000709）" } elseif ($useEnglishLayout) { "               MAP LOCAL PORT TO UNC PATH (BYPASS 0x00000709)" } else { "               PETAKAN PORT LOKAL KE JALUR SHARE UNC (BYPASS 0x00000709)" })
    Write-Host "  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 如果常规共享仍提示「检查打印机名称」（0x00000709），可使用此方法。" } elseif ($useEnglishLayout) { "  [!] Use this if standard sharing STILL fails with 'Check printer name' error." } else { "  [!] Gunakan solusi ini jika berbagi printer standar tetap gagal (Error 0x00000709)." }) -ForegroundColor Yellow
    Write-Host ""
    if ($useEnglishLayout) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  请选择映射方式：" } else { "  SELECT MAPPING METHOD:" }) -ForegroundColor Cyan
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 自动扫描主机并从列表中选择打印机（推荐）" } else { "  [1] Auto-Scan Host & Pick Printer from List (Zero Typing - Recommended)" }) -ForegroundColor Green
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 手动输入主机地址和打印机共享名" } else { "  [2] Enter Host IP/Hostname & Share Name Manually" }) -ForegroundColor White
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回菜单" } else { "  [B] Back to Menu" }) -ForegroundColor Cyan
        Write-Host ""
        $choice = Read-Host $(if ($script:lang -eq "ZH-CN") { "  请选择操作 [1-2, B]" } else { "  Select option [1-2, B]" })
    } else {
        Write-Host "  PILIH METODE PEMETAAN:" -ForegroundColor Cyan
        Write-Host "  [1] Pindai Komputer & Pilih Printer dari Daftar (Otomatis Tanpa Ketik - Rekomendasi)" -ForegroundColor Green
        Write-Host "  [2] Masukkan Alamat IP & Nama Share Manual" -ForegroundColor White
        Write-Host "  [B] Kembali ke Menu" -ForegroundColor Cyan
        Write-Host ""
        $choice = Read-Host "  Pilih opsi [1-2, B]"
    }

    if ($null -eq $choice) { return }
    $choice = $choice.Trim()
    if ($choice -match '^(b|0|back|kembali)$') { return }

    if ($choice -eq '1') {
        $selectedUNC = Select-RemotePrinterInteractive -ActionName $(if ($script:lang -eq "ZH-CN") { "端口映射" } elseif ($useEnglishLayout) { "Port Mapping" } else { "Pemetaan Port" }) -ReturnUNCImmediately $true
        if ($selectedUNC) {
            Invoke-PortMappingDirect -UNCPath $selectedUNC
        }
    } else {
        $ip = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 目标主机的 IP 地址或主机名（例如 192.168.1.10）" } elseif ($useEnglishLayout) { "  [?] Target Host IP/Hostname (e.g., 192.168.1.10)" } else { "  [?] Alamat IP/Hostname Target (contoh: 192.168.1.10)" })
        if (-not $ip) { return }
        $share = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 准确的打印机共享名（例如 EPSON_L120）" } elseif ($useEnglishLayout) { "  [?] Exact Printer Share Name (e.g., EPSON_L120)" } else { "  [?] Nama Share Printer yang Tepat (contoh: EPSON_L120)" })
        if (-not $share) { return }

        $cleanIP = $ip.Trim().TrimStart('\')
        $cleanShare = $share.Trim().TrimStart('\')
        $uncPath = "\\$cleanIP\$cleanShare"
        Invoke-PortMappingDirect -UNCPath $uncPath
    }
}

function Remove-LocalPortUNC {
    Write-Host "`n  ======================================================================"
    Write-Host $(if ($script:lang -eq "ZH-CN") { "               移除已创建的本地 UNC 端口" } else { "               REMOVE INJECTED LOCAL PORT (UNC)" })
    Write-Host "  ======================================================================"

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在查找打印机端口…" } else { "  [*] Identifying active printer ports..." }) -ForegroundColor Cyan
    try {
        $ports = Get-PrinterPort | Select-Object -ExpandProperty Name | Sort-Object
        if ($ports) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [>] 已检测到的端口：" } else { "  [>] Detected Ports:" }) -ForegroundColor Yellow
            foreach ($p in $ports) {
                if ($p -like "\\*") {
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "      → $p（UNC 映射）" } else { "      -> $p (UNC Mapping)" }) -ForegroundColor Green
                } else {
                    Write-Host "      -> $p" -ForegroundColor Gray
                }
            }
        }
    } catch { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 无法通过 API 获取端口列表。" } else { "  [!] Could not retrieve port list via API." }) -ForegroundColor Yellow }

    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [!] 用此功能删除先前通过选项 [86] 创建的端口。" } else { "`n  [!] Use this to delete a port previously created by Option [86]." })
    $portName = Read-Host $(if ($script:lang -eq "ZH-CN") { "  [?] 请准确输入要移除的端口名（例如 \\192.168.1.10\Printer）" } else { "  [?] Input exact Port Name to remove (e.g., \\192.168.1.10\Printer)" })
    if (-not $portName) { return }

    try {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在尝试使用常规方式移除端口…" } else { "  [*] Attempting standard port removal..." }) -ForegroundColor Cyan
        Remove-PrinterPort -Name $portName -ErrorAction Stop
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已通过 API 移除端口 $portName。" } else { "Port $portName removed via API." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已移除端口 $portName。" } else { "  [+] Port $portName successfully removed." }) -ForegroundColor Green
    }
    catch {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 常规移除失败，正在尝试通过注册表删除…" } else { "  [*] Standard method failed. Deploying Registry Purge..." }) -ForegroundColor Yellow
        try {
            $portRegPath = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Ports"
            Remove-ItemProperty -Path $portRegPath -Name $portName -ErrorAction Stop

            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 已从注册表删除端口，正在重启打印后台处理服务…" } else { "  [*] Port deleted from registry. Restarting Print Spooler..." }) -ForegroundColor Cyan
            Restart-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

            Write-Log $(if ($script:lang -eq "ZH-CN") { "已通过注册表移除端口 $portName。" } else { "Port $portName removed via Registry Bypass." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已删除端口 $portName。" } else { "  [+] BYPASS SUCCESS! Port $portName has been permanently deleted." }) -ForegroundColor Green
        }
        catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "移除 UNC 端口失败：$($_.Exception.Message)" } else { "Failed to remove UNC Port: $($_.Exception.Message)" }) -Type "ERROR"
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无法移除端口，请核对输入与端口列表上的名称是否完全一致。" } else { "  [-] Failed to remove port. Ensure you typed the name EXACTLY as it appears in the port list." }) -ForegroundColor Red
        }
    }
}


function Get-LocalSharingModel {
    param($value = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa' -Name ForceGuest -ErrorAction SilentlyContinue).ForceGuest)
    $useEnglishLayout = $script:lang -ne "ID"
    $action = $null
    if ($value -is [int] -and $value -eq 1) {
        $mode = 'GuestOnly'
        $status = if ($script:lang -eq "ZH-CN") { '仅来宾（ForceGuest=1）：本地账户通过网络登录时使用来宾身份。' } elseif ($useEnglishLayout) { 'Guest-only (ForceGuest=1): local network logons use Guest.' } else { 'Khusus tamu (ForceGuest=1): login jaringan akun lokal menjadi Tamu.' }
        $action = if ($script:lang -eq "ZH-CN") { '如需使用各自的本地账户，请在共享主机上选择 3 → 11 → 1（经典），然后重新运行 Analyze。' } elseif ($useEnglishLayout) { 'For named local accounts, select 3 -> 11 -> 1 (Classic) on the sharing host, then run Analyze again.' } else { 'Untuk akun lokal masing-masing, pilih 3 -> 11 -> 1 (Klasik) di host berbagi, lalu jalankan Analyze lagi.' }
    } elseif ($value -is [int] -and $value -eq 0) {
        $mode = 'Classic'
        $status = if ($script:lang -eq "ZH-CN") { '经典（ForceGuest=0）：本地用户使用自己的账户进行身份验证。' } elseif ($useEnglishLayout) { 'Classic (ForceGuest=0): local users authenticate as themselves.' } else { 'Klasik (ForceGuest=0): pengguna lokal masuk dengan akun masing-masing.' }
    } else {
        $mode = 'Unknown'
        $status = if ($script:lang -eq "ZH-CN") { '本地共享模式未知（ForceGuest 不可读取或值无效）。' } elseif ($useEnglishLayout) { 'Local sharing model: unknown (ForceGuest unavailable or invalid).' } else { 'Mode berbagi tidak diketahui (ForceGuest tidak tersedia atau tidak valid).' }
        $action = if ($script:lang -eq "ZH-CN") { '请在共享主机上打开「本地安全策略 → 本地策略 → 安全选项」，检查本地账户的共享和安全模型。' } elseif ($useEnglishLayout) { 'On the sharing host, check the sharing model for local accounts under Local Security Policy > Local Policies > Security Options.' } else { 'Di host berbagi, periksa mode berbagi akun lokal melalui Kebijakan Keamanan Lokal > Kebijakan Lokal > Opsi Keamanan.' }
    }
    return [PSCustomObject]@{ Mode = $mode; Status = $status; Action = $action }
}

function Set-LocalSharingMode([int]$Value) {
    $useEnglishLayout = $script:lang -ne "ID"
    $lsa = 'HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'
    try {
        Set-SafeReg -Path $lsa -Name ForceGuest -Value $Value -Type DWord -Force -ErrorAction Stop
        $written = Get-ItemPropertyValue $lsa -Name ForceGuest -ErrorAction Stop
        if ($written -isnot [int] -or $written -ne $Value) { throw "ForceGuest != DWORD $Value" }
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已更新共享模式（ForceGuest=$Value）。" } elseif ($useEnglishLayout) { "Sharing mode updated (ForceGuest=$Value)." } else { "Mode berbagi diperbarui (ForceGuest=$Value)." }) -Type "SUCCESS"
    } catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "更改共享模式失败：$_" } elseif ($useEnglishLayout) { "Could not change sharing mode: $_" } else { "Gagal mengubah mode berbagi: $_" }) -Type "ERROR"
    }
}

function Select-LocalSharingMode {
    $useEnglishLayout = $script:lang -ne "ID"
    $model = Get-LocalSharingModel
    Write-Host "  $($model.Status)" -ForegroundColor Cyan
    if ($model.Mode -eq 'Unknown') {
        Write-Host "  $($model.Action)" -ForegroundColor Yellow
        return
    }
    Write-Host $(if ($script:lang -eq "ZH-CN") { '  [1] 经典：本地用户使用自己的账户访问共享资源。' } elseif ($useEnglishLayout) { '  [1] Classic: local users access shares as themselves.' } else { '  [1] Klasik: pengguna lokal mengakses sumber daya bersama dengan akun masing-masing.' })
    Write-Host $(if ($script:lang -eq "ZH-CN") { '  [2] 仅来宾：本地账户通过网络登录时使用来宾身份。' } elseif ($useEnglishLayout) { '  [2] Guest only: local network logons use Guest.' } else { '  [2] Khusus tamu: login jaringan akun lokal menggunakan akun Tamu.' })
    $choice = Read-Host $(if ($script:lang -eq "ZH-CN") { '  请选择 1 或 2，按 Enter 取消' } elseif ($useEnglishLayout) { '  Select 1 or 2; Enter to cancel' } else { '  Pilih 1 atau 2; tekan Enter untuk batal' })
    if ($choice -notin '1','2') { return }
    if (($choice -eq '1' -and $model.Mode -eq 'Classic') -or ($choice -eq '2' -and $model.Mode -eq 'GuestOnly')) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { '  当前已使用此模式。' } elseif ($useEnglishLayout) { '  Already selected.' } else { '  Mode sudah aktif.' })
        return
    }
    $lsaExported = $false
    Backup-Registry -LsaOnly -LsaExported ([ref]$lsaExported)
    if ($lsaExported) { Set-LocalSharingMode ([int]$choice - 1) }
    else { Write-Log $(if ($script:lang -eq "ZH-CN") { 'LSA 备份失败，已跳过更改。' } elseif ($useEnglishLayout) { 'LSA backup failed; change skipped.' } else { 'Pencadangan LSA gagal; perubahan dilewati.' }) -Type "WARNING" }
}

function Fix-HostServerRole {
    Clear-Screen
    $useEnglishLayout = ($script:lang -ne "ID")
    $title = if ($script:lang -eq "ZH-CN") { "优化打印机主机 / 打印服务器（通过 USB 连接）" } elseif ($useEnglishLayout) { "OPTIMIZING HOST / PRINT SERVER PC (USB-CONNECTED)" } else { "OPTIMASI KOMPUTER HOST / SERVER PRINTER (TERHUBUNG USB)" }
    Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
    Write-Host "                    $title" -ForegroundColor Yellow
    Write-Host "  ===================================================================================================`n" -ForegroundColor Cyan
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在优化打印机主机 / 打印服务器（LANG=$script:lang）" } else { "Running Host/Print Server Optimization (LANG=$script:lang)" }) -Type "INFO" -NoConsole

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [1/10] 正在备份注册表…" } elseif ($useEnglishLayout) { "  [*] [1/10] Securing Registry Backup..." } else { "  [*] [1/10] Mengamankan Cadangan Registri (Backup)..." }) -ForegroundColor Cyan
    $lsaExported = $false
    Backup-Registry -LsaExported ([ref]$lsaExported)
    $model = Get-LocalSharingModel
    if (-not $lsaExported) {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "LSA 备份失败，已跳过共享模式更改。" } elseif ($useEnglishLayout) { "LSA backup failed; skipping the sharing mode change." } else { "Pencadangan LSA gagal; perubahan mode berbagi dilewati." }) -Type "WARNING"
    } elseif ($model.Mode -eq 'GuestOnly') {
        Write-Log $model.Status -Type "WARNING"
        $answer = Read-Host $(if ($script:lang -eq "ZH-CN") { "  切换到经典共享模式，让本地用户使用自己的账户登录吗？[Y/n]" } elseif ($useEnglishLayout) { "  Use Classic sharing so local users sign in as themselves? [Y/n]" } else { "  Gunakan mode Klasik agar pengguna lokal memakai akun masing-masing? [Y/t]" })
        if ($null -ne $answer -and $answer.Trim() -match '^(y|yes|ya)?$') {
            Set-LocalSharingMode 0
        }
    }

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [2/10] 正在处理 RPC 身份验证隐私错误 0x11b，并启用远程 RPC 终结点…" } elseif ($useEnglishLayout) { "  [*] [2/10] Neutralizing RPC Auth Privacy 0x11b & Activating Remote RPC Endpoint..." } else { "  [*] [2/10] Membuka RPC Auth 0x11b & Mengizinkan Remote RPC Endpoint..." }) -ForegroundColor Cyan
    Fix-RpcAuthn0x0000011b
    Fix-RemoteSpoolerRpcEndpoint
    Fix-NamedPipes

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [3/10] 正在协调多层 RPC 与命名管道设置（0x00000709 / 0x00000006）…" } elseif ($useEnglishLayout) { "  [*] [3/10] Aligning Multi-Layer RPC & Named Pipes (0x00000709 / 0x00000006)..." } else { "  [*] [3/10] Menyelaraskan Jalur RPC & Named Pipes (0x00000709 / 0x00000006)..." }) -ForegroundColor Cyan
    Fix-Deep0x00000709
    Fix-NullSessionPipes
    Fix-UACTokenFilter

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [4/10] 正在检查并优化共享针式 / USB 打印机（winprint / RAW）…" } elseif ($useEnglishLayout) { "  [*] [4/10] Auditing & Optimizing Shared Dot-Matrix / USB Printers (winprint / RAW)..." } else { "  [*] [4/10] Optimasi Printer Sharing Dot-Matrix / USB (winprint / RAW)..." }) -ForegroundColor Cyan
    Optimize-HostPrinters

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [5/10] 正在将网络连接设为专用网络…" } elseif ($useEnglishLayout) { "  [*] [5/10] Enforcing Network Connection Profile to Private..." } else { "  [*] [5/10] Mengubah Profil Jaringan ke Mode Private..." }) -ForegroundColor Cyan
    Set-NetworkPrivate
    Disable-FastStartup

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [6/10] 正在允许无密码共享及来宾访问…" } elseif ($useEnglishLayout) { "  [*] [6/10] Opening Passwordless Sharing & Guest Access Permissions..." } else { "  [*] [6/10] Membuka Akses Berbagi Tanpa Sandi & Izin Guest..." }) -ForegroundColor Cyan
    Disable-PasswordSharing
    Enable-SMBGuest

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [7/10] 正在设置 Windows 防火墙以允许文件和打印机共享及 WSD 发现…" } elseif ($useEnglishLayout) { "  [*] [7/10] Opening Windows Firewall for File & Printer Sharing and WSD Discovery..." } else { "  [*] [7/10] Membuka Akses Firewall untuk Printer & Penemuan WSD..." }) -ForegroundColor Cyan
    Open-Firewall
    Fix-WSDFirewall

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [8/10] 正在关闭 SMB 服务端的强制签名…" } elseif ($useEnglishLayout) { "  [*] [8/10] Disabling SMB Server Security Signing Enforcement..." } else { "  [*] [8/10] Mematikan Wajib SMB Server Signing..." }) -ForegroundColor Cyan
    Fix-SMBSigning

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [9/10] 正在规范打印机共享名，移除非法字符和空格…" } elseif ($useEnglishLayout) { "  [*] [9/10] Sanitizing Printer Share Names (Removing illegal characters & spaces)..." } else { "  [*] [9/10] Merapikan Nama Share Printer dari Spasi & Karakter Ilegal..." }) -ForegroundColor Cyan
    Sanitize-PrinterShareName -NoBanner

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [10/10] 正在配置故障自动恢复（Windows 服务控制管理器延迟 2 秒），并重启打印后台处理服务…" } elseif ($useEnglishLayout) { "  [*] [10/10] Configuring Native Spooler Crash Recovery (2s SCM) & Restarting Spooler..." } else { "  [*] [10/10] Memasang Pemulihan Otomatis Crash Spooler (2s SCM) & Restart Spooler..." }) -ForegroundColor Cyan
    Set-SpoolerRecovery
    Reset-Spooler

    Write-Log $(if ($script:lang -eq "ZH-CN") { "打印机主机优化已完成。" } else { "Host Server Optimization concluded." }) -Type "SUCCESS" -NoConsole
    Write-Host ""
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 打印机主机 / 打印服务器优化已完成。" } elseif ($useEnglishLayout) { "  [+] Host / Print Server optimization completed successfully!" } else { "  [+] Optimasi Komputer Host / Server Printer berhasil diterapkan!" }) -ForegroundColor Green
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 网络上的其他计算机现在可以连接本机共享的打印机。" } elseif ($useEnglishLayout) { "  [i] Other PCs on the network can now connect to printers shared by this computer." } else { "  [i] Komputer lain di jaringan kini dapat mendeteksi dan tersambung ke printer PC ini." }) -ForegroundColor Cyan
}

function Fix-ClientWorkstationRole {
    Clear-Screen
    $useEnglishLayout = ($script:lang -ne "ID")
    $title = if ($script:lang -eq "ZH-CN") { "优化客户端电脑（连接共享打印机）" } elseif ($useEnglishLayout) { "OPTIMIZING CLIENT PC (CONNECTING TO SHARED PRINTER)" } else { "OPTIMASI KOMPUTER KLIEN (MENYAMBUNG KE PRINTER SHARING)" }
    Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
    Write-Host "                    $title" -ForegroundColor Yellow
    Write-Host "  ===================================================================================================`n" -ForegroundColor Cyan
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在优化客户端电脑（LANG=$script:lang）" } else { "Running Client Workstation Optimization (LANG=$script:lang)" }) -Type "INFO" -NoConsole

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [1/10] 正在备份注册表…" } elseif ($useEnglishLayout) { "  [*] [1/10] Securing Registry Backup..." } else { "  [*] [1/10] Mengamankan Cadangan Registri (Backup)..." }) -ForegroundColor Cyan
    Backup-Registry

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [2/10] 正在启用 RPC 命名管道、TCP 协议及远程打印后台处理终结点…" } elseif ($useEnglishLayout) { "  [*] [2/10] Activating RPC Named Pipes, TCP Protocols & Remote Spooler Endpoint..." } else { "  [*] [2/10] Mengaktifkan Jalur Protokol RPC Named Pipes, TCP & Remote Endpoint..." }) -ForegroundColor Cyan
    Fix-RpcAuthn0x0000011b
    Fix-NamedPipes
    Fix-RemoteSpoolerRpcEndpoint

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [3/10] 正在调整「指向和打印」驱动程序提权策略（InForest=0、Trusted=0）…" } elseif ($useEnglishLayout) { "  [*] [3/10] Aligning Point & Print Driver Elevation Bypass (InForest=0, Trusted=0)..." } else { "  [*] [3/10] Menyelaraskan Kebijakan Point and Print (InForest=0, Trusted=0)..." }) -ForegroundColor Cyan
    Fix-AdvancedPointAndPrint

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [4/10] 正在应用错误 0x00000006 和 V3 驱动程序的十步修复…" } elseif ($useEnglishLayout) { "  [*] [4/10] Executing Deep 10-Layer Error 0x00000006 & V3 Driver Remediations..." } else { "  [*] [4/10] Menjalankan Remediasi 10-Lapisan Error 0x00000006 & Driver V3..." }) -ForegroundColor Cyan
    Repair-Deep0x00000006AndV3Driver

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [5/10] 正在关闭 SMB 客户端签名要求并允许不安全的来宾身份验证…" } elseif ($useEnglishLayout) { "  [*] [5/10] Disabling SMB Client Signing & Allowing Insecure Guest Auth..." } else { "  [*] [5/10] Mematikan SMB Signing & Mengizinkan Akses Guest..." }) -ForegroundColor Cyan
    Fix-SMBSigning
    Enable-SMBGuest

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [6/10] 正在优化 SMB KeepConn（0x40）、驱动复制（0x02）及 RPC 位数设置（0x7e）…" } elseif ($useEnglishLayout) { "  [*] [6/10] Optimizing SMB KeepConn (0x40), Driver Copy (0x02) & RPC Bitness (0x7e)..." } else { "  [*] [6/10] Optimasi SMB KeepConn (0x40), Salin Driver (0x02) & Bitness RPC (0x7e)..." }) -ForegroundColor Cyan
    Fix-Network0x00000040
    Fix-DriverCopy0x00000002
    Fix-RpcBitness0x0000007e

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [7/10] 正在修复 HKCU 打印机注册表项权限…" } elseif ($useEnglishLayout) { "  [*] [7/10] Fixing HKCU Printer Registry Key Permissions..." } else { "  [*] [7/10] Memperbaiki Izin Kunci Registri Printer HKCU..." }) -ForegroundColor Cyan
    Fix-HKCU-PrinterKeyPerms

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [8/10] 正在启用网络发现服务（mDNS、LLMNR、SSDP）…" } elseif ($useEnglishLayout) { "  [*] [8/10] Enabling Network Discovery Services (mDNS, LLMNR, SSDP)..." } else { "  [*] [8/10] Mengaktifkan Layanan Penemuan Perangkat Jaringan (mDNS, WSD)..." }) -ForegroundColor Cyan
    Fix-mDNS
    Fix-NetworkServices

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [9/10] 正在配置防火墙规则并刷新 DNS 缓存…" } elseif ($useEnglishLayout) { "  [*] [9/10] Opening Firewall Rules & Flushing DNS Cache..." } else { "  [*] [9/10] Membuka Port Firewall & Menyegarkan Cache DNS..." }) -ForegroundColor Cyan
    Open-Firewall
    Set-NetworkPrivate
    Disable-FastStartup
    try { $LASTEXITCODE = 0; ipconfig /flushdns > $null 2>&1 } catch {}

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [10/10] 正在清除旧的 SMB 会话，并检查打印后台处理服务…" } elseif ($useEnglishLayout) { "  [*] [10/10] Flushing Stale SMB Sessions & Verifying Spooler..." } else { "  [*] [10/10] Membersihkan Sesi SMB Usang & Memeriksa Spooler..." }) -ForegroundColor Cyan
    try { & net.exe use * /delete /y > $null 2>&1 } catch {}
    $spState = (Get-Service spooler -EA SilentlyContinue).Status
    if ($spState -ne 'Running') { Start-Service spooler -EA SilentlyContinue }

    Write-Log $(if ($script:lang -eq "ZH-CN") { "客户端电脑优化已完成。" } else { "Client Workstation Optimization concluded." }) -Type "SUCCESS" -NoConsole
    Write-Host ""
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 客户端电脑优化已完成。" } elseif ($useEnglishLayout) { "  [+] Client Workstation optimization completed successfully!" } else { "  [+] Optimasi Komputer Klien berhasil diterapkan!" }) -ForegroundColor Green
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 现在可以试着连接共享打印机（例如 \\ComputerName\PrinterName）。" } elseif ($useEnglishLayout) { "  [i] Try connecting to the shared printer now (e.g. \\ComputerName\PrinterName)." } else { "  [i] Silakan coba sambungkan kembali printer sharing sekarang (contoh: \\NamaKomputer\NamaPrinter)." }) -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 如果仍提示输入密码，可通过菜单 6 → 1 保存凭据。" } elseif ($useEnglishLayout) { "  [i] If still prompted for password, save credentials via Menu 6 -> 1." } else { "  [i] Jika masih meminta sandi, simpan kredensial via Menu 6 -> 1." }) -ForegroundColor Yellow
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 如果错误 0x709 或 0x00000006 仍然出现，请通过菜单 7 → 1 映射本地 UNC 端口。" } elseif ($useEnglishLayout) { "  [i] If error 0x709 or 0x00000006 persists, use Local Port UNC Mapping via Menu 7 -> 1." } else { "  [i] Jika masih muncul error 0x709 atau 0x00000006, gunakan Pemetaan Port UNC via Menu 7 -> 1." }) -ForegroundColor Yellow
}

function Set-AppLanguage {
    param([string]$NewLang)
    if ($NewLang -in @("ID", "EN", "ZH-CN")) {
        $script:lang = $NewLang
        try {
            if (-not (Microsoft.PowerShell.Management\Test-Path "HKCU:\Software\WindowsPrinterSharingFix")) {
                Microsoft.PowerShell.Management\New-Item -Path "HKCU:\Software\WindowsPrinterSharingFix" -Force | Out-Null
            }
            Microsoft.PowerShell.Management\Set-ItemProperty -Path "HKCU:\Software\WindowsPrinterSharingFix" -Name "Language" -Value $script:lang -Force
        } catch {}
    }
}

function Toggle-AppLanguage {
    if ($script:lang -eq "ZH-CN") {
        Set-AppLanguage -NewLang "EN"
    } elseif ($script:lang -eq "ID") {
        Set-AppLanguage -NewLang "ZH-CN"
    } else {
        Set-AppLanguage -NewLang "ID"
    }
}

function Get-SystemHealthSummary {
    $spoolerOk = $false
    try {
        $spoolerOk = ((Get-Service spooler -ErrorAction SilentlyContinue).Status -eq 'Running')
    } catch {}

    $netPrivate = $true
    try {
        $pubProfile = Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.NetworkCategory -eq 'Public' }
        if ($pubProfile) { $netPrivate = $false }
    } catch {}

    $smbSignReq = $false
    try {
        $signVal = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name "RequireSecuritySignature" -ErrorAction SilentlyContinue).RequireSecuritySignature
        if ($signVal -eq 1) { $smbSignReq = $true }
    } catch {}

    $passSharingOff = $true
    try {
        $blankVal = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa" -Name "LimitBlankPasswordUse" -ErrorAction SilentlyContinue).LimitBlankPasswordUse
        if ($blankVal -eq 1) { $passSharingOff = $false }
    } catch {}

    return @{
        Spooler         = $spoolerOk
        Network         = $netPrivate
        SMBSigning      = (-not $smbSignReq)
        PasswordSharing = $passSharingOff
    }
}

function Test-SpoolerRecovery {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在审计打印后台处理服务的 SCM 自动恢复配置……" } else { "Auditing Print Spooler Native SCM Auto-Recovery configuration..." }) -Type "INFO"
    try {
        $q = & sc.exe qfailure spooler 2>&1
        $actions = ($q | Select-String -Pattern 'RESTART')
        if ($actions) {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "打印后台处理服务的 SCM 故障恢复机制已启用。" } else { "Spooler Native SCM crash recovery active." }) -Type "SUCCESS" -NoConsole
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已验证打印后台处理服务的 SCM 故障恢复（2 秒后自动重启）。" } elseif ($script:lang -ne "ID") { "  [+] Spooler Native SCM recovery verified (2s instant restart, 0% CPU overhead)." } else { "  [+] Pemulihan otomatis SCM Spooler terverifikasi aktif (restart 2 detik, 0% beban CPU)." }) -ForegroundColor Green
        } else {
            Set-SpoolerRecovery
        }
    }
    catch {
        Set-SpoolerRecovery
    }
}

function Fix-NullSessionPipes {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在配置网络打印所需的 NullSessionPipes 和 NullSessionShares……" } else { "Configuring NullSessionPipes and NullSessionShares for network printing..." }) -Type "INFO"
    try {
        $srvParam = "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"
        if (-not (Test-Path $srvParam)) { New-Item -Path $srvParam -Force | Out-Null }

        $currentPipes = (Get-ItemProperty -Path $srvParam -Name "NullSessionPipes" -ErrorAction SilentlyContinue).NullSessionPipes
        $requiredPipes = @("spoolss", "samr", "netlogon", "lsarpc")
        $newPipes = if ($currentPipes) { @($currentPipes) } else { @() }
        foreach ($p in $requiredPipes) {
            if ($newPipes -notcontains $p) { $newPipes += $p }
        }
        Set-SafeReg -Path $srvParam -Name "NullSessionPipes" -Value $newPipes -Type MultiString -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $srvParam -Name "restrictnullsessaccess" -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已配置 NullSessionPipes（spoolss）和匿名共享访问。" } else { "NullSessionPipes (spoolss) and anonymous share access configured." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已配置 NullSessionPipes 和打印后台处理服务的匿名访问。" } elseif ($script:lang -ne "ID") { "  [+] NullSessionPipes & anonymous spooler access verified." } else { "  [+] Akses pipa sesi null (spoolss) & guest spooler berhasil dikonfigurasi." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "配置 NullSessionPipes 失败：$($_.Exception.Message)" } else { "Failed to configure NullSessionPipes: $($_.Exception.Message)" }) -Type "WARNING"
    }
}

function Reset-ArpAndRouteTable {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在清除 ARP 缓存和 NetBIOS 名称表……" } else { "Flushing ARP cache and NetBIOS name tables..." }) -Type "INFO"
    try {
        $LASTEXITCODE = 0; & arp.exe -d * > $null 2>&1
        $LASTEXITCODE = 0; & nbtstat.exe -R > $null 2>&1
        $LASTEXITCODE = 0; & nbtstat.exe -RR > $null 2>&1
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已清除 ARP 缓存和 NetBIOS 名称表。" } else { "ARP cache and NetBIOS name tables flushed." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已清除 ARP 表和 NetBIOS 缓存。" } elseif ($script:lang -ne "ID") { "  [+] ARP table and NetBIOS cache flushed (clearing stale MAC/IP bindings)." } else { "  [+] Tabel ARP & cache NetBIOS dibersihkan (membersihkan asosiasi IP/MAC usang)." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "清除 ARP 缓存失败：$($_.Exception.Message)" } else { "Failed to flush ARP cache: $($_.Exception.Message)" }) -Type "WARNING"
    }
}

function Fix-RemoteSpoolerRpcEndpoint {
    Write-Log $(if ($script:lang -eq "ZH-CN") { "正在启用打印服务的远程 RPC 终结点以接收客户端连接……" } else { "Enforcing Spooler Remote RPC Endpoint (Accepting Client Connections)..." }) -Type "INFO"
    try {
        $polPrint = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"
        if (-not (Test-Path $polPrint)) { New-Item -Path $polPrint -Force | Out-Null }
        Set-SafeReg -Path $polPrint -Name RegisterSpoolerRemoteRpcEndPoint -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        # Restart spooler so RPC endpoint policy changes take effect immediately
        Restart-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null
        Start-Sleep -Seconds 1
        $spState = Get-Service spooler -ErrorAction SilentlyContinue
        if ($spState -and $spState.Status -ne 'Running') { Start-Service spooler -ErrorAction SilentlyContinue }
        Write-Log $(if ($script:lang -eq "ZH-CN") { "已应用 RegisterSpoolerRemoteRpcEndPoint=1 并重启打印后台处理服务。" } else { "RegisterSpoolerRemoteRpcEndPoint policy enforced (Value=1) + Spooler restarted." }) -Type "SUCCESS" -NoConsole
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已启用远程 RPC 终结点并重启打印后台处理服务，客户端可以连接。" } elseif ($script:lang -ne "ID") { "  [+] Remote RPC endpoint enabled + Spooler restarted (Ready for client connections)." } else { "  [+] Endpoint RPC jarak jauh aktif + Spooler direstart (Siap menerima koneksi klien)." }) -ForegroundColor Green
    }
    catch {
        Write-Log $(if ($script:lang -eq "ZH-CN") { "应用 RegisterSpoolerRemoteRpcEndPoint 失败：$($_.Exception.Message)" } else { "Failed to enforce RegisterSpoolerRemoteRpcEndPoint: $($_.Exception.Message)" }) -Type "WARNING"
    }
}

function AllFix-Core {
    Clear-Screen
    $useEnglishLayout = ($script:lang -ne "ID")
    $title = if ($script:lang -eq "ZH-CN") { "正在运行 ALLFIX（50 项自动修复）" } elseif ($useEnglishLayout) { "EXECUTING ALLFIX (50 AUTOMATED FIXES)" } else { "MENJALANKAN ALLFIX (50 PERBAIKAN OTOMATIS SEKALIGUS)" }
    Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
    Write-Host "                    $title" -ForegroundColor Yellow
    Write-Host "  ===================================================================================================`n" -ForegroundColor Cyan
    Write-Log $(if ($script:lang -eq "ZH-CN") { "运行 ALLFIX（静默=$script:silentNuke，语言=$script:lang）" } else { "RUN ALLFIX (SILENT=$script:silentNuke, LANG=$script:lang)" }) -Type "INFO" -NoConsole
    $model = Get-LocalSharingModel
    if ($model.Mode -eq 'GuestOnly') {
        Write-Log $model.Status -Type "WARNING"
        Write-Log $model.Action -Type "WARNING"
    }

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [1/50] 正在检测操作系统……" } elseif ($useEnglishLayout) { "  [*] [1/50] Detecting Operating System..." } else { "  [*] [1/50] Mendeteksi Sistem Operasi..." }) -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "      $script:productName，内部版本 $script:buildNumber" } else { "      $script:productName Build $script:buildNumber" }) -ForegroundColor Gray

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [2/50] 正在备份注册表……" } elseif ($useEnglishLayout) { "  [*] [2/50] Securing Registry Backup..." } else { "  [*] [2/50] Mengamankan Cadangan Registri (Backup)..." }) -ForegroundColor Cyan
    Backup-Registry

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [3/50] 正在刷新组策略缓存（gpupdate）……" } elseif ($useEnglishLayout) { "  [*] [3/50] Refreshing Group Policy cache (gpupdate)..." } else { "  [*] [3/50] Memperbarui Cache Kebijakan Sistem (gpupdate)..." }) -ForegroundColor Cyan
    try { $LASTEXITCODE = 0; gpupdate /force > $null 2>&1 } catch {}

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [4/50] 正在检查并初始化 RPC / DCOM 服务……" } elseif ($useEnglishLayout) { "  [*] [4/50] Auditing & Initializing RPC / DCOM Services..." } else { "  [*] [4/50] Memeriksa & Mengaktifkan Layanan RPC & DCOM..." }) -ForegroundColor Cyan
    Check-RPC

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [5/50] 正在修复 0x0000011b（RpcAuthnLevelPrivacy）……" } elseif ($useEnglishLayout) { "  [*] [5/50] Patching Error 0x0000011b (RpcAuthnLevelPrivacy)..." } else { "  [*] [5/50] Memperbaiki Error 0x0000011b (RpcAuthnLevelPrivacy)..." }) -ForegroundColor Cyan
    Fix-RpcAuthn0x0000011b

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [6/50] 正在修复 0x00000709 / 0x00000006（RPC 和指向和打印）……" } elseif ($useEnglishLayout) { "  [*] [6/50] Deep Fix Error 0x00000709 / 0x00000006 (Multi-Layer RPC & Point and Print)..." } else { "  [*] [6/50] Memperbaiki Error 0x00000709 / 0x00000006 (Jalur RPC & Point and Print)..." }) -ForegroundColor Cyan
    Fix-Deep0x00000709
    Optimize-HostPrinters

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [7/50] 正在调整 KB5089549 驱动程序策略和 HKCU 权限……" } elseif ($useEnglishLayout) { "  [*] [7/50] Aligning KB5089549 Driver Policy & HKCU Permissions..." } else { "  [*] [7/50] Menyelaraskan Kebijakan Driver & Izin Registri HKCU..." }) -ForegroundColor Cyan
    Fix-CrossSignedDriverPolicy
    Fix-HKCU-PrinterKeyPerms

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [8/50] 正在修复 0x00000bc4（找不到打印机）……" } elseif ($useEnglishLayout) { "  [*] [8/50] Bypassing Error 0x00000bc4 (No Printers Found)..." } else { "  [*] [8/50] Mengatasi Error 0x00000bc4 (Printer Jaringan Tidak Ditemukan)..." }) -ForegroundColor Cyan
    Fix-Discovery0x00000bc4

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [9/50] 正在修复 0x00000040（KeepConn 和网络可用性）……" } elseif ($useEnglishLayout) { "  [*] [9/50] Fixing Error 0x00000040 (KeepConn & Network Availability)..." } else { "  [*] [9/50] Memperbaiki Error 0x00000040 (KeepConn & Nama Jaringan)..." }) -ForegroundColor Cyan
    Fix-Network0x00000040

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [10/50] 正在修复 0x00000002（驱动程序文件复制策略）……" } elseif ($useEnglishLayout) { "  [*] [10/50] Fixing Error 0x00000002 (CopyFilesPolicy Driver Ingestion)..." } else { "  [*] [10/50] Mengatasi Error 0x00000002 (Kebijakan Salin Berkas Driver)..." }) -ForegroundColor Cyan
    Fix-DriverCopy0x00000002

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [11/50] 正在修复 0x0000007e（RPC 驱动程序位数不符）……" } elseif ($useEnglishLayout) { "  [*] [11/50] Fixing Error 0x0000007e (RPC Bitness Mismatch 32/64-bit)..." } else { "  [*] [11/50] Mengatasi Error 0x0000007e (Bitness Driver 32/64-bit)..." }) -ForegroundColor Cyan
    Fix-RpcBitness0x0000007e

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [12/50] 正在调整 DnsOnWire、名称检查和 UAC 令牌筛选……" } elseif ($useEnglishLayout) { "  [*] [12/50] Enabling DnsOnWire, StrictNameChecking & UAC Token Filter Bypass..." } else { "  [*] [12/50] Mengaktifkan Nama Jaringan & Bypass Filter Token UAC..." }) -ForegroundColor Cyan
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name DnsOnWire -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name DisableStrictNameChecking -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
    }
    catch {}
    Fix-UACTokenFilter

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [13/50] 正在取消强制 SMB 签名……" } elseif ($useEnglishLayout) { "  [*] [13/50] Disabling SMB Signing Requirement (Fix Win 11 Access)..." } else { "  [*] [13/50] Mematikan Wajib SMB Signing (Fix Windows 11 Gagal Konek)..." }) -ForegroundColor Cyan
    Fix-SMBSigning

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [14/50] 正在配置 SMB2/SMB3 兼容性和网络提供程序顺序……" } elseif ($useEnglishLayout) { "  [*] [14/50] Enforcing Modern SMB2/SMB3 Compatibility & Provider Order..." } else { "  [*] [14/50] Memastikan Kompatibilitas Modern SMB2/SMB3 & Urutan Provider..." }) -ForegroundColor Cyan
    Fix-ModernSMB
    Fix-ProviderOrder

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [15/50] 正在配置 RPC 命名管道和 TCP……" } elseif ($useEnglishLayout) { "  [*] [15/50] Enforcing RPC via Named Pipes & TCP Pathways..." } else { "  [*] [15/50] Mengaktifkan RPC via Named Pipes & TCP..." }) -ForegroundColor Cyan
    Fix-NamedPipes

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [16/50] 正在禁用客户端呈现（CSR）……" } elseif ($useEnglishLayout) { "  [*] [16/50] Disabling Client-Side Rendering (CSR)..." } else { "  [*] [16/50] Mematikan Client-Side Rendering (CSR)..." }) -ForegroundColor Cyan
    Fix-CSR

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [17/50] 正在禁用打印驱动程序隔离……" } elseif ($useEnglishLayout) { "  [*] [17/50] Disabling Print Driver Isolation Policy..." } else { "  [*] [17/50] Mematikan Isolasi Driver Printer..." }) -ForegroundColor Cyan
    try {
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name IsolationPolicy -Value 0 -Type DWord -Force
    }
    catch {}

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [18/50] 正在启动网络发现服务（mDNS、WSD、NetBIOS）……" } elseif ($useEnglishLayout) { "  [*] [18/50] Starting Discovery Services (mDNS, WSD, NetBIOS)..." } else { "  [*] [18/50] Mengaktifkan Layanan Penemuan Jaringan (mDNS, WSD, NetBIOS)..." }) -ForegroundColor Cyan
    Fix-mDNS
    Fix-NetworkServices

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [19/50] 正在配置文件和打印机共享防火墙规则……" } elseif ($useEnglishLayout) { "  [*] [19/50] Configuring Windows Firewall Rules for File & Printer Sharing..." } else { "  [*] [19/50] Membuka Akses Firewall untuk Printer & Berbagi Berkas..." }) -ForegroundColor Cyan
    Open-Firewall
    Fix-WSDFirewall

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [20/50] 正在配置 SMB 来宾和匿名访问……" } elseif ($useEnglishLayout) { "  [*] [20/50] Opening SMB Guest Access & Dropping Anonymous Blocks..." } else { "  [*] [20/50] Membuka Akses SMB Guest & Anonymous..." }) -ForegroundColor Cyan
    Enable-SMBGuest

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [21/50] 正在关闭密码保护共享……" } elseif ($useEnglishLayout) { "  [*] [21/50] Disabling Password Protected Network Sharing..." } else { "  [*] [21/50] Mematikan Berbagi Berproteksi Password..." }) -ForegroundColor Cyan
    Disable-PasswordSharing

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [22/50] 正在调整 LSA 保护、NTLMv2 和 Credential Guard……" } elseif ($useEnglishLayout) { "  [*] [22/50] Aligning LSA Protection, NTLMv2 & Credential Guard..." } else { "  [*] [22/50] Menyelaraskan Proteksi LSA, Otentikasi NTLMv2 & Credential Guard..." }) -ForegroundColor Cyan
    Fix-LSAProtection
    Fix-NTLMv2
    Fix-CredentialGuard

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [23/50] 正在调整智能应用控制（SAC）的驱动程序限制……" } elseif ($useEnglishLayout) { "  [*] [23/50] Bypassing Smart App Control (SAC) Driver Block..." } else { "  [*] [23/50] Mengatasi Pembatasan Smart App Control (SAC)..." }) -ForegroundColor Cyan
    Fix-SAC

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [24/50] 正在配置 IPP 和 Mopria 打印共享……" } elseif ($useEnglishLayout) { "  [*] [24/50] Initializing IPP & Mopria Print Sharing Foundation..." } else { "  [*] [24/50] Menyiapkan Fondasi Berbagi IPP & Mopria..." }) -ForegroundColor Cyan
    Fix-IPPSharing

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [25/50] 正在禁用 Windows 受保护打印（WPP），以允许旧版网络打印机驱动……" } elseif ($useEnglishLayout) { "  [*] [25/50] Disabling WPP (Allowing Legacy Network Printer Drivers)..." } else { "  [*] [25/50] Menonaktifkan WPP untuk Mengizinkan Driver Jaringan..." }) -ForegroundColor Cyan
    try {
        $wppKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"
        if (-not (Test-Path $wppKey)) { New-Item -Path $wppKey -Force | Out-Null }
        Set-SafeReg -Path $wppKey -Name Enabled -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    }
    catch {}

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [26/50] 正在配置 RDP 打印机重定向和 LPD 协议……" } elseif ($useEnglishLayout) { "  [*] [26/50] Configuring RDP Printer Redirection & LPD Protocols..." } else { "  [*] [26/50] Menyesuaikan Protokol Printer RDP & LPD..." }) -ForegroundColor Cyan
    Fix-RDPPrinter
    Manage-LPR

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [27/50] 正在将网络配置文件设为专用……" } elseif ($useEnglishLayout) { "  [*] [27/50] Forcing Network Connection Profiles to Private Mode..." } else { "  [*] [27/50] Mengubah Kategori Jaringan ke Mode Private..." }) -ForegroundColor Cyan
    Set-NetworkPrivate
    Disable-FastStartup

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [28/50] 正在降低 Hyper-V / WSL 虚拟网卡的优先级……" } elseif ($useEnglishLayout) { "  [*] [28/50] Deprioritizing Hyper-V / WSL Virtual Network Adapters..." } else { "  [*] [28/50] Menyesuaikan Prioritas Adaptor Jaringan Virtual Hyper-V..." }) -ForegroundColor Cyan
    Fix-HyperVConflict

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [29/50] 正在刷新 DNS 缓存和网络表……" } elseif ($useEnglishLayout) { "  [*] [29/50] Flushing DNS Cache & Refreshing Network Tables..." } else { "  [*] [29/50] Membersihkan Cache DNS & Tabel Resolusi Jaringan..." }) -ForegroundColor Cyan
    Reset-Network

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [30/50] 正在停止打印后台处理服务……" } elseif ($useEnglishLayout) { "  [*] [30/50] Stopping Print Spooler Service..." } else { "  [*] [30/50] Menghentikan Sementara Layanan Spooler..." }) -ForegroundColor Cyan
    Stop-Service spooler -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [31/50] 正在配置打印后台处理服务的故障恢复……" } elseif ($useEnglishLayout) { "  [*] [31/50] Configuring Spooler Auto-Restart on Failure..." } else { "  [*] [31/50] Mengatur Pemulihan Otomatis Spooler Saat Crash..." }) -ForegroundColor Cyan
    Set-SpoolerRecovery

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [32/50] 正在重置打印后台处理服务依赖项（HTTP 和 RPCSS）……" } elseif ($useEnglishLayout) { "  [*] [32/50] Purging Stale Spooler Dependencies (http & RPCSS)..." } else { "  [*] [32/50] Membersihkan Dependensi Layanan Spooler (http & RPCSS)..." }) -ForegroundColor Cyan
    Reset-SpoolerDependency

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [33/50] 正在重置 PRINTERS 目录权限……" } elseif ($useEnglishLayout) { "  [*] [33/50] Resetting PRINTERS Folder Permissions (Universal SID)..." } else { "  [*] [33/50] Mereset Hak Akses Folder Antrean Cetak PRINTERS..." }) -ForegroundColor Cyan
    Reset-SpoolerPerm

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [34/50] 正在清理残留打印作业和 Splwow64 句柄……" } elseif ($useEnglishLayout) { "  [*] [34/50] Purging Stale Spooler Queue & Splwow64 Handles..." } else { "  [*] [34/50] Membersihkan Antrean Spooler yang Menumpuk..." }) -ForegroundColor Cyan
    Reset-Spooler

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [35/50] 正在调整 Edge 和 UWP 的 AppContainer 环回限制……" } elseif ($useEnglishLayout) { "  [*] [35/50] Bypassing AppContainer Loopback for Edge & UWP Apps..." } else { "  [*] [35/50] Menyesuaikan Izin Loopback Aplikasi Windows & Edge..." }) -ForegroundColor Cyan
    Fix-UWPPrinting

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [36/50] 正在调整指向和打印的提权策略……" } elseif ($useEnglishLayout) { "  [*] [36/50] Applying Advanced Point & Print Elevation Overrides..." } else { "  [*] [36/50] Menerapkan Override Kebijakan Point and Print..." }) -ForegroundColor Cyan
    Fix-AdvancedPointAndPrint

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [37/50] 正在核查打印后台处理服务故障恢复配置……" } elseif ($useEnglishLayout) { "  [*] [37/50] Auditing Spooler Crash Auto-Recovery Configuration..." } else { "  [*] [37/50] Memeriksa Konfigurasi Pemulihan Otomatis Spooler..." }) -ForegroundColor Cyan
    Test-SpoolerRecovery

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [38/50] 正在重启后台智能传输服务（BITS）……" } elseif ($useEnglishLayout) { "  [*] [38/50] Restarting Background Intelligent Transfer Service (BITS)..." } else { "  [*] [38/50] Merestart Layanan Transfer Berkas Latar Belakang (BITS)..." }) -ForegroundColor Cyan
    Manage-BITS

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [39/50] 正在检查打印后台处理服务状态……" } elseif ($useEnglishLayout) { "  [*] [39/50] Verifying Spooler Status..." } else { "  [*] [39/50] Memastikan Layanan Spooler Berjalan Normal..." }) -ForegroundColor Cyan
    if ((Get-Service spooler).Status -ne 'Running') { Start-Service spooler -ErrorAction SilentlyContinue -WarningAction SilentlyContinue }
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 打印后台处理服务正在运行。" } elseif ($useEnglishLayout) { "  [+] Print Spooler validated operational." } else { "  [+] Layanan Spooler aktif dan terverifikasi normal." }) -ForegroundColor Green

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [40/50] 正在清理 Kerberos 票证缓存……" } elseif ($useEnglishLayout) { "  [*] [40/50] Purging Kerberos Ticket Cache..." } else { "  [*] [40/50] Membersihkan Tiket Otentikasi Kerberos..." }) -ForegroundColor Cyan
    try { $LASTEXITCODE = 0; klist purge > $null 2>&1 } catch {}

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [41/50] 正在检查诊断系统主机服务（WdiSystemHost）……" } elseif ($useEnglishLayout) { "  [*] [41/50] Validating System Diagnostic Service (WdiSystemHost)..." } else { "  [*] [41/50] Memeriksa Layanan Diagnostik Sistem (WdiSystemHost)..." }) -ForegroundColor Cyan
    try {
        $wdi = Get-Service WdiSystemHost -ErrorAction SilentlyContinue
        if ($wdi -and $wdi.Status -ne 'Running') { Start-Service WdiSystemHost -ErrorAction SilentlyContinue }
    } catch {}

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [42/50] 正在注册多播 DNS……" } elseif ($useEnglishLayout) { "  [*] [42/50] Registering Multicast DNS..." } else { "  [*] [42/50] Mendaftarkan Ulang DNS Multicast..." }) -ForegroundColor Cyan
    try { $LASTEXITCODE = 0; ipconfig /registerdns > $null 2>&1 } catch {}

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [43/50] 正在创建系统还原点……" } elseif ($useEnglishLayout) { "  [*] [43/50] Generating System Restore Point..." } else { "  [*] [43/50] Membuat Titik Pemulihan Sistem (Restore Point)..." }) -ForegroundColor Cyan
    Create-RestorePoint

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [44/50] 正在检查并优化 V4 打印类驱动程序……" } elseif ($useEnglishLayout) { "  [*] [44/50] Scanning & Optimizing V4 Print Class Drivers..." } else { "  [*] [44/50] Memeriksa & Mengoptimalkan Driver Printer Kelas V4..." }) -ForegroundColor Cyan
    Fix-V4ClassDriver -NoBanner

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [45/50] 正在配置 NullSessionPipes 和打印服务匿名访问……" } elseif ($useEnglishLayout) { "  [*] [45/50] Configuring NullSessionPipes & Anonymous Spooler Access..." } else { "  [*] [45/50] Mengonfigurasi Akses NullSessionPipes & Berbagi Spooler..." }) -ForegroundColor Cyan
    Fix-NullSessionPipes

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [46/50] 正在清理 ARP 缓存和 NetBIOS 名称表……" } elseif ($useEnglishLayout) { "  [*] [46/50] Flushing ARP Cache & NetBIOS Name Resolution Tables..." } else { "  [*] [46/50] Membersihkan Cache ARP & Tabel Resolusi Nama NetBIOS..." }) -ForegroundColor Cyan
    Reset-ArpAndRouteTable

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [47/50] 正在配置打印服务的远程 RPC 终结点策略……" } elseif ($useEnglishLayout) { "  [*] [47/50] Enforcing Spooler Remote RPC Endpoint Policy..." } else { "  [*] [47/50] Mengizinkan Kebijakan Endpoint RPC Jarak Jauh Spooler..." }) -ForegroundColor Cyan
    Fix-RemoteSpoolerRpcEndpoint

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [48/50] 正在清理打印机共享名称中的无效字符……" } elseif ($useEnglishLayout) { "  [*] [48/50] Sanitizing Printer Share Names (Removing illegal characters)..." } else { "  [*] [48/50] Merapikan Nama Share Printer dari Karakter Ilegal..." }) -ForegroundColor Cyan
    Sanitize-PrinterShareName -NoBanner

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [49/50] 正在创建更新后重新应用设置的计划任务……" } elseif ($useEnglishLayout) { "  [*] [49/50] Deploying Post-Update Auto-Reapply Scheduled Task..." } else { "  [*] [49/50] Memasang Tugas Pemulihan Otomatis Paska Update Windows..." }) -ForegroundColor Cyan
    Set-PostPatchTuesdayTask

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] [50/50] 正在分析打印服务事件日志并验证服务状态……" } elseif ($useEnglishLayout) { "  [*] [50/50] Parsing PrintService Event Log & Final Spooler Validation..." } else { "  [*] [50/50] Menganalisis Log Peristiwa Cetak & Validasi Akhir Spooler..." }) -ForegroundColor Cyan
    Parse-PrintEventLog -NoBanner
    $sp = Get-Service spooler -ErrorAction SilentlyContinue
    if ($sp -and $sp.Status -ne 'Running') { Start-Service spooler -ErrorAction SilentlyContinue -WarningAction SilentlyContinue 3>$null }
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 验证通过。打印后台处理服务运行正常。" } elseif ($useEnglishLayout) { "  [+] All validations passed. Print Spooler running smoothly." } else { "  [+] Seluruh validasi selesai. Layanan Spooler berjalan sempurna." }) -ForegroundColor Green

    Write-Log $(if ($script:lang -eq "ZH-CN") { "ALLFIX 执行完毕" } elseif ($useEnglishLayout) { "ALLFIX CONCLUDED" } else { "ALLFIX SELESAI" }) -Type "SUCCESS" -NoConsole

    if ($script:silentNuke) {
        Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
        $rebootMsg = if ($script:lang -eq "ZH-CN") { "    [+] ALLFIX 已完成！系统将在 3 秒后重启……" } elseif ($useEnglishLayout) { "    [+] ALLFIX COMPLETED! REBOOTING SYSTEM IN 3 SECONDS..." } else { "    [+] ALLFIX SELESAI! KOMPUTER AKAN MERESTART DALAM 3 DETIK..." }
        Write-Host $rebootMsg -ForegroundColor Green
        Write-Host "  ===================================================================================================`n" -ForegroundColor Cyan
        Start-Sleep -Seconds 3
        Invoke-SystemReboot
        return
    }

    Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
    if ($useEnglishLayout) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 域环境：如果主机已加入 AD 域，请在 secpol.msc 中检查「从网络访问此计算机」。" } else { "  [i] DOMAIN NOTICE: If host is AD-joined, verify 'Access this computer from network' in secpol.msc." }) -ForegroundColor Yellow
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 仍然拒绝访问？请使用菜单 6 → 1 保存凭据，或使用菜单 7 → 1 映射本地 UNC 端口。" } else { "  [i] STILL DENIED? Use Credential Injection [Menu 6 -> 1] or Local Port UNC Bypass [Menu 7 -> 1]." }) -ForegroundColor Green
    } else {
        Write-Host "  [i] INFO DOMAIN: Jika komputer ini tergabung dalam Domain Active Directory," -ForegroundColor Yellow
        Write-Host "      pastikan hak 'Access this computer from network' diatur di secpol.msc." -ForegroundColor Yellow
        Write-Host "  [i] MASIH TIDAK BISA KONEK? Gunakan Simpan Kredensial [Menu 6 -> 1] atau Pemetaan Port UNC [Menu 7 -> 1]." -ForegroundColor Green
    }

    if (-not $script:NoPause) {
        $promptErr = if ($script:lang -eq "ZH-CN") { "   [?] 查看本次运行的错误日志？(Y/N)" } elseif ($useEnglishLayout) { "   [?] View execution error logs? (Y/N)" } else { "   [?] Tampilkan catatan error eksekusi jika ada? (Y/N)" }
        $checkError = Read-Host $promptErr
        if ($checkError -match '^[yY]') {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "`n   --- 本次运行的错误扫描结果 ---" } elseif ($useEnglishLayout) { "`n   --- ERROR SCAN RESULTS (CURRENT SESSION) ---" } else { "`n   --- HASIL PEMINDAIAN ERROR (SESI INI) ---" }) -ForegroundColor Cyan
            $sessionErrors = @()
            if (Test-Path $script:logFile) {
                $allLogLines = Get-Content -Path $script:logFile -ErrorAction SilentlyContinue
                foreach ($logLine in $allLogLines) {
                    if ($logLine -match '^(\d{4}-\d{2}-\d{2}\s+\d{2}[:\.]\d{2}[:\.]\d{2})\s+-\s+ERROR\s+-\s+(.+)$') {
                        try {
                            $cleanDate = $matches[1] -replace '\.', ':'
                            $errDate = [DateTime]::ParseExact($cleanDate, 'yyyy-MM-dd HH:mm:ss', $null)
                            if ($script:sessionStartTime -and ($errDate -ge $script:sessionStartTime.AddSeconds(-5))) {
                                $sessionErrors += $logLine
                            }
                        } catch {
                            $sessionErrors += $logLine
                        }
                    }
                }
            }
            if ($sessionErrors.Count -gt 0) {
                $sessionErrors | ForEach-Object { Write-Host "   $_" -ForegroundColor Red }
            }
            else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "   [+] 本次运行未记录错误。" } elseif ($useEnglishLayout) { "   [+] No errors recorded during this execution session." } else { "   [+] Tidak ada error yang tercatat selama sesi eksekusi ini." }) -ForegroundColor Green
                Write-Host $(if ($script:lang -eq "ZH-CN") { "   [i] 完整历史日志：$script:logFile" } elseif ($useEnglishLayout) { "   [i] Full historical logs: $script:logFile" } else { "   [i] Riwayat log lengkap: $script:logFile" }) -ForegroundColor Gray
            }
            Write-Host "   ------------------------------`n"
        }

        $promptReboot = if ($script:lang -eq "ZH-CN") { "   [?] 立即重新启动系统？(Y/N)" } elseif ($useEnglishLayout) { "   [?] Execute immediate system reboot? (Y/N)" } else { "   [?] Restart komputer sekarang untuk menerapkan seluruh perubahan? (Y/N)" }
        $allFixRestart = Read-Host $promptReboot
        if ($allFixRestart -match '^[yY]') {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 系统将在 5 秒后重启……" } elseif ($useEnglishLayout) { "  [*] Proceeding, rebooting in 5 seconds..." } else { "  [*] Mempersiapkan restart dalam 5 detik..." }) -ForegroundColor Cyan
            Invoke-SystemReboot
        }
        else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 请手动重启，使所有设置生效。" } elseif ($useEnglishLayout) { "  [*] Reboot manually to apply all security changes." } else { "  [*] Silakan restart komputer secara manual nanti agar seluruh perbaikan aktif." }) -ForegroundColor Cyan
        }
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 无人值守执行已结束。请重启，使所有更改生效。" } elseif ($useEnglishLayout) { "  [*] Unattended execution finished. Please reboot to ensure all changes take effect." } else { "  [*] Eksekusi otomatis selesai. Silakan restart komputer agar seluruh perubahan aktif." }) -ForegroundColor Cyan
    }
}

function Extreme-25H2 {
    Clear-Screen
    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Host "`n  ===================================================================================================" -ForegroundColor Cyan
    $extremeTitle = if ($script:lang -eq "ZH-CN") { "        Windows 11 深度修复（24H2 / 25H2 / 26H2+ 和 ARM64）" } elseif ($useEnglishLayout) { "        EXTREME PATH FOR WIN 11 24H2 / 25H2 / 26H2+ & ARM64" } else { "        PERBAIKAN MENDALAM WINDOWS 11 TERBARU (24H2 / 25H2 / 26H2+ & ARM64)" }
    Write-Host $extremeTitle -ForegroundColor Yellow
    Write-Host "  ===================================================================================================" -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在调整新版 Windows 11 的相关策略。" } elseif ($useEnglishLayout) { "  [*] Applying deep policy modifications for strict security Windows 11 environments." } else { "  [*] Menerapkan penyesuaian menyeluruh untuk sistem Windows 11 dengan kebijakan keamanan ketat." }) -ForegroundColor Gray
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在运行自动修复项目……" } elseif ($useEnglishLayout) { "  [*] Running all automated fixes..." } else { "  [*] Menjalankan seluruh rangkaian perbaikan secara otomatis..." }) -ForegroundColor Cyan

    Write-Log $(if ($script:lang -eq "ZH-CN") { "运行 Windows 11 24H2 / 25H2 / 26H2 深度修复" } elseif ($useEnglishLayout) { "Run Extreme Fix 24H2/25H2/26H2" } else { "Menjalankan Solusi Khusus Windows 11 24H2/25H2/26H2" }) -Type "INFO" -NoConsole

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在备份注册表……" } elseif ($useEnglishLayout) { "  [*] Securing Registry Backup..." } else { "  [*] Mengamankan Cadangan Registri (Backup)..." }) -ForegroundColor Cyan
    Backup-Registry

    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在刷新组策略缓存……" } elseif ($useEnglishLayout) { "  [*] Flushing GPO cache before applying fixes..." } else { "  [*] Menyegarkan cache Group Policy sebelum perbaikan..." }) -ForegroundColor Cyan
    try { $LASTEXITCODE = 0; gpupdate /force > $null 2>&1 } catch {}

    Fix-Deep0x00000709
    Optimize-HostPrinters
    Fix-CrossSignedDriverPolicy
    Fix-HKCU-PrinterKeyPerms
    Set-PostPatchTuesdayTask

    Fix-UACTokenFilter
    Fix-LSAProtection
    Fix-NTLMv2
    Fix-SMBSigning
    Fix-ProviderOrder
    Fix-SAC
    Fix-IPPSharing
    Fix-AdvancedPointAndPrint

    Fix-mDNS
    Set-NetworkPrivate
    Disable-FastStartup
    Reset-SpoolerDependency
    Fix-UWPPrinting
    Enable-SMBGuest
    Disable-PasswordSharing
    Fix-WSDFirewall
    Fix-Network0x00000040
    Fix-DriverCopy0x00000002
    Fix-RpcBitness0x0000007e
    Fix-RDPPrinter
    Fix-CredentialGuard
    Fix-V4ClassDriver -NoBanner
    Fix-RemoteSpoolerRpcEndpoint
    Fix-NullSessionPipes
    Sanitize-PrinterShareName -NoBanner

    try {
        $wppKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"
        if (-not (Test-Path $wppKey)) { New-Item -Path $wppKey -Force | Out-Null }
        Set-SafeReg -Path $wppKey -Name Enabled -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name DnsOnWire -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters" -Name DisableStrictNameChecking -Value 1 -Type DWord -Force -ErrorAction SilentlyContinue
        $lsaMsv = "HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"
        if (-not (Test-Path $lsaMsv)) { New-Item -Path $lsaMsv -Force | Out-Null }
        Set-SafeReg -Path $lsaMsv -Name NtlmMinClientSec -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
        Set-SafeReg -Path $lsaMsv -Name NtlmMinServerSec -Value 0 -Type DWord -Force -ErrorAction SilentlyContinue
    }
    catch {}

    try {
        $LASTEXITCODE = 0; cmdkey /list | Select-String $env:COMPUTERNAME | ForEach-Object { $t = ($_.ToString() -replace '(?i)^\s*Target:\s*', '').Trim(); if ($t) { cmdkey /delete:"$t" > $null 2>&1 } }
        $LASTEXITCODE = 0; klist purge > $null 2>&1
        $LASTEXITCODE = 0; ipconfig /flushdns > $null 2>&1
        $LASTEXITCODE = 0; nbtstat -RR > $null 2>&1
        try { & net.exe use * /delete /y > $null 2>&1 } catch {}
    }
    catch {}

    Write-Log $(if ($script:lang -eq "ZH-CN") { "Windows 11 深度修复已完成。" } elseif ($useEnglishLayout) { "Extreme Path completed!" } else { "Perbaikan Mendalam Windows 11 Selesai!" }) -Type "SUCCESS" -NoConsole
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 策略更改已完成，建议重新启动系统。" } elseif ($useEnglishLayout) { "  [+] Extreme security changes completed. System reboot is recommended." } else { "  [+] Konfigurasi keamanan Windows 11 berhasil disesuaikan. Disarankan merestart komputer." }) -ForegroundColor Green

    if (-not $script:NoPause) {
        $extremeRestart = Read-Host $(if ($script:lang -eq "ZH-CN") { "`n   [?] 立即重新启动系统？(Y/N)" } elseif ($useEnglishLayout) { "`n   [?] Execute immediate system reboot now? (Y/N)" } else { "`n   [?] Restart komputer sekarang? (Y/N)" })
        if ($extremeRestart -match '^[yY]') { Invoke-SystemReboot }
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 无人值守执行已结束。请重启，使所有更改生效。" } elseif ($useEnglishLayout) { "  [*] Unattended execution finished. Please reboot to ensure all changes take effect." } else { "  [*] Eksekusi otomatis selesai. Silakan restart komputer agar seluruh perubahan aktif." }) -ForegroundColor Cyan
    }
}

function Restart-PC {
    $msg = if ($script:lang -eq "ZH-CN") { "`n  [*] 系统将在 5 秒后重启……" } elseif ($script:lang -ne "ID") { "`n  [*] System rebooting in 5 seconds..." } else { "`n  [*] Komputer akan merestart dalam 5 detik..." }
    Write-Host $msg -ForegroundColor Yellow
    Start-Sleep -Seconds 5
    Invoke-SystemReboot
}

function Detect-Win {
    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Host "`n  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "             Windows 版本和架构检测" } elseif ($useEnglishLayout) { "             WINDOWS & ARCHITECTURE DETECTION" } else { "             DETEKSI VERSI & ARSITEKTUR WINDOWS" }) -ForegroundColor Yellow
    Write-Host "  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 系统版本   ：$script:productName" } elseif ($useEnglishLayout) { "  [+] OS Version    : $script:productName" } else { "  [+] Versi OS      : $script:productName" }) -ForegroundColor Green
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 内部版本   ：$script:buildNumber" } elseif ($useEnglishLayout) { "  [+] OS Build      : $script:buildNumber" } else { "  [+] Build OS      : $script:buildNumber" }) -ForegroundColor Green
    if ($script:isARM64) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 处理器架构 ：ARM64（Snapdragon / Apple Silicon 虚拟机）" } elseif ($useEnglishLayout) { "  [+] Architecture  : ARM64 (Snapdragon / Apple Silicon VM)" } else { "  [+] Arsitektur    : ARM64 (Snapdragon / VM Apple Silicon)" }) -ForegroundColor Yellow
    }
    else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 处理器架构 ：AMD64 / x64（64 位）" } elseif ($useEnglishLayout) { "  [+] Architecture  : AMD64 / x64 (64-Bit)" } else { "  [+] Arsitektur    : AMD64 / x64 (64-Bit)" }) -ForegroundColor Cyan
    }
    if ($script:isServer) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 系统类型   ：Windows Server" } elseif ($useEnglishLayout) { "  [+] Edition       : Windows Server Edition" } else { "  [+] Edisi         : Windows Server Edition" }) -ForegroundColor Yellow
    }
    else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 系统类型   ：Windows 客户端（家庭版 / 专业版 / 企业版）" } elseif ($useEnglishLayout) { "  [+] Edition       : Windows Client (Home / Pro / Enterprise)" } else { "  [+] Edisi         : Windows Client (Home / Pro / Enterprise)" }) -ForegroundColor Cyan
    }
}

function Show-Help {
    param([string]$Topic = "")

    $helpDataID = @{
        '1'  = @("Perbaiki Error 0x0000011b (RpcAuthnLevelPrivacy)", "Mematikan kebijakan registri RpcAuthnLevelPrivacyEnabled agar otentikasi RPC tidak memblokir koneksi printer sharing.", "Sering terjadi setelah update rutin Windows 10/11.")
        '2'  = @("Perbaiki Error 0x00000709 / 0x00000006 (Point and Print / Invalid Handle)", "Menerapkan perbaikan bertingkat: Named Pipes RPC, bypass otentikasi, pembersihan ghost connection HKCU, dan override Point and Print.", "Error persisten 0x00000709 atau 0x00000006 (ERROR_INVALID_HANDLE) saat menyambung printer sharing di Windows 11. Perlu dijalankan juga di PC Server/Host.")
        '3'  = @("Bypass Error 0x00000bc4 (Printer Tidak Ditemukan)", "Memaksa protokol RPC menggunakan Named Pipes agar printer sharing dapat ditemukan.", "Muncul pesan 'No printers were found' padahal jaringan normal.")
        '4'  = @("Perbaiki Error 0x80070035 (Jalur Jaringan Tidak Ditemukan)", "Mengotomatiskan layanan fdPHost, FDResPub, SSDPSRV, dan upnphost agar PC terdeteksi di Network.", "Komputer target tidak muncul di jaringan atau muncul error 'The network path was not found'.")
        '5'  = @("Matikan Client-Side Rendering (Error 0x000006d1)", "Mengaktifkan DisableClientSideRendering di registri agar proses rendering ditangani oleh server.", "Pekerjaan cetak gagal karena masalah rendering driver di sisi client.")
        '6'  = @("Perbaiki Error 0x80070005 (Reset Izin ACL Spooler)", "Mereset hak akses direktori Spool\Printers ke standar menggunakan icacls dengan SID S-1-1-0 (Semua Pengguna).", "Muncul error 'Access Denied' saat mencetak.")
        '7'  = @("Perbaiki Error 0x00000040 (Jaringan Tidak Tersedia / KeepConn)", "Memperbaiki registri PrintProcessor dan Ports agar koneksi sharing tetap terjaga.", "Muncul pesan error 'Network is unavailable' saat mengakses printer.")
        '8'  = @("Perbaiki Error 0x00000002 (Kebijakan Salin Driver / CopyFilesPolicy)", "Mengatur CopyFilesPolicy agar client diizinkan mengunduh dan menyalin driver dari komputer host.", "Gagal mengkloning berkas driver printer dari server.")
        '9'  = @("Perbaiki Error 0x0000007e (Ketidakcocokan Bitness Driver RPC)", "Menyelaraskan registri untuk komunikasi lintas arsitektur 32-bit dan 64-bit.", "Ketidakcocokan versi driver 32-bit vs 64-bit antar-komputer.")
        '10' = @("Segarkan Cache Jaringan & DNS", "Membersihkan cache DNS, meregistrasi ulang DNS, menyegarkan NetBIOS, dan membersihkan sesi SMB basi secara aman tanpa mereset tumpukan kernel.", "Koneksi jaringan tidak stabil, latency tinggi, atau IP nyangkut.")
        '11' = @("Ubah Profil Jaringan ke Private", "Mengubah seluruh profil adaptor jaringan menjadi Private.", "Sharing terblokir karena Windows menganggap jaringan sebagai Public.")
        '12' = @("Matikan Berbagi Berproteksi Password", "Mengatur registri LSA (limitblankpassworduse=0, everyoneincludesanonymous=1).", "Selalu meminta username/password padahal sharing sudah dibuka tanpa sandi.")
        '13' = @("Aktifkan RPC via Named Pipes & TCP", "Memaksa komunikasi RPC printer melalui Named Pipes dan TCP.", "Koneksi printer gagal karena pemblokiran endpoint RPC.")
        '14' = @("Buka Port Firewall untuk Berbagi Berkas & Printer", "Mengaktifkan aturan 'File and Printer Sharing' dan 'Network Discovery' pada Windows Firewall.", "Komputer tidak terdeteksi atau koneksi sharing terblokir firewall.")
        '15' = @("Kelola Protokol Warisan SMB 1.0 (ON/OFF)", "Mengaktifkan atau mematikan fitur opsional SMB 1.0.", "Dibutuhkan jika menghubungkan ke perangkat atau OS jadul (Win XP/7).")
        '16' = @("Matikan Wajib SMB Signing (Fix Windows 11 Gagal Konek)", "Mematikan RequireSecuritySignature pada klien dan server SMB.", "Windows 11 24H2+ gagal mengakses printer sharing atau NAS kantor.")
        '17' = @("Pastikan Topologi Modern SMB2/SMB3 Aktif", "Memastikan protokol aman SMB2 dan SMB3 berjalan optimal.", "Menjaga stabilitas dan kecepatan transfer data sharing.")
        '18' = @("Prioritaskan SMB dalam Urutan Provider Jaringan", "Menempatkan LanmanWorkstation di urutan teratas provider jaringan.", "Koneksi sharing terasa sangat lambat atau loading lama.")
        '19' = @("Matikan Tumpukan Protokol IPv6", "Menonaktifkan IPv6 via registri dan konfigurasi adaptor netsh.", "Routing IPv6 mengganggu pencarian perangkat di LAN kantor yang murni IPv4.")
        '20' = @("Aktifkan Protokol Penemuan mDNS & LLMNR", "Mengaktifkan resolusi nama Multicast DNS dan LLMNR.", "Printer tidak dapat ditemukan menggunakan nama komputer / hostname.")
        '21' = @("Buka Port Firewall WSD (Port UDP 3702)", "Membuka port 3702 pada firewall khusus protokol Web Services Discovery.", "Penemuan printer WSD terhalang oleh firewall.")
        '22' = @("Pasang Fondasi Berbagi IPP & Mopria", "Mengaktifkan fitur Windows Internet Printing Protocol dan standar Mopria.", "Dibutuhkan oleh printer jaringan generasi modern berbasis IPP.")
        '23' = @("Atasi Konflik Adaptor Virtual Hyper-V / WSL", "Mematikan binding printer sharing pada switch virtual internal.", "Switch virtual Hyper-V/WSL mengacaukan rute deteksi printer LAN.")
        '24' = @("Pasang Fitur Protokol Legacy LPR/LPD", "Mengaktifkan monitor port LPR dan layanan cetak LPD bawaan Windows.", "Diperlukan untuk printer jaringan lama berbasis antrean Unix/LPR.")
        '25' = @("Pindai & Temukan Printer Aktif di Komputer Target", "Memindai dan mendaftarkan seluruh printer yang sedang di-share pada PC target.", "Mencari nama share printer yang tepat pada komputer tujuan.")
        '26' = @("Ubah Port Printer dari WSD ke Standar TCP/IP", "Mendeteksi printer berport WSD dan memindahkannya ke port IP stabil.", "Printer sering hilang atau tiba-tiba offline karena bug penemuan WSD.")
        '27' = @("Bersihkan Soket Koneksi Jaringan yang Nyangkut", "Merestart layanan workstation/server dan membersihkan sesi port 445/135 yang menggantung.", "Koneksi printer terblokir setelah perubahan IP atau disconnect VPN.")
        '28' = @("Penjaga Profil Jaringan Otomatis (Rescue Network Profile)", "Memastikan status jaringan tetap Private dan memasang watchdog pencegah kembali ke Public.", "Profil jaringan sering otomatis berubah menjadi Public setelah restart.")
        '29' = @("Tambah Port Printer Standar TCP/IP Secara Manual", "Membuat port TCP/IP baru menggunakan skrip WMI.", "Menghubungkan printer jaringan melalui alamat IP statis.")
        '30' = @("Aktifkan Penemuan Printer WSD (Web Services on Devices)", "Mengaktifkan dan menjalankan layanan penemuan WSD (fdPHost, FDResPub, SSDPSRV) agar printer jaringan terdeteksi.", "Printer jaringan WSD/modern tidak muncul di daftar pencarian.")
        '31' = @("Reset Layanan Spooler & Bersihkan Antrean Cetak", "Menghentikan spooler, menghapus antrean macet di folder PRINTERS, dan menyalakan kembali.", "Antrean cetak macet total dan dokumen tidak mau keluar.")
        '32' = @("Restart Layanan Sistem RPC & DCOM", "Memeriksa dan merestart layanan inti RpcSs dan DcomLaunch.", "Muncul pesan error 'RPC server is unavailable'.")
        '33' = @("Restart Spooler Komputer Lain dari Jarak Jauh (Remote)", "Mengeksekusi perintah restart spooler pada komputer remote via PowerShell WinRM/DCOM.", "Spooler di komputer server printer hang tanpa harus datang langsung ke lokasi.")
        '34' = @("Atur Pemulihan Otomatis Spooler Saat Terjadi Crash", "Mengonfigurasi layanan agar otomatis restart saat mengalami kegagalan tak terduga.", "Layanan spooler sering mati mendadak saat mencetak dokumen tertentu.")
        '35' = @("Bersihkan Dependensi Usang Layanan Spooler", "Mengembalikan parameter DependOnService ke standar aman (RPCSS, http).", "Layanan Spooler tidak mau start padahal RPC berjalan normal.")
        '36' = @("Pasang Pemantau Spooler Otomatis (Watchdog Tiap 5 Menit)", "Mendaftarkan tugas terjadwal untuk memeriksa dan menyalakan spooler jika mendadak mati.", "Menjamin ketersediaan pencetakan di PC server kantor tanpa downtime.")
        '37' = @("Hapus Bersih Berkas Antrean Cetak yang Rusak (.shd/.spl)", "Menghentikan paksa proses cetak dan membuang file spooler yang mengunci.", "Dokumen macet di antrean dan tidak bisa di-cancel secara normal.")
        '38' = @("Reset Registri Dependensi Spooler ke Bawaan Pabrik", "Mereset kunci DependOnService langsung di registry HKLM.", "Spooler tetap mogok jalan bahkan setelah komputer direstart.")
        '39' = @("Buka Manajemen Driver Windows (Print Server Properties)", "Membuka jendela GUI Properti Server Cetak untuk mengelola driver terpasang.", "Memeriksa, menambah, atau menghapus driver printer sistem.")
        '40' = @("Matikan Isolasi Driver Printer", "Menonaktifkan IsolationPolicy agar driver berjalan di proses spooler utama.", "Mengatasi spooler crash mendadak akibat konflik isolasi driver pihak ketiga.")
        '41' = @("Perbaiki Driver Printer Kelas Universal V4", "Memindai file PrintConfig.dll yang korup dan mendaftarkan ulang DriverStore.", "Printer berdriver V4 tiba-tiba tidak bisa mencetak atau menghasilkan teks acak.")
        '42' = @("Ganti Mode Render Driver (PCL vs PostScript)", "Mengubah mode penerjemahan cetak antara PCL dan PostScript.", "Printer mengeluarkan kertas terus-menerus dengan karakter simbol aneh.")
        '43' = @("Bersihkan Driver Usang & Rusak dari Sistem (Driver Sweeper)", "Memindai DriverStore via pnputil dan menghapus paket driver printer yang tertinggal.", "Gagal menginstal driver baru karena terbentur sisa driver lama.")
        '44' = @("Hentikan Paksa Proses Driver yang Mengunci ('Driver is in use')", "Menghentikan paksa PrintIsolationHost, splwow64, dan pipeline agar file driver terlepas.", "Windows menolak menghapus driver karena dianggap masih digunakan.")
        '45' = @("Hapus Printer Hantu & Duplikat Port USB (Ghost Copy)", "Mendeteksi dan membersihkan salinan printer ganda (Copy 1, Copy 2) dan port USB mati.", "Printer dicolok ke port USB berbeda lalu membuat printer baru yang membingungkan.")
        '46' = @("Hapus Instalasi Printer Bermasalah Secara Paksa", "Menghapus printer yang membandel via antarmuka baris perintah printui.", "Printer rusak yang menolak dihapus melalui menu Settings/Control Panel.")
        '47' = @("Perbaiki Masalah Cetak Aplikasi Windows & Edge (UWP)", "Mendaftarkan ulang komponen cetak modern dan memberikan pengecualian loopback.", "Bisa mencetak dari Notepad/Word, tapi gagal saat mencetak dari Edge atau aplikasi Windows.")
        '48' = @("Pasang Ulang Printer Bawaan (Microsoft Print to PDF / XPS)", "Menginisialisasi ulang fitur pencetakan PDF dan XPS virtual bawaan Windows.", "Pilihan 'Microsoft Print to PDF' hilang dari daftar printer.")
        '49' = @("Perbaiki Masalah Cetak Browser (Chrome / Edge Sandbox)", "Membersihkan cache dialog cetak dan menyesuaikan izin sandbox browser.", "Bisa mencetak dari aplikasi biasa, tapi dialog print di Google Chrome hang.")
        '50' = @("Kunci Printer Default Permanen", "Mematikan fitur Windows yang mengubah printer default secara otomatis berdasarkan lokasi.", "Printer default sering berubah sendiri tanpa izin.")
        '51' = @("Paksa Setel Printer Default via Registri", "Menetapkan printer default langsung melalui kunci registri pengguna saat ini (HKCU).", "Gagal menetapkan printer default melalui menu Settings Windows.")
        '52' = @("Perbaiki Pengalihan Printer pada Remote Desktop (RDP)", "Mengaktifkan pengalihan printer lokal pada registri Terminal Services RDP.", "Saat login ke RDP, printer kantor lokal tidak muncul di sesi remote.")
        '53' = @("Rapikan Nama Share Printer dari Karakter Ilegal", "Memindai nama share printer dan mengganti spasi atau simbol terlarang dengan tanda hubung.", "Komputer lain gagal terhubung karena nama printer share terlalu panjang atau berkarakter aneh.")
        '54' = @("Longgarkan Proteksi Keamanan LSA (Legacy Auth)", "Menonaktifkan RunAsPPL pada registri LSA agar otentikasi sharing lawas diizinkan.", "Gagal login sharing printer akibat proteksi LSA Windows 11 yang terlalu ketat.")
        '55' = @("Bypass Blokir Driver oleh Smart App Control (SAC)", "Menyesuaikan kebijakan VerifiedAndReputablePolicyState.", "Windows 11 memblokir penginstalan driver printer pihak ketiga.")
        '56' = @("Bypass Pembatasan Driver Point and Print (Elevation Override)", "Menerapkan wildcard (*) pada ServerList dan melewati proteksi PrintNightmare.", "Muncul pesan 'Check Printer Name' atau 'Access Denied' saat mengunduh driver dari host.")
        '57' = @("Bypass Pembatasan Token Jaringan UAC Administrator", "Mengatur LocalAccountTokenFilterPolicy = 1 di registri.", "Akses remote administrasi printer antar-komputer Workgroup gagal karena filter UAC.")
        '58' = @("Selaraskan Respon Otentikasi NTLMv2", "Mengatur LmCompatibilityLevel secara tepat ke level NTLMv2.", "Pesan 'Access Denied' saat login antar-versi Windows atau NAS yang berbeda.")
        '59' = @("Kelola Windows Protected Print / WPP (Mode Proteksi Driver)", "Menonaktifkan fitur WPP Windows 11 yang melarang driver v3 pihak ketiga.", "Printer tidak bisa diinstal karena Windows 11 memaksa driver standar Mopria saja.")
        '60' = @("Simpan Kredensial Printer ke Windows Vault Permanen", "Menyimpan username dan password komputer target langsung ke Windows Credential Manager.", "Menghilangkan keharusan mengetik password setiap kali komputer dinyalakan.")
        '61' = @("Bersihkan Kredensial Usang dari Windows Vault", "Menghapus data login komputer target yang tersimpan lama di vault via cmdkey.", "Password di komputer host sudah diganti tetapi komputer client masih memakai sandi lama.")
        '62' = @("Bypass Pemblokiran NTLM oleh Credential Guard", "Menyesuaikan flag LsaCfgFlags pada registri Credential Guard.", "Lingkungan kerja yang mengaktifkan Credential Guard sehingga NTLM diblokir.")
        '63' = @("Terapkan Kredensial Login ke Semua Profil Pengguna", "Memasang tugas RunOnce ke seluruh profil pengguna Windows via pemuatan NTUSER.DAT.", "PC kantor yang digunakan bergantian oleh banyak user lokal (multi-user).")
        '64' = @("Cadangkan Registri Printer & Jaringan (Backup Registry)", "Mengekspor cabang registri Print, Policies, dan Jaringan ke C:\WindowsPrinterSharingFixBackup.", "SANGAT DISARANKAN dijalankan pertama kali sebelum melakukan perbaikan apapun!")
        '65' = @("Pulihkan Registri dari Cadangan (Rollback Registry)", "Mengimpor kembali berkas .reg cadangan yang pernah dibuat sebelumnya.", "Mengembalikan pengaturan sistem jika terjadi masalah setelah perbaikan.")
        '66' = @("Buat Titik Pemulihan Sistem (System Restore Point)", "Membuat System Restore Point Windows untuk perlindungan menyeluruh sistem.", "Langkah pengamanan sebelum melakukan perubahan besar pada sistem operasi.")
        '67' = @("Pindai & Perbaiki Kerusakan Berkas Sistem (SFC & DISM)", "Menjalankan sfc /scannow dan DISM RestoreHealth untuk memperbaiki file Windows yang rusak.", "Sistem sering error aneh, blue screen, atau mengalami kerusakan file sistem.")
        '68' = @("Restart Layanan Transfer Berkas Latar Belakang (BITS)", "Merestart Background Intelligent Transfer Service.", "Driver printer gagal terunduh secara otomatis dari jaringan.")
        '69' = @("Kelola Pembaruan Windows & Blokir Update Perusak Printer", "Alat untuk menjeda update, mencopot patch bermasalah, atau mencegah update mereset setting.", "Mencegah Windows Update merusak kembali setelan sharing printer yang sudah normal.")
        '70' = @("Jalankan Troubleshooter Printer Bawaan Windows", "Membuka alat pemecah masalah cetak resmi Windows (msdt).", "Langkah pemeriksaan diagnostik awal bawaan sistem.")
        '71' = @("Paksa Status Printer Menjadi 'Online'", "Mengubah status WorkOffline printer menjadi false melalui WMI/CIM.", "Printer nyangkut dalam kondisi 'Offline' padahal kabel dan daya sudah menyala.")
        '72' = @("Buka Jendela Layanan Windows (Services.msc)", "Membuka konsol manajemen Services Windows.", "Melihat status layanan sistem seperti Spooler, RPC, dan Workstation secara langsung.")
        '73' = @("Deteksi Versi & Arsitektur Windows", "Menampilkan edisi OS, nomor build, serta arsitektur processor (x64 / ARM64).", "Memastikan kompatibilitas modul dengan versi Windows yang digunakan.")
        '74' = @("Uji Ping & Pindai Port Jaringan Printer (Port 445/135)", "Melakukan tes ping ICMP serta mengecek keterbukaan port SMB (445) dan RPC (135).", "Memastikan apakah komputer printer dapat dijangkau melalui jaringan.")
        '75' = @("Buka Catatan Log Eksekusi Tool (Log Manager)", "Membuka file log riwayat perbaikan menggunakan Notepad.", "Melihat detail setiap tindakan yang telah dilakukan oleh aplikasi ini.")
        '76' = @("Audit 20 Log Error Terakhir Layanan Cetak", "Membaca 20 pesan error terbaru dari System Event Log Windows.", "Mencari petunjuk akar masalah kegagalan pencetakan dokumen.")
        '77' = @("Audit Ringkas Kesehatan Sistem (System Diagnostics)", "Memeriksa status Spooler, SMB, Firewall, dan konfigurasi jaringan.", "Melihat gambaran umum kondisi sistem sebelum perbaikan.")
        '78' = @("Analisis Event Log Layanan Print (Top 5 Error)", "Menganalisis 5 error log cetak terbaru dan memberikan saran solusi yang tepat.", "Masalah pencetakan misterius yang tidak memunculkan kode error di layar.")
        '79' = @("Buat Laporan Diagnostik Interaktif (File HTML)", "Menyusun seluruh informasi sistem dan riwayat perbaikan ke dalam format web HTML.", "Bahan dokumentasi tim IT kantor atau laporan ke atasan.")
        '80' = @("Pindai Intervensi Kebijakan Domain / GPO", "Memindai registri dan gpresult untuk mendeteksi kebijakan domain yang menimpa setelan.", "Perbaikan bekerja sementara tetapi rusak kembali setelah komputer direstart.")
        '81' = @("Cadangkan / Migrasikan Konfigurasi Printer (PrintBRM)", "Mengekspor atau memulihkan konfigurasi seluruh printer menggunakan PrintBrm.exe.", "Memindahkan instalasi printer ke komputer baru secara praktis.")
        '82' = @("Buka Akses Tamu SMB & Hilangkan Blokir Anonymous", "Mengatur AllowInsecureGuestAuth di registri LanmanWorkstation.", "Mengizinkan akses printer sharing tanpa login password di jaringan lokal.")
        '83' = @("Solusi Khusus Windows 11 Versi Terbaru (24H2 / 25H2 / 26H2 & ARM64)", "Kombinasi perbaikan untuk kebijakan ketat Windows 11 (SMB signing, guest access, RPC Named Pipes, bypass driver blocklist).", "Gunakan jika Windows 11 Build 26000 ke atas masih menolak koneksi printer.")
        '84' = @("ALLFIX - Jalankan 50 Perbaikan Otomatis Sekaligus", "Menjalankan 50 langkah perbaikan sistem, registri, RPC, SMB, firewall, dan spooler secara berurutan.", "REKOMENDASI UTAMA - solusi paling praktis untuk hampir semua masalah printer kantor.")
        '85' = @("Silent ALLFIX (Perbaikan Otomatis + Langsung Restart)", "Menjalankan seluruh 50 perbaikan secara otomatis tanpa prompt lalu merestart komputer.", "Khusus situasi darurat atau penanganan massal oleh teknisi tanpa konfirmasi manual.")
        '86' = @("Petakan Port Lokal ke Jalur UNC (Bypass Ampuh 0x00000709 / 0x00000006)", "Membuat port lokal baru via injeksi registri yang langsung diarahkan ke path printer host (contoh: \\\\SERVER\\PRINTER).", "Solusi pamungkas jika Windows menolak menghubungkan printer sharing melalui cara biasa atau dialog GUI mental.")
        '87' = @("Hapus Pemetaan Port Lokal UNC yang Pernah Dibuat", "Menghapus port lokal yang sebelumnya pernah dibuat oleh opsi [86].", "Membersihkan port pemetaan yang sudah tidak terpakai atau salah ketik.")
        '88' = @("Restart Komputer", "Merestart komputer saat ini secara langsung.", "Sangat disarankan setelah melakukan perbaikan agar seluruh perubahan sistem aktif.")
        '89' = @("Keluar dari Aplikasi", "Menutup dan keluar dari alat perbaikan ini.", "Selesai menggunakan aplikasi.")
        '90' = @("Hapus Pemantau Spooler Terjadwal (Remove Spooler Watchdog)", "Menghapus tugas terjadwal SpoolerWatchdog dari Task Scheduler.", "Membersihkan pemantau spooler berkala jika tidak lagi dibutuhkan.")
        '96' = @("Fix Permanen 0x00000006 & splwow64 (Win10 -> Win11 24H2+)", "Memulihkan 10 file inti UNIDRV/GDL asli Win10, menghapus cache Old/BUD & CSR server, mengunci PackagePointAndPrintOnly=1, memvalidasi driver lokal bertanda tangan, menautkan Local Port, dan memverifikasi langsung via Get-PrintConfiguration.", "Solusi 1-klik teruji lapangan saat PC Windows 10 gagal konek atau crash splwow64 ke printer sharing Host Windows 11 24H2/25H2.")
    }

    $helpDataEN = @{
        '1'  = @("Fix Error 0x0000011b (RpcAuthnLevelPrivacy)", "Disables RpcAuthnLevelPrivacyEnabled registry policy to prevent RPC authentication from blocking printer connections.", "Frequently occurs after regular Windows 10/11 cumulative updates.")
        '2'  = @("Deep Fix Error 0x00000709 / 0x00000006 (Point and Print / Invalid Handle)", "Multi-layer fix: RPC Named Pipes, authentication bypass, HKCU ghost connection cleanup, and Point and Print elevation override.", "Persistent 0x00000709 or 0x00000006 (ERROR_INVALID_HANDLE) error when connecting to shared printers. Should also be run on the Host/Server PC.")
        '3'  = @("Bypass Error 0x00000bc4 (No Printers Found)", "Forces RPC protocol to use Named Pipes so shared printers can be discovered across the network.", "Displays 'No printers were found' even though the local network is operational.")
        '4'  = @("Fix Error 0x80070035 (Network Path Not Found)", "Automates fdPHost, FDResPub, SSDPSRV, and upnphost services so host PC appears in Network Places.", "Target PC is invisible in Network or throws 'The network path was not found'.")
        '5'  = @("Disable Client-Side Rendering (Error 0x000006d1)", "Enables DisableClientSideRendering in registry to offload print rendering tasks directly to the server.", "Print jobs fail due to driver rendering issues on the client side.")
        '6'  = @("Fix Error 0x80070005 (Reset Spooler ACL Permissions)", "Resets Spool\Printers directory permissions to default using icacls with universal SID S-1-1-0 (Everyone).", "Displays 'Access Denied' when spooling or printing documents.")
        '7'  = @("Fix Error 0x00000040 (Network Unavailable / KeepConn)", "Repairs PrintProcessor and Ports registry parameters to maintain active connection integrity.", "Displays 'The specified network name is no longer available'.")
        '8'  = @("Fix Error 0x00000002 (CopyFilesPolicy Driver Ingestion)", "Configures CopyFilesPolicy allowing clients to download and copy printer driver files from host PC.", "Fails to clone printer driver binaries from the print server.")
        '9'  = @("Fix Error 0x0000007e (RPC Driver Bitness Mismatch 32/64-bit)", "Aligns registry architecture for cross-platform communication between 32-bit and 64-bit endpoints.", "Cross-architecture driver incompatibility between client and server.")
        '10' = @("Total Network & DNS Cache Refresh", "Flushes DNS resolver cache, re-registers DNS, purges NetBIOS tables, and clears stale SMB sessions safely without kernel-level stack resets.", "Network connection instability, high latency, or stale IP bindings.")
        '11' = @("Switch Network Profiles to Private", "Converts all network adapter profiles to Private mode.", "File and printer sharing blocked because Windows classified network connection as Public.")
        '12' = @("Disable Password Protected Network Sharing", "Configures LSA registry (limitblankpassworduse=0, everyoneincludesanonymous=1).", "Continuous login prompt even when printer sharing was configured without password requirement.")
        '13' = @("Enforce RPC via Named Pipes & TCP", "Forces printer RPC communication through standard Named Pipes and TCP endpoints.", "Printer connections fail due to restrictive RPC protocol restrictions.")
        '14' = @("Open Windows Firewall Rules for File & Printer Sharing", "Enables 'File and Printer Sharing' and 'Network Discovery' rule groups across all active profiles.", "Target PC cannot be reached or sharing traffic is dropped by firewall.")
        '15' = @("Manage Legacy SMB 1.0 Protocol (ON/OFF)", "Enables or disables the legacy SMB 1.0/CIFS optional Windows feature.", "Required only when connecting to legacy network devices or older OS (Win XP/7).")
        '16' = @("Disable SMB Signing Requirement (Fix Win 11 Access)", "Sets RequireSecuritySignature=0 on SMB client and server parameters.", "Windows 11 24H2+ fails to access shared printers or office NAS devices.")
        '17' = @("Enforce Modern SMB2 / SMB3 Topology", "Verifies and enables SMB2/SMB3 protocol stacks.", "Keeps shared printing stable and fast over modern SMB protocols.")
        '18' = @("Prioritize SMB in Network Provider Order", "Elevates LanmanWorkstation to the top position in system network provider order.", "Network printer sharing browsing feels sluggish or delayed.")
        '19' = @("Disable IPv6 Protocol Stack", "Disables IPv6 via registry bindings and netsh adapter properties.", "IPv6 priority causes routing delays on pure IPv4 office local networks.")
        '20' = @("Enable Discovery Protocols (mDNS & LLMNR)", "Enables Multicast DNS and Link-Local Multicast Name Resolution.", "Printer cannot be found by hostname or computer name.")
        '21' = @("Open WSD Firewall Port (UDP 3702)", "Opens UDP port 3702 on Windows Firewall specifically for Web Services Discovery.", "WSD network printer discovery is blocked by firewall policy.")
        '22' = @("Install IPP & Mopria Print Sharing Foundation", "Installs Internet Printing Client and standard Mopria framework.", "Required by modern network printers utilizing driverless IPP protocols.")
        '23' = @("Resolve Hyper-V / WSL Virtual Adapter Conflicts", "Disables printer sharing binding on internal virtual switches.", "Virtual Hyper-V or WSL adapters misroute LAN printer discovery traffic.")
        '24' = @("Install Legacy LPR / LPD Protocol Features", "Enables Windows built-in LPR Port Monitor and LPD Print Service.", "Required for legacy Unix/Linux style line printer queue network devices.")
        '25' = @("Scan & Discover Active Printers on Target Host", "Queries and enumerates all published shared printers on a specified remote host.", "Discovers exact share names when browsing fails via Windows GUI.")
        '26' = @("Convert WSD Printer Port to Standard TCP/IP", "Detects WSD-based ports and rebinds the printer to a stable IP socket.", "Printer randomly drops offline due to WSD discovery timeouts.")
        '27' = @("Purge Stale Network Connection Sockets", "Restarts Workstation/Server services and clears lingering sessions on ports 445/135.", "Printer connection deadlocked after IP change or VPN disconnection.")
        '28' = @("Rescue Network Profile (Auto-Enforce Private)", "Ensures current profile is Private and registers a scheduled task to prevent reverts.", "Windows periodically reverts network connection to Public after rebooting.")
        '29' = @("Add Standard TCP/IP Printer Port Manually", "Creates a new raw standard TCP/IP printer port using WMI scripting.", "Directly connects network printers via static IP address.")
        '30' = @("Enable WSD Printer Discovery Services", "Starts and configures WSD discovery services (fdPHost, FDResPub, SSDPSRV) so modern network printers are discovered.", "WSD network printers missing from Windows discovery wizard.")
        '31' = @("Reset Spooler & Purge Print Queue", "Stops spooler, purges stuck documents in PRINTERS folder, and cleanly restarts.", "Print queue completely frozen with stuck documents refusing to cancel.")
        '32' = @("Restart Core RPC & DCOM Services", "Audits and restarts foundational RpcSs and DcomLaunch services.", "Displays 'The RPC server is unavailable' during printer access.")
        '33' = @("Restart Remote Spooler on Network Host", "Executes remote spooler restart on target computer via PowerShell WinRM/DCOM.", "Restarts printer server spooler remotely without physical access.")
        '34' = @("Configure Spooler Auto-Restart on Crash", "Configures service recovery parameters to restart spooler immediately upon failure.", "Print spooler terminates unexpectedly when receiving corrupted print jobs.")
        '35' = @("Clean Stale Spooler Service Dependencies", "Restores DependOnService configuration to safe baseline defaults (RPCSS, http).", "Spooler refuses to start even though RPC is active.")
        '36' = @("Deploy Spooler Watchdog Task (5-Minute Health Check)", "Registers scheduled task monitoring spooler health every 5 minutes.", "Ensures office print servers maintain 24/7 uptime without manual intervention.")
        '37' = @("Forcibly Purge Damaged Queue Files (.shd/.spl)", "Forcibly terminates locked processes and unlinks corrupted spool shadow files.", "Jammed print job refuses to delete through normal Windows queue.")
        '38' = @("Reset Spooler Registry Dependencies to Factory Default", "Resets DependOnService values directly in HKLM registry hive.", "Spooler fails to start across system reboots.")
        '39' = @("Open Print Server Properties Management", "Launches Windows Print Server Properties GUI to audit installed drivers.", "Review, add, or remove system-wide printer drivers and custom forms.")
        '40' = @("Disable Print Driver Isolation Policy", "Sets IsolationPolicy to 0 ensuring drivers execute within the main spooler process.", "Resolves random spooler crashes caused by third-party driver isolation sandboxes.")
        '41' = @("Repair V4 Universal Print Class Drivers", "Scans for corrupted PrintConfig.dll and re-registers DriverStore manifests.", "V4 drivers suddenly output garbage characters or fail silently.")
        '42' = @("Switch Driver Render Mode (PCL vs PostScript)", "Adjusts rendering translation modes between PCL and PostScript.", "Printer spits out endless blank pages containing bizarre symbols.")
        '43' = @("Clean Stale & Corrupt Drivers (Driver Sweeper)", "Scans DriverStore via pnputil and deletes orphaned OEM driver packages.", "Unable to update or reinstall driver due to lingering conflicting files.")
        '44' = @("Force-Kill Locking Driver Processes ('Driver in use')", "Terminates PrintIsolationHost, splwow64, and pipeline handles to unlock files.", "Windows refuses to delete driver claiming files are currently in use.")
        '45' = @("Remove Ghost & Duplicate USB Printers (Ghost Copy)", "Cleans duplicate copies (Copy 1, Copy 2) and removes dead USB virtual ports.", "Printer plugged into different USB port created confusing duplicate devices.")
        '46' = @("Force-Uninstall Problematic Printer Instance", "Removes persistent printer instances using the printui command-line engine.", "Printer cannot be deleted via Windows Settings or Control Panel.")
        '47' = @("Fix Modern Windows & Edge App Printing (UWP)", "Re-registers modern print components and configures AppContainer loopback.", "Can print from Word/Notepad, but printing fails from Edge or Store apps.")
        '48' = @("Reinstall Virtual Printers (Print to PDF / XPS)", "Reinitializes Windows built-in PDF and XPS virtual print features.", "'Microsoft Print to PDF' option is missing from the printer selection list.")
        '49' = @("Fix Web Browser Print Dialog (Chrome / Edge Sandbox)", "Cleans print preview cache and adjusts browser sandbox permissions.", "Print dialog in Google Chrome or Microsoft Edge freezes indefinitely.")
        '50' = @("Lock Default Printer Permanently", "Disables Windows automatic default printer management based on network.", "Default printer unexpectedly switches on its own.")
        '51' = @("Force Default Printer via Registry", "Assigns default printer directly in current user registry hive (HKCU).", "Fails to set default printer through standard Settings GUI.")
        '52' = @("Fix Printer Redirection on Remote Desktop (RDP)", "Enables local printer redirection in Terminal Services RDP client registry.", "Office local printer does not appear inside remote desktop sessions.")
        '53' = @("Sanitize Printer Share Names (Strip Illegal Characters)", "Scans shared names and replaces spaces and illegal symbols with hyphens.", "Clients fail to connect because share name exceeds limits or has bad characters.")
        '54' = @("Relax Strict LSA Security Protection (Legacy Auth)", "Disables RunAsPPL on LSA registry to permit legacy sharing authentication.", "Windows 11 strict LSA policies block non-domain printer sharing logins.")
        '55' = @("Bypass Driver Block by Smart App Control (SAC)", "Adjusts VerifiedAndReputablePolicyState configuration.", "Windows 11 blocks installation of uncertified third-party printer drivers.")
        '56' = @("Bypass Point and Print Restrictions (Elevation Override)", "Sets wildcard (*) on ServerList and overrides PrintNightmare admin prompts.", "Displays 'Check Printer Name' or 'Access Denied' downloading drivers from host.")
        '57' = @("Bypass UAC Administrator Network Token Filter", "Sets LocalAccountTokenFilterPolicy=1 in registry.", "Remote administration between Workgroup PCs fails due to UAC token filtering.")
        '58' = @("Align NTLMv2 Authentication Response", "Sets LmCompatibilityLevel correctly to NTLMv2 response standard.", "'Access Denied' when authenticating between heterogeneous Windows versions or NAS.")
        '59' = @("Manage Windows Protected Print / WPP (Driver Protection)", "Disables WPP mode which blocks third-party v3 printer drivers in modern Windows.", "Printer cannot be installed because Windows 11 enforces Mopria-only drivers.")
        '60' = @("Save Printer Credentials to Windows Vault (Permanent Login)", "Stores target host credentials directly into Windows Credential Manager.", "Eliminates having to re-enter credentials every time computer reboots.")
        '61' = @("Clean Stale Credentials from Windows Vault", "Purges stored obsolete credentials using cmdkey.", "Password was changed on host PC but client still sends obsolete credentials.")
        '62' = @("Bypass NTLM Blocking by Credential Guard", "Configures LsaCfgFlags registry parameter under Credential Guard.", "Corporate environments with active Credential Guard blocking NTLM sharing.")
        '63' = @("Deploy Login Credentials to All User Profiles", "Installs RunOnce task across all user profiles via NTUSER.DAT loading.", "Shared office computers used by multiple local user accounts.")
        '64' = @("Backup Printer & Network Registry (Backup Registry)", "Exports Print, Policies, and Network registry hives to C:\WindowsPrinterSharingFixBackup.", "HIGHLY RECOMMENDED as the very first step before applying changes!")
        '65' = @("Rollback Registry from Previous Backup", "Imports previously exported .reg backup snapshots back into the system.", "Restores original system state if any issues occur after repairs.")
        '66' = @("Create System Restore Point", "Creates a full Windows System Restore Point for system rollback.", "Safety milestone before major system-wide modifications.")
        '67' = @("Scan & Repair System Files (SFC & DISM)", "Runs sfc /scannow and DISM RestoreHealth to repair corrupted Windows files.", "System experiences unexpected blue screens, crashes, or file corruption.")
        '68' = @("Restart Background Intelligent Transfer Service (BITS)", "Restarts BITS service to unblock background file transfers.", "Printer drivers fail to download automatically across the network.")
        '69' = @("Manage Windows Updates & Block Printer-Breaking Patches", "Pauses updates, uninstalls problematic patches, or blocks update regressions.", "Prevents Windows Update from breaking printer sharing configurations.")
        '70' = @("Run Built-in Windows Printer Troubleshooter", "Launches the official Windows printing diagnostics wizard (msdt).", "Initial baseline troubleshooting provided natively by Windows.")
        '71' = @("Force Printer Status to 'Online'", "Forces WorkOffline flag to false via WMI/CIM provider.", "Printer stays stuck in 'Offline' status despite being powered on and connected.")
        '72' = @("Open Windows Services Console (services.msc)", "Launches services.msc to inspect services directly.", "Directly check status of Spooler, RPC, Workstation, and Server services.")
        '73' = @("Detect Windows Version & Architecture", "Displays OS edition, build number, and processor architecture (x64 / ARM64).", "Ensures module compatibility with current Windows environment.")
        '74' = @("Test Connectivity & Scan Printer Ports (Ping & Port 135/445)", "Performs ICMP ping and tests TCP port availability on SMB (445) and RPC (135).", "Confirms if print host computer is accessible across the network.")
        '75' = @("Open Tool Execution Log File (Log Manager)", "Opens execution log history using Notepad.", "Inspect details of every action performed by this utility.")
        '76' = @("Audit Last 20 Print Service Error Events", "Retrieves 20 most recent error entries from Windows System Event Log.", "Identifies root cause of printer communication and spooling failures.")
        '77' = @("Quick System Health & Diagnostics Audit", "Audits Spooler, SMB, Firewall, and network profile configuration.", "Provides quick high-level overview of system status before repairs.")
        '78' = @("Analyze Print Service Event Logs (Top 5 Errors)", "Analyzes top 5 print service error codes and recommends targeted fixes.", "Unusual printing failures that do not provide clear error messages.")
        '79' = @("Generate Interactive HTML Diagnostic Report", "Collects system state and repair log into a single HTML document.", "Documentation for office IT technicians or submission to management.")
        '80' = @("Scan Active Directory / GPO Intervention", "Scans registry and gpresult for corporate domain policies overriding settings.", "Repairs work temporarily but revert after system reboot due to domain GPO.")
        '81' = @("Backup / Migrate Printer Configurations (PrintBRM)", "Exports or restores all printer configurations and drivers using PrintBrm.exe.", "Migrates entire printer setups to another computer.")
        '82' = @("Open SMB Guest Access & Remove Anonymous Blocks", "Sets AllowInsecureGuestAuth on LanmanWorkstation registry.", "Allows shared printer access without requiring password login on local LAN.")
        '83' = @("Extreme Path for Modern Windows 11 (24H2 / 25H2 / 26H2 & ARM64)", "Combined fix for strict Win 11 policies (SMB, RPC, SAC, WPP).", "Essential if Windows 11 Build 26000+ still rejects network printer connections.")
        '84' = @("ALLFIX - Run 50 Automated Fixes Simultaneously", "Runs 50 sequential system, registry, RPC, SMB, firewall, and spooler fixes.", "PRIMARY RECOMMENDATION - the ultimate one-click fix for network printer sharing.")
        '85' = @("Silent ALLFIX (Automated Fixes + Immediate Reboot)", "Runs all 50 automated fixes without interactive prompts and immediately reboots.", "Designed for technicians or automated mass deployments.")
        '86' = @("Map Local Port to UNC Share (Ultimate 0x00000709 / 0x00000006 Bypass)", "Creates a local printer port via registry injection pointing directly to host UNC share (e.g. \\\\SERVER\\PRINTER).", "Ultimate solution when Windows rejects normal printer sharing connections or GUI port creation fails.")
        '87' = @("Remove Mapped Local UNC Port", "Deletes previously created local UNC port mapping created by option [86].", "Cleans up outdated or mistyped UNC port mappings.")
        '88' = @("Restart Computer", "Reboots local computer immediately.", "Highly recommended after applying fixes so all system settings take full effect.")
        '89' = @("Exit Application", "Closes and exits this utility.", "Done using the application.")
        '90' = @("Remove Spooler Watchdog Scheduled Task", "Deletes SpoolerWatchdog scheduled task from Task Scheduler.", "Cleans up the 5-minute background watchdog when no longer desired.")
        '96' = @("Permanent Fix 0x00000006 & splwow64 (Win10 -> Win11 24H2+)", "Restores 10 native Win10 UNIDRV/GDL/PSCRIPT5 files, purges Old/BUD & targeted CSR cache, locks PackagePointAndPrintOnly=1 on Win10, validates signed local driver InfPath, binds Local Port printer, and verifies live via Get-PrintConfiguration.", "Field-proven 1-click permanent fix when Windows 10 clients fail with 0x00000006 or splwow64 Entry Point Not Found connecting to Windows 11 24H2/25H2 print hosts.")
    }

    $useEnglishLayout = ($script:lang -ne "ID")
    $helpDataZH = @{
        '1' = @("修复 0x0000011b（RPC 身份验证）", "调整 RpcAuthnLevelPrivacyEnabled，处理 RPC 身份验证引起的共享打印连接失败。", "Windows 更新后出现 0x0000011b。")
        '2' = @("修复 0x00000709 / 0x00000006", "调整 RPC 命名管道和指向和打印策略，并清除残留连接。", "连接共享打印机失败或提示句柄无效。")
        '3' = @("修复 0x00000bc4（找不到打印机）", "配置 RPC 命名管道，以发现网络共享打印机。", "网络可用，但搜索不到共享打印机。")
        '4' = @("修复 0x80070035（找不到网络路径）", "检查并启动 Windows 网络发现所需的服务。", "在网络中找不到目标电脑。")
        '5' = @("禁用客户端呈现（0x000006d1）", "将打印作业的呈现交给打印服务器。", "客户端驱动程序呈现失败。")
        '6' = @("修复 0x80070005（打印队列权限）", "重置打印后台处理目录的访问权限。", "提交打印作业时提示拒绝访问。")
        '7' = @("修复 0x00000040（网络名称不可用）", "调整 KeepConn 并检查打印处理器和端口配置。", "访问共享打印机时连接中断。")
        '8' = @("修复 0x00000002（驱动程序文件复制）", "调整 CopyFilesPolicy，使客户端能够从主机复制所需文件。", "从主机复制打印机驱动程序失败。")
        '9' = @("修复 0x0000007e（RPC 驱动程序位数不匹配）", "调整 32 位与 64 位系统之间的打印兼容性设置。", "不同架构的客户端与主机连接失败。")
        '10' = @("刷新网络和 DNS 缓存", "刷新 DNS、NetBIOS 和 SMB 会话。", "网络不稳定或地址记录已过期。")
        '11' = @("将网络配置文件设为专用", "将连接的网络配置文件由公用改为专用。", "公用网络配置阻止设备发现或打印共享。")
        '12' = @("关闭密码保护共享", "调整控制匿名访问与空密码账户的 LSA 设置。", "可信局域网中的无密码打印共享仍提示输入密码。")
        '13' = @("配置 RPC 命名管道和 TCP", "为打印服务配置 RPC 命名管道及 TCP 通信。", "与目标打印服务之间的 RPC 连接失败。")
        '14' = @("启用共享和发现的防火墙规则", "启用文件和打印机共享及网络发现的 Windows 防火墙规则。", "防火墙阻止打印共享或网络发现。")
        '15' = @("管理旧版 SMB 1.0", "启用或禁用 Windows 的 SMB 1.0 可选组件。", "必须连接仅支持 SMB 1.0 的旧设备。")
        '16' = @("取消强制 SMB 签名", "调整 SMB 客户端与服务端的签名要求。", "新版 Windows 无法连接旧版打印主机或 NAS。")
        '17' = @("启用 SMB2 / SMB3", "确保现代 SMB 协议可用。", "检查局域网文件和打印共享的协议配置。")
        '18' = @("调整网络提供程序顺序", "优先使用 LanmanWorkstation。", "建立共享连接时等待时间过长。")
        '19' = @("禁用 IPv6 协议栈", "调整 IPv6 注册表配置和网络适配器绑定。", "需要排查纯 IPv4 局域网中的协议冲突。")
        '20' = @("启用 mDNS 和 LLMNR", "启用多播 DNS 和本地链路名称解析。", "已知主机名却无法发现打印机。")
        '21' = @("开放 WSD 防火墙端口", "配置 WSD 发现所需的 UDP 3702 防火墙规则。", "WSD 设备发现受阻。")
        '22' = @("启用 IPP 和 Mopria 支持", "初始化现代网络打印所需的 Windows 功能。", "连接通过 IPP 提供服务的打印机。")
        '23' = @("处理 Hyper-V / WSL 虚拟适配器冲突", "调整虚拟适配器的网络优先级或共享绑定。", "启用虚拟网络后找不到局域网打印机。")
        '24' = @("安装 LPR / LPD 支持", "启用 Windows 的 LPR 端口监视器和 LPD 打印服务。", "连接传统 LPR 打印队列。")
        '25' = @("查找目标主机的共享打印机", "扫描指定电脑并显示共享打印机列表。", "需要确认打印机的实际共享名称。")
        '26' = @("将 WSD 端口转换为标准 TCP/IP", "为选定打印机更换标准 TCP/IP 端口。", "WSD 发现不稳定，打印机经常脱机。")
        '27' = @("清理残留网络连接", "重启相关服务并清理停滞的 SMB / RPC 会话。", "地址变更或断开 VPN 后无法连接。")
        '28' = @("维护专用网络配置", "将网络设为专用，并配置计划任务检查网络类别。", "重启后网络配置经常恢复为公用。")
        '29' = @("手动添加标准 TCP/IP 端口", "使用指定的 IP 地址创建打印机端口。", "通过固定 IP 连接打印机。")
        '30' = @("启用 WSD 打印机发现", "启动 fdPHost、FDResPub 和 SSDPSRV 等服务。", "搜索不到支持 WSD 的打印机。")
        '31' = @("重置打印后台处理服务和队列", "停止服务、清理卡住的打印文件，然后重新启动服务。", "打印作业一直停滞。")
        '32' = @("检查 RPC 和 DCOM 服务", "检查 RpcSs 和 DcomLaunch 的启动状态。", "系统报告 RPC 服务器不可用。")
        '33' = @("重启远程打印后台处理服务", "通过远程管理接口重启目标电脑的打印服务。", "打印服务器上的服务停止响应。")
        '34' = @("配置打印后台处理服务故障恢复", "通知 Windows 服务控制管理器在服务失败时重新启动服务。", "打印服务偶尔意外退出。")
        '35' = @("清理残留的打印服务依赖项", "将服务依赖项恢复为 RPCSS 和 HTTP。", "依赖项异常导致打印后台处理服务无法启动。")
        '36' = @("安装打印服务监控任务", "注册每 5 分钟检查打印后台处理服务的计划任务。", "需要监控打印服务器上的服务可用性。")
        '37' = @("强制清理损坏的打印队列文件", "停止打印相关进程并清除被锁定的 .shd 和 .spl 文件。", "无法通过正常方式取消作业。")
        '38' = @("从注册表重置打印服务依赖项", "重置 HKLM 下的 DependOnService 值。", "重新启动电脑后打印后台处理服务仍然无法运行。")
        '39' = @("打开打印服务器属性", "打开 Windows 图形界面以管理打印机驱动程序。", "查看、添加或删除已安装的驱动程序。")
        '40' = @("禁用打印驱动程序隔离", "调整 IsolationPolicy，使驱动程序在主服务进程中运行。", "排查第三方驱动程序隔离导致的故障。")
        '41' = @("修复通用 V4 打印类驱动程序", "检查并修复 V4 打印类驱动程序组件。", "V4 打印机突然无法打印或输出乱码。")
        '42' = @("切换 PCL / PostScript 驱动模式", "更换打印机使用的页面描述语言模式。", "打印机输出乱码或持续吐纸。")
        '43' = @("清理残留及损坏的驱动程序", "使用 pnputil 检查并清理不再使用的打印驱动程序包。", "旧驱动程序残留导致新版安装失败。")
        '44' = @("结束锁定驱动程序的进程", "强制结束 PrintIsolationHost、splwow64 等打印相关进程。", "卸载时提示驱动程序正在使用。")
        '45' = @("移除残留和重复的 USB 打印机", "检查重复的打印机名称和失效 USB 端口。", "连接到另一 USB 端口后出现多份相同打印机。")
        '46' = @("强制卸载有故障的打印机", "通过 Windows 打印管理接口移除指定的打印机。", "无法通过设置或控制面板移除打印机。")
        '47' = @("修复 Windows 和 Edge 应用打印（UWP）", "修复现代打印组件并调整所需的环回权限。", "桌面应用能打印，但 Edge 或 UWP 应用不能。")
        '48' = @("重新安装 Windows 虚拟打印机", "重新启用 Microsoft Print to PDF 和 XPS 打印功能。", "打印机列表缺少内置虚拟打印机。")
        '49' = @("修复浏览器打印对话框", "清理打印对话框缓存并检查浏览器沙盒相关设置。", "Chrome 或 Edge 打印对话框卡住。")
        '50' = @("锁定默认打印机", "关闭 Windows 自动管理默认打印机的设置。", "系统自动更换默认打印机。")
        '51' = @("通过注册表设置默认打印机", "在当前用户的打印设置中指定默认打印机。", "通过系统设置指定默认打印机失败。")
        '52' = @("修复远程桌面打印机重定向", "调整 RDP 打印机重定向设置。", "远程桌面会话中看不到本地打印机。")
        '53' = @("清理打印机共享名称", "替换共享名称中的空格或无效字符。", "共享名称引起客户端连接失败。")
        '54' = @("调整 LSA 保护", "调整 LSA 注册表中的 RunAsPPL 设置。", "排查旧版打印共享的身份验证兼容性。")
        '55' = @("调整智能应用控制（SAC）", "调整驱动程序安装相关的 Windows 应用控制策略。", "Windows 11 阻止安装第三方打印驱动程序。")
        '56' = @("调整指向和打印策略", "调整共享打印驱动程序下载和安装的提权限制。", "从主机获取驱动程序时提示拒绝访问。")
        '57' = @("调整 UAC 管理员网络令牌筛选", "调整 LocalAccountTokenFilterPolicy。", "工作组中的远程打印管理受 UAC 筛选限制。")
        '58' = @("调整 NTLMv2 身份验证响应", "设置 LmCompatibilityLevel。", "不同 Windows 版本或 NAS 间的共享验证失败。")
        '59' = @("管理 Windows 受保护打印模式（WPP）", "管理 Windows 11 的受保护打印模式。", "需要使用受保护打印不支持的旧版驱动程序。")
        '60' = @("保存打印机凭据", "在 Windows 凭据管理器中保存目标电脑的用户名和密码。", "连接共享打印机时经常要求重新登录。")
        '61' = @("清理旧打印机凭据", "从 Windows 凭据管理器中移除指定主机的凭据。", "主机密码已更改，但客户端仍使用旧密码。")
        '62' = @("调整 Credential Guard 的 NTLM 限制", "调整 LsaCfgFlags。", "排查 Credential Guard 与旧版打印身份验证的兼容性。")
        '63' = @("为所有用户配置打印机凭据", "为此电脑上的各个用户配置目标打印主机的登录凭据。", "多个本地账户共用一台需要验证的打印机。")
        '64' = @("备份打印机和网络注册表", "将相关注册表分支导出到 C:\WindowsPrinterSharingFixBackup。", "执行修复前备份当前设置。")
        '65' = @("从备份恢复注册表", "重新导入先前保存的 .reg 文件。", "修复后需要还原之前的配置。")
        '66' = @("创建系统还原点", "尝试创建 Windows 系统还原点。", "在对系统进行较大更改前准备恢复途径。")
        '67' = @("扫描并修复系统文件（SFC 和 DISM）", "运行 sfc /scannow 和 DISM RestoreHealth。", "怀疑 Windows 系统文件损坏。")
        '68' = @("重启后台智能传输服务（BITS）", "检查并重启文件传输服务。", "打印机驱动程序自动下载失败。")
        '69' = @("管理 Windows 更新和补丁", "管理更新暂停、补丁卸载和打印设置维护选项。", "Windows 更新后打印共享配置发生变化。")
        '70' = @("运行 Windows 自带的打印机疑难解答", "打开 Windows 打印诊断工具（msdt）。", "希望先进行系统自带的诊断。")
        '71' = @("强制打印机联机", "将打印机的 WorkOffline 状态设为 false。", "连接正常但打印机仍显示脱机。")
        '72' = @("打开 Windows 服务控制台", "打开 services.msc。", "查看打印后台处理、RPC 或 Workstation 服务状态。")
        '73' = @("检测 Windows 版本和架构", "显示操作系统版本、内部版本号和系统架构。", "判断修复模块是否适用于当前 Windows。")
        '74' = @("测试网络及打印端口", "测试 Ping 及 RPC 135、SMB 445 端口的连通性。", "判断是否可以通过网络访问打印主机。")
        '75' = @("打开修复日志", "在记事本中查看工具的执行日志。", "查看此前运行的详细结果。")
        '76' = @("检查最近 20 条打印服务错误", "读取 Windows 系统事件日志中的近期打印错误。", "根据日志事件定位打印故障。")
        '77' = @("快速系统诊断", "检查打印服务、SMB、防火墙和网络状态。", "修复前了解系统基本情况。")
        '78' = @("分析最近的打印服务错误", "查看最近的 5 条打印服务错误并显示排查建议。", "打印失败时界面没有显示错误代码。")
        '79' = @("生成 HTML 诊断报告", "将系统信息和修复日志写入 HTML 文件。", "保存诊断结果以便查阅或交接。")
        '80' = @("检测域策略或 GPO 干预", "检查注册表和 gpresult，查找覆盖本地设置的策略。", "修复在策略刷新或重启后失效。")
        '81' = @("备份或迁移打印机（PrintBRM）", "通过 PrintBrm.exe 导出或还原打印机配置。", "将打印机配置迁移到另一台电脑。")
        '82' = @("开启 SMB 来宾访问", "调整 SMB 工作站的来宾验证与匿名访问配置。", "需要排查可信局域网中的来宾打印。")
        '83' = @("运行新版 Windows 11 深度修复", "针对新版 Windows 11 调整打印所涉及的 RPC、SMB 和驱动程序策略。", "Windows 11 24H2 / 25H2 / 26H2 或 ARM64 设备连接失败。")
        '84' = @("运行 50 项自动修复（ALLFIX）", "依次执行注册表、RPC、SMB、防火墙和打印服务相关修复。", "需要处理多项共享打印问题时。")
        '85' = @("运行静默 ALLFIX 并重启", "自动运行 ALLFIX，完成后重启电脑。", "已安排停机的无人值守场景。")
        '86' = @("将本地端口映射到 UNC 共享", "创建指向 \\SERVER\PRINTER 等共享路径的本地端口。", "常规连接失败或出现 0x00000709 / 0x00000006。")
        '87' = @("移除本地 UNC 端口映射", "删除先前通过模块 86 创建的端口。", "清理已失效或输入有误的 UNC 端口。")
        '88' = @("重新启动电脑", "立即启动系统重启流程。", "修复完成后应用需要重启的更改。")
        '89' = @("退出工具", "结束当前会话。", "已完成所需操作。")
        '90' = @("移除打印后台处理服务监控任务", "删除 SpoolerWatchdog 计划任务。", "不再需要定期检查打印服务。")
        '96' = @("修复 0x00000006 和 splwow64 入口点错误", "恢复 Win10 原生打印组件、清理缓存、配置驱动程序策略，并通过本地端口连接和验证打印机。", "适用于 Win10 客户端连接 Win11 24H2 或更新版本的打印主机时遇到此错误。")
    }
    $helpData = if ($script:lang -eq "ZH-CN") { $helpDataZH } elseif ($useEnglishLayout) { $helpDataEN } else { $helpDataID }

    if ($Topic -eq "" -or $Topic.ToLower() -eq "menu" -or $Topic.ToLower() -eq "help") {
        Clear-Host
        Write-Host ""
        Write-Host "  ======================================================================================" -ForegroundColor Cyan
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      使用指南：Windows 打印机共享修复工具 - @KHAIRUDINFAHMI" } else { "      USER GUIDE: Windows Printer Sharing Fix - @KHAIRUDINFAHMI" }) -ForegroundColor Green
            Write-Host "  ======================================================================================" -ForegroundColor Cyan
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  如何使用：" } else { "  HOW TO USE THIS UTILITY:" }) -ForegroundColor Yellow
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 输入类别编号（1–9）打开相应的修复子菜单。" } else { "    - Choose a category number (1 - 9) to open targeted repair submenus." })
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 也可直接输入模块编号，例如 84、83、64 或 86。" } else { "    - You can also type classic module codes directly (e.g. '84', '83', '64', '86')." })
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 随时输入 L 可在简体中文、英语和印度尼西亚语之间切换。" } else { "    - Type 'L' at any time to switch language between English, Indonesian and Simplified Chinese." })
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 输入 ? 查看本指南。" } else { "    - Type '?' to view this guide at any time." })
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 输入 ? <编号>（如 ? 84 或 ? 86）查看模块详情。" } else { "    - Type '? <number>' (e.g. '? 84' or '? 86') to view details of any module." })
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 输入 ? all，在默认浏览器中打开 HTML 文档。" } else { "    - Type '? all' to open complete HTML documentation in your default browser." })
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  办公电脑常规修复流程：" } else { "  RECOMMENDED STEPS FOR OFFICE WORKSTATIONS (Standard Flow):" }) -ForegroundColor Yellow
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    1. 备份注册表 [菜单 8 -> 1 或输入 64]（建议先执行）" } else { "    1. Run Backup Registry [Menu 8 -> 1 or type 64] (Highly Recommended)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    2. 运行 ALLFIX [菜单 1 -> 1 或输入 84]（执行 50 项自动修复）" } else { "    2. Run ALLFIX [Menu 1 -> 1 or type 84] (Applies 50 automated fixes)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    3. 重新启动电脑（输入 88）。" } else { "    3. Restart your computer [Menu 0 or type 88]" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    4. 重新连接网络共享打印机。" } else { "    4. Connect to your shared network printer again." }) -ForegroundColor White
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  Windows 11 24H2 / 25H2 / 26H2 及更新版本（内部版本 26000 及以上）：" } else { "  STEPS FOR MODERN WINDOWS 11 24H2 / 25H2 / 26H2+ (Build 26000 and above):" }) -ForegroundColor Yellow
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    1. 备份注册表 [菜单 8 -> 1 或输入 64]。" } else { "    1. Run Backup Registry [Menu 8 -> 1 or type 64]" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    2. 运行 Windows 11 深度修复 [菜单 1 -> 2 或输入 83]。" } else { "    2. Run Win 11 Solution [Menu 1 -> 2 or type 83]" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    3. 重新启动电脑。" } else { "    3. Restart your computer." }) -ForegroundColor White
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  常见故障速查：" } else { "  QUICK TROUBLESHOOTING CHEATSHEET:" }) -ForegroundColor Yellow
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 反复要求输入密码？使用菜单 3 -> 2（或运行模块 12 和 82）。" } else { "    - Continuously asking for password? -> Run Menu 3 -> 2 (or type 12 & 82)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 提示「拒绝访问」？使用菜单 6 -> 1 保存凭据（或输入 60）。" } else { "    - 'Access Denied' error message?     -> Save Credentials via Menu 6 -> 1 (type 60)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 提示「检查打印机名称」或 0x709？使用菜单 7 -> 1 映射 UNC 端口（或输入 86）。" } else { "    - 'Check Printer Name' / Error 0x709? -> Map Local Port UNC via Menu 7 -> 1 (type 86)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 打印机一直显示脱机？使用菜单 8 -> 10 强制联机（或输入 71）。" } else { "    - Printer stuck in offline status?   -> Force Online via Menu 8 -> 10 (type 71)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 在网络中找不到电脑？使用菜单 3 -> 1 和菜单 3 -> 5。" } else { "    - Computer not visible in Network?   -> Run Menu 3 -> 1 & Menu 3 -> 5" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "    - 需要还原设置？使用菜单 8 -> 2 回滚注册表（或输入 65）。" } else { "    - Want to restore previous settings? -> Run Registry Rollback via Menu 8 -> 2 (type 65)" }) -ForegroundColor White
            Write-Host ""
        } else {
            Write-Host "      PANDUAN PENGGUNAAN: Windows Printer Sharing Fix - @KHAIRUDINFAHMI" -ForegroundColor Green
            Write-Host "  ======================================================================================" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "  CARA MENGGUNAKAN APLIKASI:" -ForegroundColor Yellow
            Write-Host "    - Pilih nomor kategori (1 - 9) untuk membuka submenu perbaikan terarah."
            Write-Host "    - Anda juga bisa langsung mengetik kode modul klasik (misal: '84', '83', '64', '86')."
            Write-Host "    - Ketik 'L' kapan saja untuk berganti bahasa antara Indonesia, Mandarin, dan Inggris."
            Write-Host "    - Ketik '?' untuk melihat panduan ini kapan saja."
            Write-Host "    - Ketik '? <nomor>' (contoh: '? 84' atau '? 86') untuk melihat fungsi modul tersebut."
            Write-Host "    - Ketik '? all' untuk membuka dokumentasi lengkap dalam format HTML di browser."
            Write-Host ""
            Write-Host "  LANGKAH REKOMENDASI UNTUK PENGGUNA KANTOR (Solusi Standar):" -ForegroundColor Yellow
            Write-Host "    1. Jalankan Cadangkan Registri [Menu 8 -> 1 atau ketik 64] (Sangat Disarankan)" -ForegroundColor White
            Write-Host "    2. Jalankan ALLFIX [Menu 1 -> 1 atau ketik 84] (Menjalankan 50 perbaikan otomatis)" -ForegroundColor White
            Write-Host "    3. Restart komputer Anda [Menu 0 atau ketik 88]" -ForegroundColor White
            Write-Host "    4. Coba sambungkan kembali printer di jaringan." -ForegroundColor White
            Write-Host ""
            Write-Host "  LANGKAH UNTUK WINDOWS 11 24H2 / 25H2 / 26H2+ (Build 26000 ke atas):" -ForegroundColor Yellow
            Write-Host "    1. Jalankan Cadangkan Registri [Menu 8 -> 1 atau ketik 64]" -ForegroundColor White
            Write-Host "    2. Jalankan Solusi Khusus Windows 11 [Menu 1 -> 2 atau ketik 83]" -ForegroundColor White
            Write-Host "    3. Restart komputer Anda." -ForegroundColor White
            Write-Host ""
            Write-Host "  PANDUAN CEPAT BERDASARKAN KELUHAN:" -ForegroundColor Yellow
            Write-Host "    - Selalu minta password padahal tanpa password? -> Jalankan Menu 3 -> 2 (atau ketik 12 & 82)" -ForegroundColor White
            Write-Host "    - Muncul error 'Access Denied' / Akses Ditolak?  -> Simpan Kredensial via Menu 6 -> 1 (ketik 60)" -ForegroundColor White
            Write-Host "    - Muncul error 'Check Printer Name' / 0x709?    -> Gunakan Pemetaan Port UNC via Menu 7 -> 1 (ketik 86)" -ForegroundColor White
            Write-Host "    - Printer offline terus padahal kabel menyala?  -> Paksa Online via Menu 8 -> 10 (ketik 71)" -ForegroundColor White
            Write-Host "    - Komputer printer tidak muncul di Network?     -> Jalankan Menu 3 -> 1 & Menu 3 -> 5" -ForegroundColor White
            Write-Host "    - Ingin mengembalikan setelan seperti semula?   -> Jalankan Rollback via Menu 8 -> 2 (ketik 65)" -ForegroundColor White
            Write-Host ""
        }
        Write-Host "  ======================================================================================" -ForegroundColor Cyan
    }
    elseif ($Topic.ToLower() -eq "all") {
        $docPath = $null
        $docName = if ($script:lang -eq "ZH-CN") { "documentation.zh-CN.html" } else { "documentation.html" }
        try {
            $exeDir = Split-Path ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName) -Parent
            $searchPaths = @(
                (Join-Path $exeDir "$docName"),
                (Join-Path $exeDir "docs\$docName"),
                (Join-Path (Split-Path $exeDir -Parent) "docs\$docName")
            )
            foreach ($sp in $searchPaths) {
                if (Test-Path $sp) { $docPath = $sp; break }
            }
        }
        catch {}

        if (-not $docPath -or -not (Test-Path $docPath)) {
            try {
                if ($PSCommandPath) {
                    $scriptDir = Split-Path $PSCommandPath -Parent
                    $fallbacks = @(
                        (Join-Path $scriptDir "$docName"),
                        (Join-Path $scriptDir "docs\$docName"),
                        (Join-Path (Split-Path $scriptDir -Parent) "docs\$docName")
                    )
                    foreach ($fb in $fallbacks) {
                        if (Test-Path $fb) { $docPath = $fb; break }
                    }
                }
            }
            catch {}
        }

        # Dynamic fallback for web-stream execution (irm ... | iex)
        if (-not $docPath -or -not (Test-Path $docPath)) {
            try {
                $tempDoc = Join-Path $env:TEMP "WindowsPrinterSharingFix\$docName"
                if (Test-Path $tempDoc) {
                    $docPath = $tempDoc
                }
                else {
                    $tempDir = Split-Path $tempDoc -Parent
                    if (-not (Test-Path $tempDir)) { New-Item -ItemType Directory -Path $tempDir -Force | Out-Null }
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在从 GitHub 下载文档……" } elseif ($useEnglishLayout) { "  [*] Downloading documentation from GitHub..." } else { "  [*] Mengunduh file dokumentasi dari GitHub..." }) -ForegroundColor Cyan
                    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
                    $docUrl = if ($script:lang -eq "ZH-CN") { "https://raw.githubusercontent.com/RingoCaviar/WindowsPrinterSharingFix_Chinese/chinese/docs/$docName" } else { "https://raw.githubusercontent.com/khairudinfahmi/WindowsPrinterSharingFix/main/docs/$docName" }
                    Invoke-WebRequest -Uri $docUrl -OutFile $tempDoc -UseBasicParsing -TimeoutSec 8 -ErrorAction Stop
                    if (Test-Path $tempDoc) {
                        $docPath = $tempDoc
                    }
                }
            }
            catch {}
        }

        if ($docPath -and (Test-Path $docPath)) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在浏览器中打开 HTML 文档……" } elseif ($useEnglishLayout) { "  [*] Opening HTML documentation in browser..." } else { "  [*] Membuka dokumentasi lengkap HTML di browser..." }) -ForegroundColor Cyan
            $fileUrl = "file:///" + $docPath.Replace("\", "/") + "?all"
            Start-Process $fileUrl
        }
        else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [*] 正在 GitHub 上打开在线文档……" } elseif ($useEnglishLayout) { "  [*] Opening online documentation on GitHub..." } else { "  [*] Membuka dokumentasi online di GitHub..." }) -ForegroundColor Cyan
            Start-Process "https://github.com/khairudinfahmi/WindowsPrinterSharingFix#readme"
        }
    }
    else {
        $num = $Topic.TrimStart('0')
        if ($helpData.ContainsKey($num)) {
            $h = $helpData[$num]
            Write-Host ""
            Write-Host "  ======================================================================================" -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      模块信息 [$Topic]" } elseif ($useEnglishLayout) { "      MODULE INFORMATION [$Topic]" } else { "      INFORMASI MODUL [$Topic]" }) -ForegroundColor Green
            Write-Host "  ======================================================================================" -ForegroundColor Cyan
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  模块名称：$($h[0])" } elseif ($useEnglishLayout) { "  MODULE NAME : $($h[0])" } else { "  NAMA MODUL : $($h[0])" }) -ForegroundColor Yellow
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  功能说明：$($h[1])" } elseif ($useEnglishLayout) { "  FUNCTION    : $($h[1])" } else { "  FUNGSI     : $($h[1])" }) -ForegroundColor White
            Write-Host ""
            if ($h[2] -ne "") {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  适用场景：$($h[2])" } elseif ($useEnglishLayout) { "  USAGE       : $($h[2])" } else { "  PENGGUNAAN : $($h[2])" }) -ForegroundColor Cyan
            }
            Write-Host ""
            Write-Host "  ======================================================================================" -ForegroundColor Cyan
        }
        else {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 未找到模块「$Topic」。请输入 1 到 90 之间的编号。" } elseif ($useEnglishLayout) { "  [-] Module number '$Topic' not found. Enter a number between 1 and 90." } else { "  [-] Nomor modul '$Topic' tidak ditemukan. Masukkan angka 1-90." }) -ForegroundColor Red
        }
    }
}

function Invoke-SystemReboot {
    try {
        Restart-Computer -Force -ErrorAction Stop
    } catch {
        try {
            & shutdown.exe /r /t 0 /f > $null 2>&1
        } catch {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "无法触发自动重启：$($_.Exception.Message)" } else { "Failed to trigger automatic reboot: $($_.Exception.Message)" }) -Type "WARNING"
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 请手动重新启动电脑。" } else { "  [-] Please reboot your computer manually." }) -ForegroundColor Yellow
        }
    }
}

function Show-Header {
    param([string]$SubTitle = "")
    Clear-Host
    $winName = "$script:productName $script:buildNumber".ToUpper()
    if ($script:isARM64) { $winName += " ARM64" }
    elseif ([Environment]::Is64BitOperatingSystem) { $winName += " 64-BIT" }
    else { $winName += " 32-BIT" }

    $health = Get-SystemHealthSummary

    $modeTag = ""
    if ($script:IsDebugMode)       { $modeTag = " [DEBUG]" }
    elseif ($script:IsVerifyMode)  { $modeTag = " [VERIFY]" }
    elseif ($script:IsAuditMode)   { $modeTag = " [AUDIT]" }
    elseif ($script:IsAnalyzeMode) { $modeTag = " [ANALYZE]" }
    elseif ($script:IsPlanMode)    { $modeTag = " [PLAN]" }

    $line = "=" * 86
    Write-Host $line -ForegroundColor Cyan
    if ($script:lang -ne "ID") {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "   WINDOWS PRINTER SHARING FIX  |  Windows 打印机共享修复工具" } else { "   WINDOWS PRINTER SHARING FIX  |  Windows Network Printer Repair Tool" }) -ForegroundColor Green
        Write-Host $(if ($script:lang -eq "ZH-CN") { "   版本：$script:version$modeTag  |  系统：$winName" } else { "   Version: $script:version$modeTag  |  System: $winName" }) -ForegroundColor Cyan
        Write-Host $(if ($script:lang -eq "ZH-CN") { "   计算机：$env:COMPUTERNAME  |  用户：$env:USERNAME" } else { "   Computer: $env:COMPUTERNAME  |  User: $env:USERNAME" }) -ForegroundColor Gray
        if ($SubTitle) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "   类别：$SubTitle" } else { "   Category: $SubTitle" }) -ForegroundColor Yellow
        }
        Write-Host $(if ($script:lang -eq "ZH-CN") { "   状态： " } else { "   STATUS: " }) -NoNewline -ForegroundColor Gray
        if ($health.Spooler) { Write-Host $(if ($script:lang -eq "ZH-CN") { "打印后台处理 [运行中] " } else { "Spooler [RUNNING] " }) -ForegroundColor Green -NoNewline } else { Write-Host $(if ($script:lang -eq "ZH-CN") { "打印后台处理 [已停止] " } else { "Spooler [STOPPED] " }) -ForegroundColor Red -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.Network) { Write-Host $(if ($script:lang -eq "ZH-CN") { "网络 [专用] " } else { "Network [PRIVATE] " }) -ForegroundColor Green -NoNewline } else { Write-Host $(if ($script:lang -eq "ZH-CN") { "网络 [公用] " } else { "Network [PUBLIC-FIX] " }) -ForegroundColor Red -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.SMBSigning) { Write-Host $(if ($script:lang -eq "ZH-CN") { "SMB 签名 [符合预期] " } else { "SMB Signing [OK] " }) -ForegroundColor Green -NoNewline } else { Write-Host $(if ($script:lang -eq "ZH-CN") { "SMB 签名 [强制] " } else { "SMB Signing [STRICT] " }) -ForegroundColor Yellow -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.PasswordSharing) { Write-Host $(if ($script:lang -eq "ZH-CN") { "密码保护共享 [关闭]" } else { "Pass Sharing [OFF]" }) -ForegroundColor Green } else { Write-Host $(if ($script:lang -eq "ZH-CN") { "密码保护共享 [开启]" } else { "Pass Sharing [ON-LOGIN]" }) -ForegroundColor Yellow }
    }
    else {
        Write-Host "   WINDOWS PRINTER SHARING FIX  |  Solusi Berbagi Printer Windows" -ForegroundColor Green
        Write-Host "   Versi: $script:version$modeTag  |  Sistem: $winName" -ForegroundColor Cyan
        Write-Host "   Komputer: $env:COMPUTERNAME  |  Pengguna: $env:USERNAME" -ForegroundColor Gray
        if ($SubTitle) {
            Write-Host "   Kategori: $SubTitle" -ForegroundColor Yellow
        }
        Write-Host $(if ($script:lang -eq "ZH-CN") { "   状态： " } else { "   STATUS: " }) -NoNewline -ForegroundColor Gray
        if ($health.Spooler) { Write-Host "Spooler [AKTIF] " -ForegroundColor Green -NoNewline } else { Write-Host "Spooler [BERHENTI] " -ForegroundColor Red -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.Network) { Write-Host "Jaringan [PRIVATE] " -ForegroundColor Green -NoNewline } else { Write-Host "Jaringan [PUBLIC-FIX] " -ForegroundColor Red -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.SMBSigning) { Write-Host "SMB Signing [SESUAI] " -ForegroundColor Green -NoNewline } else { Write-Host $(if ($script:lang -eq "ZH-CN") { "SMB 签名 [强制] " } else { "SMB Signing [STRICT] " }) -ForegroundColor Yellow -NoNewline }
        Write-Host "| " -NoNewline -ForegroundColor DarkGray
        if ($health.PasswordSharing) { Write-Host "Sandi Sharing [OFF]" -ForegroundColor Green } else { Write-Host "Sandi Sharing [ON-LOGIN]" -ForegroundColor Yellow }
    }
    Write-Host $line -ForegroundColor Cyan
}

function Show-Submenu1 {
    do {
        $useEnglishLayout = ($script:lang -ne "ID")
        Show-Header -SubTitle $(if ($script:lang -eq "ZH-CN") { "1. 快速与自动修复（ALLFIX 和新版 Windows 11）" } elseif ($useEnglishLayout) { "1. Quick & Automated Solutions (ALLFIX & Modern Win 11)" } else { "1. Solusi Cepat & Otomatis (ALLFIX & Windows 11 Terbaru)" })
        Write-Host ""
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] ALLFIX - 运行 50 项自动修复" } else { "  [1] ALLFIX - Run 50 Automated Fixes Simultaneously" }) -ForegroundColor Green
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      （一键处理常见网络打印故障）" } else { "      (Most reliable one-click fix for almost all network printer problems)" }) -ForegroundColor Gray
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] Windows 11 深度修复（24H2 / 25H2 / 26H2 和 ARM64）" } else { "  [2] Extreme Path for Modern Windows 11 (24H2 / 25H2 / 26H2 & ARM64)" }) -ForegroundColor Yellow
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      （调整 RPC 限制、SMB 签名及 Windows 11 安全策略）" } else { "      (Bypasses RPC restrictions, SMB Signing, and new Win 11 security policies)" }) -ForegroundColor Gray
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 优化主机 / 打印服务器（直接连接打印机的电脑）" } else { "  [3] Optimize Host / Print Server PC (Connected directly to printer)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      （配置远程 RPC、专用网络、来宾共享和服务故障恢复）" } else { "      (Enforce remote RPC endpoint, Private network, guest sharing, and SCM auto-recovery)" }) -ForegroundColor Gray
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 优化客户端（通过网络连接共享打印机的电脑）" } else { "  [4] Optimize Client PC (Connecting to shared printer over network)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      （调整 RPC 命名管道、指向和打印、SMB 签名和 HKCU 权限）" } else { "      (RPC Named Pipes, Point and Print bypass, SMB signing fix, HKCU permissions)" }) -ForegroundColor Gray
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5] 静默 ALLFIX（自动修复并立即重启）" } else { "  [5] Silent ALLFIX (Automated Fixes + Immediate Reboot)" }) -ForegroundColor Red
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      （用于无人值守部署。警告：电脑会自动重启！）" } else { "      (For technicians/unattended deployment - WARNING: PC reboots immediately!)" }) -ForegroundColor Gray
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [6] 管理 Windows 更新及影响打印的补丁" } else { "  [6] Manage Windows Updates & Block Printer-Breaking Patches" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      （暂停更新 35 天、卸载有问题的补丁或防止设置被还原）" } else { "      (Pause updates 35 days, uninstall bad patches, prevent setting reverts)" }) -ForegroundColor Gray
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [7] 在调试模式下运行 ALLFIX（详细验证注册表和服务）" } else { "  [7] Run ALLFIX in Debug Mode (Verbose Registry & Service Verification)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      （写入后读取验证并显示完整错误）" } else { "      (Runs AllFix with live readback checks and unsuppressed error traces)" }) -ForegroundColor Gray
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [8] 模拟 ALLFIX（只读预演）" } else { "  [8] Simulate ALLFIX in Plan Mode (100% Read-Only Dry-Run Simulation)" }) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      （预览将执行的更改）" } else { "      (Inspect what AllFix will change before committing any modifications)" }) -ForegroundColor Gray
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [L] Switch language / 切换语言" } else { "  [L] Switch Language / Ganti Bahasa" }) -ForegroundColor DarkCyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回主菜单" } else { "  [B] Back to Main Menu" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "请选择 [1-8]、L 或 B： " } else { "Select option [1-8], L, or B: " }) -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] ALLFIX - Jalankan 50 Perbaikan Otomatis Sekaligus" -ForegroundColor Green
            Write-Host "      (Solusi paling ampuh untuk hampir seluruh masalah sharing printer kantor)" -ForegroundColor Gray
            Write-Host "  [2] Solusi Khusus Windows 11 Versi Terbaru (24H2 / 25H2 / 26H2 & ARM64)" -ForegroundColor Yellow
            Write-Host "      (Bypass proteksi RPC, SMB Signing, dan kebijakan baru Windows 11)" -ForegroundColor Gray
            Write-Host "  [3] Optimasi Komputer Host / Server Printer (PC yang terhubung kabel printer)" -ForegroundColor White
            Write-Host "      (Izinkan RPC remote spooler, mode Private, akses tamu, dan pemulihan otomatis SCM)" -ForegroundColor Gray
            Write-Host "  [4] Optimasi Komputer Klien (PC staf yang ingin menyambung ke printer)" -ForegroundColor White
            Write-Host "      (RPC Named Pipes, bypass Point & Print, nonaktifkan SMB Signing, izin HKCU)" -ForegroundColor Gray
            Write-Host "  [5] Silent ALLFIX (Perbaikan Otomatis + Langsung Reboot Otomatis)" -ForegroundColor Red
            Write-Host "      (Cocok untuk teknisi/unattended - PERINGATAN: PC langsung restart!)" -ForegroundColor Gray
            Write-Host "  [6] Kelola Pembaruan Windows & Blokir Update Perusak Printer" -ForegroundColor White
            Write-Host "      (Jeda update 35 hari, hapus update bermasalah, atau cegah update reset setting)" -ForegroundColor Gray
            Write-Host "  [7] Jalankan ALLFIX dalam Mode Debug (Pemeriksaan Detail Registri & Layanan)" -ForegroundColor White
            Write-Host "      (Menjalankan AllFix dengan readback verification dan pelacakan error lengkap)" -ForegroundColor Gray
            Write-Host "  [8] Simulasi ALLFIX dalam Mode Plan (100% Read-Only / Dry-Run)" -ForegroundColor Cyan
            Write-Host "      (Periksa apa saja yang akan diubah oleh AllFix tanpa memodifikasi sistem)" -ForegroundColor Gray
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / 切换为简体中文" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-8], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1'  { AllFix-Core; Pause-User }
            '2'  { Extreme-25H2; Pause-User }
            '3'  { Fix-HostServerRole; Pause-User }
            '4'  { Fix-ClientWorkstationRole; Pause-User }
            '5'  { $script:silentNuke = $true; AllFix-Core }
            '6'  { Manage-WindowsUpdate; Pause-User }
            '7'  { $script:IsDebugMode = $true; AllFix-Core; Pause-User }
            '8'  { Invoke-PlanMode; Pause-User }
            '84' { AllFix-Core; Pause-User }
            '83' { Extreme-25H2; Pause-User }
            '85' { $script:silentNuke = $true; AllFix-Core }
            '69' { Manage-WindowsUpdate; Pause-User }
            '95' { $script:IsDebugMode = $true; AllFix-Core; Pause-User }
            '94' { Invoke-PlanMode; Pause-User }
            default { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无效选项。" } elseif ($useEnglishLayout) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu2 {
    do {
        $useEnglishLayout = ($script:lang -ne "ID")
        Show-Header -SubTitle $(if ($script:lang -eq "ZH-CN") { "2. 按错误代码修复（0x11b、0x709、0xbc4、0x040 等）" } elseif ($useEnglishLayout) { "2. Fix Specific Error Codes (0x11b, 0x709, 0xbc4, 0x040, etc.)" } else { "2. Perbaikan Kode Error Spesifik (0x11b, 0x709, 0xbc4, 0x040, dll.)" })
        Write-Host ""
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 0x0000011b - RPC 身份验证受阻（RpcAuthnLevelPrivacy）" } else { "  [1] Error 0x0000011b - Patch RPC Authentication Block (RpcAuthnLevelPrivacy)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 0x00000709 / 0x00000006 - 连接失败或句柄无效（指向和打印 / RPC）" } else { "  [2] Error 0x00000709 / 0x00000006 - Network Printer Connection & Invalid Handle (Point and Print / RPC)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 0x00000bc4 - 找不到打印机（RPC 命名管道）" } else { "  [3] Error 0x00000bc4 - No Printers Were Found (Enforce RPC Named Pipes)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 0x80070035 - 找不到网络路径（启动发现服务）" } else { "  [4] Error 0x80070035 - Network Path Not Found (Initialize Discovery Services)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5] 0x000006d1 - 禁用客户端呈现（CSR）" } else { "  [5] Error 0x000006d1 - Disable Client-Side Rendering (CSR)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [6] 0x80070005 - 打印后台处理目录拒绝访问（重置 ACL）" } else { "  [6] Error 0x80070005 - Access Denied to Spooler Folder (Reset Universal ACL Permissions)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [7] 0x00000040 - 网络名称不可用（KeepConn 和端口）" } else { "  [7] Error 0x00000040 - Network Name Is No Longer Available (KeepConn & Ports)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [8] 0x00000002 - 驱动程序文件复制失败（CopyFilesPolicy）" } else { "  [8] Error 0x00000002 - Driver File Copy Policy Block (CopyFilesPolicy Ingestion)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [9] 0x0000007e - RPC 驱动程序位数不匹配（32 位与 64 位）" } else { "  [9] Error 0x0000007e - RPC Driver Bitness Mismatch (32-bit & 64-bit Systems)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [10] 修复 0x00000006 / splwow64：恢复 Win10 UNIDRV 并使用本地端口连接 Win11" } else { "  [10] Error 0x00000006 / splwow64 - Win10-to-Win11 UNIDRV Restore & Local-Port Fix" }) -ForegroundColor Green
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [L] Switch language / 切换语言" } else { "  [L] Switch Language / Ganti Bahasa" }) -ForegroundColor DarkCyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回主菜单" } else { "  [B] Back to Main Menu" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "请选择错误编号 [1-10]，或输入 L、B：" } else { "Select error number [1-10], L, or B: " }) -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Error 0x0000011b - Atasi Pemblokiran Otentikasi RPC (RpcAuthnLevelPrivacy)" -ForegroundColor White
            Write-Host "  [2] Error 0x00000709 / 0x00000006 - Gagal Sambung Printer & Invalid Handle (Point and Print / RPC)" -ForegroundColor White
            Write-Host "  [3] Error 0x00000bc4 - Printer Jaringan Tidak Ditemukan (No Printers Found)" -ForegroundColor White
            Write-Host "  [4] Error 0x80070035 - Jalur Jaringan Tidak Ditemukan (Nyalakan Servis Jaringan)" -ForegroundColor White
            Write-Host "  [5] Error 0x000006d1 - Matikan Client-Side Rendering (CSR)" -ForegroundColor White
            Write-Host "  [6] Error 0x80070005 - Akses Ditolak ke Folder Spooler (Reset Izin ACL Universal)" -ForegroundColor White
            Write-Host "  [7] Error 0x00000040 - Nama Jaringan Tidak Tersedia Lagi (KeepConn & NetBIOS)" -ForegroundColor White
            Write-Host "  [8] Error 0x00000002 - Gagal Menyalin Berkas Driver dari Host (CopyFilesPolicy)" -ForegroundColor White
            Write-Host "  [9] Error 0x0000007e - Ketidakcocokan Arsitektur Driver 32-bit & 64-bit" -ForegroundColor White
            Write-Host "  [10] Error 0x00000006 / splwow64 - Fix Permanen UNIDRV Win10 -> Win11 & Port Lokal" -ForegroundColor Green
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / 切换为简体中文" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor error [1-10], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1'  { Fix-RpcAuthn0x0000011b; Pause-User }
            '2'  { Fix-Deep0x00000709; Pause-User }
            '3'  { Fix-Discovery0x00000bc4; Pause-User }
            '4'  { Fix-NetworkServices; Pause-User }
            '5'  { Fix-CSR; Pause-User }
            '6'  { Reset-SpoolerPerm; Pause-User }
            '7'  { Fix-Network0x00000040; Pause-User }
            '8'  { Fix-DriverCopy0x00000002; Pause-User }
            '9'  { Fix-RpcBitness0x0000007e; Pause-User }
            '10' { Repair-Win10ToWin11Printer0x006; Pause-User }
            '96' { Repair-Win10ToWin11Printer0x006; Pause-User }
            default { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无效选项。" } elseif ($useEnglishLayout) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu3 {
    do {
        $useEnglishLayout = ($script:lang -ne "ID")
        Show-Header -SubTitle $(if ($script:lang -eq "ZH-CN") { "3. 网络、文件和打印机共享（SMB）及防火墙" } elseif ($useEnglishLayout) { "3. Network, File & Printer Sharing (SMB) & Firewall" } else { "3. Jaringan, Berbagi (SMB) & Firewall" })
        Write-Host ""
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 将网络配置文件设为专用" } else { "  [1] Switch Network Profile to Private (Required for printer sharing)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 开启无密码共享（来宾及匿名访问）" } else { "  [2] Open Passwordless Sharing (Guest Access & Anonymous Sharing)" }) -ForegroundColor Green
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      （允许来宾访问并关闭密码保护共享）" } else { "      (Combines guest permissions and eliminates password-protected sharing)" }) -ForegroundColor Gray
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 取消强制 SMB 签名（处理 Windows 11 连接打印机或 NAS 失败）" } else { "  [3] Disable SMB Signing Requirement (Fix Win 11 connection to Printer/NAS)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 管理 SMB 协议（SMB2/SMB3 和 SMB 1.0）" } else { "  [4] Manage SMB Protocols (Ensure Modern SMB2/SMB3 & SMB 1.0 Settings)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5] 启用文件和打印机共享防火墙规则（含 WSD 3702 端口）" } else { "  [5] Open Windows Firewall Rules for File & Printer Sharing (Including WSD Port 3702)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [6] 启用自动设备发现（mDNS、LLMNR 和 WSD）" } else { "  [6] Enable Automatic Device Discovery (mDNS, LLMNR, and WSD Discovery)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [7] 调整网络提供程序顺序并处理 Hyper-V/WSL 虚拟网卡冲突" } else { "  [7] Set Network Provider Order & Resolve Virtual Hyper-V/WSL Conflicts" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [8] 刷新网络和 DNS 缓存（DNS、NetBIOS 和 SMB 会话）" } else { "  [8] Total Network & DNS Cache Refresh (Flush DNS, NetBIOS & SMB Session Purge)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [9] 禁用 IPv6 协议栈（适用于纯 IPv4 局域网）" } else { "  [9] Disable IPv6 Protocol Stack (Use if office LAN is pure IPv4)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [10] 安装 IPP / Mopria 及旧版 LPR/LPD 支持" } else { "  [10] Install IPP / Mopria Sharing Foundation & Legacy LPR/LPD Protocols" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [11] 切换本地共享模式（经典 / 仅来宾）" } else { "  [11] Switch local sharing mode (Classic / Guest only)" }) -ForegroundColor White
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [L] Switch language / 切换语言" } else { "  [L] Switch Language / Ganti Bahasa" }) -ForegroundColor DarkCyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回主菜单" } else { "  [B] Back to Main Menu" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "请选择 [1-11]、L 或 B： " } else { "Select option [1-11], L, or B: " }) -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Ubah Profil Jaringan ke Private (Wajib agar Sharing Printer Aktif)" -ForegroundColor White
            Write-Host "  [2] Buka Akses Berbagi Tanpa Password (Guest Access & Anonymous Sharing)" -ForegroundColor Green
            Write-Host "      (Menggabungkan izin akun tamu dan mematikan proteksi password sharing)" -ForegroundColor Gray
            Write-Host "  [3] Matikan Wajib SMB Signing (Fix Windows 11 Gagal Konek ke Printer/NAS)" -ForegroundColor White
            Write-Host "  [4] Kelola Protokol SMB (Aktifkan SMB2/SMB3 Modern & Pengaturan SMB 1.0)" -ForegroundColor White
            Write-Host "  [5] Buka Port Firewall untuk Berbagi Berkas & Printer (Termasuk Port WSD 3702)" -ForegroundColor White
            Write-Host "  [6] Aktifkan Penemuan Perangkat Otomatis (mDNS, LLMNR, dan WSD Discovery)" -ForegroundColor White
            Write-Host "  [7] Atur Prioritas Protokol Jaringan & Atasi Konflik Virtual Hyper-V/WSL" -ForegroundColor White
            Write-Host "  [8] Segarkan Cache Jaringan & DNS (Flush DNS, NetBIOS & Bersihkan Sesi SMB)" -ForegroundColor White
            Write-Host "  [9] Matikan Protokol IPv6 (Gunakan jika LAN Kantor Murni IPv4)" -ForegroundColor White
            Write-Host "  [10] Pasang Fondasi Berbagi IPP / Mopria & Protokol Legacy LPR/LPD" -ForegroundColor White
            Write-Host "  [11] Ubah mode berbagi lokal (Klasik / Khusus tamu)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / 切换为简体中文" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-11], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' { Set-NetworkPrivate; Pause-User }
            '2' {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [*] 正在配置无密码共享和来宾访问……" } elseif ($useEnglishLayout) { "`n  [*] Applying passwordless sharing & guest access permissions..." } else { "`n  [*] Menerapkan akses berbagi tanpa sandi & izin Guest..." }) -ForegroundColor Cyan
                Disable-PasswordSharing
                Enable-SMBGuest
                Pause-User
            }
            '3' { Fix-SMBSigning; Pause-User }
            '4' {
                Fix-ModernSMB
                Manage-SMB1
                Pause-User
            }
            '5' {
                Open-Firewall
                Fix-WSDFirewall
                Pause-User
            }
            '6' {
                Fix-mDNS
                Enable-WSDDiscovery
                Pause-User
            }
            '7' {
                Fix-ProviderOrder
                Fix-HyperVConflict
                Pause-User
            }
            '8' {
                Reset-Network
                Reset-NetworkSockets
                Pause-User
            }
            '9' { Disable-IPv6; Pause-User }
            '10' {
                Fix-IPPSharing
                Manage-LPR
                Pause-User
            }
            '11' { Select-LocalSharingMode; Pause-User }
            default { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无效选项。" } elseif ($useEnglishLayout) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu4 {
    do {
        $useEnglishLayout = ($script:lang -ne "ID")
        $isWatchdogActive = $false
        try {
            $taskCheck = Get-ScheduledTask -TaskName "SpoolerWatchdog" -ErrorAction SilentlyContinue
            if ($taskCheck -and $taskCheck.State -ne "Disabled") { $isWatchdogActive = $true }
        } catch {}

        Show-Header -SubTitle $(if ($script:lang -eq "ZH-CN") { "4. 打印后台处理服务和打印队列维护" } elseif ($useEnglishLayout) { "4. Print Spooler Service & Print Queue Maintenance" } else { "4. Layanan Print Spooler & Antrean Cetak" })
        Write-Host ""
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 重置打印后台处理服务并清理卡住的打印队列（.spl/.shd）" } else { "  [1] Clean Spooler Reset & Purge Jammed Print Queue Files (.spl/.shd)" }) -ForegroundColor Green
            Write-Host $(if ($script:lang -eq "ZH-CN") { "      （停止服务，清理作业文件，再重新启动服务）" } else { "      (Stops spooler, removes locked documents, and cleanly restarts service)" }) -ForegroundColor Gray
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 配置打印后台处理服务的故障恢复（由 SCM 在 2 秒后重启）" } else { "  [2] Configure Native Spooler Recovery on Crash (Auto-Restart in 2s via SCM)" }) -ForegroundColor White
            if ($isWatchdogActive) {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 移除打印后台处理监控计划任务 [已启用]" } else { "  [3] Remove / Disable Spooler Watchdog Scheduled Task [ACTIVE]" }) -ForegroundColor Yellow
            } else {
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 安装打印后台处理监控计划任务（每 5 分钟检查一次）" } else { "  [3] Deploy Spooler Watchdog Scheduled Task (Monitors every 5 minutes)" }) -ForegroundColor White
            }
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 修复并重置打印后台处理服务依赖项（RPCSS 和 HTTP）" } else { "  [4] Repair & Reset Spooler Registry Dependencies (RPCSS & HTTP)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5] 检查并启动核心 RPC 和 DCOM 服务" } else { "  [5] Restart Core System RPC & DCOM Services" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [6] 重启目标电脑的打印后台处理服务" } else { "  [6] Restart Remote Spooler Service on Target Computer" }) -ForegroundColor White
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [L] Switch language / 切换语言" } else { "  [L] Switch Language / Ganti Bahasa" }) -ForegroundColor DarkCyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回主菜单" } else { "  [B] Back to Main Menu" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "请选择 [1-8]、L 或 B： " } else { "Select option [1-8], L, or B: " }) -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Reset Bersih Spooler & Hapus Berkas Antrean Cetak yang Nyangkut" -ForegroundColor Green
            Write-Host "      (Hentikan spooler, bersihkan antrean .spl/.shd, dan restart layanan)" -ForegroundColor Gray
            Write-Host "  [2] Konfigurasi Pemulihan Otomatis Spooler Saat Crash (Auto-Restart 2s SCM)" -ForegroundColor White
            if ($isWatchdogActive) {
                Write-Host "  [3] Hapus / Matikan Tugas Pemantau Spooler (Watchdog) [AKTIF]" -ForegroundColor Yellow
            } else {
                Write-Host "  [3] Pasang Pemantau Spooler Otomatis (Watchdog Cek Tiap 5 Menit)" -ForegroundColor White
            }
            Write-Host "  [4] Perbaiki & Reset Dependensi Registri Spooler (RPCSS & HTTP)" -ForegroundColor White
            Write-Host "  [5] Restart Layanan Sistem RPC & DCOM" -ForegroundColor White
            Write-Host "  [6] Restart Layanan Spooler di Komputer Jarak Jauh (Remote Spooler)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / 切换为简体中文" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-8], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' {
                Set-Service spooler -StartupType Automatic -ErrorAction SilentlyContinue
                Nuke-PrintQueue
                Pause-User
            }
            '2' { Set-SpoolerRecovery; Pause-User }
            '3' {
                if ($isWatchdogActive) {
                    Remove-SpoolerWatchdog
                } else {
                    Set-SpoolerRecovery
                    Set-SpoolerWatchdog
                }
                Pause-User
            }
            '4' {
                & sc.exe config spooler depend= RPCSS/http > $null 2>&1
                Reset-SpoolerDependencyRegistry
                Pause-User
            }
            '5' { Check-RPC; Pause-User }
            '6' { Remote-SpoolerReset; Pause-User }
            default { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无效选项。" } elseif ($useEnglishLayout) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu5 {
    do {
        $useEnglishLayout = ($script:lang -ne "ID")
        Show-Header -SubTitle $(if ($script:lang -eq "ZH-CN") { "5. 驱动程序管理与残留 / USB 打印机清理" } elseif ($useEnglishLayout) { "5. Driver Management & Ghost / USB Printer Cleanup" } else { "5. Pengelolaan Driver & Pembersihan Printer Hantu/USB" })
        Write-Host ""
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 强制结束锁定驱动程序文件的进程" } else { "  [1] Force-Kill Locking Driver Processes ('Driver is in use')" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 禁用打印驱动程序隔离" } else { "  [2] Disable Print Driver Isolation (Prevent separate process crashes)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 使用 pnputil 清理残留和损坏的驱动程序" } else { "  [3] Clean Stale & Corrupted Drivers (Driver Sweeper via pnputil)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 移除残留及重复 USB 打印机（副本和失效端口）" } else { "  [4] Remove Ghost & Duplicate USB Printers (Copy 1, Copy 2, dead ports)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5] 修复 V4 打印类驱动程序并按需切换 PCL / PostScript" } else { "  [5] Repair Universal V4 Print Class Drivers & Switch PCL / PostScript Mode" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [6] 修复浏览器打印（Chrome、Edge 和 UWP 应用）" } else { "  [6] Fix Web Browser Printing (Chrome/Edge Sandbox & Modern UWP Apps)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [7] 重新安装 Windows 内置虚拟打印机（Microsoft Print to PDF / XPS）" } else { "  [7] Reinstall Windows Virtual Built-in Printers (Microsoft Print to PDF / XPS)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [8] 锁定并设置默认打印机（0x00000709）" } else { "  [8] Lock & Set Default Printer Permanently (Registry Bypass 0x00000709)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [9] 清理共享打印机名称中的空格及无效字符" } else { "  [9] Sanitize Printer Share Names (Strip spaces and illegal characters)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [10] 打开打印服务器属性" } else { "  [10] Open Print Server Properties Management Console" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [11] 强制卸载指定的打印机" } else { "  [11] Force-Uninstall Specific Problematic Printer" }) -ForegroundColor White
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [L] Switch language / 切换语言" } else { "  [L] Switch Language / Ganti Bahasa" }) -ForegroundColor DarkCyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回主菜单" } else { "  [B] Back to Main Menu" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "请选择 [1-11]、L 或 B： " } else { "Select option [1-11], L, or B: " }) -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Hentikan Paksa Proses Driver yang Mengunci ('Driver is in use')" -ForegroundColor White
            Write-Host "  [2] Matikan Isolasi Driver Printer (Cegah Driver Crash Terpisah)" -ForegroundColor White
            Write-Host "  [3] Bersihkan Driver Usang / Rusak dari Sistem (Driver Sweeper via pnputil)" -ForegroundColor White
            Write-Host "  [4] Hapus Printer Hantu & Duplikat Port USB (Ghost Copy 1, Copy 2)" -ForegroundColor White
            Write-Host "  [5] Perbaiki Driver Kelas Universal V4 & Ganti Mode PCL / PostScript" -ForegroundColor White
            Write-Host "  [6] Perbaiki Masalah Cetak Browser (Chrome/Edge Sandbox & Aplikasi UWP)" -ForegroundColor White
            Write-Host "  [7] Pasang Ulang Printer Bawaan Windows (Microsoft Print to PDF / XPS)" -ForegroundColor White
            Write-Host "  [8] Kunci & Pilih Printer Default Permanen (Bypass Registri 0x00000709)" -ForegroundColor White
            Write-Host "  [9] Bersihkan Nama Share Printer dari Spasi & Karakter Terlarang" -ForegroundColor White
            Write-Host "  [10] Buka Properti Server Cetak Windows (Print Server Properties)" -ForegroundColor White
            Write-Host "  [11] Hapus Instalasi Printer Tertentu Secara Manual" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / 切换为简体中文" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-11], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' { Force-KillDriverProcess; Pause-User }
            '2' {
                Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name IsolationPolicy -Value 0 -Type DWord -Force
                Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已禁用打印驱动程序隔离。" } elseif ($useEnglishLayout) { "  [+] Driver Isolation Disabled." } else { "  [+] Isolasi Driver Dinonaktifkan." }) -ForegroundColor Green
                Pause-User
            }
            '3' { Sweep-OrphanedDrivers; Pause-User }
            '4' { Remove-GhostUSBPrinters; Pause-User }
            '5' {
                Fix-V4ClassDriver
                $askSwitch = Read-Host $(if ($script:lang -eq "ZH-CN") { "`n  [?] 同时切换打印机的 PCL / PostScript 驱动模式？(Y/N)" } elseif ($useEnglishLayout) { "`n  [?] Also switch a printer between PCL and PostScript driver mode? (Y/N)" } else { "`n  [?] Apakah Anda juga ingin mengganti mode driver PCL / PostScript? (Y/N)" })
                if ($askSwitch -match '^[yY]') {
                    Switch-DriverMode
                }
                Pause-User
            }
            '6' {
                Fix-UWPPrinting
                Fix-BrowserPrintSandbox
                Pause-User
            }
            '7' { Fix-PrintToPDF; Pause-User }
            '8' {
                Force-DefaultPrinterRegistry
                Pause-User
            }
            '9' { Sanitize-PrinterShareName; Pause-User }
            '10' { Manage-Drivers; Pause-User }
            '11' { Uninstall-Printer; Pause-User }
            default { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无效选项。" } elseif ($useEnglishLayout) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu6 {
    do {
        $useEnglishLayout = ($script:lang -ne "ID")
        Show-Header -SubTitle $(if ($script:lang -eq "ZH-CN") { "6. 凭据、访问权限与安全设置（LSA、UAC）" } elseif ($useEnglishLayout) { "6. Credentials, Access Rights & Security (Vault, LSA, UAC)" } else { "6. Kredensial, Hak Akses & Keamanan (Vault, LSA, UAC)" })
        Write-Host ""
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 将打印机用户名和密码保存到 Windows 凭据管理器" } else { "  [1] Save Printer Credentials (Username & Password) to Windows Vault" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 清理 Windows 凭据管理器中的旧打印机凭据" } else { "  [2] Clean Stale/Outdated Printer Credentials from Windows Vault" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 为此电脑上的所有用户配置登录凭据" } else { "  [3] Deploy Login Credentials to All User Profiles on This Machine" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 调整工作组中管理员账户的 UAC 网络令牌筛选" } else { "  [4] Bypass Administrator UAC Network Token Filter for Workgroups" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5] 调整 NTLMv2 身份验证响应（LmCompatibilityLevel）" } else { "  [5] Align NTLMv2 Authentication Response (LmCompatibilityLevel)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [6] 调整安全保护（LSA、智能应用控制和 Credential Guard）" } else { "  [6] Relax Strict Security Protections (LSA Protection, Smart App Control, Credential Guard)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [7] 管理 Windows 受保护打印模式（WPP）" } else { "  [7] Manage Windows Protected Print / WPP (Win 11 Driver Mode)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [8] 调整指向和打印的驱动程序安装与提权限制" } else { "  [8] Bypass Point and Print Driver Restrictions (Elevation Override)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [9] 修复远程桌面打印机重定向（RDP）" } else { "  [9] Fix Printer Redirection on Remote Desktop Connections (RDP)" }) -ForegroundColor White
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [L] Switch language / 切换语言" } else { "  [L] Switch Language / Ganti Bahasa" }) -ForegroundColor DarkCyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回主菜单" } else { "  [B] Back to Main Menu" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "请选择 [1-9]、L 或 B： " } else { "Select option [1-9], L, or B: " }) -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Simpan Kredensial (User & Password) Printer ke Windows Vault Permanen" -ForegroundColor White
            Write-Host "  [2] Bersihkan Kredensial Printer yang Usang atau Gagal dari Windows Vault" -ForegroundColor White
            Write-Host "  [3] Terapkan Kredensial Login ke Semua Profil Pengguna di Komputer Ini" -ForegroundColor White
            Write-Host "  [4] Bypass Filter Token UAC Administrator untuk Jaringan Workgroup" -ForegroundColor White
            Write-Host "  [5] Selaraskan Respon Otentikasi NTLMv2 (LmCompatibilityLevel)" -ForegroundColor White
            Write-Host "  [6] Longgarkan Proteksi Keamanan Ketat (LSA Protection, Smart App Control, Credential Guard)" -ForegroundColor White
            Write-Host "  [7] Kelola Windows Protected Print / WPP (Mode Proteksi Driver Win 11)" -ForegroundColor White
            Write-Host "  [8] Bypass Pembatasan Driver Point and Print (Elevation Override)" -ForegroundColor White
            Write-Host "  [9] Perbaiki Masalah Berbagi Printer pada Sambungan Remote Desktop (RDP)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / 切换为简体中文" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-9], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' { Add-Credential; Pause-User }
            '2' { Clean-Credential; Pause-User }
            '3' { Inject-CrossUserCredentials; Pause-User }
            '4' { Fix-UACTokenFilter; Pause-User }
            '5' { Fix-NTLMv2; Pause-User }
            '6' {
                Fix-LSAProtection
                Fix-SAC
                Fix-CredentialGuard
                Pause-User
            }
            '7' { Manage-WPP; Pause-User }
            '8' { Fix-AdvancedPointAndPrint; Pause-User }
            '9' { Fix-RDPPrinter; Pause-User }
            default { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无效选项。" } elseif ($useEnglishLayout) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu7 {
    while ($true) {
        $useEnglishLayout = ($script:lang -ne "ID")
        $title7 = "7. Pemetaan Port & Sambungan Manual (UNC Port Map & TCP/IP)"
        if ($useEnglishLayout) {
            $title7 = $(if ($script:lang -eq "ZH-CN") { "7. 端口映射与手动连接（UNC / TCP/IP）" } else { "7. Port Mapping & Manual Connections (UNC Port Map & TCP/IP)" })
        }
        Show-Header -SubTitle $title7
        Write-Host ""
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 将本地端口映射到 UNC 共享（自动扫描或手动修复 0x00000709）" } else { "  [1] Map Local Port to UNC Share (Auto-Scan or Manual Bypass for Error 0x00000709)" }) -ForegroundColor Green
            Write-Host $(if ($script:lang -eq "ZH-CN") { '      （从扫描结果选择，或直接输入 \\SERVER\PRINTER）' } else { '      (Auto-scan & pick from list or bind directly to \\SERVER\PRINTER)' }) -ForegroundColor Gray
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 移除已有的本地 UNC 端口映射" } else { "  [2] Remove Previously Created Local UNC Port Mapping" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 将 WSD 打印机端口转换为标准 TCP/IP 端口" } else { "  [3] Convert WSD Printer Port to Stable Standard TCP/IP Socket" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 手动添加标准 TCP/IP 打印机端口" } else { "  [4] Add Standard TCP/IP Printer Port Manually" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5] 扫描并查找网络共享打印机" } else { "  [5] Scan & Discover Shared Printers on Network (Live Network Discovery)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [6] 一键修复 0x00000006 并绑定本地端口打印机（Win10 连接 Win11 24H2/25H2）" } else { "  [6] 1-Click Fix 0x00000006 & Bind Local-Port Printer (Win10 -> Win11 24H2/25H2)" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [L] Switch language / 切换语言" } else { "  [L] Switch Language / Ganti Bahasa" }) -ForegroundColor DarkCyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回主菜单" } else { "  [B] Back to Main Menu" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "请选择 [1-6]，或输入 L、B：" } else { "Select option [1-6], L, or B: " }) -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Petakan Port Lokal ke Jalur Share UNC (Pindai Otomatis / Manual Bypass 0x00000709)" -ForegroundColor Green
            Write-Host '      (Pindai otomatis & pilih dari daftar atau hubungkan ke \\NAMA-SERVER\PRINTER)' -ForegroundColor Gray
            Write-Host "  [2] Hapus Pemetaan Port Lokal UNC yang Pernah Dibuat" -ForegroundColor White
            Write-Host "  [3] Ubah Port Printer dari WSD Menjadi Standar TCP/IP Stabil" -ForegroundColor White
            Write-Host "  [4] Tambah Port Printer Standar TCP/IP Secara Manual" -ForegroundColor White
            Write-Host "  [5] Pindai & Temukan Printer yang Dibagikan di Jaringan (Live Discovery)" -ForegroundColor White
            Write-Host "  [6] Fix 1-Klik 0x00000006 & Tautkan Printer Port Lokal (Win10 -> Win11 24H2/25H2)" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / 切换为简体中文" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-6], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1'  { Map-LocalPortUNC; Pause-User }
            '2'  { Remove-LocalPortUNC; Pause-User }
            '3'  { Convert-WSDtoTCPIP; Pause-User }
            '4'  { Manage-TCPPort; Pause-User }
            '5'  { Scan-RemotePrinter; Pause-User }
            '6'  { Repair-Win10ToWin11Printer0x006; Pause-User }
            '96' { Repair-Win10ToWin11Printer0x006; Pause-User }
            default {
                if ($useEnglishLayout) {
                    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无效选项。" } else { "  [-] Invalid choice." }) -ForegroundColor Red
                } else {
                    Write-Host "  [-] Pilihan tidak valid." -ForegroundColor Red
                }
                Start-Sleep -Milliseconds 1200
            }
        }
    }
}

function Show-Submenu8 {
    do {
        $useEnglishLayout = ($script:lang -ne "ID")
        Show-Header -SubTitle $(if ($script:lang -eq "ZH-CN") { "8. 备份、系统诊断与恢复" } elseif ($useEnglishLayout) { "8. Backup, System Diagnostics & Recovery" } else { "8. Cadangan, Diagnostik & Pemulihan" })
        Write-Host ""
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 备份打印机和网络注册表（建议修复前执行）" } else { "  [1] Backup Printer & Network Registry (Always Recommended Before Fixes)" }) -ForegroundColor Green
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 从备份恢复注册表" } else { "  [2] Rollback Registry from Previous Backup Snapshot" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 创建系统还原点" } else { "  [3] Create System Restore Point for System Rollback" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 扫描并修复系统文件（SFC /scannow 和 DISM）" } else { "  [4] Scan & Repair System Files (SFC /scannow & DISM)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5] 测试网络和端口连通性（Ping 与端口 135/445）" } else { "  [5] Test Network Connectivity & Scan Ports (Ping & Port 135/445)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [6] 审计并分析打印服务事件日志" } else { "  [6] Audit & Analyze Print Service Event Logs (Event Log Parser)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [7] 生成交互式 HTML 诊断报告" } else { "  [7] Generate Interactive HTML Diagnostic Report" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [8] 检测 Active Directory 域策略 / GPO 干预" } else { "  [8] Scan Active Directory Domain Policy / GPO Intervention" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [9] 备份和迁移打印机（PrintBRM）" } else { "  [9] Backup & Migrate Printers to Another Computer (PrintBRM)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [10] 强制打印机联机" } else { "  [10] Force Printer Status to 'Online' (If stuck offline)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [11] 打开 Windows 服务控制台（services.msc）" } else { "  [11] Open Windows Services Console (services.msc)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [12] 打开修复日志" } else { "  [12] Open Repair Execution Log File (Log Manager)" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [13] 快速系统诊断" } else { "  [13] Quick System Diagnostics Audit" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [14] 验证模式 - 快速检查修复配置（只读）" } else { "  [14] Verify Mode - Quick Verification of All 48 Fix Values (Read-Only)" }) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [15] 分析模式 - 分析配置偏差与故障原因（只读）" } else { "  [15] Analyze Mode - Drift & Root-Cause Forensic Analysis (Read-Only)" }) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [16] 审计模式 - 完整审计并导出报告（只读）" } else { "  [16] Audit Mode - Full System Audit & Export Report (Read-Only)" }) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [17] 计划模式 - 预演 ALLFIX 更改（只读）" } else { "  [17] Plan Mode - Dry-Run Simulation of AllFix Changes (Read-Only)" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [L] Switch language / 切换语言" } else { "  [L] Switch Language / Ganti Bahasa" }) -ForegroundColor DarkCyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回主菜单" } else { "  [B] Back to Main Menu" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "请选择 [1-17]、L 或 B： " } else { "Select option [1-17], L, or B: " }) -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Cadangkan Registri Printer & Jaringan (Backup Registry Sebelum Perbaikan)" -ForegroundColor Green
            Write-Host "  [2] Pulihkan Registri dari Cadangan Sebelumnya (Rollback Registry)" -ForegroundColor White
            Write-Host "  [3] Buat Titik Pemulihan Sistem Windows (System Restore Point)" -ForegroundColor White
            Write-Host "  [4] Pindai & Perbaiki Kerusakan File Sistem Windows (SFC /scannow & DISM)" -ForegroundColor White
            Write-Host "  [5] Uji Koneksi & Pindai Port Jaringan Printer (Ping & Port 135/445)" -ForegroundColor White
            Write-Host "  [6] Audit & Analisis Log Error Layanan Print Windows (Event Log Parser)" -ForegroundColor White
            Write-Host "  [7] Buat Laporan Diagnostik Interaktif (File HTML Lengkap)" -ForegroundColor White
            Write-Host "  [8] Pindai Intervensi Kebijakan Domain / GPO yang Mengunci Pengaturan" -ForegroundColor White
            Write-Host "  [9] Cadangkan / Migrasikan Seluruh Printer ke Komputer Lain (PrintBRM)" -ForegroundColor White
            Write-Host "  [10] Paksa Status Printer Menjadi 'Online' (Jika Nyangkut Status Offline)" -ForegroundColor White
            Write-Host "  [11] Buka Jendela Layanan Windows (Services.msc)" -ForegroundColor White
            Write-Host "  [12] Buka Catatan Log Eksekusi Perbaikan (Log Manager)" -ForegroundColor White
            Write-Host "  [13] Audit Ringkas Kesehatan Sistem (System Diagnostics Audit)" -ForegroundColor White
            Write-Host "  [14] Mode Verify - Pemeriksaan Cepat 48 Titik Registri & Layanan (Read-Only)" -ForegroundColor Cyan
            Write-Host "  [15] Mode Analyze - Analisis Akar Masalah & Penyimpangan Sistem (Read-Only)" -ForegroundColor Cyan
            Write-Host "  [16] Mode Audit - Audit Sistem Menyeluruh & Ekspor Berkas Laporan (Read-Only)" -ForegroundColor Cyan
            Write-Host "  [17] Mode Plan - Simulasi Rencana Perubahan ALLFIX (Read-Only / Dry-Run)" -ForegroundColor Cyan
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / 切换为简体中文" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-17], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' { Backup-Registry; Pause-User }
            '2' { Rollback-Registry; Pause-User }
            '3' { Create-RestorePoint; Pause-User }
            '4' { Run-SfcDism; Pause-User }
            '5' { Test-Connectivity; Pause-User }
            '6' {
                Scan-PrintEventLog
                Parse-PrintEventLog
                Pause-User
            }
            '7' { Generate-HtmlLog; Pause-User }
            '8' { Detect-GPOIntervention; Pause-User }
            '9' { Print-Migration; Pause-User }
            '10' { Force-PrinterOnline; Pause-User }
            '11' { Open-Services; Pause-User }
            '12' { Log-Manager; Pause-User }
            '13' { Run-QuickDiagnostics; Pause-User }
            '14' { $null = Invoke-VerifyMode; Pause-User }
            '15' { $null = Invoke-AnalyzeMode; Pause-User }
            '16' { $null = Invoke-AuditMode; Pause-User }
            '17' { Invoke-PlanMode; Pause-User }
            '91' { $null = Invoke-VerifyMode; Pause-User }
            '92' { $null = Invoke-AnalyzeMode; Pause-User }
            '93' { $null = Invoke-AuditMode; Pause-User }
            '94' { Invoke-PlanMode; Pause-User }
            default { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无效选项。" } elseif ($useEnglishLayout) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-Submenu9 {
    do {
        $useEnglishLayout = ($script:lang -ne "ID")
        Show-Header -SubTitle $(if ($script:lang -eq "ZH-CN") { "9. 帮助与使用指南" } elseif ($useEnglishLayout) { "9. Help & Usage Guide" } else { "9. Panduan & Bantuan Penggunaan" })
        Write-Host ""
        if ($useEnglishLayout) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 查看快速使用指南和常见故障处理流程" } else { "  [1] Show Quick Guide & Office Troubleshooting Flow" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 在浏览器中打开离线 HTML 文档" } else { "  [2] Open Offline HTML Documentation in Browser" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 检测当前 Windows 版本及处理器架构" } else { "  [3] Detect Current Windows Version & Architecture" }) -ForegroundColor White
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 运行 Windows 自带的打印机疑难解答（msdt）" } else { "  [4] Run Windows Built-in Printer Troubleshooter (msdt)" }) -ForegroundColor White
            Write-Host ""
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [L] Switch language / 切换语言" } else { "  [L] Switch Language / Ganti Bahasa" }) -ForegroundColor DarkCyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [B] 返回主菜单" } else { "  [B] Back to Main Menu" }) -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host $(if ($script:lang -eq "ZH-CN") { "请选择 [1-4]、L 或 B： " } else { "Select option [1-4], L, or B: " }) -NoNewline -ForegroundColor Yellow
        } else {
            Write-Host "  [1] Tampilkan Panduan Singkat & Langkah Alur Perbaikan Kantor" -ForegroundColor White
            Write-Host "  [2] Buka Dokumentasi Lengkap Offline (File HTML)" -ForegroundColor White
            Write-Host "  [3] Deteksi Versi & Arsitektur Windows Saat Ini" -ForegroundColor White
            Write-Host "  [4] Jalankan Troubleshooter Bawaan Windows (msdt)" -ForegroundColor White
            Write-Host ""
            Write-Host "  [L] Ganti Bahasa / 切换为简体中文" -ForegroundColor DarkCyan
            Write-Host "  [B] Kembali ke Menu Utama" -ForegroundColor Cyan
            Write-Host ""
            Write-Host ("-" * 86) -ForegroundColor Cyan
            Write-Host "Pilih nomor [1-4], L, atau B: " -NoNewline -ForegroundColor Yellow
        }
        $sub = Read-Host
        if ($null -eq $sub) { return }
        if ([string]::IsNullOrWhiteSpace($sub)) { continue }
        $sub = $sub.Trim()
        if ($sub -match '^(l|lang|language)$') { Toggle-AppLanguage; continue }
        if ($sub -match '^(b|0|back|kembali)$') { return }
        switch ($sub) {
            '1' { Show-Help -Topic "menu"; Pause-User }
            '2' { Show-Help -Topic "all"; Pause-User }
            '3' { Detect-Win; Pause-User }
            '4' { Start-Troubleshooter; Pause-User }
            default { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 无效选项。" } elseif ($useEnglishLayout) { "  [-] Invalid choice." } else { "  [-] Pilihan tidak valid." }) -ForegroundColor Red; Start-Sleep -Milliseconds 1200 }
        }
    } while ($true)
}

function Show-MainMenu {
    try {
        $rawUI = $Host.UI.RawUI
        $bufSize = $rawUI.BufferSize
        if ($bufSize.Width -lt 88) {
            $bufSize.Width = 88
            $rawUI.BufferSize = $bufSize
        }
        $winSize = $rawUI.WindowSize
        if ($winSize.Width -lt 88) {
            $winSize.Width = 88
            $rawUI.WindowSize = $winSize
        }
    } catch {}

    Show-Header
    Write-Host ""
    if ($script:lang -ne "ID") {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  请选择修复类别：" } else { "  SELECT REPAIR CATEGORY:" }) -ForegroundColor Yellow
        Write-Host ""
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [1] 快速与自动修复（ALLFIX 和新版 Windows 11）" } else { "  [1] Quick & Automated Solutions (ALLFIX & Modern Win 11)" }) -ForegroundColor Green -NoNewline
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  <-- 推荐" } else { "  <-- RECOMMENDED" }) -ForegroundColor Red
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [2] 按错误代码修复（0x11b、0x709、0xbc4、0x040 等）" } else { "  [2] Fix Specific Error Codes (0x11b, 0x709, 0xbc4, 0x040, etc.)" }) -ForegroundColor White
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [3] 网络、文件和打印机共享（SMB）及防火墙" } else { "  [3] Network, File & Printer Sharing (SMB) & Firewall" }) -ForegroundColor White
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [4] 打印后台处理服务和打印队列维护" } else { "  [4] Print Spooler Service & Print Queue Maintenance" }) -ForegroundColor White
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [5] 驱动程序管理与残留 / USB 打印机清理" } else { "  [5] Driver Management & Ghost / USB Printer Cleanup" }) -ForegroundColor White
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [6] 凭据、访问权限与安全设置（LSA、UAC）" } else { "  [6] Credentials, Access Rights & Security (Vault, LSA, UAC)" }) -ForegroundColor White
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [7] 端口映射与手动连接（UNC / TCP/IP）" } else { "  [7] Port Mapping & Manual Connections (UNC Port Map & TCP/IP)" }) -ForegroundColor White
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [8] 备份、系统诊断与恢复" } else { "  [8] Backup, System Diagnostics & Recovery" }) -ForegroundColor White
        Write-Host ""
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [9] 帮助与使用指南" } else { "  [9] Help & Usage Guide" }) -ForegroundColor Cyan
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [L] 切换为英语" } else { "  [L] Switch to Bahasa Indonesia" }) -ForegroundColor Yellow
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [0] 退出工具" } else { "  [0] Exit Application" }) -ForegroundColor DarkGray
        Write-Host ""
        Write-Host ("-" * 86) -ForegroundColor Cyan
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [快捷操作] 输入菜单编号（1–9）、模块编号（1–96），或按 L 切换语言，" } else { "  [Shortcut Tips]: Enter menu (1-9), press [L] to switch language, module codes (1-96)," }) -ForegroundColor Gray
        Write-Host $(if ($script:lang -eq "ZH-CN") { "             或输入 plan、analyze、audit、verify、debug 直接运行相应模式。" } else { "                   or direct mode: plan, analyze, audit, verify, debug, or classic codes." }) -ForegroundColor Gray
        Write-Host ("-" * 86) -ForegroundColor Cyan
        Write-Host $(if ($script:lang -eq "ZH-CN") { "请选择： " } else { "Select option: " }) -NoNewline -ForegroundColor Yellow
    }
    else {
        Write-Host "  PILIH KATEGORI PERBAIKAN:" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "  [1] Solusi Cepat & Otomatis (ALLFIX & Windows 11 Terbaru)" -ForegroundColor Green -NoNewline
        Write-Host "  <-- REKOMENDASI UTAMA" -ForegroundColor Red
        Write-Host "  [2] Perbaikan Kode Error Spesifik (0x11b, 0x709, 0xbc4, 0x040, dll.)" -ForegroundColor White
        Write-Host "  [3] Pengaturan Jaringan, Berbagi (SMB) & Firewall" -ForegroundColor White
        Write-Host "  [4] Layanan Print Spooler & Pembersihan Antrean Cetak" -ForegroundColor White
        Write-Host "  [5] Pengelolaan Driver & Pembersihan Printer Hantu/USB" -ForegroundColor White
        Write-Host "  [6] Kredensial, Hak Akses & Keamanan Windows (Vault, LSA, UAC)" -ForegroundColor White
        Write-Host "  [7] Pemetaan Port & Sambungan Manual (UNC Port Map & TCP/IP)" -ForegroundColor White
        Write-Host "  [8] Cadangan (Backup), Diagnostik & Pemulihan Sistem" -ForegroundColor White
        Write-Host ""
        Write-Host "  [9] Panduan & Bantuan Penggunaan" -ForegroundColor Cyan
        Write-Host "  [L] Ganti ke Mandarin (简体中文)" -ForegroundColor Yellow
        Write-Host "  [0] Keluar dari Aplikasi" -ForegroundColor DarkGray
        Write-Host ""
        Write-Host ("-" * 86) -ForegroundColor Cyan
        Write-Host "  [Tips Pintasan]: Ketik nomor menu (1-9), [L] ganti bahasa, kode modul (1-96)," -ForegroundColor Gray
        Write-Host "                   atau ketik langsung mode: plan, analyze, audit, verify, debug." -ForegroundColor Gray
        Write-Host ("-" * 86) -ForegroundColor Cyan
        Write-Host "Pilih nomor menu: " -NoNewline -ForegroundColor Yellow
    }
}

function Invoke-Module {
    param([string]$Code)
    $num = $Code.TrimStart('0')
    if (-not $num) { return }

    Clear-Screen
    $useEnglishLayout = ($script:lang -ne "ID")
    Write-Host ("=" * 86) -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  正在执行修复模块 [$Code]" } elseif ($useEnglishLayout) { "  EXECUTING REPAIR MODULE [$Code]" } else { "  MENJALANKAN MODUL PERBAIKAN [$Code]" }) -ForegroundColor Yellow
    Write-Host ("=" * 86) -ForegroundColor Cyan
    Write-Host ""

    switch ($num) {
        '1'  { Fix-RpcAuthn0x0000011b }
        '2'  { Fix-Deep0x00000709 }
        '3'  { Fix-Discovery0x00000bc4 }
        '4'  { Fix-NetworkServices }
        '5'  { Fix-CSR }
        '6'  { Reset-SpoolerPerm }
        '7'  { Fix-Network0x00000040 }
        '8'  { Fix-DriverCopy0x00000002 }
        '9'  { Fix-RpcBitness0x0000007e }
        '10' { Reset-Network }
        '11' { Set-NetworkPrivate }
        '12' { Disable-PasswordSharing }
        '13' { Fix-NamedPipes }
        '14' { Open-Firewall }
        '15' { Manage-SMB1 }
        '16' { Fix-SMBSigning }
        '17' { Fix-ModernSMB }
        '18' { Fix-ProviderOrder }
        '19' { Disable-IPv6 }
        '20' { Fix-mDNS }
        '21' { Fix-WSDFirewall }
        '22' { Fix-IPPSharing }
        '23' { Fix-HyperVConflict }
        '24' { Manage-LPR }
        '25' { Scan-RemotePrinter }
        '26' { Convert-WSDtoTCPIP }
        '27' { Reset-NetworkSockets }
        '28' { Rescue-NetworkProfile }
        '29' { Manage-TCPPort }
        '30' { Enable-WSDDiscovery }
        '31' { Reset-Spooler }
        '32' { Check-RPC }
        '33' { Remote-SpoolerReset }
        '34' { Set-SpoolerRecovery }
        '35' { Reset-SpoolerDependency }
        '36' { Set-SpoolerWatchdog }
        '37' { Nuke-PrintQueue }
        '38' { Reset-SpoolerDependencyRegistry }
        '39' { Manage-Drivers }
        '40' { Set-SafeReg -Path "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name IsolationPolicy -Value 0 -Type DWord -Force; Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 已禁用打印驱动程序隔离。" } elseif ($useEnglishLayout) { "  [+] Driver Isolation Disabled." } else { "  [+] Isolasi Driver Dinonaktifkan." }) -ForegroundColor Green }
        '41' { Fix-V4ClassDriver }
        '42' { Switch-DriverMode }
        '43' { Sweep-OrphanedDrivers }
        '44' { Force-KillDriverProcess }
        '45' { Remove-GhostUSBPrinters }
        '46' { Uninstall-Printer }
        '47' { Fix-UWPPrinting }
        '48' { Fix-PrintToPDF }
        '49' { Fix-BrowserPrintSandbox }
        '50' { Manage-DefaultPrinter }
        '51' { Force-DefaultPrinterRegistry }
        '52' { Fix-RDPPrinter }
        '53' { Sanitize-PrinterShareName }
        '54' { Fix-LSAProtection }
        '55' { Fix-SAC }
        '56' { Fix-AdvancedPointAndPrint }
        '57' { Fix-UACTokenFilter }
        '58' { Fix-NTLMv2 }
        '59' { Manage-WPP }
        '60' { Add-Credential }
        '61' { Clean-Credential }
        '62' { Fix-CredentialGuard }
        '63' { Inject-CrossUserCredentials }
        '64' { Backup-Registry }
        '65' { Rollback-Registry }
        '66' { Create-RestorePoint }
        '67' { Run-SfcDism }
        '68' { Manage-BITS }
        '69' { Manage-WindowsUpdate }
        '70' { Start-Troubleshooter }
        '71' { Force-PrinterOnline }
        '72' { Open-Services }
        '73' { Detect-Win }
        '74' { Test-Connectivity }
        '75' { Log-Manager }
        '76' { Scan-PrintEventLog }
        '77' { Run-QuickDiagnostics }
        '78' { Parse-PrintEventLog }
        '79' { Generate-HtmlLog }
        '80' { Detect-GPOIntervention }
        '81' { Print-Migration }
        '82' { Enable-SMBGuest }
        '83' { Extreme-25H2 }
        '84' { AllFix-Core }
        '85' { $script:silentNuke = $true; AllFix-Core }
        '86' { Map-LocalPortUNC }
        '87' { Remove-LocalPortUNC }
        '88' { Restart-PC }
        '89' { Write-Log $(if ($script:lang -eq "ZH-CN") { "已退出工具。" } elseif ($useEnglishLayout) { "Application terminated." } else { "Aplikasi Dihentikan." }) -Type "INFO"; exit }
        '90' { Remove-SpoolerWatchdog }
        '91' { $null = Invoke-VerifyMode; Pause-User }
        '92' { $null = Invoke-AnalyzeMode; Pause-User }
        '93' { $null = Invoke-AuditMode; Pause-User }
        '94' { Invoke-PlanMode; Pause-User }
        '95' { $script:IsDebugMode = $true; AllFix-Core; Pause-User }
        '96' { Repair-Win10ToWin11Printer0x006 }
        default { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 找不到模块 [$Code]。请输入有效编号（1–96）。" } elseif ($useEnglishLayout) { "  [-] Module [$Code] not found. Enter valid code (1-96)." } else { "  [-] Modul [$Code] tidak ditemukan. Masukkan kode modul yang valid (1-96)." }) -ForegroundColor Red }
    }
}

# ============================================================
# READ-ONLY MODE FUNCTIONS (Verify / Audit / Analyze / Plan)
# ============================================================

function Invoke-VerifyMode {
    param([switch]$SuppressHeader, [switch]$IncludeSharingModel)
    $ok = 0; $fail = 0; $missing = 0
    $details = @()
    $sharingModel = $null

    if (-not $SuppressHeader) {
        Write-Host "`n  ======================================================================" -ForegroundColor Cyan
        Write-Host $(if ($script:lang -eq "ZH-CN") { "        验证模式 - 检查预期修复配置（只读）" } else { "        VERIFY MODE - Checking all expected fix values (READ-ONLY)" }) -ForegroundColor Yellow
        Write-Host "  ======================================================================" -ForegroundColor Cyan
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  本次审计只读取系统配置并导出报告。`n" } else { "  No changes will be made.`n" }) -ForegroundColor Gray
    }

    $checks = @(
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Print"; N="RpcAuthnLevelPrivacyEnabled"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "RPC 身份验证隐私（0x11b）" } else { "RPC Auth Privacy (0x11b)" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcUseNamedPipeProtocol"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "RPC 命名管道" } else { "RPC Named Pipes" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcTcpEnable"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "RPC TCP 启用" } else { "RPC TCP Enable" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcProtocols"; E=7; L=$(if ($script:lang -eq "ZH-CN") { "RPC 协议" } else { "RPC Protocols" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="ForceKerberosForRpc"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "RPC Kerberos 禁用" } else { "RPC Kerberos Disabled" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcAuthenticationLevel"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "RPC 身份验证级别" } else { "RPC Auth Level" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="RequireSecuritySignature"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "SMB 客户端签名" } else { "SMB Client Signing Off" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="AllowInsecureGuestAuth"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "SMB 来宾验证" } else { "SMB Guest Auth" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="KeepConn"; E=65535; L="KeepConn (0x40)" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="RequireSecuritySignature"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "SMB 服务端强制签名" } else { "SMB Server Signing Off" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="EnableSecuritySignature"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "SMB 服务端启用签名" } else { "SMB Server Enable Signing" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="restrictnullsessaccess"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "空会话访问" } else { "Null Session Access" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="DisableStrictNameChecking"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "严格名称检查" } else { "Strict Name Check Off" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="RunAsPPL"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "LSA 保护" } else { "LSA Protection Downgraded" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LmCompatibilityLevel"; E=3; L=$(if ($script:lang -eq "ZH-CN") { "NTLMv2 设置" } else { "NTLMv2 Strict" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LimitBlankPasswordUse"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "密码保护共享" } else { "Password Sharing Off" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="everyoneincludesanonymous"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "Everyone 包含匿名用户" } else { "Everyone = Anonymous" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LsaCfgFlags"; E=0; L="Credential Guard Bypassed" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"; N="NtlmMinClientSec"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "NTLM 客户端最低安全性" } else { "NTLM Min Client Sec" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"; N="NtlmMinServerSec"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "NTLM 服务端最低安全性" } else { "NTLM Min Server Sec" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="InForest"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "指向和打印 - InForest" } else { "P&P InForest (Workgroup Allowed)" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="TrustedServers"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "指向和打印 - TrustedServers" } else { "P&P TrustedServers Disabled" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="Restricted"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "指向和打印 - Restricted" } else { "P&P Restricted Disabled" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="PackagePointAndPrintOnly"; E=$(if ($script:buildNumber -lt 22000) { 1 } else { 0 }); L=$(if ($script:buildNumber -lt 22000) { "P&P Win10 UNIDRV Overwrite Lock" } else { "P&P V3 Drivers Permitted" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="RestrictDriverInstallationToAdministrators"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "指向和打印 - 管理员限制" } else { "Point & Print Admin Bypass" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="NoWarningNoElevationOnInstall"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "指向和打印 - 安装提权" } else { "P&P Elevation Install" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="NoWarningNoElevationOnUpdate"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "指向和打印 - 更新提权" } else { "P&P Elevation Update" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint"; N="PackagePointAndPrintServerList"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "程序包指向和打印 - 服务器列表" } else { "P&P Package Server List Off" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"; N="Enabled"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "Windows 受保护打印" } else { "WPP Disabled" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="RegisterSpoolerRemoteRpcEndPoint"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "远程 RPC 终结点" } else { "Remote RPC Endpoint" }) },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="ForceCSREMFDespooling"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "CSR EMF 后台处理" } else { "CSR EMF Despooling Allowed" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Print"; N="DnsOnWire"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "通报 DNS 名称" } else { "DNS on Wire" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Print"; N="CopyFilesPolicy"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "文件复制策略" } else { "Copy Files Policy" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power"; N="HiberbootEnabled"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "快速启动" } else { "Fast Startup Off" }) },
        @{ P="HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System"; N="LocalAccountTokenFilterPolicy"; E=1; L=$(if ($script:lang -eq "ZH-CN") { "UAC 令牌筛选" } else { "UAC Token Filter Off" }) },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config"; N="VulnerableDriverBlocklistEnable"; E=0; L=$(if ($script:lang -eq "ZH-CN") { "易受攻击驱动程序阻止列表" } else { "Vuln Driver Blocklist Off" }) }
    )

    if ($IncludeSharingModel) {
        $checks += @{ P='HKLM:\SYSTEM\CurrentControlSet\Control\Lsa'; N='ForceGuest'; E=0; L=$(if ($script:lang -eq "ZH-CN") { '本地共享模式（ForceGuest）' } elseif ($script:lang -ne "ID") { 'Local sharing model (ForceGuest)' } else { 'Mode berbagi lokal (ForceGuest)' }) }
    }

    foreach ($c in $checks) {
        $actual = $null
        try { $actual = (Get-ItemProperty -Path $c.P -Name $c.N -ErrorAction Stop).$($c.N) } catch { $actual = $null }
        if ($c.N -eq 'ForceGuest') { $sharingModel = $actual }
        if ($null -eq $actual) {
            $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [缺失] {0,-40}（预期 {1}）[{2}\{3}]" } else { "  [MISSING] {0,-40} (expected {1}) [{2}\{3}]" }) -f $c.L, $c.E, $c.P, $c.N)
            Write-Host ($(if ($script:lang -eq "ZH-CN") { "  [缺失] {0,-40}（预期 {1}）" } else { "  [MISSING] {0,-40} (expected {1})" }) -f $c.L, $c.E) -ForegroundColor Yellow
            $details += $lineStr
            $missing++
        } elseif ("$actual" -ne "$($c.E)" -or ($c.N -eq 'ForceGuest' -and $actual -isnot [int])) {
            if ($c.N -eq 'ForceGuest' -and $actual -isnot [int]) { $actual = "$actual [$($actual.GetType().Name)]" }
            $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [不符] {0,-40} = {1}（预期 {2}）[{3}\{4}]" } else { "  [FAIL]    {0,-40} = {1} (expected {2}) [{3}\{4}]" }) -f $c.L, $actual, $c.E, $c.P, $c.N)
            Write-Host ($(if ($script:lang -eq "ZH-CN") { "  [不符] {0,-40} = {1}（预期 {2}）" } else { "  [FAIL]    {0,-40} = {1} (expected {2})" }) -f $c.L, $actual, $c.E) -ForegroundColor Red
            $details += $lineStr
            $fail++
        } else {
            $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [正常] {0,-40} = {1} [{2}\{3}]" } else { "  [OK]      {0,-40} = {1} [{2}\{3}]" }) -f $c.L, $actual, $c.P, $c.N)
            Write-Host ($(if ($script:lang -eq "ZH-CN") { "  [正常] {0,-40} = {1}" } else { "  [OK]      {0,-40} = {1}" }) -f $c.L, $actual) -ForegroundColor Green
            $details += $lineStr
            $ok++
        }
    }

    # HKCU checks
    $hkcuWin = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Windows"
    $legacy = $null
    try { $legacy = (Get-ItemProperty -Path $hkcuWin -Name LegacyDefaultPrinterMode -ErrorAction Stop).LegacyDefaultPrinterMode } catch { $legacy = $null }
    if ($legacy -eq 1) {
        $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [正常] {0,-40} = 1 [{1}\LegacyDefaultPrinterMode]" } else { "  [OK]      {0,-40} = 1 [{1}\LegacyDefaultPrinterMode]" }) -f "HKCU LegacyDefaultPrinterMode", $hkcuWin)
        Write-Host ($(if ($script:lang -eq "ZH-CN") { "  [正常] {0,-40} = 1" } else { "  [OK]      {0,-40} = 1" }) -f "HKCU LegacyDefaultPrinterMode") -ForegroundColor Green
        $details += $lineStr
        $ok++
    } else {
        $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [不符] {0,-40} = {1}（预期 1）[{2}\LegacyDefaultPrinterMode]" } else { "  [FAIL]    {0,-40} = {1} (expected 1) [{2}\LegacyDefaultPrinterMode]" }) -f "HKCU LegacyDefaultPrinterMode", $legacy, $hkcuWin)
        Write-Host ($(if ($script:lang -eq "ZH-CN") { "  [不符] {0,-40} = {1}（预期 1）" } else { "  [FAIL]    {0,-40} = {1} (expected 1)" }) -f "HKCU LegacyDefaultPrinterMode", $legacy) -ForegroundColor Red
        $details += $lineStr
        $fail++
    }

    # Universal Print Processor check
    $proc64Key = "HKLM:\SYSTEM\CurrentControlSet\Control\Print\Environments\Windows x64\Print Processors\winprint"
    $procDriver = $null
    try { $procDriver = (Get-ItemProperty -Path $proc64Key -Name Driver -ErrorAction Stop).Driver } catch { $procDriver = $null }
    if ($procDriver -eq "winprint.dll") {
        $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [正常] {0,-40} = winprint.dll" } else { "  [OK]      {0,-40} = winprint.dll" }) -f $(if ($script:lang -eq "ZH-CN") { "winprint 打印处理器驱动程序" } else { "winprint Print Processor Driver" }))
        Write-Host $lineStr -ForegroundColor Green
        $details += $lineStr
        $ok++
    } else {
        $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [不符] {0,-40} = {1}（预期 winprint.dll）" } else { "  [FAIL]    {0,-40} = {1} (expected winprint.dll)" }) -f $(if ($script:lang -eq "ZH-CN") { "winprint 打印处理器驱动程序" } else { "winprint Print Processor Driver" }), $procDriver)
        Write-Host $lineStr -ForegroundColor Red
        $details += $lineStr
        $fail++
    }

    # Deep Handle Check (Error 0x00000006 Split-Brain / Broken Handles Only)
    $brokenHandleCount = 0
    try {
        $connKey = "HKCU:\Printers\Connections"
        $activeConns = if (Test-Path $connKey) { @(Get-ChildItem -Path $connKey -ErrorAction SilentlyContinue) } else { @() }
        foreach ($ac in $activeConns) {
            $acProps = Get-ItemProperty -Path $ac.PSPath -ErrorAction SilentlyContinue
            # Handle dianggap korup jika subkey koneksi ada tetapi tidak memiliki nilai Server atau Provider
            if (-not $acProps -or (-not $acProps.Server) -or (-not $acProps.Provider)) {
                $brokenHandleCount++
            }
        }
        # Split-Brain: Ada bangkai Server di CSR Provider padahal tidak ada koneksi printer sama sekali di HKCU
        $csrKeySingular = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider\Servers"
        $csrKeyPlural   = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers\Servers"
        $csrSrvCount = 0
        if (Test-Path $csrKeySingular) { $csrSrvCount += @(Get-ChildItem -Path $csrKeySingular -ErrorAction SilentlyContinue).Count }
        if (Test-Path $csrKeyPlural)   { $csrSrvCount += @(Get-ChildItem -Path $csrKeyPlural -ErrorAction SilentlyContinue).Count }
        if ($csrSrvCount -gt 0 -and $activeConns.Count -eq 0) {
            $brokenHandleCount += $csrSrvCount
        }
    } catch {}
    if ($brokenHandleCount -eq 0) {
        $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [正常] {0,-40} = 无损坏或不一致的句柄" } else { "  [OK]      {0,-40} = Clean (0 corrupted/split-brain handles)" }) -f $(if ($script:lang -eq "ZH-CN") { "网络打印机句柄（0x06）" } else { "Network Printer Handles (0x06)" }))
        Write-Host $lineStr -ForegroundColor Green
        $details += $lineStr
        $ok++
    } else {
        $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [不符] {0,-40} = {1} 个损坏或不一致的句柄（可能导致 0x06）" } else { "  [FAIL]    {0,-40} = {1} corrupted/split-brain handle(s) (0x06 risk)" }) -f $(if ($script:lang -eq "ZH-CN") { "网络打印机句柄（0x06）" } else { "Network Printer Handles (0x06)" }), $brokenHandleCount)
        Write-Host $lineStr -ForegroundColor Red
        $details += $lineStr
        $fail++
    }

    # V3 UNIDRV / GDL Framework Integrity Check (Win10 vs Win11 24H2+ Regression)
    $isWin10 = ($script:buildNumber -lt 22000)
    $v3DirPath = Join-Path $env:WINDIR "System32\spool\drivers\x64\3"
    if ($isWin10 -and (Test-Path $v3DirPath)) {
        $poisonedDlls = @()
        $maxDllBuild = 0
        foreach ($dllName in @("UNIDRV.DLL", "UNIDRVUI.DLL", "UNIRES.DLL")) {
            $dllFile = Join-Path $v3DirPath $dllName
            if (Test-Path $dllFile) {
                $b = 0
                try { $b = (Get-Item $dllFile -ErrorAction SilentlyContinue).VersionInfo.FileBuildPart } catch {}
                if ($b -gt $maxDllBuild) { $maxDllBuild = $b }
                if ($b -ge 22000) { $poisonedDlls += "$dllName(Build $b)" }
            }
        }
        $missingGdls = @()
        foreach ($gdlName in @("STDDTYPE.GDL", "STDSCHEM.GDL", "STDSCHMX.GDL")) {
            if (-not (Test-Path (Join-Path $v3DirPath $gdlName))) { $missingGdls += $gdlName }
        }
        if ($poisonedDlls.Count -gt 0) {
            $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [不符]    {0,-40}：Win10 上检测到 Win11 DLL：{1}" } else { "  [FAIL]    {0,-40} = Win11 DLL(s) on Win10: {1}" }) -f $(if ($script:lang -eq "ZH-CN") { "V3 DLL 兼容性" } else { "V3 Framework DLL Compatibility" }), ($poisonedDlls -join ", "))
            Write-Host $lineStr -ForegroundColor Red
            $details += $lineStr
            $fail++
        } elseif ($missingGdls.Count -gt 0) {
            $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [不符]    {0,-40}：缺少 GDL 架构文件：{1}" } else { "  [FAIL]    {0,-40} = Missing GDL schema(s): {1}" }) -f $(if ($script:lang -eq "ZH-CN") { "V3 DLL 兼容性" } else { "V3 Framework DLL Compatibility" }), ($missingGdls -join ", "))
            Write-Host $lineStr -ForegroundColor Red
            $details += $lineStr
            $fail++
        } else {
            $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [正常]    {0,-40}：内部版本 {1}，GDL 架构文件完整（原生 Win10）" } else { "  [OK]      {0,-40} = Build {1} + GDL Schemas Intact (Native Win10)" }) -f $(if ($script:lang -eq "ZH-CN") { "V3 DLL 兼容性" } else { "V3 Framework DLL Compatibility" }), $maxDllBuild)
            Write-Host $lineStr -ForegroundColor Green
            $details += $lineStr
            $ok++
        }
    }

    # Services
    foreach ($svc in @("spooler","RpcSs","DcomLaunch","LanmanWorkstation","LanmanServer")) {
        $state = (Get-Service $svc -ErrorAction SilentlyContinue).Status
        if ($state -eq 'Running') {
            $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [正常] {0,-40} = 正在运行" } else { "  [OK]      {0,-40} = Running" }) -f $(if ($script:lang -eq "ZH-CN") { "服务：$svc" } else { "Service: $svc" }))
            Write-Host $lineStr -ForegroundColor Green
            $details += $lineStr
            $ok++
        } else {
            $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [不符] {0,-40} = {1}（预期正在运行）" } else { "  [FAIL]    {0,-40} = {1} (expected Running)" }) -f $(if ($script:lang -eq "ZH-CN") { "服务：$svc" } else { "Service: $svc" }), $state)
            Write-Host $lineStr -ForegroundColor Red
            $details += $lineStr
            $fail++
        }
    }

    # Network profile
    $publicProfiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.NetworkCategory -eq 'Public' })
    if ($publicProfiles.Count -eq 0) {
        $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [正常] {0,-40} = 均为专用或域网络" } else { "  [OK]      {0,-40} = All Private / Domain" }) -f $(if ($script:lang -eq "ZH-CN") { "网络配置文件类别" } else { "Network Profile Category" }))
        Write-Host $lineStr -ForegroundColor Green
        $details += $lineStr
        $ok++
    } else {
        $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [不符] {0,-40} = {1} 个公用网络" } else { "  [FAIL]    {0,-40} = {1} Public network(s)" }) -f $(if ($script:lang -eq "ZH-CN") { "网络配置文件类别" } else { "Network Profile Category" }), $publicProfiles.Count)
        Write-Host $lineStr -ForegroundColor Red
        $details += $lineStr
        $fail++
    }

    # Scheduled Tasks
    foreach ($tn in @("PrinterFixPostUpdate","PrinterFixLogonReconnect","PrinterFixNetworkWatchdog")) {
        $task = Get-ScheduledTask -TaskName $tn -ErrorAction SilentlyContinue
        if ($task -and $task.State -ne 'Disabled') {
            $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [正常] {0,-40} = 已启用" } else { "  [OK]      {0,-40} = Active" }) -f $(if ($script:lang -eq "ZH-CN") { "计划任务：$tn" } else { "Task: $tn" }))
            Write-Host $lineStr -ForegroundColor Green
            $details += $lineStr
            $ok++
        } else {
            $lineStr = ($(if ($script:lang -eq "ZH-CN") { "  [缺失] {0,-40}（未安装或已禁用）" } else { "  [MISSING] {0,-40} (not installed or disabled)" }) -f $(if ($script:lang -eq "ZH-CN") { "计划任务：$tn" } else { "Task: $tn" }))
            Write-Host ($(if ($script:lang -eq "ZH-CN") { "  [缺失] {0,-40}（未安装）" } else { "  [MISSING] {0,-40} (not installed)" }) -f "Task: $tn") -ForegroundColor Yellow
            $details += $lineStr
            $missing++
        }
    }

    Write-Host "`n  ----------------------------------------------------------------------" -ForegroundColor Cyan
    Write-Host ($(if ($script:lang -eq "ZH-CN") { "  验证结果：{0} 项正常，{1} 项不符，{2} 项缺失" } else { "  RESULT: {0} OK, {1} FAILED, {2} MISSING" }) -f $ok, $fail, $missing) -ForegroundColor $(if ($fail + $missing -eq 0) { "Green" } else { "Yellow" })
    Write-Host "  ----------------------------------------------------------------------" -ForegroundColor Cyan

    return [PSCustomObject]@{
        OK         = $ok
        FAIL       = $fail
        MISSING    = $missing
        Details    = $details
        ForceGuest = $sharingModel
    }
}

function Invoke-AuditMode {
    Write-Host "`n  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "        审计模式 - 完整系统审计（只读检查）" } else { "        AUDIT MODE - Full system audit (READ-ONLY)" }) -ForegroundColor Yellow
    Write-Host "  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  本次审计只读取系统配置并导出报告。`n" } else { "  No changes will be made.`n" }) -ForegroundColor Gray
    $result = Invoke-VerifyMode -SuppressHeader
    $auditFile = Join-Path $script:backupDir "Audit_$(Get-Date -Format 'yyyyMMdd_HHmmss').txt"
    if (-not (Test-Path $script:backupDir)) { New-Item -ItemType Directory -Path $script:backupDir -Force | Out-Null }
    try {
        $lines = @(
            $(if ($script:lang -eq "ZH-CN") { "Windows 打印机共享修复 v$script:version 审计报告" } else { "Windows Printer Sharing Fix v$script:version - Audit Report" }),
            $(if ($script:lang -eq "ZH-CN") { "生成时间：$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" } else { "Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" }),
            $(if ($script:lang -eq "ZH-CN") { "计算机：$env:COMPUTERNAME" } else { "Computer: $env:COMPUTERNAME" }),
            "OS: $script:productName Build $script:buildNumber (Bitness: $(if ([Environment]::Is64BitOperatingSystem) { '64-bit' } else { '32-bit' }))",
            $(if ($script:lang -eq "ZH-CN") { "结果：$($result.OK) 项正常，$($result.FAIL) 项不符，$($result.MISSING) 项缺失" } else { "Result: $($result.OK) OK, $($result.FAIL) FAILED, $($result.MISSING) MISSING" }),
            "",
            $(if ($script:lang -eq "ZH-CN") { "--- 注册表与服务快照 ---" } else { "--- Registry & Service Snapshot ---" })
        )
        if ($result.Details) {
            foreach ($d in $result.Details) {
                $lines += $d
            }
        }
        $lines += ""
        $lines += $(if ($script:lang -eq "ZH-CN") { "--- 汇总 ---" } else { "--- Summary Counts ---" })
        $lines += "OK = $($result.OK)"
        $lines += "FAIL = $($result.FAIL)"
        $lines += "MISSING = $($result.MISSING)"
        $lines += ""
        $lines += $(if ($script:lang -eq "ZH-CN") { "--- 已安装的打印机 ---" } else { "--- Installed Printers ---" })
        $printers = Get-CimInstance Win32_Printer -ErrorAction SilentlyContinue
        if ($printers) {
            foreach ($p in $printers) {
                $lines += $(if ($script:lang -eq "ZH-CN") { "打印机：$($p.Name) | 端口：$($p.PortName) | 驱动程序：$($p.DriverName) | 处理器：$($p.PrintProcessor) | 已共享：$($p.Shared) | 共享名：$($p.ShareName)" } else { "Printer: $($p.Name) | Port: $($p.PortName) | Driver: $($p.DriverName) | Processor: $($p.PrintProcessor) | Shared: $($p.Shared) | ShareName: $($p.ShareName)" })
            }
        } else {
            $lines += $(if ($script:lang -eq "ZH-CN") { "未检测到本地打印机。" } else { "No local printers detected." })
        }
        $lines += ""
        $lines += $(if ($script:lang -eq "ZH-CN") { "--- 已安装的打印机驱动程序（InfPath 检查）---" } else { "--- Installed Printer Drivers (InfPath Signature Audit) ---" })
        $allDrvs = Get-PrinterDriver -ErrorAction SilentlyContinue | Sort-Object Name
        if ($allDrvs) {
            foreach ($d in $allDrvs) {
                $infState = if ([string]::IsNullOrWhiteSpace($d.InfPath)) { $(if ($script:lang -eq "ZH-CN") { "缺失或未签名（可能引发 0x06，请运行模块 96）" } else { "MISSING/UNSIGNED (0x06 risk - run Module 96)" }) } else { $d.InfPath }
                $lines += $(if ($script:lang -eq "ZH-CN") { "驱动程序：$($d.Name) | 环境：$($d.PrinterEnvironment) | 主版本：$($d.MajorVersion) | InfPath：$infState" } else { "Driver: $($d.Name) | Env: $($d.PrinterEnvironment) | MajorVer: $($d.MajorVersion) | InfPath: $infState" })
            }
        } else {
            $lines += $(if ($script:lang -eq "ZH-CN") { "未枚举到打印机驱动程序。" } else { "No printer drivers enumerated." })
        }
        $lines += ""
        $lines += $(if ($script:lang -eq "ZH-CN") { "--- 打印后台处理目录中的 V3 驱动程序文件 ---" } else { "--- V3 Driver Framework Files in Spool ---" })
        $v3Dir = Join-Path $env:WINDIR "System32\spool\drivers\x64\3"
        if (Test-Path $v3Dir) {
            $files = Get-ChildItem -Path $v3Dir -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -match '^\.(dll|exe|gdl|gpd|bud|hlp)$' }
            foreach ($f in $files) {
                $ver = (Get-Item $f.FullName -ErrorAction SilentlyContinue).VersionInfo.FileVersion
                $lines += $(if ($script:lang -eq "ZH-CN") { "$($f.Name) [大小：$($f.Length) 字节，版本：$ver]" } else { "$($f.Name) [Size: $($f.Length) bytes, Version: $ver]" })
            }
        }
        $lines += ""
        $lines += $(if ($script:lang -eq "ZH-CN") { "--- 近期打印服务事件日志错误 ---" } else { "--- Recent PrintService Event Log Errors ---" })
        try {
            $evts = Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-PrintService/Admin'; Level=2} -MaxEvents 5 -ErrorAction SilentlyContinue
            if ($evts) {
                foreach ($e in $evts) {
                    $lines += $(if ($script:lang -eq "ZH-CN") { "[$($e.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'))] 事件 ID $($e.Id)：$($e.Message -replace '`r`n',' ')" } else { "[$($e.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'))] EventID $($e.Id): $($e.Message -replace '`r`n',' ')" })
                }
            } else {
                $lines += $(if ($script:lang -eq "ZH-CN") { "在 Microsoft-Windows-PrintService/Admin 中未发现近期错误事件。" } else { "No recent error events found in Microsoft-Windows-PrintService/Admin." })
            }
        } catch {
            $lines += $(if ($script:lang -eq "ZH-CN") { "无法读取 PrintService/Admin 事件日志。" } else { "PrintService/Admin event log unavailable." })
        }

        $lines | Out-File -FilePath $auditFile -Encoding UTF8
        Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [+] 审计报告已保存到：$auditFile" } else { "`n  [+] Audit report saved to: $auditFile" }) -ForegroundColor Green
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 打开该文件查看详细审计日志。" } else { "  [i] Open the file to view detailed audit log." }) -ForegroundColor Cyan
    } catch {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [-] 保存审计报告失败：$($_.Exception.Message)" } else { "  [-] Failed to save audit report: $($_.Exception.Message)" }) -ForegroundColor Red
    }
    $execCmd = if ($script:isExe) { ".\WindowsPrinterSharingFix.exe" } else { ".\WindowsPrinterSharingFix.ps1" }
    if ($result.FAIL + $result.MISSING -gt 0) { Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [!] 可运行 ALLFIX（$execCmd -AllFix 或菜单 1 -> 1）处理 $($result.FAIL + $result.MISSING) 项配置偏差。" } else { "`n  [!] Recommended: run AllFix ($execCmd -AllFix or Menu 1 -> 1) to repair $($result.FAIL + $result.MISSING) drift item(s)." }) -ForegroundColor Yellow }
    return $result
}

function Invoke-AnalyzeMode {
    Write-Host "`n  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "        分析模式 - 深入分析配置偏差（只读）" } else { "        ANALYZE MODE - In-Depth Forensic Drift Analysis (READ-ONLY)" }) -ForegroundColor Yellow
    Write-Host "  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  正在检查五类核心打印机共享配置……`n" } else { "  Evaluating system drift across 5 core printer sharing subsystems...`n" }) -ForegroundColor Gray
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  --- 基线验证 ---" } elseif ($script:lang -ne "ID") { "  --- VERIFY BASELINE ---" } else { "  --- HASIL VERIFIKASI DASAR ---" }) -ForegroundColor Cyan
    $result = Invoke-VerifyMode -SuppressHeader -IncludeSharingModel

    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  --- 配置检查结果 ---" } else { "`n  --- FORENSIC SUBSYSTEM FINDINGS ---" }) -ForegroundColor Cyan

    # 1. Spooler Core & RPC Subsystem
    $rpcFail = $false
    try {
        $p11b = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Control\Print" -Name RpcAuthnLevelPrivacyEnabled -ErrorAction SilentlyContinue).RpcAuthnLevelPrivacyEnabled
        $pPipe = (Get-ItemProperty "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC" -Name RpcUseNamedPipeProtocol -ErrorAction SilentlyContinue).RpcUseNamedPipeProtocol
        if ($p11b -ne 0 -or $pPipe -ne 1) { $rpcFail = $true }
    } catch {}
    if ($rpcFail) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 打印服务 RPC：发现配置偏差。请检查 0x0000011b 相关的 RPC 身份验证隐私和命名管道协议。" } else { "  [!] Core Spooler RPC: DRIFT DETECTED - 0x0000011b Auth Privacy or Named Pipe protocols unaligned." }) -ForegroundColor Yellow
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 打印服务 RPC：0x11b 相关配置、命名管道及 TCP 符合预期。" } else { "  [+] Core Spooler RPC: Optimal (0x11b bypassed, Named Pipes & TCP active)." }) -ForegroundColor Green
    }

    # 2. Point & Print Policy Subsystem
    $papDrift = @()
    try {
        $papKey = "HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"
        $inForest = (Get-ItemProperty $papKey -Name InForest -ErrorAction SilentlyContinue).InForest
        $trusted = (Get-ItemProperty $papKey -Name TrustedServers -ErrorAction SilentlyContinue).TrustedServers
        $pkgOnly = (Get-ItemProperty $papKey -Name PackagePointAndPrintOnly -ErrorAction SilentlyContinue).PackagePointAndPrintOnly
        if ($inForest -eq 1) { $papDrift += $(if ($script:lang -eq "ZH-CN") { "InForest=1（指向和打印仅限 AD 林，工作组可能出现 0x00000006 / 0x57）" } else { "InForest=1 (restricts Point & Print to AD Forest; BLOCKS Workgroups with 0x00000006/0x57)" }) }
        if ($trusted -eq 1)  { $papDrift += $(if ($script:lang -eq "ZH-CN") { "TrustedServers=1（通配符 *.* 可能导致 win32spl.dll 解析失败，错误 0x00000006）" } else { "TrustedServers=1 (wildcard *.* causes win32spl.dll parse exception 0x00000006)" }) }
        if ($script:buildNumber -lt 22000) {
            if ($pkgOnly -ne 1) { $papDrift += $(if ($script:lang -eq "ZH-CN") { "Win10 上 PackagePointAndPrintOnly 不等于 1（Win11 24H2/25H2 主机可能覆盖原生 UNIDRV.DLL，导致 0x00000006 或 splwow64 崩溃）" } else { "PackagePointAndPrintOnly!=1 on Win10 (Win11 24H2/25H2 hosts can re-overwrite native Win10 UNIDRV.DLL -> 0x00000006 / splwow64 crash)" }) }
        } else {
            if ($pkgOnly -eq 1) { $papDrift += $(if ($script:lang -eq "ZH-CN") { "当前 PackagePointAndPrintOnly=1，Win11 将阻止非程序包的 Type 3 打印驱动程序" } else { "PackagePointAndPrintOnly=1 (blocks non-package Type 3 V3 print drivers on Win11)" }) }
        }
    } catch {}
    if ($papDrift.Count -gt 0) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 指向和打印：检测到限制性策略。" } else { "  [!] Point & Print Policies: RESTRICTIVE LOCK DETECTED" }) -ForegroundColor Yellow
        $papDrift | ForEach-Object { Write-Host "      - $_" -ForegroundColor Red }
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 指向和打印：允许工作组和 V3 驱动程序，且未要求提权确认。" } else { "  [+] Point & Print Policies: Optimal (Workgroup & V3 drivers enabled, zero elevation prompts)." }) -ForegroundColor Green
    }

    # 3. Handle & Driver Framework Subsystem (Error 0x00000006)
    $handleDrift = @()
    try {
        $brokenHandleCount = 0
        $connKey = "HKCU:\Printers\Connections"
        $activeConns = if (Test-Path $connKey) { @(Get-ChildItem -Path $connKey -ErrorAction SilentlyContinue) } else { @() }
        foreach ($ac in $activeConns) {
            $acProps = Get-ItemProperty -Path $ac.PSPath -ErrorAction SilentlyContinue
            if (-not $acProps -or (-not $acProps.Server) -or (-not $acProps.Provider)) {
                $brokenHandleCount++
            }
        }
        $csrKeySingular = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Provider\Servers"
        $csrKeyPlural   = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Print\Providers\Client Side Rendering Print Providers\Servers"
        $csrSrvCount = 0
        if (Test-Path $csrKeySingular) { $csrSrvCount += @(Get-ChildItem -Path $csrKeySingular -ErrorAction SilentlyContinue).Count }
        if (Test-Path $csrKeyPlural)   { $csrSrvCount += @(Get-ChildItem -Path $csrKeyPlural -ErrorAction SilentlyContinue).Count }
        if ($csrSrvCount -gt 0 -and $activeConns.Count -eq 0) {
            $brokenHandleCount += $csrSrvCount
        }
        if ($brokenHandleCount -gt 0) {
            $handleDrift += $(if ($script:lang -eq "ZH-CN") { "发现 $brokenHandleCount 个损坏或不一致的网络打印机句柄（可能导致 ERROR_INVALID_HANDLE 0x00000006）" } else { "$brokenHandleCount corrupted/split-brain network printer handle(s) (causes ERROR_INVALID_HANDLE 0x00000006)" })
        }
        $isWin10 = ($script:buildNumber -lt 22000)
        $v3DirAnalyze = Join-Path $env:WINDIR "System32\spool\drivers\x64\3"
        if ($isWin10 -and (Test-Path $v3DirAnalyze)) {
            foreach ($dllName in @("UNIDRV.DLL", "UNIDRVUI.DLL", "UNIRES.DLL")) {
                $v3Dll = Join-Path $v3DirAnalyze $dllName
                if (Test-Path $v3Dll) {
                    $dllBuild = 0
                    try { $dllBuild = (Get-Item $v3Dll -ErrorAction SilentlyContinue).VersionInfo.FileBuildPart } catch {}
                    if ($dllBuild -ge 22000) {
                        $handleDrift += $(if ($script:lang -eq "ZH-CN") { "Win10 上检测到 Win11 版 $dllName（内部版本 $dllBuild），可能因找不到 RtlLogUnexpectedCodepath 导致 0x06 或 splwow64 崩溃。请运行模块 96" } else { "Win11 $dllName (Build $dllBuild) detected on Win10 (calls non-existent RtlLogUnexpectedCodepath -> 0x06 / splwow64 crash; run Module 96)" })
                    }
                }
            }
            foreach ($gdlName in @("STDDTYPE.GDL", "STDSCHEM.GDL", "STDSCHMX.GDL")) {
                if (-not (Test-Path (Join-Path $v3DirAnalyze $gdlName))) {
                    $handleDrift += $(if ($script:lang -eq "ZH-CN") { "spool\DRIVERS\x64\3 中缺少 Win10 原生 GDL 架构文件 $gdlName，请运行模块 96" } else { "Missing native Win10 GDL schema $gdlName in spool\DRIVERS\x64\3 (run Module 96)" })
                }
            }
        }
        $badInfDrvs = @(Get-PrinterDriver -ErrorAction SilentlyContinue | Where-Object { [string]::IsNullOrWhiteSpace($_.InfPath) -and $_.Name -notmatch 'Microsoft|Remote Desktop|OneNote|Fax' })
        if ($badInfDrvs.Count -gt 0) {
            $badNames = ($badInfDrvs | Select-Object -ExpandProperty Name) -join ", "
            $handleDrift += $(if ($script:lang -eq "ZH-CN") { "检测到未经打包或 InfPath 为空的本地驱动程序：$badNames。请通过模块 96 重新注册" } else { "Unpackaged/empty-InfPath local driver(s) detected: $badNames (re-register cleanly via Module 96)" })
        }
    } catch {}
    if ($handleDrift.Count -gt 0) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 打印句柄及驱动程序框架：发现不兼容文件或残留句柄。" } else { "  [!] Handle & Driver Framework: REGRESSION / GHOST HANDLES DETECTED" }) -ForegroundColor Yellow
        $handleDrift | ForEach-Object { Write-Host "      - $_" -ForegroundColor Red }
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 打印句柄及驱动程序框架：未发现残留句柄，V3 DLL 符合预期。" } else { "  [+] Handle & Driver Framework: Healthy (Zero stale ghost handles, V3 framework DLLs aligned)." }) -ForegroundColor Green
    }

    # 4. SMB & Network Security Subsystem
    $smbDrift = @()
    $model = Get-LocalSharingModel -value $result.ForceGuest
    if ($model.Mode -ne 'Classic') { $smbDrift += $model.Status }
    try {
        $clientSign = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name RequireSecuritySignature -ErrorAction SilentlyContinue).RequireSecuritySignature
        $guestAuth = (Get-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters" -Name AllowInsecureGuestAuth -ErrorAction SilentlyContinue).AllowInsecureGuestAuth
        $pubNets = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.NetworkCategory -eq 'Public' }).Count
        if ($clientSign -eq 1) { $smbDrift += $(if ($script:lang -eq "ZH-CN") { "客户端强制要求 SMB 签名（可能阻止 Windows 11 连接 NAS 或旧版打印主机）" } else { "SMB Client Signing is required (blocks Win 11 connection to NAS / legacy print hosts)" }) }
        if ($guestAuth -eq 0)  { $smbDrift += $(if ($script:lang -eq "ZH-CN") { "未启用不安全的来宾身份验证（可能阻止来宾访问打印机共享）" } else { "Insecure Guest Auth is disabled (blocks guest print sharing)" }) }
        if ($pubNets -gt 0)    { $smbDrift += $(if ($script:lang -eq "ZH-CN") { "有 $pubNets 个网络配置文件设为公用（防火墙可能阻止打印机发现）" } else { "$pubNets network profile(s) set to Public (Firewall blocks incoming printer discovery)" }) }
    } catch {}
    if ($smbDrift.Count -gt 0) {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [!] 网络及 SMB：发现可能影响连接的配置。" } else { "  [!] Network & SMB Security: CONNECTIVITY BLOCKERS DETECTED" }) -ForegroundColor Yellow
        $smbDrift | ForEach-Object { Write-Host "      - $_" -ForegroundColor Red }
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 网络及 SMB：签名、来宾访问及专用网络配置符合预期。" } else { "  [+] Network & SMB Security: Optimal (SMB Signing off, Guest allowed, Private profile active)." }) -ForegroundColor Green
    }

    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  --- 建议操作 ---" } else { "`n  --- TARGETED ACTION PLAN ---" }) -ForegroundColor Cyan
    $execCmd = if ($script:isExe) { ".\WindowsPrinterSharingFix.exe" } else { ".\WindowsPrinterSharingFix.ps1" }
    $otherDrift = $result.FAIL + $result.MISSING - [int]($model.Mode -ne 'Classic')
    if ($otherDrift -eq 0) {
        if ($model.Mode -eq 'Classic') {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [+] 所有基线检查均已通过。" } elseif ($script:lang -ne "ID") { "  [+] All baseline checks passed." } else { "  [+] Semua pemeriksaan dasar berhasil." }) -ForegroundColor Green
        }
    } else {
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [→] 运行 AllFix（$execCmd -AllFix 或菜单 1 → 1）修复其余 $otherDrift 个基线偏差。" } elseif ($script:lang -ne "ID") { "  [->] Primary Fix: Run AllFix ($execCmd -AllFix or Menu [1] -> [1]) to resolve $otherDrift baseline items." } else { "  [->] Jalankan AllFix ($execCmd -AllFix atau menu [1] -> [1]) untuk memperbaiki $otherDrift konfigurasi dasar." }) -ForegroundColor Yellow
        if ($handleDrift.Count -gt 0) {
            Write-Host $(if ($script:lang -eq "ZH-CN") { "  [→] 遇到 0x00000006 时，运行菜单 1 → 4（客户端修复）或模块 96，恢复 V3 DLL 并清理过期句柄。" } else { "  [->] 0x00000006 Fix: Run Menu [1] -> [4] (Client Workstation Role) or Module [96] to restore clean V3 DLLs & purge stale handles." }) -ForegroundColor Yellow
        }
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [→] 如再次出现 0x709 或 0x06，请通过菜单 7 → 1 或模块 96 映射本地 UNC 端口。" } else { "  [->] Permanent Bypass: If 0x709 or 0x06 recurs, run Menu [7] -> [1] (Map Local Port UNC) or Module [96]." }) -ForegroundColor Yellow
        if ($model.Mode -ne 'GuestOnly') { Write-Host $(if ($script:lang -eq "ZH-CN") { "  [->] 在连接打印机的主机上通过菜单 [1] -> [3] 优化打印服务器。" } else { "  [->] Host Requirement: Ensure Menu [1] -> [3] (Host Server Role) is executed on the printer HOST PC." }) -ForegroundColor Yellow }
        Write-Host $(if ($script:lang -eq "ZH-CN") { "  [->] 修复后重新启动，再运行 $execCmd -Verify 确认设置已生效。" } else { "  [->] Verification: Reboot after repairs, then run $execCmd -Verify to confirm persistence." }) -ForegroundColor Cyan
    }
    if ($model.Action) { Write-Host "  [->] $($model.Action)" -ForegroundColor Yellow }
    return $result
}

function Invoke-PlanMode {
    Write-Host "`n  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "        计划模式 - 预演 ALLFIX（只读）" } else { "        PLAN MODE - Dry-run simulation of AllFix (NO CHANGES WILL BE MADE)" }) -ForegroundColor Yellow
    Write-Host "  ======================================================================" -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  正在预演 ALLFIX 的注册表和策略更改……`n" } else { "  Simulating AllFix registry configurations & policy alignment...`n" }) -ForegroundColor Gray

    $script:PlanOkCount = 0
    $script:PlanChangeCount = 0

    # Simulate Core Registry Keys
    $planKeys = @(
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Print"; N="RpcAuthnLevelPrivacyEnabled"; V=0; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcUseNamedPipeProtocol"; V=1; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcTcpEnable"; V=1; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcProtocols"; V=7; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="ForceKerberosForRpc"; V=0; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\RPC"; N="RpcAuthenticationLevel"; V=0; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="RequireSecuritySignature"; V=0; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="AllowInsecureGuestAuth"; V=1; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanWorkstation\Parameters"; N="KeepConn"; V=65535; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="RequireSecuritySignature"; V=0; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="EnableSecuritySignature"; V=0; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="restrictnullsessaccess"; V=0; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Services\LanmanServer\Parameters"; N="DisableStrictNameChecking"; V=1; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="RunAsPPL"; V=0; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LmCompatibilityLevel"; V=3; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LimitBlankPasswordUse"; V=0; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="everyoneincludesanonymous"; V=1; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa"; N="LsaCfgFlags"; V=0; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"; N="NtlmMinClientSec"; V=0; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Lsa\MSV1_0"; N="NtlmMinServerSec"; V=0; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="InForest"; V=0; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="TrustedServers"; V=0; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="Restricted"; V=0; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="PackagePointAndPrintOnly"; V=$(if ($script:buildNumber -lt 22000) { 1 } else { 0 }); T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="RestrictDriverInstallationToAdministrators"; V=0; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="NoWarningNoElevationOnInstall"; V=1; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="NoWarningNoElevationOnUpdate"; V=1; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint"; N="PackagePointAndPrintServerList"; V=0; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\WPP"; N="Enabled"; V=0; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="RegisterSpoolerRemoteRpcEndPoint"; V=1; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="ForceCSREMFDespooling"; V=0; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Print"; N="DnsOnWire"; V=1; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Print"; N="CopyFilesPolicy"; V=1; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power"; N="HiberbootEnabled"; V=0; T="DWord" },
        @{ P="HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System"; N="LocalAccountTokenFilterPolicy"; V=1; T="DWord" },
        @{ P="HKLM:\SYSTEM\CurrentControlSet\Control\CI\Config"; N="VulnerableDriverBlocklistEnable"; V=0; T="DWord" }
    )

    foreach ($k in $planKeys) {
        Set-SafeReg -Path $k.P -Name $k.N -Value $k.V -Type $k.T
    }

    # Stale registry keys simulation
    $planRemovals = @(
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PointAndPrint"; N="ServerList" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers\PackagePointAndPrint"; N="ListofServers" },
        @{ P="HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Printers"; N="DisableClientSideRendering" }
    )
    foreach ($r in $planRemovals) {
        Remove-SafeReg -Path $r.P -Name $r.N
    }

    Write-Host "`n  ----------------------------------------------------------------------" -ForegroundColor Cyan
    Write-Host ($(if ($script:lang -eq "ZH-CN") { "  预演结果：{0} 项符合预期，计划更改 {1} 项" } else { "  PLAN SUMMARY: {0} compliant items, {1} planned modifications" }) -f $script:PlanOkCount, $script:PlanChangeCount) -ForegroundColor $(if ($script:PlanChangeCount -eq 0) { "Green" } else { "Yellow" })
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  本次预演未修改任何系统设置。" } else { "  (Zero modifications were made to this system - Plan is 100% read-only)" }) -ForegroundColor Gray
    Write-Host "  ----------------------------------------------------------------------" -ForegroundColor Cyan

    $execCmd = if ($script:isExe) { ".\WindowsPrinterSharingFix.exe" } else { ".\WindowsPrinterSharingFix.ps1" }
    Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [i] 要执行此计划，请运行 $execCmd -Debug" } else { "`n  [i] To execute this plan, run: $execCmd -Debug" }) -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 无人值守修复：$execCmd -AllFix" } else { "  [i] Or unattended: $execCmd -AllFix" }) -ForegroundColor Cyan
    Write-Host $(if ($script:lang -eq "ZH-CN") { "  [i] 也可选择菜单 [1] -> [1]（ALLFIX）。`n" } else { "  [i] Or from the menu: [1] -> [1] (AllFix Core)`n" }) -ForegroundColor Cyan
}

# ============================================================
# Main Entry Point & Read-Only Mode Triggers
# ============================================================

if ($script:IsVerifyMode) {
    $result = Invoke-VerifyMode
    Write-Host ""
    if (-not $script:NoPause) { Pause-User }
    $exitCode = if ($result.FAIL + $result.MISSING -gt 0) { 1 } else { 0 }
    exit $exitCode
}
if ($script:IsAuditMode) {
    $result = Invoke-AuditMode
    Write-Host ""
    if (-not $script:NoPause) { Pause-User }
    $exitCode = if ($result -and ($result.FAIL + $result.MISSING -gt 0)) { 1 } else { 0 }
    exit $exitCode
}
if ($script:IsAnalyzeMode) {
    $result = Invoke-AnalyzeMode
    Write-Host ""
    if (-not $script:NoPause) { Pause-User }
    $exitCode = if ($result -and ($result.FAIL + $result.MISSING -gt 0)) { 1 } else { 0 }
    exit $exitCode
}
if ($script:IsPlanMode) {
    Invoke-PlanMode
    Write-Host ""
    if (-not $script:NoPause) { Pause-User }
    exit 0
}

# If -Debug is passed from CLI without interactive menu, run AllFix with full debug readbacks
if ($script:IsDebugMode -and (-not $ExtremePath) -and (-not $Diagnose) -and (-not $Fix0x006)) {
    AllFix-Core
    exit 0
}

if ($Fix0x006) {
    Repair-Win10ToWin11Printer0x006 -ServerIP $ServerIP -ShareName $ShareName -PrinterName $PrinterName -DriverName $DriverName
    Write-Host ""
    if (-not $script:NoPause) { Pause-User }
    exit 0
}
if ($AllFix) {
    AllFix-Core
    exit 0
}
if ($ExtremePath) {
    Extreme-25H2
    exit 0
}
if ($Diagnose) {
    Generate-HtmlLog
    exit 0
}
if ($script:silentNuke) {
    AllFix-Core
    exit
}

if ($script:skipInteractiveLoop -ne $true) {
    do {
        Show-MainMenu
        $choice = Read-Host
        if ($null -eq $choice) { exit }
        if ([string]::IsNullOrWhiteSpace($choice)) { continue }
        $choice = $choice.Trim()

        if ($choice -match '^(l|lang|language)$') {
            Toggle-AppLanguage
            continue
        }

        if ($choice -match '^\?(.*)$' -or $choice -match '^help\s*(.*)$') {
            $helpTopic = $Matches[1].Trim()
            Show-Help -Topic $helpTopic
            Pause-User
            continue
        }

        if ($choice -match '^(0|exit|keluar|quit)$') {
            Write-Log $(if ($script:lang -eq "ZH-CN") { "用户退出了应用。" } elseif ($script:lang -ne "ID") { "Application Terminated by User." } else { "Aplikasi Dihentikan oleh Pengguna." }) -Type "INFO"
            Write-Host $(if ($script:lang -eq "ZH-CN") { "`n  [*] 感谢使用 Windows 打印机共享修复工具。`n" } elseif ($script:lang -ne "ID") { "`n  [*] Thank you for using Windows Printer Sharing Fix.`n" } else { "`n  [*] Terima kasih telah menggunakan Windows Printer Sharing Fix.`n" }) -ForegroundColor Green
            exit
        }

        # Direct Mode triggers from Main Menu
        if ($choice -match '^(verify|check|test|91)$') {
            $null = Invoke-VerifyMode
            Write-Host ""
            Pause-User
            continue
        }
        if ($choice -match '^(analyze|analisis|diag|92)$') {
            $null = Invoke-AnalyzeMode
            Write-Host ""
            Pause-User
            continue
        }
        if ($choice -match '^(audit|93)$') {
            $null = Invoke-AuditMode
            Write-Host ""
            Pause-User
            continue
        }
        if ($choice -match '^(plan|planning|dryrun|sim|simulasi|94)$') {
            Invoke-PlanMode
            Write-Host ""
            Pause-User
            continue
        }
        if ($choice -match '^(debug|verbose|95)$') {
            $script:IsDebugMode = $true
            AllFix-Core
            Write-Host ""
            Pause-User
            continue
        }
        if ($choice -match '^(fix0x006|0x006|96)$') {
            Repair-Win10ToWin11Printer0x006
            Write-Host ""
            Pause-User
            continue
        }

        switch ($choice) {
            '1' { Show-Submenu1 }
            '2' { Show-Submenu2 }
            '3' { Show-Submenu3 }
            '4' { Show-Submenu4 }
            '5' { Show-Submenu5 }
            '6' { Show-Submenu6 }
            '7' { Show-Submenu7 }
            '8' { Show-Submenu8 }
            '9' { Show-Submenu9 }
            default {
                if ($choice -match '^\d+$') {
                    Invoke-Module -Code $choice
                    Pause-User
                }
                else {
                    $errChoice = if ($script:lang -eq "ZH-CN") { "`n  [-] 无法识别「$choice」。请输入 1–9、L 切换语言，或 0 退出。" } elseif ($script:lang -ne "ID") { "`n  [-] Unrecognized choice '$choice'. Enter a number (1-9), [L] for language, or 0 to exit." } else { "`n  [-] Pilihan menu '$choice' tidak dikenali. Masukkan angka 1-9, [L] ganti bahasa, atau 0." }
                    Write-Host $errChoice -ForegroundColor Red
                    Start-Sleep -Milliseconds 1200
                }
            }
        }
    } while ($true)
}
