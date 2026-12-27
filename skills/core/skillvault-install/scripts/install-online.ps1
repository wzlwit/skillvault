# Installs skills from one GitHub revision when this PC has no SkillVault checkout, and keeps no clone.
# Without -Select, it returns the catalog of that revision.
[CmdletBinding()]
param(
    [string[]]$Select,
    [switch]$Preview,
    [string]$Revision = 'main',
    [ValidateSet('default', 'global', 'project')][string]$Scope = 'default',
    [string]$ProjectPath = (Get-Location).ProviderPath,
    [string]$GlobalSkillsPath = (Join-Path $HOME '.copilot/skills'),
    [ValidateSet('default', 'adapt', 'origin')][string]$Variant = 'default',
    [switch]$Force,
    [switch]$ConfirmStopped
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$headers = @{ Accept = 'application/vnd.github+json'; 'User-Agent' = 'SkillVault-Setup' }
$commit = [string](Invoke-RestMethod -Uri "https://api.github.com/repos/wzlwit/skillvault/commits/$([uri]::EscapeDataString($Revision))" -Headers $headers).sha
if ($commit -cnotmatch '^[a-f0-9]{40}$') { throw 'GitHub did not return a SkillVault revision.' }

$options = @{} + $PSBoundParameters
$options.Revision = $commit
$options.NonInteractive = $true
if (-not $Select) { $options.ShowCatalog = $true }
$setupPath = Join-Path ([System.IO.Path]::GetTempPath()) ('skillvault-' + [guid]::NewGuid().ToString('N') + '.ps1')
try {
    Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/wzlwit/skillvault/$commit/scripts/setup.ps1" -OutFile $setupPath
    & $setupPath @options
}
finally { Remove-Item -LiteralPath $setupPath -Force -ErrorAction SilentlyContinue }
