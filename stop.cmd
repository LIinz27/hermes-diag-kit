@echo off
rem ===========================================================================
rem  Hermes Pocket - stop.cmd
rem  Removes every trace the kit left: Tailscale (logout + uninstall), the
rem  Hermes key from administrators_authorized_keys, sshd (stop + Disabled),
rem  firewall rule.
rem  Run: right-click stop.cmd -> "Run as administrator".
rem  Optional: stop.cmd /removeopenssh  -> also removes the OpenSSH.Server
rem  capability.
rem  Safe to repeat (idempotent).
rem ===========================================================================
setlocal EnableExtensions

net session >nul 2>&1
if errorlevel 1 (
  echo.
  echo [FAIL] stop.cmd must be run as Administrator.
  echo Right-click stop.cmd -^> "Run as administrator", then try again.
  echo.
  exit /b 1
)

set "HP_SELF=%~f0"
set "HP_ROOT=%~dp0"
set "HP_REMOVE_OPENSSH=0"
if /i "%~1"=="/removeopenssh" set "HP_REMOVE_OPENSSH=1"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$l=[IO.File]::ReadAllLines($env:HP_SELF); $m=[Array]::IndexOf($l,'#__HP_PS__'); if($m -lt 0){ Write-Host 'PowerShell block not found in stop.cmd'; exit 9 }; $global:HP_EXIT=0; & ([scriptblock]::Create((($l[($m+1)..($l.Count-1)]) -join [Environment]::NewLine))); exit $global:HP_EXIT"
set "HP_RC=%ERRORLEVEL%"
exit /b %HP_RC%

#__HP_PS__
# ---------------------------------------------------------------------------
# Hermes Pocket - PowerShell part of stop.cmd
# ---------------------------------------------------------------------------
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$Root = $env:HP_ROOT
if (-not $Root) { $Root = (Get-Location).Path + '\' }
$LogDir = Join-Path $Root 'logs'
if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$LogPath = Join-Path $LogDir ("stop-$Stamp.log")
$RuleName = 'Hermes Pocket SSH'
$CapName = 'OpenSSH.Server~~~~0.0.1.0'
$script:Failed = $false

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '[{0}] {1,-5} {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    Write-Host $line
    Add-Content -LiteralPath $LogPath -Value $line -Encoding Ascii
}
function Fail {
    param([string]$Message)
    $script:Failed = $true
    Write-Log $Message 'ERROR'
}
function Invoke-Exe {
    param([string]$Exe, [string[]]$Arguments = @(), [switch]$Quiet)
    $lines = & $Exe @Arguments 2>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" }
    }
    $rc = $LASTEXITCODE
    $text = ((@($lines) -join ' ') -replace '\s+', ' ').Trim()
    if (-not $Quiet) {
        Write-Log ("{0} {1} -> exit {2} {3}" -f (Split-Path -Leaf $Exe), ($Arguments -join ' '), $rc, $text)
    }
    return @{ ExitCode = $rc; Text = $text }
}
function Get-TailscaleExe {
    $dirs = @()
    if ($env:ProgramFiles) { $dirs += (Join-Path $env:ProgramFiles 'Tailscale') }
    if (${env:ProgramFiles(x86)}) { $dirs += (Join-Path ${env:ProgramFiles(x86)} 'Tailscale') }
    foreach ($d in $dirs) {
        $c = Join-Path $d 'tailscale.exe'
        if (Test-Path -LiteralPath $c) { return $c }
    }
    return $null
}

Write-Log ("Hermes Pocket stop. PC={0} Root={1}" -f $env:COMPUTERNAME, $Root)

# --- 1. tailscale logout ------------------------------------------------------
$tsExe = Get-TailscaleExe
if ($tsExe) {
    $r = Invoke-Exe $tsExe @('logout')
    if ($r.ExitCode -ne 0) { Write-Log ("tailscale logout exit {0} (maybe already logged out) - continue" -f $r.ExitCode) 'WARN' }
} else {
    Write-Log 'tailscale.exe not found (Tailscale not installed / already uninstalled) - logout skipped'
}

# --- 2. Silent Tailscale uninstall -------------------------------------------
$prodCode = $null
$uninstallRoots = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
foreach ($p in $uninstallRoots) {
    $hit = Get-ItemProperty -Path $p -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'Tailscale*' } | Select-Object -First 1
    if ($hit) { $prodCode = $hit.PSChildName; break }
}
if ($prodCode -and $prodCode -notlike '{*') {
    Write-Log ("Tailscale found in the registry under key {0} (not an MSI ProductCode) - trying tailscale-setup.msi instead" -f $prodCode) 'WARN'
    $prodCode = $null
}
if ($prodCode) {
    Write-Log ("Removing Tailscale (msiexec /x {0} /qn) ..." -f $prodCode)
    $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/x', $prodCode, '/qn', '/norestart') -Wait -PassThru
    Write-Log ("msiexec /x finished: exit={0}" -f $p.ExitCode)
    if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010 -and $p.ExitCode -ne 1605) { Fail ("Tailscale uninstall failed (msiexec exit={0})" -f $p.ExitCode) }
} else {
    $msi = Join-Path $Root 'tailscale-setup.msi'
    if ($tsExe -and (Test-Path -LiteralPath $msi)) {
        Write-Log 'MSI ProductCode not found - uninstalling through tailscale-setup.msi on the stick'
        $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/x', ('"' + $msi + '"'), '/qn', '/norestart') -Wait -PassThru
        Write-Log ("msiexec /x msi finished: exit={0}" -f $p.ExitCode)
        if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010 -and $p.ExitCode -ne 1605) { Fail ("Tailscale uninstall through the msi failed (exit={0})" -f $p.ExitCode) }
    } else {
        Write-Log 'Tailscale not in the registry (nothing to uninstall)'
    }
}
$tsGone = $false
for ($i = 0; $i -lt 15; $i++) {
    if (-not (Get-Service -Name Tailscale -ErrorAction SilentlyContinue)) { $tsGone = $true; break }
    Start-Sleep -Seconds 2
}
if ($tsGone) { Write-Log 'Tailscale service is gone' } else { Fail 'Tailscale service still present 30 seconds after uninstall' }
$tsAdapter = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceDescription -match 'Tailscale' })
Write-Log ("Tailscale adapters left: {0}" -f $tsAdapter.Count)
if ($tsAdapter.Count -gt 0) { Write-Log 'Tailscale adapter still registered - check Device Manager' 'WARN' }

# --- 3. Remove the hermes_pocket key line from administrators_authorized_keys -
$adminKeys = Join-Path (Join-Path $env:ProgramData 'ssh') 'administrators_authorized_keys'
if (-not (Test-Path -LiteralPath $adminKeys)) {
    Write-Log 'administrators_authorized_keys not present (skipped)'
} else {
    $blob = ''
    $pubPath = Join-Path $Root 'hermes_pocket.pub'
    if (Test-Path -LiteralPath $pubPath) {
        $pub = (Get-Content -LiteralPath $pubPath -Raw)
        if ($pub) { $pub = $pub.Trim([char[]](0xFEFF, 0x20, 0x09, 0x0D, 0x0A)) }
        $f = @($pub -split '\s+' | Where-Object { $_ })
        if ($f.Count -ge 2) { $blob = $f[1] }
    }
    $kept = @()
    $removed = 0
    foreach ($line in @(Get-Content -LiteralPath $adminKeys)) {
        $t = $line.Trim()
        if (-not $t) { continue }
        $f = @($t -split '\s+')
        $isOurs = $false
        if ($f.Count -ge 2 -and $blob -and $f[1] -eq $blob) { $isOurs = $true }
        elseif ($f.Count -ge 3 -and $f[$f.Count - 1] -eq 'hermes-pocket') { $isOurs = $true }
        if ($isOurs) { $removed++; continue }
        $kept += $line
    }
    if ($removed -eq 0) {
        Write-Log 'administrators_authorized_keys: no hermes-pocket key line found (unchanged)'
    } elseif ($kept.Count -eq 0) {
        Remove-Item -LiteralPath $adminKeys -Force -ErrorAction SilentlyContinue
        Write-Log ("hermes-pocket key line removed ({0}); file was empty -> file deleted" -f $removed)
    } else {
        Set-Content -LiteralPath $adminKeys -Value $kept -Encoding Ascii
        Write-Log ("hermes-pocket key line removed ({0}); {1} lines left" -f $removed, $kept.Count)
    }
}

# --- 4. sshd: stop + StartupType Disabled ------------------------------------
$sshdSvc = Get-Service -Name sshd -ErrorAction SilentlyContinue
if ($sshdSvc) {
    $sshdSvc.Refresh()
    if ($sshdSvc.Status -eq 'Running') {
        try { Stop-Service -Name sshd -Force -ErrorAction Stop; Write-Log 'sshd: stopped' }
        catch { Fail ("Stop-Service sshd failed: " + $_.Exception.Message) }
    } else {
        Write-Log ("sshd: already stopped (status {0})" -f $sshdSvc.Status)
    }
    try { Set-Service -Name sshd -StartupType Disabled -ErrorAction Stop; Write-Log 'sshd: StartupType = Disabled' }
    catch { Fail ("Set-Service sshd Disabled failed: " + $_.Exception.Message) }
    $r = Invoke-Exe 'sc.exe' @('query', 'sshd') -Quiet
    Write-Log ("sc query sshd : {0}" -f $r.Text)
    $r = Invoke-Exe 'sc.exe' @('qc', 'sshd') -Quiet
    Write-Log ("sc qc sshd    : {0}" -f $r.Text)
} else {
    Write-Log 'sshd service not present (skipped)'
}

# --- 5. Remove the firewall rule "Hermes Pocket SSH" -------------------------
$rule = @(Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue)
if ($rule.Count -gt 0) {
    $rule | Remove-NetFirewallRule -ErrorAction SilentlyContinue
    Write-Log ("Firewall rule '{0}' removed ({1} rule)" -f $RuleName, $rule.Count)
} else {
    Write-Log ("Firewall rule '{0}' not present (skipped)" -f $RuleName)
}
if (@(Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue).Count -eq 0) {
    Write-Log 'Verified: firewall rule Hermes Pocket SSH is gone'
} else { Fail 'Firewall rule Hermes Pocket SSH still present after removal' }

# --- 6. Restore built-in OpenSSH rules that start.cmd disabled ---------------
$statePath = Join-Path $Root 'state.json'
if (Test-Path -LiteralPath $statePath) {
    $st = $null
    try { $st = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json } catch { Write-Log 'state.json unreadable (skipped)' 'WARN' }
    if ($st) {
        foreach ($n in @($st.blockedBuiltinRules)) {
            if (-not $n) { continue }
            if (Get-NetFirewallRule -Name $n -ErrorAction SilentlyContinue) {
                try { Enable-NetFirewallRule -Name $n -ErrorAction Stop; Write-Log ("Built-in rule '{0}' re-enabled" -f $n) }
                catch { Fail ("Failed to re-enable built-in rule '{0}': {1}" -f $n, $_.Exception.Message) }
            } else { Write-Log ("Built-in rule '{0}' no longer exists" -f $n) }
        }
    }
    Remove-Item -LiteralPath $statePath -Force -ErrorAction SilentlyContinue
    Write-Log 'state.json deleted'
} else {
    Write-Log 'state.json not present (no built-in rules to restore)'
}

# --- 7. Optional: remove the OpenSSH.Server capability -----------------------
if ($env:HP_REMOVE_OPENSSH -eq '1') {
    $r = Invoke-Exe 'dism.exe' @('/Online', '/Remove-Capability', "/CapabilityName:$CapName", '/NoRestart')
    if ($r.ExitCode -ne 0 -and $r.ExitCode -ne 3010) { Write-Log ("dism Remove-Capability exit {0} (maybe not installed)" -f $r.ExitCode) 'WARN' }
} else {
    Write-Log 'OpenSSH.Server capability left installed (sshd service Disabled). Use "stop.cmd /removeopenssh" to remove it.'
}

# --- 8. Summary ---------------------------------------------------------------
Write-Log '--- SUMMARY ---'
$svcSshd = Get-Service -Name sshd -ErrorAction SilentlyContinue
if ($svcSshd) { $d = $svcSshd.StartType; if (-not $d) { $d = '?' }; Write-Log ("sshd: status={0} startup={1}" -f $svcSshd.Status, $d) } else { Write-Log 'sshd: service not present' }
Write-Log ("firewall rule Hermes Pocket SSH: {0}" -f $(if (@(Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue).Count -eq 0) { 'not present' } else { 'STILL PRESENT' }))
Write-Log ("administrators_authorized_keys: {0}" -f $(if (Test-Path -LiteralPath $adminKeys) { 'present' } else { 'not present' }))
Write-Log ("log: " + $LogPath)

Write-Host ''
if ($script:Failed) {
    Write-Host 'RESULT: SOME STEPS FAILED. See the [ERROR] lines above and the log:' $LogPath
    $global:HP_EXIT = 1
} else {
    Write-Host 'RESULT: DONE. Hermes access and Tailscale have been removed from this PC.'
    Write-Host ("  Log : {0}" -f $LogPath)
    $global:HP_EXIT = 0
}
