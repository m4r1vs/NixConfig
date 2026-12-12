<#
.SYNOPSIS
    Idempotent Windows host setup for the winix WSL2 NixOS host and native Windows OpenSSH.

.DESCRIPTION
    Configures the Windows host side of `winix` so that:
      - `ssh winix`   reaches NixOS WSL2 sshd on TCP port 22 (via WSL2 mirrored networking + Hyper-V firewall)
      - `ssh windows` reaches native Windows OpenSSH (PowerShell 7) on TCP port 2222

    Specifically, this script ensures:
      1. ~/.wslconfig sets networkingMode=mirrored, hostAddressLoopback=true, vmIdleTimeout=-1
      2. Windows OpenSSH Server (sshd) is installed, Automatic, Running, and uses PowerShell 7 as DefaultShell
      3. C:\ProgramData\ssh\sshd_config sets Port 2222, PubkeyAuthentication yes, PasswordAuthentication no,
         and Match Group administrators -> administrators_authorized_keys
      4. C:\ProgramData\ssh\administrators_authorized_keys is synced from hosts/nixos.nix (or -AuthorizedKeys)
         with strict SYSTEM + Administrators-only ACLs
      5. Windows Defender Firewall Private profile has DefaultInboundAction=Block and AllowInboundRules=True
         (preventing DoNotAllowExceptions=1 from silently dropping port 2222)
      6. Built-in port-22 rule OpenSSH-Server-In-TCP is disabled; Windows-SSH-Inbound-2222 allows sshd.exe on
         TCP 2222 (Private profile, scoped to -RemoteAddress)
      7. Hyper-V Firewall rule WSL-SSH-Inbound allows TCP 22 to the WSL2 VM (Private profile)

.EXAMPLE
    # Preview changes without modifying the system (from an elevated PowerShell 7 prompt):
    & \\wsl.localhost\NixOS\home\mn\NixConfig\hosts\winix\setup-windows.ps1 -WhatIf

.EXAMPLE
    # Apply configuration:
    & \\wsl.localhost\NixOS\home\mn\NixConfig\hosts\winix\setup-windows.ps1

.EXAMPLE
    # Apply configuration and also block all inbound exceptions on the Public profile:
    & \\wsl.localhost\NixOS\home\mn\NixConfig\hosts\winix\setup-windows.ps1 -LockdownPublic
#>

#Requires -RunAsAdministrator

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateRange(1, 65535)]
    [int]$WindowsSshPort = 2222,

    [ValidateRange(1, 65535)]
    [int]$WslSshPort = 22,

    [string]$WslConfigPath = (Join-Path $env:USERPROFILE '.wslconfig'),

    [string]$DefaultShell = 'C:\Program Files\PowerShell\7\pwsh.exe',

    [string[]]$AuthorizedKeys = @(),

    [string[]]$RemoteAddress = @('LocalSubnet'),

    [string[]]$WslRemoteAddresses = @('Any'),

    [switch]$LockdownPublic
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$Utf8NoBom = [System.Text.UTF8Encoding]::new($false)

function Write-Step {
    param([string]$Message)
    Write-Host "`n==> $Message" -ForegroundColor Cyan
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Content
    )
    $dir = Split-Path -Path $Path -Parent
    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($Path, $Content, $Utf8NoBom)
}

function Get-AuthorizedKeysFromNixConfig {
    param([string]$NixFile)

    if (-not (Test-Path -LiteralPath $NixFile)) {
        throw "Could not find '$NixFile' to read SSH authorized keys. Pass -AuthorizedKeys explicitly."
    }

    $content = [System.IO.File]::ReadAllText($NixFile)
    $blockMatch = [regex]::Match(
        $content,
        'openssh\.authorizedKeys\.keys\s*=\s*\[(?<body>[^\]]*)\]',
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )
    if (-not $blockMatch.Success) {
        throw "Could not parse openssh.authorizedKeys.keys from '$NixFile'. Pass -AuthorizedKeys explicitly."
    }

    $keys = [System.Collections.Generic.List[string]]::new()
    foreach ($m in [regex]::Matches($blockMatch.Groups['body'].Value, '"([^"]+)"')) {
        $candidate = $m.Groups[1].Value.Trim()
        if ($candidate -match '^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-\S+|sk-(ssh-ed25519|ecdsa-sha2-\S+)@openssh\.com)\s+\S+') {
            $keys.Add($candidate)
        }
    }

    if ($keys.Count -eq 0) {
        throw "No SSH public keys found in openssh.authorizedKeys.keys inside '$NixFile'."
    }

    return , $keys.ToArray()
}

function Update-WslConfig {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory)] [string]$Path,
        [Parameter(Mandatory)] [System.Collections.Specialized.OrderedDictionary]$DesiredSettings
    )

    $existingRaw = if (Test-Path -LiteralPath $Path) { [System.IO.File]::ReadAllText($Path) } else { '' }
    $lines = [System.Collections.Generic.List[string]]::new()
    if ($existingRaw.Length -gt 0) {
        foreach ($line in ($existingRaw -split '\r?\n')) {
            $lines.Add($line)
        }
        # Strip trailing empty line caused by final newline so round-tripping stays stable
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
            $lines.RemoveAt($lines.Count - 1)
        }
    }

    $sectionStart = -1
    $sectionEnd = $lines.Count
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\[([^\]]+)\]\s*$') {
            $sectionName = $Matches[1].Trim()
            if ($sectionStart -ge 0) {
                $sectionEnd = $i
                break
            }
            if ($sectionName -ieq 'wsl2') {
                $sectionStart = $i
            }
        }
    }

    if ($sectionStart -lt 0) {
        if ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -ne '') {
            $lines.Add('')
        }
        $lines.Add('[wsl2]')
        foreach ($key in $DesiredSettings.Keys) {
            $lines.Add("$key=$($DesiredSettings[$key])")
        }
    } else {
        $seen = @{}
        for ($i = $sectionStart + 1; $i -lt $sectionEnd; $i++) {
            if ($lines[$i] -match '^\s*([A-Za-z0-9_.-]+)\s*=') {
                $existingKey = $Matches[1]
                foreach ($desiredKey in $DesiredSettings.Keys) {
                    if ($existingKey -ieq $desiredKey) {
                        $lines[$i] = "$desiredKey=$($DesiredSettings[$desiredKey])"
                        $seen[$desiredKey] = $true
                        break
                    }
                }
            }
        }

        $insertAt = $sectionEnd
        while ($insertAt -gt ($sectionStart + 1) -and $lines[$insertAt - 1] -match '^\s*$') {
            $insertAt--
        }
        foreach ($desiredKey in $DesiredSettings.Keys) {
            if (-not $seen.ContainsKey($desiredKey)) {
                $lines.Insert($insertAt, "$desiredKey=$($DesiredSettings[$desiredKey])")
                $insertAt++
            }
        }
    }

    $newRaw = ($lines -join "`r`n") + "`r`n"
    $normalizedOld = if ($existingRaw.Length -gt 0) { ($existingRaw -replace '\r?\n', "`r`n").TrimEnd("`r", "`n") + "`r`n" } else { '' }

    if ($newRaw -ceq $normalizedOld -and (Test-Path -LiteralPath $Path)) {
        Write-Host "Already up to date: $Path"
        return $false
    }

    if ($PSCmdlet.ShouldProcess($Path, 'Update [wsl2] settings')) {
        Write-Utf8NoBom -Path $Path -Content $newRaw
        Write-Host "Updated: $Path"
    }
    return $true
}

function Set-SshdConfigOption {
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [System.Collections.Generic.List[string]]$Lines,
        [Parameter(Mandatory)] [string]$Key,
        [Parameter(Mandatory)] [string]$Value
    )

    $desiredLine = "$Key $Value"
    $escapedKey = [regex]::Escape($Key)

    # Only inspect global directives before the first Match block.
    $firstMatchIdx = $Lines.Count
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^\s*Match\s+') {
            $firstMatchIdx = $i
            break
        }
    }

    for ($i = 0; $i -lt $firstMatchIdx; $i++) {
        if ($Lines[$i] -match "^\s*$escapedKey\s+(.+?)\s*$") {
            if ($Lines[$i].Trim() -ceq $desiredLine) {
                return $false
            }
            $Lines[$i] = $desiredLine
            return $true
        }
    }

    for ($i = 0; $i -lt $firstMatchIdx; $i++) {
        if ($Lines[$i] -match "^\s*#\s*$escapedKey\b") {
            $Lines[$i] = $desiredLine
            return $true
        }
    }

    $insertAt = $firstMatchIdx
    while ($insertAt -gt 0 -and $Lines[$insertAt - 1] -match '^\s*$') {
        $insertAt--
    }
    $Lines.Insert($insertAt, $desiredLine)
    return $true
}

function Ensure-AdminAuthorizedKeysMatchBlock {
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [AllowEmptyString()] [System.Collections.Generic.List[string]]$Lines)

    $inAdminMatch = $false
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        $line = $Lines[$i]
        if ($line -match '^\s*Match\s+Group\s+administrators\s*$') {
            $inAdminMatch = $true
            continue
        }
        if ($inAdminMatch -and $line -match '^\s*Match\s+') {
            $inAdminMatch = $false
        }
        if ($inAdminMatch -and $line -match '^\s*AuthorizedKeysFile\s+__PROGRAMDATA__/ssh/administrators_authorized_keys\s*$') {
            return $false
        }
    }

    if ($Lines.Count -gt 0 -and $Lines[$Lines.Count - 1] -ne '') {
        $Lines.Add('')
    }
    $Lines.Add('Match Group administrators')
    $Lines.Add('       AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys')
    return $true
}

function Ensure-StrictAdminAuthorizedKeysAcl {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory)] [string]$Path)

    $systemSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-18')   # NT AUTHORITY\SYSTEM
    $adminsSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544') # BUILTIN\Administrators
    $expectedSids = @($systemSid.Value, $adminsSid.Value)

    $acl = Get-Acl -LiteralPath $Path
    $currentRules = @($acl.Access)
    $needsFix = -not $acl.AreAccessRulesProtected -or $currentRules.Count -ne 2
    if (-not $needsFix) {
        foreach ($rule in $currentRules) {
            $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value
            if ($sid -notin $expectedSids -or
                $rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow -or
                ($rule.FileSystemRights -band [System.Security.AccessControl.FileSystemRights]::FullControl) -ne [System.Security.AccessControl.FileSystemRights]::FullControl) {
                $needsFix = $true
                break
            }
        }
    }

    if (-not $needsFix) {
        Write-Host "ACL already strict on $Path"
        return
    }

    if ($PSCmdlet.ShouldProcess($Path, 'Enforce SYSTEM + Administrators-only ACL')) {
        $newAcl = [System.Security.AccessControl.FileSecurity]::new()
        $newAcl.SetAccessRuleProtection($true, $false)
        $newAcl.SetOwner($adminsSid)
        foreach ($sid in @($systemSid, $adminsSid)) {
            $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
                $sid,
                [System.Security.AccessControl.FileSystemRights]::FullControl,
                [System.Security.AccessControl.AccessControlType]::Allow
            )
            $newAcl.AddAccessRule($rule)
        }
        Set-Acl -LiteralPath $Path -AclObject $newAcl
        Write-Host "Applied strict ACL on $Path"
    }
}

$wslConfigChanged = $false
$sshdNeedsRestart = $false

# ---------------------------------------------------------------------------
# 1. WSL2 .wslconfig (mirrored networking + persistent VM)
# ---------------------------------------------------------------------------
Write-Step "Ensuring WSL2 mirrored networking in $WslConfigPath"
$wslDesired = [ordered]@{
    networkingMode      = 'mirrored'
    hostAddressLoopback = 'true'
    vmIdleTimeout       = '-1'
}
$wslConfigChanged = Update-WslConfig -Path $WslConfigPath -DesiredSettings $wslDesired

# ---------------------------------------------------------------------------
# 2. Windows OpenSSH Server capability & service
# ---------------------------------------------------------------------------
Write-Step 'Ensuring Windows OpenSSH Server is installed and set to Automatic'
$sshCapability = Get-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0'
if ($sshCapability.State -ne 'Installed') {
    if ($PSCmdlet.ShouldProcess('OpenSSH.Server~~~~0.0.1.0', 'Install Windows capability')) {
        Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' | Out-Null
        Write-Host 'Installed OpenSSH.Server'
    }
} else {
    Write-Host 'OpenSSH.Server capability already installed'
}

$sshdService = Get-Service -Name 'sshd' -ErrorAction SilentlyContinue
if ($sshdService) {
    $sshdWmi = Get-CimInstance -ClassName Win32_Service -Filter "Name='sshd'"
    if ($sshdWmi.StartMode -ne 'Auto') {
        if ($PSCmdlet.ShouldProcess('sshd', 'Set StartupType to Automatic')) {
            Set-Service -Name 'sshd' -StartupType Automatic
            Write-Host 'Set sshd StartupType to Automatic'
        }
    } else {
        Write-Host 'sshd StartupType already Automatic'
    }
}

$sshdConfigPath = 'C:\ProgramData\ssh\sshd_config'
if (-not (Test-Path -LiteralPath $sshdConfigPath) -and $sshdService -and $sshdService.Status -ne 'Running') {
    # OpenSSH generates C:\ProgramData\ssh\sshd_config and host keys on first start.
    if ($PSCmdlet.ShouldProcess('sshd', 'Start service once to initialize default sshd_config')) {
        Start-Service -Name 'sshd'
        Write-Host 'Started sshd to generate initial sshd_config'
    }
}

# ---------------------------------------------------------------------------
# 3. OpenSSH DefaultShell -> PowerShell 7
# ---------------------------------------------------------------------------
Write-Step "Ensuring OpenSSH DefaultShell is PowerShell 7 ($DefaultShell)"
if (-not (Test-Path -LiteralPath $DefaultShell)) {
    $pwshCmd = Get-Command pwsh -ErrorAction SilentlyContinue
    if ($pwshCmd) {
        $DefaultShell = $pwshCmd.Source
        Write-Host "Resolved PowerShell 7 at $DefaultShell"
    } else {
        throw "PowerShell 7 not found at '$DefaultShell' and 'pwsh' is not on PATH. Install PowerShell 7 or pass -DefaultShell."
    }
}

$openSshRegPath = 'HKLM:\SOFTWARE\OpenSSH'
$currentShell = (Get-ItemProperty -Path $openSshRegPath -Name 'DefaultShell' -ErrorAction SilentlyContinue).DefaultShell
if ($currentShell -ne $DefaultShell) {
    if ($PSCmdlet.ShouldProcess($openSshRegPath, "Set DefaultShell to '$DefaultShell'")) {
        if (-not (Test-Path -LiteralPath $openSshRegPath)) {
            New-Item -Path $openSshRegPath -Force | Out-Null
        }
        New-ItemProperty -Path $openSshRegPath -Name 'DefaultShell' -Value $DefaultShell -PropertyType String -Force | Out-Null
        Write-Host "Set DefaultShell = $DefaultShell"
        $sshdNeedsRestart = $true
    }
} else {
    Write-Host "DefaultShell already set to $DefaultShell"
}

# ---------------------------------------------------------------------------
# 4. C:\ProgramData\ssh\sshd_config (port 2222, key-only auth)
# ---------------------------------------------------------------------------
Write-Step "Ensuring $sshdConfigPath uses Port $WindowsSshPort with key-only auth"
if (Test-Path -LiteralPath $sshdConfigPath) {
    $rawSshdConfig = [System.IO.File]::ReadAllText($sshdConfigPath)
    $sshdLines = [System.Collections.Generic.List[string]]::new()
    foreach ($line in ($rawSshdConfig -split '\r?\n')) {
        $sshdLines.Add($line)
    }
    if ($sshdLines.Count -gt 0 -and $sshdLines[$sshdLines.Count - 1] -eq '') {
        $sshdLines.RemoveAt($sshdLines.Count - 1)
    }

    $cfgChanged = $false
    $cfgChanged = (Set-SshdConfigOption -Lines $sshdLines -Key 'Port' -Value "$WindowsSshPort") -or $cfgChanged
    $cfgChanged = (Set-SshdConfigOption -Lines $sshdLines -Key 'PubkeyAuthentication' -Value 'yes') -or $cfgChanged
    $cfgChanged = (Set-SshdConfigOption -Lines $sshdLines -Key 'PasswordAuthentication' -Value 'no') -or $cfgChanged
    $cfgChanged = (Ensure-AdminAuthorizedKeysMatchBlock -Lines $sshdLines) -or $cfgChanged

    if ($cfgChanged) {
        $newSshdConfig = ($sshdLines -join "`r`n") + "`r`n"
        if ($PSCmdlet.ShouldProcess($sshdConfigPath, "Update sshd_config (Port $WindowsSshPort, key-only auth)")) {
            $backupPath = "$sshdConfigPath.bak"
            Copy-Item -LiteralPath $sshdConfigPath -Destination $backupPath -Force
            Write-Utf8NoBom -Path $sshdConfigPath -Content $newSshdConfig

            & "$env:SystemRoot\System32\OpenSSH\sshd.exe" -t
            if ($LASTEXITCODE -ne 0) {
                Move-Item -LiteralPath $backupPath -Destination $sshdConfigPath -Force
                throw "sshd.exe -t failed; restored previous $sshdConfigPath."
            }
            Remove-Item -LiteralPath $backupPath -Force
            Write-Host "Updated and validated $sshdConfigPath"
            $sshdNeedsRestart = $true
        }
    } else {
        Write-Host "Already up to date: $sshdConfigPath"
    }
} else {
    Write-Warning "$sshdConfigPath does not exist yet (expected under -WhatIf on a fresh host)."
}

# ---------------------------------------------------------------------------
# 5. C:\ProgramData\ssh\administrators_authorized_keys + strict ACL
# ---------------------------------------------------------------------------
Write-Step 'Ensuring C:\ProgramData\ssh\administrators_authorized_keys and ACL'
$resolvedKeys = if ($AuthorizedKeys.Count -gt 0) {
    $AuthorizedKeys
} else {
    $nixosNix = Join-Path (Split-Path -Path $PSScriptRoot -Parent) 'nixos.nix'
    Get-AuthorizedKeysFromNixConfig -NixFile $nixosNix
}

$authKeysPath = 'C:\ProgramData\ssh\administrators_authorized_keys'
$desiredAuthKeysContent = ($resolvedKeys -join "`n") + "`n"
$existingAuthKeysContent = if (Test-Path -LiteralPath $authKeysPath) {
    ([System.IO.File]::ReadAllText($authKeysPath) -replace '\r?\n', "`n").TrimEnd("`n") + "`n"
} else {
    ''
}

if ($existingAuthKeysContent -cne $desiredAuthKeysContent) {
    if ($PSCmdlet.ShouldProcess($authKeysPath, "Write $($resolvedKeys.Count) authorized key(s)")) {
        Write-Utf8NoBom -Path $authKeysPath -Content $desiredAuthKeysContent
        Write-Host "Updated $authKeysPath ($($resolvedKeys.Count) key(s))"
    }
} else {
    Write-Host "Already up to date: $authKeysPath"
}

if (Test-Path -LiteralPath $authKeysPath) {
    Ensure-StrictAdminAuthorizedKeysAcl -Path $authKeysPath
}

# ---------------------------------------------------------------------------
# 6. Start or restart sshd if needed
# ---------------------------------------------------------------------------
Write-Step 'Ensuring sshd service is running'
$sshdService = Get-Service -Name 'sshd' -ErrorAction SilentlyContinue
if ($sshdService) {
    if ($sshdNeedsRestart) {
        if ($PSCmdlet.ShouldProcess('sshd', 'Restart service to apply config changes')) {
            Restart-Service -Name 'sshd'
            Write-Host 'Restarted sshd'
        }
    } elseif ($sshdService.Status -ne 'Running') {
        if ($PSCmdlet.ShouldProcess('sshd', 'Start service')) {
            Start-Service -Name 'sshd'
            Write-Host 'Started sshd'
        }
    } else {
        Write-Host 'sshd already running'
    }
}

# ---------------------------------------------------------------------------
# 7. Windows Defender Firewall: Private profile + host SSH rule (port 2222)
# ---------------------------------------------------------------------------
Write-Step 'Ensuring Windows Defender Firewall Private profile allows explicit inbound rules'
$privateProfile = Get-NetFirewallProfile -Name 'Private'
if ($privateProfile.DefaultInboundAction -ne 'Block' -or $privateProfile.AllowInboundRules -ne 'True') {
    if ($PSCmdlet.ShouldProcess('Windows Defender Firewall (Private profile)', 'Set DefaultInboundAction=Block, AllowInboundRules=True')) {
        Set-NetFirewallProfile -Name 'Private' -DefaultInboundAction Block -AllowInboundRules True
        Write-Host 'Set Private profile: DefaultInboundAction=Block, AllowInboundRules=True'
    }
} else {
    Write-Host 'Private profile already has DefaultInboundAction=Block and AllowInboundRules=True'
}

if ($LockdownPublic) {
    $publicProfile = Get-NetFirewallProfile -Name 'Public'
    if ($publicProfile.DefaultInboundAction -ne 'Block' -or $publicProfile.AllowInboundRules -ne 'False') {
        if ($PSCmdlet.ShouldProcess('Windows Defender Firewall (Public profile)', 'Set DefaultInboundAction=Block, AllowInboundRules=False')) {
            Set-NetFirewallProfile -Name 'Public' -DefaultInboundAction Block -AllowInboundRules False
            Write-Host 'Set Public profile: DefaultInboundAction=Block, AllowInboundRules=False'
        }
    } else {
        Write-Host 'Public profile already locked down (AllowInboundRules=False)'
    }
}

$defaultSshRule = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
if ($defaultSshRule -and $defaultSshRule.Enabled -eq 'True') {
    if ($PSCmdlet.ShouldProcess('OpenSSH-Server-In-TCP', 'Disable built-in port 22 rule (WSL sshd owns port 22)')) {
        Disable-NetFirewallRule -Name 'OpenSSH-Server-In-TCP'
        Write-Host 'Disabled built-in OpenSSH-Server-In-TCP (port 22)'
    }
} else {
    Write-Host 'Built-in OpenSSH-Server-In-TCP already disabled or absent'
}

$winSshRuleName = "Windows-SSH-Inbound-$WindowsSshPort"
$winSshDisplayName = "Allow Windows OpenSSH Server (TCP $WindowsSshPort)"
$winSshProgram = '%SystemRoot%\System32\OpenSSH\sshd.exe'
$existingWinRule = Get-NetFirewallRule -Name $winSshRuleName -ErrorAction SilentlyContinue

if (-not $existingWinRule) {
    if ($PSCmdlet.ShouldProcess($winSshRuleName, "Create inbound Allow rule for TCP $WindowsSshPort on Private")) {
        New-NetFirewallRule `
            -Name $winSshRuleName `
            -DisplayName $winSshDisplayName `
            -Direction Inbound `
            -Action Allow `
            -Profile Private `
            -Protocol TCP `
            -LocalPort $WindowsSshPort `
            -Program $winSshProgram `
            -RemoteAddress $RemoteAddress `
            -Enabled True | Out-Null
        Write-Host "Created firewall rule $winSshRuleName"
    }
} else {
    $portFilter = $existingWinRule | Get-NetFirewallPortFilter
    $addrFilter = $existingWinRule | Get-NetFirewallAddressFilter
    $appFilter = $existingWinRule | Get-NetFirewallApplicationFilter

    $remoteMatches = (@($addrFilter.RemoteAddress) -join ',') -ieq (@($RemoteAddress) -join ',')
    $ruleNeedsUpdate = (
        $existingWinRule.DisplayName -cne $winSshDisplayName -or
        $existingWinRule.Enabled -ne 'True' -or
        $existingWinRule.Direction -ne 'Inbound' -or
        $existingWinRule.Action -ne 'Allow' -or
        $existingWinRule.Profile -ne 'Private' -or
        $portFilter.Protocol -ne 'TCP' -or
        "$($portFilter.LocalPort)" -ne "$WindowsSshPort" -or
        $appFilter.Program -ine $winSshProgram -or
        -not $remoteMatches
    )

    if ($ruleNeedsUpdate) {
        if ($PSCmdlet.ShouldProcess($winSshRuleName, "Update inbound Allow rule for sshd.exe TCP $WindowsSshPort (Private, RemoteAddress=$($RemoteAddress -join ','))")) {
            Set-NetFirewallRule `
                -Name $winSshRuleName `
                -NewDisplayName $winSshDisplayName `
                -Direction Inbound `
                -Action Allow `
                -Profile Private `
                -Protocol TCP `
                -LocalPort $WindowsSshPort `
                -Program $winSshProgram `
                -RemoteAddress $RemoteAddress `
                -Enabled True | Out-Null
            Write-Host "Updated firewall rule $winSshRuleName"
        }
    } else {
        Write-Host "Already up to date: $winSshRuleName"
    }
}

# ---------------------------------------------------------------------------
# 8. Hyper-V Firewall: WSL2 mirrored SSH rule (port 22)
# ---------------------------------------------------------------------------
Write-Step "Ensuring Hyper-V Firewall rule WSL-SSH-Inbound (TCP $WslSshPort, Private)"
$wslCreator = Get-NetFirewallHyperVVMCreator -ErrorAction SilentlyContinue |
    Where-Object { $_.FriendlyName -eq 'WSL' } |
    Select-Object -First 1
$wslVmCreatorId = if ($wslCreator) {
    $wslCreator.VMCreatorId
} else {
    '{40E0AC32-46A5-438A-A0B2-2B479E8F2E90}'
}

$wslRuleName = 'WSL-SSH-Inbound'
$wslRuleDisplayName = 'Allow WSL SSH Inbound'
$existingWslRule = Get-NetFirewallHyperVRule -Name $wslRuleName -ErrorAction SilentlyContinue |
    Where-Object { $_.PolicyStoreSourceType -eq 'Local' } |
    Select-Object -First 1

if (-not $existingWslRule) {
    if ($PSCmdlet.ShouldProcess($wslRuleName, "Create Hyper-V inbound Allow rule for WSL TCP $WslSshPort (Private)")) {
        New-NetFirewallHyperVRule `
            -Name $wslRuleName `
            -DisplayName $wslRuleDisplayName `
            -Direction Inbound `
            -VMCreatorId $wslVmCreatorId `
            -Protocol TCP `
            -LocalPorts "$WslSshPort" `
            -RemoteAddresses $WslRemoteAddresses `
            -Action Allow `
            -Profiles Private `
            -Enabled True | Out-Null
        Write-Host "Created Hyper-V firewall rule $wslRuleName"
    }
} else {
    $wslRemoteMatches = (@($existingWslRule.RemoteAddresses) -join ',') -ieq (@($WslRemoteAddresses) -join ',')
    $wslRuleNeedsUpdate = (
        $existingWslRule.DisplayName -cne $wslRuleDisplayName -or
        $existingWslRule.Enabled -ne 'True' -or
        $existingWslRule.Direction -ne 'Inbound' -or
        $existingWslRule.Action -ne 'Allow' -or
        $existingWslRule.Profiles -ne 'Private' -or
        $existingWslRule.Protocol -ne 'TCP' -or
        "$($existingWslRule.LocalPorts)" -ne "$WslSshPort" -or
        $existingWslRule.VMCreatorId -ine $wslVmCreatorId -or
        -not $wslRemoteMatches
    )

    if ($wslRuleNeedsUpdate) {
        if ($PSCmdlet.ShouldProcess($wslRuleName, "Update Hyper-V inbound Allow rule for WSL TCP $WslSshPort (Private)")) {
            Set-NetFirewallHyperVRule `
                -Name $wslRuleName `
                -NewDisplayName $wslRuleDisplayName `
                -Direction Inbound `
                -VMCreatorId $wslVmCreatorId `
                -Protocol TCP `
                -LocalPorts "$WslSshPort" `
                -RemoteAddresses $WslRemoteAddresses `
                -Action Allow `
                -Profiles Private `
                -Enabled True | Out-Null
            Write-Host "Updated Hyper-V firewall rule $wslRuleName"
        }
    } else {
        Write-Host "Already up to date: $wslRuleName"
    }
}

# ---------------------------------------------------------------------------
# 9. Verification summary
# ---------------------------------------------------------------------------
Write-Step 'Current active state'
Get-NetFirewallProfile -PolicyStore ActiveStore |
    Select-Object Name, Enabled, DefaultInboundAction, AllowInboundRules |
    Format-Table -AutoSize

Get-NetTCPConnection -LocalPort $WindowsSshPort -State Listen -ErrorAction SilentlyContinue |
    Select-Object LocalAddress, LocalPort, State, OwningProcess |
    Format-Table -AutoSize

if ($wslConfigChanged) {
    Write-Warning "WSL config ($WslConfigPath) changed. Run 'wsl --shutdown' to apply."
}

Write-Host "Done. Verify from another LAN host with 'ssh winix' (WSL, port $WslSshPort) and 'ssh windows' (PowerShell 7, port $WindowsSshPort)." -ForegroundColor Green
