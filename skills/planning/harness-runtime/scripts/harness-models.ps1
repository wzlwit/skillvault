# The default review models: families in review order, and the newest model first in each family.
# The bundled list holds the families and the ranking rule. The scheduled refresh saves the models that GitHub lists now.

function Get-HarnessSavedReviewModelPath { Join-Path $HOME '.copilot/skillvault/review-models.json' }

function Read-HarnessReviewModelFile {
    param([string]$Path)
    $list = [System.IO.File]::ReadAllText($Path) | ConvertFrom-Json -NoEnumerate
    if ($list -isnot [pscustomobject] -or $list.families -isnot [array]) { throw "The review model list needs a families array: $Path" }
    foreach ($family in $list.families) {
        if ($family.id -isnot [string] -or $family.label -isnot [string] -or $family.pattern -isnot [string] -or $family.models -isnot [array]) { throw "Each review model family needs id, label, pattern, and models: $Path" }
        foreach ($model in $family.models) {
            if ($model -isnot [string] -or $model -cnotmatch '^[A-Za-z0-9][A-Za-z0-9._:-]*$' -or $model -notlike $family.pattern) { throw "Review model '$model' does not belong to the $($family.label) family: $Path" }
        }
    }
    $list
}

function Get-HarnessReviewModelList {
    param([string]$SavedPath = (Get-HarnessSavedReviewModelPath))
    # Fixtures set SKILLVAULT_REVIEW_MODELS to a fixed list, which replaces the bundled and the saved one.
    if ($env:SKILLVAULT_REVIEW_MODELS) { return Read-HarnessReviewModelFile $env:SKILLVAULT_REVIEW_MODELS }
    $list = Read-HarnessReviewModelFile (Join-Path $PSScriptRoot 'review-models.json')
    if (-not (Test-Path -LiteralPath $SavedPath -PathType Leaf)) { return $list }
    # A damaged saved list, or one older than the bundled list, never stops a review.
    try { $saved = Read-HarnessReviewModelFile $SavedPath } catch { return $list }
    if ([string]$saved.updated -cnotmatch '^\d{4}-\d{2}-\d{2}$' -or [string]::CompareOrdinal([string]$saved.updated, [string]$list.updated) -lt 0) { return $list }
    foreach ($family in $list.families) {
        $current = @($saved.families | Where-Object { $_.id -ceq $family.id })
        if ($current.Count -eq 1 -and @($current[0].models).Count) { $family.models = @($current[0].models) }
    }
    $list.updated = $saved.updated
    $list
}

# Returns one family's models from GitHub's table: only those the Copilot CLI supports, and only the tiers that the
# family names. The first tier leads; after it, the newest version comes first, and the tier order breaks ties.
function Get-HarnessRankedModels {
    param([string]$TableText, $Family)
    $prefix = [regex]::Escape($Family.pattern.TrimEnd('*'))
    $tiers = @($Family.tiers | Where-Object { $_ })
    $models = foreach ($entry in [regex]::Matches($TableText, '(?ms)^- name:[ \t]*(?<name>[^\r\n]+?)[ \t]*\r?$(?<fields>.*?)(?=^- name:|\z)')) {
        if ($entry.Groups['fields'].Value -notmatch '(?m)^[ \t]+cli:[ \t]*true[ \t]*\r?$') { continue }
        $id = $entry.Groups['name'].Value.Trim([char[]]"'""").ToLowerInvariant() -replace '\s+', '-'
        if ($id -cnotmatch "^$prefix(?<version>\d+(?:\.\d+)?)(?:-(?<tier>[a-z]+))?$") { continue }
        $version = $Matches['version']
        $tier = [string]$Matches['tier']
        if ($tier -and $tier -cnotin $tiers) { continue }
        [pscustomobject]@{ id = $id; leads = [bool]($tier -and $tier -ceq $tiers[0]); version = [version]$(if ($version.Contains('.')) { $version } else { "$version.0" }); tier = [array]::IndexOf($tiers, $tier) }
    }
    @($models | Sort-Object @{ Expression = 'leads'; Descending = $true }, @{ Expression = 'version'; Descending = $true }, tier | ForEach-Object { $_.id } | Select-Object -Unique)
}

# Saves the current models for later reviews. It never throws: a failed update keeps the last list.
function Update-HarnessReviewModels {
    param([string]$Path = (Get-HarnessSavedReviewModelPath))
    try {
        if ($env:SKILLVAULT_REVIEW_MODELS) { return [pscustomobject]@{ status = 'Skipped'; reason = 'SKILLVAULT_REVIEW_MODELS sets a fixed list.' } }
        $list = Read-HarnessReviewModelFile (Join-Path $PSScriptRoot 'review-models.json')
        # Fixtures set SKILLVAULT_MODEL_TABLE to a local copy of the table.
        $table = if ($env:SKILLVAULT_MODEL_TABLE) { [System.IO.File]::ReadAllText($env:SKILLVAULT_MODEL_TABLE) } else { [string](Invoke-RestMethod -Uri $list.source -TimeoutSec 20) }
        foreach ($family in $list.families) {
            $family.models = @(Get-HarnessRankedModels $table $family)
            if (-not $family.models.Count) { throw "The table lists no $($family.label) model for the Copilot CLI: $($list.source)" }
        }
        $previous = (Get-HarnessReviewModelList -SavedPath $Path).families | ForEach-Object { $_.models }
        $current = $list.families | ForEach-Object { $_.models }
        New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
        Write-HarnessJson $Path ([pscustomobject]@{ source = $list.source; updated = [datetime]::UtcNow.ToString('yyyy-MM-dd'); families = @($list.families) })
        [pscustomobject]@{ status = $(if (($previous -join ',') -ceq ($current -join ',')) { 'Unchanged' } else { 'Updated' }); reason = ''; first = @($list.families | ForEach-Object { $_.models[0] }) }
    }
    catch { [pscustomobject]@{ status = 'Failed'; reason = $_.Exception.Message } }
}
