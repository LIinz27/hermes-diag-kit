<#
  Hermes Pocket - collect.ps1  (READ-ONLY: gathers diagnostic evidence)

  How to run from the stick:
      powershell -NoProfile -ExecutionPolicy Bypass -File .\collect.ps1
  (right-click -> Run with PowerShell, or run it from cmd as Administrator
   so that powercfg /energy and dism are filled in too)

  Output : hermes-collect-<pc-name>-<date>.zip next to this script (on the stick).
  Time   : about 3-10 minutes (powercfg /energy 60 s, dism /ScanHealth 5-15 min).

  This script DOES NOT change the system: no sfc /scannow, no chkdsk, no
  dism /RestoreHealth. All temporary files are written to the stick folder and
  cleaned up after the ZIP is built.
#>

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$Root = $PSScriptRoot
if (-not $Root) { $Root = Split-Path -Parent $MyInvocation.MyCommand.Path }
$Pc = $env:COMPUTERNAME
$DateTag = Get-Date -Format 'yyyyMMdd'
$Tag = "$Pc-$DateTag"
$Work = Join-Path $Root ("_collect-$Tag")
$LogPath = Join-Path $Work '_collect.log'

if (Test-Path -LiteralPath $Work) { Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Path $Work -Force | Out-Null
Push-Location -LiteralPath $Work

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '[{0}] {1,-5} {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    Write-Host $line
    Add-Content -LiteralPath $LogPath -Value $line -Encoding Ascii
}
function Save-Text {
    param([string]$FileName, [string]$Text)
    if ($null -eq $Text) { $Text = '' }
    $Text = $Text -replace "`0", ''
    Set-Content -LiteralPath (Join-Path $Work $FileName) -Value $Text -Encoding UTF8
}
function Invoke-Exe {
    # run a system exe, capture stdout+stderr, record the exit code
    param([string]$Exe, [string[]]$Arguments = @(), [string]$Label = '')
    if (-not $Label) { $Label = Split-Path -Leaf $Exe }
    Write-Log ("{0} {1} ..." -f $Label, ($Arguments -join ' '))
    $lines = & $Exe @Arguments 2>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" }
    }
    $rc = $LASTEXITCODE
    $text = (@($lines) -join "`r`n")
    Write-Log ("{0} {1} -> exit {2} ({3} lines)" -f $Label, ($Arguments -join ' '), $rc, @($lines).Count)
    return @{ ExitCode = $rc; Text = $text }
}

Write-Log ("Hermes Pocket collect start. PC={0} Root={1}" -f $Pc, $Root)
$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Write-Log ("Running as Administrator: {0}" -f $IsAdmin)
if (-not $IsAdmin) {
    Write-Log 'Not Administrator: battery/energy reports and dism may fail or be empty. Use "Run as administrator" for complete results.' 'WARN'
}

# --- 1. System -----------------------------------------------------------------
$r = Invoke-Exe 'systeminfo.exe' @()
Save-Text 'systeminfo.txt' $r.Text

# --- 2. Network ----------------------------------------------------------------
$net = @()
$net += '# Get-NetAdapter'
$net += (Get-NetAdapter -ErrorAction SilentlyContinue | Format-Table -AutoSize Name,InterfaceDescription,Status,LinkSpeed,MacAddress,ifIndex | Out-String -Width 300)
$net += '# Get-NetAdapter (detail)'
$net += (Get-NetAdapter -ErrorAction SilentlyContinue | Select-Object Name,InterfaceDescription,ifIndex,Status,MacAddress,LinkSpeed,MediaType,PhysicalMediaType,DriverProvider,DriverVersion,DriverDate | Format-List | Out-String -Width 300)
Save-Text 'net-adapter.txt' ($net -join "`r`n")

$r = Invoke-Exe 'ipconfig.exe' @('/all')
Save-Text 'ipconfig-all.txt' $r.Text

Save-Text 'net-ipconfiguration.txt' ((Get-NetIPConfiguration -Detailed -ErrorAction SilentlyContinue | Out-String -Width 400))

Save-Text 'firewall-profiles.txt' ((Get-NetFirewallProfile -ErrorAction SilentlyContinue | Select-Object Name,Enabled,DefaultInboundAction,DefaultOutboundAction,AllowInboundRules,AllowLocalFirewallRules,LogFileName,LogMaxSizeKilobytes | Format-List | Out-String -Width 300))

# --- 3. Disk and storage -------------------------------------------------------
$disk = @()
$disk += '# Get-PhysicalDisk'
$disk += (Get-PhysicalDisk -ErrorAction SilentlyContinue | Select-Object DeviceId,FriendlyName,Model,SerialNumber,MediaType,BusType,FirmwareVersion,@{n='SizeGB';e={[math]::Round($_.Size/1GB,1)}},HealthStatus,OperationalStatus,Usage | Format-Table -AutoSize | Out-String -Width 300)
$disk += '# Get-PhysicalDisk | Get-StorageReliabilityCounter'
foreach ($pd in @(Get-PhysicalDisk -ErrorAction SilentlyContinue)) {
    $disk += ("## {0} (DeviceId {1})" -f $pd.FriendlyName, $pd.DeviceId)
    try {
        $disk += ($pd | Get-StorageReliabilityCounter -ErrorAction Stop | Select-Object DeviceId,Temperature,TemperatureMax,Wear,ReadErrorsTotal,ReadErrorsUncorrected,WriteErrorsTotal,WriteErrorsUncorrected,PowerOnHours,StartStopCycleCount,LoadUnloadCycleCount | Format-List | Out-String -Width 300)
    } catch { $disk += ("counter failed: " + $_.Exception.Message) }
}
$disk += '# Get-Disk'
$disk += (Get-Disk -ErrorAction SilentlyContinue | Select-Object Number,FriendlyName,Model,SerialNumber,@{n='SizeGB';e={[math]::Round($_.Size/1GB,1)}},PartitionStyle,HealthStatus,OperationalStatus,BusType,IsBoot,IsSystem | Format-Table -AutoSize | Out-String -Width 300)
$disk += '# Get-Volume'
$disk += (Get-Volume -ErrorAction SilentlyContinue | Select-Object DriveLetter,FileSystemLabel,FileSystem,DriveType,HealthStatus,OperationalStatus,@{n='SizeGB';e={[math]::Round($_.Size/1GB,2)}},@{n='FreeGB';e={[math]::Round($_.SizeRemaining/1GB,2)}} | Format-Table -AutoSize | Out-String -Width 300)
Save-Text 'disk-storage.txt' ($disk -join "`r`n")

# --- 4. Power reports ----------------------------------------------------------
$br = Join-Path $Work 'battery-report.html'
$r = Invoke-Exe 'powercfg.exe' @('/batteryreport', '/output', $br)
if (-not (Test-Path -LiteralPath $br)) { Write-Log 'powercfg /batteryreport produced no file (maybe a desktop PC without a battery)' 'WARN' }

$er = Join-Path $Work 'energy-report.html'
Write-Log 'powercfg /energy for 60 seconds (please wait) ...'
$r = Invoke-Exe 'powercfg.exe' @('/energy', '/output', $er, '/duration', '60')
if (-not (Test-Path -LiteralPath $er)) { Write-Log 'powercfg /energy produced no file' 'WARN' }

# --- 5. Event logs -------------------------------------------------------------
function Export-Events {
    param([string]$LogName, [string]$FileName, [int]$Days = 3, [int]$Max = 5000)
    $start = (Get-Date).AddDays(-$Days)
    $ev = @()
    try { $ev = @(Get-WinEvent -FilterHashtable @{ LogName = $LogName; StartTime = $start; Level = 1, 2, 3 } -MaxEvents $Max -ErrorAction Stop) }
    catch { Write-Log ("Get-WinEvent {0} (Level 1-3, {1} days): {2}" -f $LogName, $Days, $_.Exception.Message) }
    if ($ev.Count -eq 0) {
        Save-Text $FileName ("No Level 1-3 events in the last {0} days in log {1}." -f $Days, $LogName)
        Write-Log ("{0}: 0 events" -f $FileName)
        return
    }
    $rows = $ev | Select-Object @{n='TimeCreated';e={$_.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss')}}, Id, LevelDisplayName, ProviderName, @{n='Message';e={ if ($_.Message) { ($_.Message -replace '\s+', ' ').Trim() } else { '' } }}
    $rows | Export-Csv -LiteralPath (Join-Path $Work $FileName) -NoTypeInformation -Encoding UTF8
    Write-Log ("{0}: {1} events" -f $FileName, $ev.Count)
    if ($ev.Count -ge $Max) { Write-Log ("{0} capped at the newest {1} events" -f $FileName, $Max) 'WARN' }
}
Export-Events -LogName 'System' -FileName 'event-system-3days.csv'
Export-Events -LogName 'Application' -FileName 'event-application-3days.csv'

$whea = @()
try { $whea = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger' } -MaxEvents 200 -ErrorAction Stop) }
catch { Write-Log ("Get-WinEvent WHEA-Logger: " + $_.Exception.Message) }
if ($whea.Count -eq 0) {
    Save-Text 'whea-logger.txt' 'No Microsoft-Windows-WHEA-Logger events in the System log.'
} else {
    $txt = $whea | ForEach-Object { "[{0}] Id={1} Level={2}`r`n{3}`r`n" -f $_.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'), $_.Id, $_.LevelDisplayName, $_.Message }
    Save-Text 'whea-logger.txt' ($txt -join "`r`n")
}
Write-Log ("WHEA-Logger: {0} events" -f $whea.Count)

$dump = @()
$mdDir = Join-Path $env:SystemRoot 'Minidump'
if (Test-Path -LiteralPath $mdDir) {
    $files = @(Get-ChildItem -LiteralPath $mdDir -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    $dump += ("Folder {0}: {1} files" -f $mdDir, $files.Count)
    foreach ($f in $files) { $dump += ("{0}  {1,12} B  {2}" -f $f.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'), $f.Length, $f.Name) }
} else { $dump += ("Folder {0} does not exist (no minidumps)" -f $mdDir) }
$memDmp = Join-Path $env:SystemRoot 'MEMORY.DMP'
if (Test-Path -LiteralPath $memDmp) {
    $fi = Get-Item -LiteralPath $memDmp
    $dump += ("MEMORY.DMP present: {0} B, {1}" -f $fi.Length, $fi.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss'))
} else { $dump += 'MEMORY.DMP not present' }
Save-Text 'minidump.txt' ($dump -join "`r`n")

# --- 6. Drivers, hotfixes, installed programs, startup -------------------------
Save-Text 'drivers.txt' ((Get-CimInstance Win32_PnPSignedDriver -ErrorAction SilentlyContinue | Select-Object DeviceName,DeviceClass,Manufacturer,DriverVersion,DriverDate,DriverProviderName,InfName | Sort-Object DeviceClass,DeviceName | Format-Table -AutoSize | Out-String -Width 400))

Save-Text 'hotfix.txt' ((Get-HotFix -ErrorAction SilentlyContinue | Select-Object HotFixID,Description,InstalledOn,InstalledBy | Sort-Object InstalledOn | Format-Table -AutoSize | Out-String -Width 250))

$apps = @()
foreach ($p in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
    $view = '64'
    if ($p -like '*WOW6432Node*') { $view = '32' }
    $apps += @(Get-ItemProperty -Path $p -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName } | ForEach-Object {
        [pscustomobject]@{ Name = $_.DisplayName; Version = $_.DisplayVersion; Publisher = $_.Publisher; InstallDate = $_.InstallDate; View = $view }
    })
}
if ($apps.Count -eq 0) { Save-Text 'programs-installed.txt' 'Uninstall registry empty / unreadable.' }
else {
    $apps | Sort-Object Name | Export-Csv -LiteralPath (Join-Path $Work 'programs-installed.csv') -NoTypeInformation -Encoding UTF8
    Write-Log ("programs-installed.csv: {0} entries" -f $apps.Count)
}

$startup = @(Get-CimInstance Win32_StartupCommand -ErrorAction SilentlyContinue | Select-Object Name,Command,Location,User)
if ($startup.Count -eq 0) { Save-Text 'startup-commands.txt' 'Win32_StartupCommand empty / unreadable.' }
else { $startup | Export-Csv -LiteralPath (Join-Path $Work 'startup-commands.csv') -NoTypeInformation -Encoding UTF8; Write-Log ("startup-commands.csv: {0} entries" -f $startup.Count) }

# --- 7. Windows component health checks (read-only) ----------------------------
Write-Log 'dism /Cleanup-Image /CheckHealth ...'
$r = Invoke-Exe 'dism.exe' @('/Online', '/Cleanup-Image', '/CheckHealth')
Save-Text 'dism-checkhealth.txt' $r.Text

Write-Log 'dism /Cleanup-Image /ScanHealth (may take 5-15 minutes, please wait) ...'
$r = Invoke-Exe 'dism.exe' @('/Online', '/Cleanup-Image', '/ScanHealth')
Save-Text 'dism-scanhealth.txt' $r.Text

Write-Log 'sfc /verifyonly (a few minutes) ...'
$r = Invoke-Exe 'sfc.exe' @('/verifyonly')
Save-Text 'sfc-verifyonly.txt' $r.Text

# --- 8. Pack into a ZIP on the stick folder ------------------------------------
Pop-Location
$zip = Join-Path $Root ("hermes-collect-$Tag.zip")
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue }
Write-Log '--- FILE LIST ---'
$bundle = @(Get-ChildItem -LiteralPath $Work -File | Sort-Object Name)
foreach ($f in $bundle) { Write-Log ("  {0,12}  {1}" -f $f.Length, $f.Name) }

$ok = $false
try {
    Compress-Archive -Path (Join-Path $Work '*') -DestinationPath $zip -Force -ErrorAction Stop
    $ok = $true
} catch {
    Write-Log ("Compress-Archive failed: " + $_.Exception.Message) 'ERROR'
}
if ($ok -and (Test-Path -LiteralPath $zip)) {
    $zi = Get-Item -LiteralPath $zip
    Write-Log ("ZIP created: {0} ({1} files, {2} MB)" -f $zip, $bundle.Count, [math]::Round($zi.Length / 1MB, 2))
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host ''
    Write-Host ("DONE: {0}" -f $zip)
    Write-Host ("  Hand this ZIP file to Hermes. File count: {0}" -f $bundle.Count)
    exit 0
} else {
    Write-Host ''
    Write-Host ("FAILED to create the ZIP. Raw files are still in: {0}" -f $Work)
    exit 1
}
