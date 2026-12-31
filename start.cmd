@echo off
rem ===========================================================================
rem  Hermes Pocket - start.cmd
rem  Opens temporary SSH access to this PC through Tailscale (Windows 10/11).
rem  Run: right-click start.cmd -> "Run as administrator".
rem  Safe to repeat (idempotent). No secret keys in this script.
rem ===========================================================================
setlocal EnableExtensions

net session >nul 2>&1
if errorlevel 1 (
  echo.
  echo [FAIL] start.cmd must be run as Administrator.
  echo Right-click start.cmd -^> "Run as administrator", then try again.
  echo.
  exit /b 1
)

set "HP_SELF=%~f0"
set "HP_ROOT=%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "$l=[IO.File]::ReadAllLines($env:HP_SELF); $m=[Array]::IndexOf($l,'#__HP_PS__'); if($m -lt 0){ Write-Host 'PowerShell block not found in start.cmd'; exit 9 }; $global:HP_EXIT=0; & ([scriptblock]::Create((($l[($m+1)..($l.Count-1)]) -join [Environment]::NewLine))); exit $global:HP_EXIT"
set "HP_RC=%ERRORLEVEL%"
exit /b %HP_RC%

#__HP_PS__
# ---------------------------------------------------------------------------
# Hermes Pocket - PowerShell part of start.cmd
# ---------------------------------------------------------------------------
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'

$Root = $env:HP_ROOT
if (-not $Root) { $Root = (Get-Location).Path + '\' }
$LogDir = Join-Path $Root 'logs'
if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$LogPath = Join-Path $LogDir ("start-$Stamp.log")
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

Write-Log ("Hermes Pocket start. PC={0} Root={1}" -f $env:COMPUTERNAME, $Root)

# --- 1. OpenSSH Server via dism (0x800f0805 = already installed -> continue) --
$r = Invoke-Exe 'dism.exe' @('/Online', '/Add-Capability', "/CapabilityName:$CapName", '/NoRestart')
$dismHex = '0x{0:X8}' -f [int]$r.ExitCode
if ($r.ExitCode -ne 0 -and $r.ExitCode -ne 3010) {
    if ($dismHex -eq '0x800F0805') {
        Write-Log "dism: capability OpenSSH.Server already present (0x800F0805) - continue" 'INFO'
    } else {
        Write-Log ("dism exit {0} ({1}) - checking whether the sshd service exists anyway" -f $r.ExitCode, $dismHex) 'WARN'
    }
}
$sshdSvc = Get-Service -Name sshd -ErrorAction SilentlyContinue
if (-not $sshdSvc) {
    Fail ("sshd service is missing after dism (exit={0} {1}). Check internet / Windows Update and try again." -f $r.ExitCode, $dismHex)
}

# --- 2. sshd service: StartupType Manual + start ------------------------------
if ($sshdSvc) {
    try {
        Set-Service -Name sshd -StartupType Manual -ErrorAction Stop
        Write-Log 'sshd: StartupType = Manual'
    } catch { Fail ("Set-Service sshd Manual failed: " + $_.Exception.Message) }
    $sshdSvc.Refresh()
    if ($sshdSvc.Status -eq 'Running') {
        Write-Log 'sshd: already running'
    } else {
        try { Start-Service -Name sshd -ErrorAction Stop; Write-Log 'sshd: started' }
        catch { Fail ("Start-Service sshd failed: " + $_.Exception.Message) }
    }
}

# --- 3. Firewall rule: TCP 22 only from the Tailscale subnet 100.64.0.0/10 ---
$old = @(Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue)
if ($old.Count -gt 0) { $old | Remove-NetFirewallRule -ErrorAction SilentlyContinue }
try {
    New-NetFirewallRule -DisplayName $RuleName -Description 'Hermes Pocket: SSH only from Tailscale' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 22 -RemoteAddress '100.64.0.0/10' -Profile Any -Enabled True -ErrorAction Stop | Out-Null
    Write-Log ("Firewall rule '{0}' created: TCP 22 from 100.64.0.0/10" -f $RuleName)
} catch { Fail ("Failed to create firewall rule: " + $_.Exception.Message) }

# --- 3b. Built-in OpenSSH-Server-In-TCP* rules allow port 22 from EVERY
#         address (which would leak past the restriction above). Disable them
#         temporarily; rule names go into state.json so stop.cmd restores them.
$blocked = @()
foreach ($fr in @(Get-NetFirewallRule -DisplayName 'OpenSSH-Server-In-TCP*' -ErrorAction SilentlyContinue)) {
    if ("$($fr.Enabled)" -eq 'True') {
        try {
            Disable-NetFirewallRule -Name $fr.Name -ErrorAction Stop
            $blocked += $fr.Name
            Write-Log ("Built-in rule '{0}' disabled temporarily" -f $fr.DisplayName)
        } catch { Fail ("Failed to disable built-in rule '{0}': {1}" -f $fr.DisplayName, $_.Exception.Message) }
    }
}
$statePath = Join-Path $Root 'state.json'
$prev = @()
if (Test-Path -LiteralPath $statePath) {
    try { $prev = @((Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json).blockedBuiltinRules | Where-Object { $_ }) } catch { $prev = @() }
}
$allBlocked = @(@($prev) + @($blocked) | Where-Object { $_ } | Select-Object -Unique)
if ($allBlocked.Count -gt 0) {
    $json = '{"pc":"' + $env:COMPUTERNAME + '","started":"' + (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss') + '","blockedBuiltinRules":[' + (($allBlocked | ForEach-Object { '"' + $_ + '"' }) -join ',') + ']}'
    Set-Content -LiteralPath $statePath -Value $json -Encoding Ascii
    Write-Log ("state.json written: blockedBuiltinRules={0}" -f ($allBlocked -join ','))
}

# --- 4. Tailscale: silent install from the stick if not present yet -----------
$tsExe = Get-TailscaleExe
if ($tsExe) {
    Write-Log ("Tailscale already installed: " + $tsExe)
} else {
    $msi = Join-Path $Root 'tailscale-setup.msi'
    if (-not (Test-Path -LiteralPath $msi)) {
        Fail ("tailscale-setup.msi is missing from the stick (" + $Root + ")")
    } else {
        Write-Log 'Installing Tailscale from tailscale-setup.msi (silent) ...'
        $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/i', ('"' + $msi + '"'), '/qn', '/norestart') -Wait -PassThru
        Write-Log ("msiexec /i finished: exit={0}" -f $p.ExitCode)
        if ($p.ExitCode -ne 0 -and $p.ExitCode -ne 3010) { Fail ("Tailscale install failed (msiexec exit={0})" -f $p.ExitCode) }
        $tsExe = Get-TailscaleExe
        if (-not $tsExe) { Fail 'tailscale.exe not found after installation' }
    }
}

# --- 5. Auth key from authkey.txt (its value is never written to the log) -----
$tsKey = ''
$keyPath = Join-Path $Root 'authkey.txt'
if (-not (Test-Path -LiteralPath $keyPath)) {
    Fail 'authkey.txt is missing from the stick'
} else {
    $tsKey = (Get-Content -LiteralPath $keyPath -Raw)
    if ($tsKey) { $tsKey = $tsKey.Trim([char[]](0xFEFF, 0x20, 0x09, 0x0D, 0x0A)) }
    if (-not $tsKey) { Fail 'authkey.txt is empty (paste a Tailscale auth key from the admin console)'; $tsKey = '' }
    elseif ($tsKey -notmatch '^tskey-[A-Za-z0-9_-]{12,}$') { Fail 'authkey.txt is not a valid Tailscale auth key (must start with tskey-)'; $tsKey = '' }
}

# --- 6. tailscale up (ephemeral auth key + tag:pocket are set in the admin
#        console, so this node is ephemeral automatically - no CLI flag) ------
$tsHostRaw = [string]$env:COMPUTERNAME
$tsHost = ('client-' + ($tsHostRaw -replace '[^A-Za-z0-9-]', '-')).ToLowerInvariant()
$tsHost = ($tsHost -replace '-{2,}', '-').Trim('-')
if ($tsHost.Length -gt 63) { $tsHost = $tsHost.Substring(0, 63).TrimEnd('-') }
if ($tsHost -notmatch '^[a-z0-9]([a-z0-9-]*[a-z0-9])?$') { $tsHost = 'client-pc' }
Write-Log ("hostname={0} (from {1})" -f $tsHost, $tsHostRaw)
$upOk = $false
if ($tsExe -and $tsKey) {
    Write-Log ("tailscale up --hostname={0} --unattended (auth key from authkey.txt)" -f $tsHost)
    $lines = & $tsExe up "--auth-key=$tsKey" "--hostname=$tsHost" '--unattended' '--timeout=90s' 2>&1 | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.Exception.Message } else { "$_" }
    }
    $upRc = $LASTEXITCODE
    $upText = ((@($lines) -join ' ') -replace '\s+', ' ').Trim()
    Write-Log ("tailscale up exit={0}: {1}" -f $upRc, $upText)
    if ($upRc -ne 0) { Fail ("tailscale up failed (exit={0})" -f $upRc) } else { $upOk = $true }
}
$tsKey = ''

# --- 7. Wait for the Tailscale IP + set the adapter network profile to Private -
$tsIp = ''
if ($tsExe -and $upOk) {
    for ($i = 0; $i -lt 20; $i++) {
        $tsIp = (((& $tsExe ip -4 2>$null) | Out-String).Trim())
        if ($tsIp) { break }
        Start-Sleep -Seconds 2
    }
    if (-not $tsIp) { Fail 'Tailscale adapter did not get an IPv4 address within 40 seconds' }
}
$profileOk = $false
$na = $null
if ($tsIp) {
    for ($i = 0; $i -lt 15; $i++) {
        $na = Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object { $_.InterfaceDescription -match 'Tailscale' } | Select-Object -First 1
        if ($na) {
            try {
                Set-NetConnectionProfile -InterfaceIndex $na.ifIndex -NetworkCategory Private -ErrorAction Stop
                $profileOk = $true
                break
            } catch { Start-Sleep -Seconds 2 }
        } else { Start-Sleep -Seconds 2 }
    }
    if ($profileOk) { Write-Log ("Tailscale adapter network profile (ifIndex {0}) = Private" -f $na.ifIndex) }
    else { Fail 'Failed to set the Tailscale adapter network profile to Private' }
}

# --- 8. Public key hermes_pocket -> administrators_authorized_keys ------------
$pubPath = Join-Path $Root 'hermes_pocket.pub'
$adminDir = Join-Path $env:ProgramData 'ssh'
$adminKeys = Join-Path $adminDir 'administrators_authorized_keys'
if (-not (Test-Path -LiteralPath $pubPath)) {
    Fail 'hermes_pocket.pub is missing from the stick'
} else {
    $pub = (Get-Content -LiteralPath $pubPath -Raw)
    if ($pub) { $pub = $pub.Trim([char[]](0xFEFF, 0x20, 0x09, 0x0D, 0x0A)) }
    $parts = @($pub -split '\s+' | Where-Object { $_ })
    if ($pub -match 'PRIVATE KEY') { Fail 'hermes_pocket.pub contains a PRIVATE key - the kit must never carry one'; $pub = '' }
    elseif ($parts.Count -lt 2 -or $parts[0] -notmatch '^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521))$') {
        Fail 'hermes_pocket.pub is not a valid OpenSSH public key line'
        $pub = ''
    }
    if ($pub) {
        if (-not (Test-Path -LiteralPath $adminDir)) { New-Item -ItemType Directory -Path $adminDir -Force | Out-Null }
        $blob = $parts[1]
        $kept = @()
        if (Test-Path -LiteralPath $adminKeys) {
            foreach ($line in @(Get-Content -LiteralPath $adminKeys)) {
                $t = $line.Trim()
                if (-not $t) { continue }
                $f = @($t -split '\s+')
                if ($f.Count -ge 2 -and $f[1] -eq $blob) { continue }
                $kept += $line
            }
        }
        $kept += $pub
        Set-Content -LiteralPath $adminKeys -Value $kept -Encoding Ascii
        $r = Invoke-Exe 'icacls.exe' @($adminKeys, '/inheritance:r', '/grant', '*S-1-5-32-544:F', '/grant', '*S-1-5-18:F')
        if ($r.ExitCode -ne 0) { Fail ("icacls administrators_authorized_keys failed (exit={0})" -f $r.ExitCode) }
        else { Write-Log ("hermes_pocket public key written to {0} (ACL: Administrators+SYSTEM full)" -f $adminKeys) }
    }
}
$sshdCfg = Join-Path $adminDir 'sshd_config'
if (Test-Path -LiteralPath $sshdCfg) {
    if ((Get-Content -LiteralPath $sshdCfg -Raw) -match 'administrators_authorized_keys') {
        Write-Log 'sshd_config: Match Group administrators -> administrators_authorized_keys PRESENT'
    } else {
        Write-Log 'sshd_config does NOT reference administrators_authorized_keys - admin key login may fail, check manually' 'WARN'
    }
}

# --- 9. Summary + evidence ----------------------------------------------------
Write-Log '--- SUMMARY ---'
Write-Log ("Tailscale IP (tailscale ip -4) : {0}" -f $(if ($tsIp) { $tsIp } else { '(empty)' }))
if ($tsExe) {
    $stText = (((& $tsExe status 2>$null) | Out-String) -replace '\s+', ' ').Trim()
    if ($stText.Length -gt 300) { $stText = $stText.Substring(0, 300) }
    Write-Log ("tailscale status              : {0}" -f $stText)
}
Write-Log ("Tailscale hostname            : {0}" -f $tsHost)
$r = Invoke-Exe 'sc.exe' @('query', 'sshd') -Quiet
Write-Log ("sc query sshd                 : {0}" -f $r.Text)
$ruleNow = @(Get-NetFirewallRule -DisplayName $RuleName -ErrorAction SilentlyContinue) | Select-Object -First 1
if ($ruleNow) {
    $af = Get-NetFirewallAddressFilter -AssociatedNetFirewallRule $ruleNow
    $pf = Get-NetFirewallPortFilter -AssociatedNetFirewallRule $ruleNow
    Write-Log ("firewall rule                 : Enabled={0} Action={1} {2}/{3} RemoteAddress={4}" -f $ruleNow.Enabled, $ruleNow.Action, (@($pf.Protocol) -join ''), (@($pf.LocalPort) -join ''), (@($af.RemoteAddress) -join ','))
} else { Write-Log 'firewall rule                 : MISSING' 'WARN' }
Write-Log ("log                           : " + $LogPath)

Write-Host ''
if ($script:Failed) {
    Write-Host 'RESULT: SOME STEPS FAILED. See the [ERROR] lines above and the log:' $LogPath
    $global:HP_EXIT = 1
} else {
    Write-Host 'RESULT: DONE. SSH access over Tailscale is now active:'
    Write-Host ("  Tailscale IP : {0}" -f $tsIp)
    Write-Host ("  Hostname     : {0}" -f $tsHost)
    Write-Host ("  Log          : {0}" -f $LogPath)
    $global:HP_EXIT = 0
}
