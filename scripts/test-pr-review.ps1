$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../skills/github/pr-review/scripts/pr-review-core.ps1')
. (Join-Path $PSScriptRoot '../skills/github/pr-review/scripts/pr-review-runner.ps1')
$fixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('pr-review-' + [guid]::NewGuid().ToString('N'))
$savedFixtureOwnershipRoot = $env:SKILLVAULT_OWNERSHIP_ROOT
$env:SKILLVAULT_OWNERSHIP_ROOT = Join-Path $fixtureRoot 'runtime-ownership'
$savedGitConfigGlobal = $env:GIT_CONFIG_GLOBAL
$savedReviewModels = $env:SKILLVAULT_REVIEW_MODELS
$reviewModelsFixture = Join-Path ([System.IO.Path]::GetTempPath()) ('pr-review-models-' + [guid]::NewGuid().ToString('N') + '.json')
[System.IO.File]::WriteAllText($reviewModelsFixture, '{"families":[{"id":"gpt","label":"GPT","pattern":"gpt-*","models":["gpt-fixture-top","gpt-fixture-next"]},{"id":"claude-opus","label":"Claude Opus","pattern":"claude-opus-*","models":["claude-opus-fixture-top"]}]}')
$env:SKILLVAULT_REVIEW_MODELS = $reviewModelsFixture

function Assert-PrFailure {
    param([scriptblock]$Operation, [string]$Expected)
    try { & $Operation | Out-Null }
    catch { if ($_.Exception.Message -notlike "*$Expected*") { throw }; return }
    throw "Expected failure: $Expected"
}

try {
    $paths = Get-PrReviewPaths $fixtureRoot
    $empty = Get-PrReviewList $paths
    $emptyResults = Get-PrReviewResults $paths
    if ($empty.entries.Count -ne 0 -or $emptyResults.reviews.Count -ne 0 -or $emptyResults.configured -or (Test-Path -LiteralPath $fixtureRoot)) { throw 'Read-only listing created user-wide state.' }
    $canonical = ConvertTo-PrReviewTarget 'https://GitHub.com/Owner/Repo/pull/12#discussion'
    if ($canonical.key -cne 'https://github.com/owner/repo/pull/12' -or $canonical.kind -cne 'pr') { throw 'PR identity was not normalized.' }
    foreach ($bad in @('https://user:secret@github.com/owner/repo', 'https://github.com/owner/repo?token=x', 'http://github.com/owner/repo', 'https://example.invalid/owner/repo', 'https://github.com/owner/repo/pull/0', 'https://github.com/owner/repo/issues/1', 'https://github.com/owner/a%2fb')) {
        Assert-PrFailure { ConvertTo-PrReviewTarget $bad } ''
    }
    $entry = Add-PrReviewWatch $paths 'https://github.com/owner/repo.git' -Limit 7 -IncludeDrafts
    $original = [System.IO.File]::ReadAllText($paths.Watchlist)
    $duplicate = Add-PrReviewWatch $paths 'https://GITHUB.com/OWNER/REPO/'
    if ($entry.id -cne $duplicate.id -or $duplicate.limit -ne 7 -or -not $duplicate.includeDrafts -or [System.IO.File]::ReadAllText($paths.Watchlist) -cne $original) { throw 'Idempotent add changed existing filters or duplicated a target.' }
    if (Test-Path -LiteralPath $paths.Config) { throw 'Adding a watch initialized runner settings.' }
    $preview = Remove-PrReviewWatch $paths $entry.id
    if (-not $preview.preview -or [System.IO.File]::ReadAllText($paths.Watchlist) -cne $original) { throw 'Removal preview changed the list.' }
    $null = Remove-PrReviewWatch $paths $entry.url -Apply
    $readded = Add-PrReviewWatch $paths $entry.url
    if ($entry.id -ceq $readded.id) { throw 'A removed entry ID was reused.' }
    $watchLock = Enter-HarnessLock $paths.WatchLock
    try { Assert-PrFailure { Add-PrReviewWatch $paths 'https://github.com/owner/other' } 'busy' }
    finally { $watchLock.Dispose() }
    $rulePath = Join-Path $fixtureRoot 'fixture-rules.md'
    [System.IO.File]::WriteAllText($rulePath, 'Fixture rules: review only approved sources.')
    $definition = [pscustomobject]@{
        runner = [pscustomobject]@{ command = 'pwsh'; maxMinutes = 1; maxCredits = 2; rulesPath = $rulePath }
        prReview = [pscustomobject]@{
            profiles = @(
                [pscustomobject]@{ model = 'fixture-best'; efforts = @('high', 'max'); contexts = @('default', 'long_context') },
                [pscustomobject]@{ model = 'fixture-other'; efforts = @('high'); contexts = @('default') }
            )
            githubHosts = @('github.com'); maxPullRequests = 2; maxCycleMinutes = 5; maxCycleCredits = 8; allowScheduled = $false; securityReview = $false
        }
    }
    $configPreview = Set-PrReviewConfiguration $paths $definition
    if (-not $configPreview.preview -or (Test-Path -LiteralPath $paths.Config)) { throw 'Configuration preview initialized state.' }
    $inheritedDefinition = $definition | ConvertTo-Json -Depth 15 | ConvertFrom-Json
    $inheritedDefinition.runner.maxMinutes = 'None'
    $inheritedDefinition.runner.maxCredits = 'Max'
    $cycleDefaults = Set-PrReviewConfiguration $paths $inheritedDefinition
    if ($cycleDefaults.effectiveRunner.maxMinutes -ne 5 -or $cycleDefaults.effectiveRunner.maxCredits -ne 8 -or (Test-Path -LiteralPath $paths.Config)) { throw 'Missing PR agent limits did not inherit the declared cycle budget without writes.' }
    $null = Set-PrReviewConfiguration $paths $definition -Apply
    $runtime = Get-HarnessPaths $paths.Root
    $config = Read-HarnessConfig $runtime
    $currentDefaults = Set-PrReviewConfiguration $paths $inheritedDefinition
    if ($currentDefaults.effectiveRunner.maxMinutes -ne 1 -or $currentDefaults.effectiveRunner.maxCredits -ne 2) { throw 'Missing PR agent limits did not preserve the current controller allowance.' }
    $profile = Select-PrReviewProfile $config ([pscustomobject]@{ efforts = @('high', 'max'); contexts = @('default', 'long_context') })
    if ($profile.model -cne 'fixture-best' -or $profile.effort -cne 'max' -or $profile.context -cne 'long_context') { throw 'Highest approved model, effort, and context were not selected.' }
    $config | Add-Member -NotePropertyName restrictions -NotePropertyValue ([pscustomobject]@{ allowedModels = @('fixture-other') })
    $restricted = Select-PrReviewProfile $config
    if ($restricted.model -cne 'fixture-other') { throw 'Model selection ignored restrictions.' }
    Write-HarnessConfig $runtime $config
    $restrictedPreview = Set-PrReviewConfiguration $paths $definition
    if ($restrictedPreview.selection.model -cne 'fixture-other') { throw 'Configuration preview ignored the existing model restriction.' }
    $null = Set-PrReviewConfiguration $paths $definition -Apply
    if ((Read-HarnessConfig $runtime).runner.model -cne 'fixture-other') { throw 'Applied runner selection differed from the restricted preview.' }
    $config = Read-HarnessConfig $runtime
    $config.restrictions.allowedModels = @('unapproved-fixture')
    Assert-PrFailure { Select-PrReviewProfile $config } 'No approved ranked model'
    foreach ($placeholder in @($null, '', ' ', @(), 'None', 'Max')) {
        $config.restrictions.allowedModels = $placeholder
        if ((Select-PrReviewProfile $config).model -cne 'fixture-best') { throw 'An unspecified model allowance blocked the approved ranked PR profiles.' }
    }
    $config.PSObject.Properties.Remove('restrictions')
    Write-HarnessConfig $runtime $config
    Assert-PrFailure { Select-PrReviewProfile $config ([pscustomobject]@{ efforts = @('low'); contexts = @('default') }) } 'do not silently choose another model'
    $definition.prReview.profiles[0].model = 'auto'
    Assert-PrFailure { Set-PrReviewConfiguration $paths $definition } 'unique explicit model'
    $definition.prReview.profiles[0].model = 'fixture-best'
    $realProcess = ${function:Invoke-HarnessProcess}
    $script:capabilityFailure = $null
    function Invoke-HarnessProcess {
        param($Executable, $Arguments, $Directory, $MaxMinutes)
        if ($script:capabilityFailure) { return $script:capabilityFailure }
        $help = @('model', 'no-custom-instructions', 'silent', 'max-ai-credits', 'available-tools', 'deny-tool', 'no-ask-user', 'disable-builtin-mcps', 'disallow-temp-dir') | ForEach-Object { "  --$_ <value>" }
        $help += '  --reasoning-effort <level> Set effort [possible values: none, high, max]'
        $help += '  --context <tier> Set context [possible values: default, long_context]'
        [pscustomobject]@{ ExitCode = 0; Output = ($help -join "`n") }
    }
    $capabilities = Get-PrReviewCapabilities $runtime $config 1
    if ($capabilities.efforts -cnotcontains 'max' -or $capabilities.contexts -cnotcontains 'long_context') { throw 'CLI capability parsing lost supported settings.' }
    foreach ($failure in @(
        [pscustomobject]@{ ExitCode = 124; TimedOut = $true; Stopped = $false; Kind = 'Budget' },
        [pscustomobject]@{ ExitCode = 125; TimedOut = $false; Stopped = $true; Kind = 'Stopped' }
    )) {
        $script:capabilityFailure = $failure
        $caught = $null
        try { $null = Invoke-PrReviewRun $paths }
        catch { $caught = $_ }
        if (-not $caught -or (Get-HarnessFailureKind $caught) -cne $failure.Kind -or -not (Get-HarnessPause $runtime review)) { throw "Capability probe lost its $($failure.Kind) classification or durable review pause." }
        $null = Resume-HarnessTarget $runtime review 'fixture-owner' 'Fixture process is stopped' -ConfirmStopped
    }
    $script:capabilityFailure = $null
    Set-Item Function:Invoke-HarnessProcess $realProcess
    $sourceRepo = Join-Path $fixtureRoot 'fixture-origin'
    New-Item -ItemType Directory -Path $sourceRepo | Out-Null
    $null = Invoke-HarnessGit $sourceRepo @('init', '--quiet')
    [System.IO.File]::WriteAllText((Join-Path $sourceRepo 'source.txt'), 'base fixture')
    $null = Invoke-HarnessGit $sourceRepo @('add', '--', 'source.txt')
    $commitOptions = @('-c', 'user.name=PR Fixture', '-c', 'user.email=pr@example.invalid', '-c', 'commit.gpgSign=false', '-c', "core.hooksPath=$sourceRepo/no-hooks", 'commit', '--quiet', '-m')
    $null = Invoke-HarnessGit $sourceRepo ($commitOptions + @('base fixture'))
    $baseCommit = [string](Invoke-HarnessGit $sourceRepo @('rev-parse', 'HEAD'))
    $null = Invoke-HarnessGit $sourceRepo @('update-ref', 'refs/heads/main', $baseCommit)
    [System.IO.File]::WriteAllText((Join-Path $sourceRepo 'source.txt'), 'changed PR fixture')
    $prHookDirectory = Join-Path $sourceRepo '.git-empty-template'
    New-Item -ItemType Directory -Path $prHookDirectory | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $prHookDirectory 'post-checkout'), "#!/bin/sh`nprintf 'unexpected fixture hook' > ../hook-executed.txt`n")
    [System.IO.File]::WriteAllText((Join-Path $sourceRepo '.gitattributes'), "source.txt filter=pr-fixture`n")
    $null = Invoke-HarnessGit $sourceRepo @('add', '--', 'source.txt', '.git-empty-template/post-checkout', '.gitattributes')
    $null = Invoke-HarnessGit $sourceRepo @('update-index', '--chmod=+x', '--', '.git-empty-template/post-checkout')
    $null = Invoke-HarnessGit $sourceRepo ($commitOptions + @('head fixture'))
    $headCommit = [string](Invoke-HarnessGit $sourceRepo @('rev-parse', 'HEAD'))
    foreach ($number in @(1, 2)) { $null = Invoke-HarnessGit $sourceRepo @('update-ref', "refs/pull/$number/head", $headCommit) }
    $script:providerFixture = [pscustomobject]@{ Commands = [Collections.Generic.List[object]]::new(); PullReads = 0; ChangeAfterReview = $false; FailEvidence = $false; Numbers = @(1); Workers = 0; Guidance = ''; Level = ''; LastWorkspace = ''; Current = $null; Credits = [Collections.Generic.List[object]]::new() }
    $realCommand = ${function:Invoke-PrReviewCommand}
    function Invoke-PrReviewCommand {
        param($Runtime, $Config, $Clock, $Executable, $Arguments, $Directory, $EnvironmentVariables)
        $script:providerFixture.Commands.Add([pscustomobject]@{ executable = $Executable; arguments = @($Arguments); directory = $Directory })
        if ($Executable -ceq 'git') {
            $argumentsCopy = @($Arguments | ForEach-Object { if ($_ -ceq 'https://github.com/owner/repo.git') { $sourceRepo } elseif ($_ -ceq 'protocol.file.allow=never') { 'protocol.file.allow=always' } else { $_ } })
            return & $realCommand -Runtime $Runtime -Config $Config -Clock $Clock -Executable git -Arguments $argumentsCopy -Directory $Directory -EnvironmentVariables $EnvironmentVariables
        }
        if ($Executable -cne 'gh') { throw 'Unexpected fixture launcher.' }
        if ($Arguments[0] -ceq 'auth') { return '' }
        if ($Arguments[0] -ceq 'pr') {
            if ($Arguments -cnotcontains 'sort:updated-desc draft:false') { throw 'Repository discovery lost latest open/non-draft filters.' }
            return ConvertTo-Json -InputObject @($script:providerFixture.Numbers | ForEach-Object { [pscustomobject]@{ url = "https://github.com/owner/repo/pull/$_"; isDraft = $false; updatedAt = '2026-09-15T00:00:00Z' } })
        }
        if ($Arguments -ccontains 'graphql') {
            $second = $Arguments -ccontains 'endCursor=fixture-cursor'
            return @{ data = @{ repository = @{ pullRequest = @{ reviewThreads = @{ nodes = @(@{ id = $(if ($second) { 'thread-2' } else { 'thread-1' }); isResolved = $second; isOutdated = $false; comments = @{ nodes = @(@{ databaseId = $(if ($second) { 101 } else { 1 }) }) } }); pageInfo = @{ hasNextPage = (-not $second); endCursor = $(if ($second) { $null } else { 'fixture-cursor' }) } } } } } } | ConvertTo-Json -Depth 15
        }
        $endpoint = @($Arguments | Where-Object { $_ -like 'repos/*' })[0]
        if ($endpoint -match '/pulls/([12])$') {
            $number = [int]$Matches[1]
            $script:providerFixture.PullReads++
            $head = if ($script:providerFixture.ChangeAfterReview -and $script:providerFixture.PullReads -eq 3) { 'c' * 40 } else { $headCommit }
            return @{ number = $number; state = 'open'; draft = $false; html_url = "https://github.com/owner/repo/pull/$number"; title = 'Fixture PR'; body = 'Untrusted fixture body'; base = @{ sha = $baseCommit; ref = 'main'; repo = @{ full_name = 'owner/repo' } }; head = @{ sha = $head } } | ConvertTo-Json -Depth 8
        }
        if ($script:providerFixture.FailEvidence) { throw 'Fixture evidence unavailable' }
        if ($endpoint -match '/pulls/[12]/comments\?') {
            $comments = if ($endpoint -like '*page=1') { @(1..100 | ForEach-Object { @{ id = $_; body = "Comment $_" } }) } else { @(@{ id = 101; body = 'Last comment' }) }
            return ConvertTo-Json -InputObject @($comments)
        }
        if ($endpoint -match '/(reviews|comments)\?') { return '[]' }
        throw "Unexpected fixture request: $endpoint"
    }
    function Get-PrReviewCapabilities { param($Runtime, $Config, $MaxMinutes); $capabilities }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot, $ReviewGuidance)
        $script:providerFixture.Workers++
        $script:providerFixture.Credits.Add($Config.runner.maxCredits)
        $script:providerFixture.Guidance = $ReviewGuidance
        $script:providerFixture.Level = Get-HarnessReviewLevel $Task
        $script:providerFixture.LastWorkspace = $Workspace
        $script:providerFixture.Current = (Read-HarnessState $Paths).prReviewCurrent
        if (-not $Task.untrustedInput -or $Workspace -ceq $sourceRepo -or ($Snapshot | ConvertFrom-Json).head -cne $headCommit) { throw 'Review lost snapshot isolation or exact head.' }
        [System.IO.File]::SetLastWriteTimeUtc((Join-Path $Workspace 'source.txt'), [datetime]::UtcNow.AddSeconds(2))
        [pscustomobject]@{ verdict = 'clean'; summary = 'Fixture review'; findings = @() }
    }
    $prEntry = Add-PrReviewWatch $paths 'https://github.com/owner/repo/pull/1'
    $filterMarker = Join-Path $fixtureRoot 'snapshot-filter-executed.txt'
    $filterConfig = Join-Path $fixtureRoot 'fixture-global.gitconfig'
    $filterCommand = "printf 'unexpected fixture filter' > '$($filterMarker.Replace('\', '/'))'; cat"
    $null = Invoke-HarnessGit $sourceRepo @('config', '--file', $filterConfig, 'filter.pr-fixture.clean', $filterCommand)
    $env:GIT_CONFIG_GLOBAL = $filterConfig
    $run = Invoke-PrReviewRun $paths
    if (Test-Path -LiteralPath $filterMarker) { throw 'PR snapshot reads loaded a user Git clean filter.' }
    $env:GIT_CONFIG_GLOBAL = $savedGitConfigGlobal
    if (Test-Path -LiteralPath (Join-Path $paths.Workspaces 'hook-executed.txt')) { throw 'PR-supplied content executed as a checkout hook.' }
    if ($run.status -cne 'Completed' -or $run.discovered -ne 1 -or $run.attempted -ne 1 -or $run.results[0].status -cne 'clean' -or $run.results[0].fullPass -or $script:providerFixture.Workers -ne 1) { throw ('PR cycle did not deduplicate and run one bounded review without the Full pass: ' + ($run | ConvertTo-Json -Depth 10)) }
    if (-not (Test-Path -LiteralPath (Join-Path $script:providerFixture.LastWorkspace '.git-empty-template/post-checkout') -PathType Leaf)) { throw 'Checkout preparation removed a PR source file that collided with a controller path.' }
    if ($script:providerFixture.Guidance -notmatch 'Last comment' -or $script:providerFixture.Guidance -notmatch 'thread-2' -or (Invoke-HarnessGit $sourceRepo @('rev-parse', 'HEAD')) -cne $headCommit) { throw 'Evidence pagination or original-checkout preservation failed.' }
    if (@(Invoke-HarnessGit $script:providerFixture.LastWorkspace @('status', '--porcelain')).Count) { throw 'Prepared PR checkout contained untracked controller input.' }
    if ($script:providerFixture.Current.key -cne 'https://github.com/owner/repo/pull/1' -or $script:providerFixture.Current.ownerProcessId -ne $PID -or (Read-HarnessState $runtime).prReviewCurrent) { throw 'The review in progress was not recorded while running and cleared with its result.' }
    $watchView = Get-PrReviewList $paths
    $resultView = Get-PrReviewResults $paths
    $firstResult = @($resultView.reviews | Where-Object key -CEQ 'https://github.com/owner/repo/pull/1')
    $firstWatchers = @($firstResult.watchedBy | Sort-Object) -join ','
    $expectedWatchers = @($readded.id, $prEntry.id | Sort-Object) -join ','
    if ($watchView.entries.Count -ne 2 -or @($watchView.entries | Where-Object { $_.PSObject.Properties['reviews'] }).Count -or $resultView.reviews.Count -ne 1 -or $firstResult.Count -ne 1 -or $firstResult[0].status -cne 'clean' -or $firstWatchers -cne $expectedWatchers) { throw 'The watch view and review results were not separated.' }
    $again = Invoke-PrReviewRun $paths
    if ($again.results[0].status -cne 'Unchanged' -or $script:providerFixture.Workers -ne 1) { throw 'An unchanged completed snapshot was reviewed again.' }
    if ($run.results[0].reviewLevel -cne 'blocking' -or $script:providerFixture.Level -cne 'blocking') { throw 'PR review did not default to the blocking level.' }
    $fullRun = Invoke-PrReviewRun $paths -FullPass
    if ($fullRun.results[0].status -cne 'clean' -or -not $fullRun.results[0].fullPass -or $script:providerFixture.Workers -ne 3 -or $null -ne (Read-HarnessConfig $runtime).prReview.fullPass) { throw 'An ad-hoc full-pass PR review did not run the Full pass, or changed the saved setting.' }
    $afterFull = Invoke-PrReviewRun $paths
    if ($afterFull.results[0].status -cne 'Unchanged' -or $script:providerFixture.Workers -ne 3) { throw 'A result with the Full pass did not cover a later request without it on the same snapshot.' }
    $broadRun = Invoke-PrReviewRun $paths -ReviewLevel broad
    if ($broadRun.results[0].status -cne 'clean' -or $broadRun.results[0].reviewLevel -cne 'broad' -or -not $broadRun.results[0].fullPass -or $script:providerFixture.Level -cne 'broad' -or $script:providerFixture.Workers -ne 5 -or $null -ne (Read-HarnessConfig $runtime).prReview.reviewLevel) { throw 'An ad-hoc broad PR review did not run at broad with the Full pass, or changed the saved level.' }
    $afterBroad = Invoke-PrReviewRun $paths
    if ($afterBroad.results[0].status -cne 'Unchanged' -or $script:providerFixture.Workers -ne 5) { throw 'A broad result did not cover a later blocking request on the same snapshot.' }
    $script:providerFixture.PullReads = 0
    $script:providerFixture.ChangeAfterReview = $true
    $stale = Invoke-PrReviewRun $paths -Again
    if ($stale.results[0].status -cne 'Stale' -or $stale.status -cne 'Partial') { throw 'A remotely changed PR was accepted as current.' }
    $script:providerFixture.ChangeAfterReview = $false
    $script:providerFixture.FailEvidence = $true
    $beforeFailure = $script:providerFixture.Workers
    $failed = Invoke-PrReviewRun $paths
    if ($failed.results[0].status -cne 'blocked' -or $script:providerFixture.Workers -ne $beforeFailure) { throw 'Missing evidence started an agent or was marked clean.' }
    if ((Read-HarnessState $runtime).prReviewCurrent) { throw 'A failed review left its in-progress marker.' }
    $script:providerFixture.FailEvidence = $false
    $retry = Invoke-PrReviewRun $paths
    if ($retry.results[0].status -cne 'clean' -or $script:providerFixture.Workers -ne $beforeFailure + 1) { throw 'A failed snapshot did not remain pending for a later explicit run.' }
    $securityPath = Join-Path $fixtureRoot '.github/skills/differential-review'
    New-Item -ItemType Directory -Path $securityPath -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $securityPath 'SKILL.md'), 'Fixture security methodology only.')
    $securityRun = Invoke-PrReviewRun $paths -SecurityReview
    if (-not $securityRun.results[0].securityReview -or $script:providerFixture.Guidance -notmatch 'Fixture security methodology' -or (Read-HarnessConfig $runtime).prReview.securityReview) { throw 'Ad-hoc security review did not load guidance or changed the saved timer mode.' }
    $marker = [pscustomobject]@{ key = 'https://github.com/owner/repo/pull/1'; repositoryUrl = 'https://github.com/owner/repo'; base = $baseCommit; head = $headCommit; startedAt = [datetimeoffset]::UtcNow.ToString('o'); ownerProcessId = $PID }
    $null = Update-HarnessState $runtime { param($state); $state | Add-Member -NotePropertyName prReviewCurrent -NotePropertyValue $marker -Force }
    $inProgress = @((Get-PrReviewResults $paths).reviews | Where-Object key -CEQ $marker.key)
    # Same PID but a marker older than this process: the recording process ended and its PID was reused.
    $marker.startedAt = ([datetimeoffset](Get-Process -Id $PID).StartTime).AddMinutes(-1).ToString('o')
    $null = Update-HarnessState $runtime { param($state); $state | Add-Member -NotePropertyName prReviewCurrent -NotePropertyValue $marker -Force }
    $interrupted = @((Get-PrReviewResults $paths).reviews | Where-Object key -CEQ $marker.key)
    $null = Update-HarnessState $runtime { param($state); $state.PSObject.Properties.Remove('prReviewCurrent') }
    if ($inProgress.Count -ne 1 -or $inProgress[0].status -cne 'Running' -or $inProgress[0].lastCompleted.status -cne 'clean' -or $interrupted.Count -ne 1 -or $interrupted[0].status -cne 'Interrupted') { throw 'A live review was not shown as Running, or an ended one as Interrupted.' }
    $cycleLock = Enter-HarnessLock $paths.CycleLock
    try { if ((Invoke-PrReviewRun $paths).status -cne 'Busy') { throw 'Concurrent review bypassed the one-list cycle lock.' } }
    finally { $cycleLock.Dispose() }
    Assert-PrFailure { Invoke-PrReviewRun $paths -Scheduled } 'not approved'
    Assert-PrFailure { Invoke-PrReviewRun $paths -Scheduled -ReviewLevel broad } 'without per-tick overrides'
    Assert-PrFailure { Invoke-PrReviewRun $paths -Scheduled -FullPass } 'without per-tick overrides'
    $definition.prReview.maxPullRequests = 1
    $null = Set-PrReviewConfiguration $paths $definition -Apply
    $script:providerFixture.Numbers = @(2, 1)
    $bounded = Invoke-PrReviewRun $paths -Again
    if ($bounded.status -cne 'Bounded' -or $bounded.attempted -ne 1 -or $bounded.deferred -ne 1 -or $bounded.results[0].key -cne 'https://github.com/owner/repo/pull/2') { throw 'Per-cycle bound or latest-PR ordering was lost.' }
    $definition.prReview.maxPullRequests = 2
    $definition.prReview.maxCycleCredits = 1
    $null = Set-PrReviewConfiguration $paths $definition -Apply
    $workersBeforeBudget = $script:providerFixture.Workers
    $creditBounded = Invoke-PrReviewRun $paths -Again
    if ($creditBounded.status -cne 'Bounded' -or $creditBounded.attempted -ne 1 -or $creditBounded.deferred -ne 1 -or $creditBounded.reservedCreditCeiling -ne 1 -or $script:providerFixture.Workers -ne $workersBeforeBudget + 1) { throw 'The exhausted reserved-credit ceiling launched another PR review.' }
    $definition.prReview.maxCycleCredits = 8
    $null = Set-PrReviewConfiguration $paths $definition -Apply
    $unlimitedDefinition = $definition | ConvertTo-Json -Depth 15 | ConvertFrom-Json
    $unlimitedDefinition.runner.PSObject.Properties.Remove('maxCredits')
    $unlimitedDefinition.prReview.PSObject.Properties.Remove('maxCycleCredits')
    $freshPaths = Get-PrReviewPaths (Join-Path $fixtureRoot 'fresh-controller')
    $unlimitedPreview = Set-PrReviewConfiguration $freshPaths $unlimitedDefinition
    if ($null -ne $unlimitedPreview.effectiveRunner.maxCredits -or (Test-Path -LiteralPath $freshPaths.Config)) { throw 'An omitted cycle credit budget became a per-session cap.' }
    $uncappedConfig = Read-HarnessConfig $runtime
    $uncappedConfig.prReview.PSObject.Properties.Remove('maxCycleCredits')
    $uncappedConfig.runner.maxCredits = $null
    Write-HarnessConfig $runtime $uncappedConfig
    $script:providerFixture.Credits.Clear()
    $uncapped = Invoke-PrReviewRun $paths -Again
    if ($uncapped.attempted -ne 2 -or $uncapped.reservedCreditCeiling -ne 0 -or $script:providerFixture.Credits.Count -ne 2 -or @($script:providerFixture.Credits | Where-Object { $null -ne $_ }).Count) { throw 'Without a declared credit budget, PR review sessions received a cap or the cycle stopped on credits.' }
    $null = Set-PrReviewConfiguration $paths $definition -Apply
    $savedSettings = (Read-HarnessConfig $runtime).prReview
    if ($savedSettings.maxCycleCredits -ne 8 -or (Read-HarnessConfig $runtime).runner.maxCredits -ne 2) { throw 'Restoring the declared budgets lost the cycle or per-session credit cap.' }
    $defaults = Get-PrReviewSettings $null
    if (-not $defaults.defaultProfiles -or ($defaults.githubHosts -join ',') -cne 'github.com' -or $null -ne $defaults.maxPullRequests -or $null -ne $defaults.maxCycleMinutes -or $null -ne $defaults.maxCycleCredits -or $defaults.allowScheduled -or $defaults.securityReview -or $defaults.fullPass) { throw 'Unsaved PR settings did not default to github.com, no limits, no schedule, no Full pass, and the review model list.' }
    if (-not (Get-PrReviewSettings ([pscustomobject]@{ fullPass = $true })).fullPass) { throw 'A saved fullPass setting was not kept.' }
    Assert-PrFailure { Assert-PrReviewSettings ([pscustomobject]@{ fullPass = 'yes' }) } 'fullPass must be true or false'
    if ($defaults.reviewLevel -cne 'blocking' -or (Get-PrReviewSettings ([pscustomobject]@{ reviewLevel = 'broad' })).reviewLevel -cne 'broad') { throw 'The PR review level did not default to blocking or keep a saved broad level.' }
    if ((Get-PrReviewSettings ([pscustomobject]@{ reviewLevel = 'critical' })).reviewLevel -cne 'blocking') { throw 'A PR review level saved as critical was not read as blocking.' }
    Assert-PrFailure { Assert-PrReviewSettings ([pscustomobject]@{ reviewLevel = 'deep' }) } 'reviewLevel must be blocking or broad'
    $defaultChoice = Select-PrReviewProfile ([pscustomobject]@{ prReview = $null }) $capabilities
    if ($defaultChoice.model -cne 'gpt-fixture-top' -or $defaultChoice.effort -cne 'max' -or $defaultChoice.context -cne 'long_context' -or (@($defaultChoice.options).model -join ',') -cne 'gpt-fixture-top,gpt-fixture-next,claude-opus-fixture-top') { throw 'The default PR reviewer did not come from the review model list, strongest first.' }
    $narrowedChoice = Select-PrReviewProfile ([pscustomobject]@{ prReview = $null; restrictions = [pscustomobject]@{ allowedModels = @('claude-opus-fixture-top') } }) $capabilities
    if ($narrowedChoice.model -cne 'claude-opus-fixture-top' -or @($narrowedChoice.options).Count -ne 1) { throw 'allowedModels did not narrow the default PR models.' }
    $fixedChoice = Select-PrReviewProfile ([pscustomobject]@{ prReview = $null; restrictions = [pscustomobject]@{ allowedModels = @('claude-opus-unlisted') } }) $capabilities
    if ($fixedChoice.model -cne 'claude-opus-unlisted') { throw 'An allowed model that the default list does not have was ignored.' }
    if ((Select-PrReviewProfile (Read-HarnessConfig $runtime) $capabilities).PSObject.Properties['options']) { throw 'Saved PR profiles gained automatic model fallback.' }
    $partialPreview = Set-PrReviewConfiguration $freshPaths ([pscustomobject]@{ prReview = [pscustomobject]@{ allowScheduled = $true } })
    if ($partialPreview.selection.model -cne 'gpt-fixture-top' -or $null -ne $partialPreview.effectiveRunner.maxMinutes -or $null -ne $partialPreview.effectiveRunner.maxCredits -or (Test-Path -LiteralPath $freshPaths.Config)) { throw 'A partial PR configuration did not keep defaults for omitted settings.' }
    Assert-PrFailure { Set-PrReviewConfiguration $freshPaths ([pscustomobject]@{ schedule = 'daily' }) } 'accepts only runner and prReview'
    $zeroRoot = Join-Path $fixtureRoot 'zero-config'
    New-Item -ItemType Directory -Path (Join-Path $zeroRoot '.github/skills/rules/references') -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $zeroRoot '.github/skills/rules/references/core.md'), 'Fixture rules for the unconfigured controller.')
    $zeroPaths = Get-PrReviewPaths $zeroRoot
    $script:providerFixture.Credits.Clear()
    $workersBeforeZero = $script:providerFixture.Workers
    $zeroRun = Invoke-PrReviewRun $zeroPaths -Url 'https://github.com/owner/repo/pull/1'
    $zeroRuntime = Get-HarnessPaths $zeroRoot
    $zeroConfig = Read-HarnessConfig $zeroRuntime
    $zeroRecord = @((Read-HarnessState $zeroRuntime).prReviews)[-1]
    if ($zeroRun.status -cne 'Completed' -or $zeroRun.results[0].status -cne 'clean' -or $script:providerFixture.Workers -ne $workersBeforeZero + 1) { throw ('A PR review without saved settings did not run: ' + ($zeroRun | ConvertTo-Json -Depth 8)) }
    if ($null -ne $zeroConfig.prReview -or $zeroConfig.boardPath -cne 'reports' -or $zeroRecord.model -cne 'gpt-fixture-top' -or $zeroRecord.effort -cne 'max' -or @($script:providerFixture.Credits | Where-Object { $null -ne $_ }).Count) { throw 'The first run saved settings, misplaced reports, or used a model or cap other than the defaults.' }
    $zeroResults = Get-PrReviewResults $zeroPaths
    if (-not $zeroResults.configured -or @($zeroResults.reviews).Count -ne 1 -or $zeroResults.reviews[0].status -cne 'clean') { throw 'Results did not show a review made without saved settings.' }
    $null = Add-PrReviewWatch $zeroPaths 'https://github.com/owner/repo/pull/1'
    Assert-PrFailure { Invoke-PrReviewRun $zeroPaths -Scheduled } 'Save allowScheduled: true'
    $reportsBeforeRemove = @((Read-HarnessState $runtime).prReviews).Count
    $null = Remove-PrReviewWatch $paths $readded.id -Apply
    if (@((Read-HarnessState $runtime).prReviews).Count -ne $reportsBeforeRemove -or -not (Test-Path -LiteralPath $run.results[0].report)) { throw 'Removing a watch deleted review evidence.' }
    if ((Read-HarnessState $runtime).prReviews -isnot [array]) { throw 'PR history lost its array schema.' }
    $adHocKey = 'https://github.com/owner/repo/pull/2'
    $adHoc = Invoke-PrReviewRun $paths -Url $adHocKey -Again
    if ($adHoc.results[0].status -cne 'clean' -or @((Get-PrReviewList $paths).entries | Where-Object url -CEQ $adHocKey).Count) { throw 'An ad-hoc review failed or added a watch entry.' }
    $afterRemove = Get-PrReviewResults $paths
    $adHocResult = @($afterRemove.reviews | Where-Object key -CEQ $adHocKey)
    $watchedResult = @($afterRemove.reviews | Where-Object key -CEQ 'https://github.com/owner/repo/pull/1')
    if ($adHocResult.Count -ne 1 -or $adHocResult[0].status -cne 'clean' -or @($adHocResult[0].watchedBy).Count -or (@($watchedResult[0].watchedBy) -join ',') -cne $prEntry.id -or $afterRemove.reviews[0].key -cne $adHocKey) { throw 'Review results lost an unwatched ad-hoc review, its watch marks, or newest-first order.' }
    $script:timerFixture = [pscustomobject]@{ Tasks = @([pscustomobject]@{ TaskName = 'Unrelated fixture task'; TaskPath = '\'; Description = 'Preserve'; State = 'Ready' }); Writes = 0 }
    function Get-ScheduledTask { param($TaskPath); $script:timerFixture.Tasks }
    function New-ScheduledTaskAction { param($Execute, $Argument); [pscustomobject]@{ Execute = $Execute; Arguments = $Argument } }
    function New-ScheduledTaskTrigger { param([switch]$Once, $At, $RepetitionInterval); [pscustomobject]@{ At = $At; Repetition = [pscustomobject]@{ Interval = [System.Xml.XmlConvert]::ToString([timespan]$RepetitionInterval) } } }
    function New-ScheduledTaskSettingsSet { param($MultipleInstances, [switch]$StartWhenAvailable, [switch]$AllowStartIfOnBatteries, [switch]$DontStopIfGoingOnBatteries, $ExecutionTimeLimit); [pscustomobject]@{ Instances = $MultipleInstances; Limit = $ExecutionTimeLimit } }
    function New-ScheduledTaskPrincipal { param($UserId, $LogonType, $RunLevel); [pscustomobject]@{ UserId = $UserId; LogonType = $LogonType; RunLevel = $RunLevel } }
    function Register-ScheduledTask {
        param($TaskName, $TaskPath, $Action, $Trigger, $Settings, $Principal, $Description, [switch]$Force)
        $script:timerFixture.Writes++
        $script:timerFixture.Tasks = @($script:timerFixture.Tasks | Where-Object TaskName -INE $TaskName) + @([pscustomobject]@{ TaskName = $TaskName; TaskPath = $TaskPath; Description = $Description; State = 'Ready'; Actions = @($Action); Triggers = @($Trigger); Settings = $Settings; Principal = $Principal })
    }
    function Disable-ScheduledTask { param($TaskName, $TaskPath); $script:timerFixture.Writes++; ($script:timerFixture.Tasks | Where-Object TaskName -IEQ $TaskName).State = 'Disabled' }
    function Enable-ScheduledTask { param($TaskName, $TaskPath); $script:timerFixture.Writes++; ($script:timerFixture.Tasks | Where-Object TaskName -IEQ $TaskName).State = 'Ready' }
    $runnerPath = Join-Path $PSScriptRoot '../skills/github/pr-review/scripts/pr-review.ps1'
    $timerStatus = Invoke-PrReviewTimer $paths -Action Status -RunnerPath $runnerPath
    if ($timerStatus.exists -or $script:timerFixture.Writes) { throw 'Timer inspection created a schedule.' }
    Assert-PrFailure { Invoke-PrReviewTimer $paths -RunnerPath $runnerPath } 'No single saved cadence'
    Assert-PrFailure { Invoke-PrReviewTimer $paths -IntervalDays 0.5 -RunnerPath $runnerPath -Apply } 'not approved'
    $definition.prReview.allowScheduled = $true
    $null = Set-PrReviewConfiguration $paths $definition -Apply
    $previewTimer = Invoke-PrReviewTimer $paths -IntervalDays 0.5 -RunnerPath $runnerPath
    if (-not $previewTimer.preview -or $script:timerFixture.Writes) { throw 'Timer preview performed a scheduler write.' }
    $created = Invoke-PrReviewTimer $paths -IntervalDays 0.5 -RunnerPath $runnerPath -Apply
    $null = Add-PrReviewWatch $paths 'https://github.com/owner/another-repository'
    $updated = Invoke-PrReviewTimer $paths -IntervalDays 0.25 -RunnerPath $runnerPath -Apply
    $savedTimer = $script:timerFixture.Tasks | Where-Object TaskName -CEQ $created.taskName
    if ($created.taskName -cne $updated.taskName -or $script:timerFixture.Tasks.Count -ne 2 -or $savedTimer.Actions[0].Arguments -notmatch '-Action Review.*-Scheduled' -or $savedTimer.Actions[0].Arguments -match '-Url|-Selector' -or $savedTimer.Settings.Instances -cne 'IgnoreNew' -or $savedTimer.Principal.RunLevel -cne 'Limited') { throw 'Timer setup created per-target tasks or lost the whole-list non-elevated worker.' }
    if ($savedTimer.Actions[0].Arguments -notmatch '-NonInteractive -WindowStyle Hidden -File') { throw 'PR timers must request hidden noninteractive PowerShell.' }
    $reused = Invoke-PrReviewTimer $paths -RunnerPath $runnerPath
    if ($reused.intervalDays -ne 0.25) { throw 'Bare timer setup did not reuse its one saved cadence.' }
    $triggerBefore = $savedTimer.Triggers[0].Repetition.Interval
    $null = Invoke-PrReviewTimer $paths -Action Disable -RunnerPath $runnerPath -Apply
    $null = Invoke-PrReviewTimer $paths -Action Resume -RunnerPath $runnerPath -Apply
    if ($savedTimer.Triggers[0].Repetition.Interval -cne $triggerBefore -or $script:timerFixture.Tasks[0].State -cne 'Ready') { throw 'Resume changed the cadence or touched an unrelated task.' }
    $savedTimer.Description = 'Foreign ownership'
    Assert-PrFailure { Invoke-PrReviewTimer $paths -IntervalDays 1 -RunnerPath $runnerPath -Apply } 'different ownership'
    Write-Output 'One-timer checks passed: whole-list worker, stable current-user identity, preview, fractional cadence/reuse, upsert, disable/resume, ownership verification, and unrelated-task preservation. All schedules were fake.'
    Write-Output 'PR review checks passed: user-wide list, approved maximum profiles, complete pagination, deduplication, isolated Git snapshots, unchanged skipping, pending failures/stale heads, cycle bounds, locks, and separate watch/result views with Running/Interrupted status. All GitHub and AI calls were fake.'
}
finally {
    $env:SKILLVAULT_OWNERSHIP_ROOT = $savedFixtureOwnershipRoot
    $env:GIT_CONFIG_GLOBAL = $savedGitConfigGlobal
    $env:SKILLVAULT_REVIEW_MODELS = $savedReviewModels
    Remove-Item -LiteralPath $reviewModelsFixture -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $fixtureRoot) { Remove-Item -LiteralPath $fixtureRoot -Recurse -Force }
}