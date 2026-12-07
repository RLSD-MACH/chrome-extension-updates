<#
.SYNOPSIS
Switches the RLSD Chrome add-in (legacy e-conomic extension) on this PC to the
update feed that survives the rlsd.dk shutdown (December 2026).

.DESCRIPTION
The add-in is force-installed through the Chrome/Edge policy
ExtensionInstallForcelist with an update URL on www.rlsd.dk or
www.regnskabskontoret-loeve.dk. Both hosts are the RLSD Odoo server, which shuts
down around 2026-12-08.

For every Chrome and Edge policy entry (machine HKLM and user HKCU) that names
the add-in's extension id, this script:
  1. rewrites the ExtensionInstallForcelist value to "<id>;<new feed URL>", and
  2. sets ExtensionSettings[<id>] = force_installed + update_url = new feed +
     override_update_url = true, merged into any existing ExtensionSettings JSON.

Step 2 matters for a PC that is still on a version from before v1.64.5: by
default Chrome uses the policy URL only for the FIRST install and takes later
updates from the update_url inside the installed extension. override_update_url
makes Chrome use the policy URL for updates as well.

Nothing else is changed. Entries for other extensions are left alone. Run with
-WhatIf first to see what would change.

Windows PowerShell 5.1 compatible. HKLM entries need "Run as administrator".

.PARAMETER FeedUrl
The new update feed. Default: https://rlsd-mach.github.io/chrome-extension-updates/stable/updates.xml

.PARAMETER ExtensionId
Default: ilaiegoajipjemmnbpfhloahkalcnaje (RLSD add-in, stable).

.PARAMETER Install
If no policy entry exists for the add-in, add one (HKLM when elevated, else HKCU).
Without -Install the script only rewrites existing entries.

.PARAMETER SkipExtensionSettings
Only rewrite ExtensionInstallForcelist; do not touch ExtensionSettings.

.EXAMPLE
# See what would change (no writes)
powershell -ExecutionPolicy Bypass -File .\Switch-RLSDChromeAddinFeed.ps1 -WhatIf

.EXAMPLE
# Switch (run PowerShell as administrator)
powershell -ExecutionPolicy Bypass -File .\Switch-RLSDChromeAddinFeed.ps1
#>

[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$FeedUrl = 'https://rlsd-mach.github.io/chrome-extension-updates/stable/updates.xml',
    [string]$ExtensionId = 'ilaiegoajipjemmnbpfhloahkalcnaje',
    [switch]$Install,
    [switch]$SkipExtensionSettings
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$ExtensionId = $ExtensionId.Trim().ToLowerInvariant()
if ($ExtensionId -notmatch '^[a-p]{32}$') { throw "ExtensionId must be 32 characters a-p: '$ExtensionId'" }
if ($FeedUrl -notmatch '^https://') { throw "FeedUrl must start with https:// : '$FeedUrl'" }

function Test-IsAdmin {
    try {
        $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}
$isAdmin = Test-IsAdmin

$browsers = @(
    @{ Name = 'Chrome'; Path = 'Software\Policies\Google\Chrome' },
    @{ Name = 'Edge';   Path = 'Software\Policies\Microsoft\Edge' }
)
$hives = @('HKLM:', 'HKCU:')
$desired = "$ExtensionId;$FeedUrl"
$touched = New-Object System.Collections.ArrayList
$skippedNoAdmin = New-Object System.Collections.ArrayList

function Set-ExtensionSettingsEntry([string]$policyRoot, [string]$label) {
    if ($SkipExtensionSettings) { return }
    if (Test-Path -Path (Join-Path $policyRoot 'ExtensionSettings')) {
        Write-Warning "$label : ExtensionSettings exists as a registry KEY (not a JSON value). Left unchanged - set it by hand."
        return
    }
    $current = $null
    try { $current = (Get-ItemProperty -Path $policyRoot -Name 'ExtensionSettings' -ErrorAction Stop).ExtensionSettings } catch { $current = $null }

    $obj = $null
    if ($current -and ([string]$current).Trim()) {
        try { $obj = ([string]$current) | ConvertFrom-Json }
        catch {
            Write-Warning "$label : existing ExtensionSettings is not valid JSON. Left unchanged."
            return
        }
    }
    if ($null -eq $obj) { $obj = New-Object PSObject }

    $entry = New-Object PSObject
    $entry | Add-Member -NotePropertyName 'installation_mode' -NotePropertyValue 'force_installed'
    $entry | Add-Member -NotePropertyName 'update_url' -NotePropertyValue $FeedUrl
    $entry | Add-Member -NotePropertyName 'override_update_url' -NotePropertyValue $true
    $obj | Add-Member -NotePropertyName $ExtensionId -NotePropertyValue $entry -Force

    $json = $obj | ConvertTo-Json -Depth 10 -Compress
    if ($PSCmdlet.ShouldProcess("$policyRoot\ExtensionSettings", "Set $ExtensionId -> $FeedUrl (override_update_url)")) {
        New-ItemProperty -Path $policyRoot -Name 'ExtensionSettings' -PropertyType String -Value $json -Force | Out-Null
        Write-Host "  $label ExtensionSettings: $ExtensionId -> force_installed, $FeedUrl, override_update_url=true" -ForegroundColor Green
    }
}

foreach ($b in $browsers) {
    foreach ($h in $hives) {
        $policyRoot = "$h\$($b.Path)"
        $forcelist = "$policyRoot\ExtensionInstallForcelist"
        $label = "$($b.Name) $($h.TrimEnd(':'))"
        if (-not (Test-Path -Path $forcelist)) { continue }

        $item = Get-Item -Path $forcelist
        $hits = @()
        foreach ($name in $item.GetValueNames()) {
            $val = [string]$item.GetValue($name)
            $idPart = ($val.Split(';', 2)[0]).Trim().ToLowerInvariant()
            if ($idPart -eq $ExtensionId) { $hits += ,@($name, $val) }
        }
        if ($hits.Count -eq 0) { continue }

        if ($h -eq 'HKLM:' -and -not $isAdmin) {
            [void]$skippedNoAdmin.Add($label)
            Write-Warning "$label : entry found but this PowerShell is not elevated. Re-run as administrator."
            continue
        }

        Write-Host "$label :" -ForegroundColor Cyan
        foreach ($m in $hits) {
            $name = $m[0]; $old = $m[1]
            if ($old -eq $desired) {
                Write-Host "  Forcelist '$name' already points to the new feed." -ForegroundColor Green
            } elseif ($PSCmdlet.ShouldProcess("$forcelist\$name", "'$old' -> '$desired'")) {
                New-ItemProperty -Path $forcelist -Name $name -PropertyType String -Value $desired -Force | Out-Null
                Write-Host "  Forcelist '$name': $old" -ForegroundColor Yellow
                Write-Host "               -> $desired" -ForegroundColor Green
            }
        }
        Set-ExtensionSettingsEntry -policyRoot $policyRoot -label $label
        [void]$touched.Add($label)
    }
}

if ($touched.Count -eq 0 -and $skippedNoAdmin.Count -eq 0) {
    if ($Install) {
        $h = if ($isAdmin) { 'HKLM:' } else { 'HKCU:' }
        $policyRoot = "$h\Software\Policies\Google\Chrome"
        $forcelist = "$policyRoot\ExtensionInstallForcelist"
        if ($PSCmdlet.ShouldProcess($forcelist, "Add $desired")) {
            New-Item -Path $forcelist -Force | Out-Null
            $nums = @(0)
            foreach ($n in (Get-Item -Path $forcelist).GetValueNames()) { $x = 0; if ([int]::TryParse($n, [ref]$x)) { $nums += $x } }
            $next = [string](($nums | Measure-Object -Maximum).Maximum + 1)
            New-ItemProperty -Path $forcelist -Name $next -PropertyType String -Value $desired -Force | Out-Null
            Write-Host "Chrome $($h.TrimEnd(':')) : added Forcelist '$next' = $desired" -ForegroundColor Green
            Set-ExtensionSettingsEntry -policyRoot $policyRoot -label "Chrome $($h.TrimEnd(':'))"
        }
    } else {
        Write-Host "No Chrome/Edge policy entry for $ExtensionId was found on this PC. Nothing changed." -ForegroundColor Yellow
        Write-Host "(Use -Install to add one.)"
    }
}

Write-Host ''
Write-Host 'Next steps on this PC:' -ForegroundColor Cyan
Write-Host '1) Open chrome://policy and click "Reload policies" (or restart Chrome).'
Write-Host '2) ExtensionInstallForcelist (and ExtensionSettings) must show status OK with the new URL.'
Write-Host '3) chrome://extensions -> Developer mode -> "Update" pulls the newest version from the new feed.'
Write-Host "Feed check: $FeedUrl"
