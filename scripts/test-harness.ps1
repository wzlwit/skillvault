param([switch]$LayoutOnly, [switch]$BoardNameOnly, [switch]$ProcessOnly)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\skills\planning\harness-runtime\scripts\harness-store.ps1')
. (Join-Path $PSScriptRoot '..\skills\planning\harness-runtime\scripts\harness-runner.ps1')
$fixtureRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('harness-' + [guid]::NewGuid().ToString('N'))
$savedFixtureOwnershipRoot = $env:SKILLVAULT_OWNERSHIP_ROOT
$env:SKILLVAULT_OWNERSHIP_ROOT = Join-Path $fixtureRoot 'runtime-ownership'
$bundledReviewModels = Join-Path $PSScriptRoot '..\skills\planning\harness-runtime\scripts\review-models.json'
$savedReviewModels = $env:SKILLVAULT_REVIEW_MODELS
$reviewModelsFixture = Join-Path ([System.IO.Path]::GetTempPath()) ('harness-review-models-' + [guid]::NewGuid().ToString('N') + '.json')
$env:SKILLVAULT_REVIEW_MODELS = $reviewModelsFixture
# These fixtures replace runtime functions, which a background test thread would not see.
$savedInlineValidation = $env:SKILLVAULT_INLINE_VALIDATION
$env:SKILLVAULT_INLINE_VALIDATION = '1'
$originalInvokeHarnessAgent = ${function:Invoke-HarnessAgent}

function Assert-HarnessFailure {
    param([scriptblock]$Operation, [string]$Expected)
    $failed = $false
    try { & $Operation | Out-Null }
    catch {
        $failed = $true
        if ($_.Exception.Message -notlike "*$Expected*") { throw }
    }
    if (-not $failed) { throw "Expected failure: $Expected" }
}

function Test-HarnessProcessBehavior {
    param([string]$Directory)
    $windowOptions = @(${function:Start-HarnessProcess}.Ast.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and $node.Left.Extent.Text -ceq '$start.CreateNoWindow'
    }, $true))
    if ($windowOptions.Count -ne 1 -or $windowOptions[0].Right.Extent.Text.Trim() -cne '$true') { throw 'Child processes must explicitly disable new console windows before running fixtures.' }
    $processResult = Invoke-HarnessProcess -Executable 'pwsh' -Arguments @('-NoProfile', '-NonInteractive', '-Command', '[Console]::Out.Write("fixture out"); [Console]::Error.Write("fixture err"); exit 7') -Directory $Directory -MaxMinutes 1
    if ($processResult.ExitCode -ne 7 -or $processResult.Output -cne 'fixture out' -or $processResult.Error -cne 'fixture err') { throw 'Actual subprocess handling lost exit code or output streams.' }
    $nativeBudgetResult = Invoke-HarnessProcess -Executable pwsh -Arguments @('-NoProfile', '-NonInteractive', '-Command', '[Console]::Out.Write("native limit"); exit 0') -Directory $Directory
    if ($nativeBudgetResult.ExitCode -ne 0 -or $nativeBudgetResult.Output -cne 'native limit') { throw 'An omitted process budget was converted to an invalid zero limit.' }
    $savedApproval = $env:COPILOT_ALLOW_ALL
    try {
        $env:COPILOT_ALLOW_ALL = 'fixture-approval'
        $permissionProbe = @('-NoProfile', '-NonInteractive', '-Command', '[Console]::Out.Write($env:COPILOT_ALLOW_ALL)')
        $inheritedProcess = Invoke-HarnessProcess -Executable pwsh -Arguments $permissionProbe -Directory $Directory -MaxMinutes 1 -InheritPermissions
        $isolatedProcess = Invoke-HarnessProcess -Executable pwsh -Arguments $permissionProbe -Directory $Directory -MaxMinutes 1
        if ($inheritedProcess.Output -cne 'fixture-approval' -or $isolatedProcess.Output -or $inheritedProcess.ExitCode -ne 0 -or $isolatedProcess.ExitCode -ne 0) { throw 'Native permission inheritance or reviewer environment isolation was lost.' }
    }
    finally { $env:COPILOT_ALLOW_ALL = $savedApproval }
    $largeInput = 'Fixture input ' * 8000
    $inputResult = Invoke-HarnessProcess -Executable pwsh -Arguments @('-NoProfile', '-NonInteractive', '-Command', '[Console]::Out.Write([Console]::In.ReadToEnd().Length)') -Directory $Directory -MaxMinutes 1 -InputText $largeInput
    if ($inputResult.ExitCode -ne 0 -or [int]$inputResult.Output -ne $largeInput.Length) { throw 'Large worker standard input was truncated or blocked.' }
    # The Copilot CLI is often an npm .ps1 shim. Its prompt goes on standard input, larger than any command line,
    # and must keep characters outside the console code page; the shim's exit code must still reach the runner.
    $shim = Join-Path $Directory 'stdin-shim.ps1'
    [IO.File]::WriteAllLines($shim, @(
        '$text = @($input) -join "`n"'
        '[pscustomobject]@{ arguments = @($args); text = $text } | ConvertTo-Json -Compress -Depth 3 -EscapeHandling EscapeNonAscii'
        'exit 3'
    ))
    $shimText = "Check $([char]0x4E2D)$([char]0x6587) caf$([char]0xE9) $([char]0x2014) $([char]0x2713) $([char]0xD83D)$([char]0xDE80)`nnext line`n" + ('d' * 40000)
    $shimArguments = @('-C', 'C:\dir with space', '--model', 'gpt-fixture', '-File', '--', '', '-C:inline', '--%', "it's", '$(Get-Date)', '--allow-tool=shell(npm run test:*)')
    $shimResult = Invoke-HarnessProcess -Executable $shim -Arguments $shimArguments -Directory $Directory -MaxMinutes 1 -InputText $shimText
    $shimEcho = $shimResult.Output | ConvertFrom-Json
    if ($shimResult.ExitCode -ne 3 -or $shimEcho.text -cne $shimText -or (@($shimEcho.arguments) -join '|') -cne ($shimArguments -join '|')) { throw 'A script launcher lost standard input that is longer than a command line, characters outside the console code page, its arguments, or its exit code.' }
    $timedProbe = '$started = [DateTime]::UtcNow.Ticks; Start-Sleep -Milliseconds 1500; [Console]::Out.Write(("{0}:{1}:{2}" -f "NAME", $started, [DateTime]::UtcNow.Ticks))'
    $group = @(Invoke-HarnessProcessGroup -Launches @(
        @{ Executable = 'pwsh'; Arguments = @('-NoProfile', '-NonInteractive', '-Command', $timedProbe.Replace('NAME', 'first')); Directory = $Directory; MaxMinutes = 1 }
        @{ Executable = 'pwsh'; Arguments = @('-NoProfile', '-NonInteractive', '-Command', $timedProbe.Replace('NAME', 'second')); Directory = $Directory; MaxMinutes = 1 }
    ))
    $spans = @($group | ForEach-Object { $parts = $_.Output -split ':'; [pscustomobject]@{ name = $parts[0]; start = [long]$parts[1]; end = [long]$parts[2] } })
    if ($group.Count -ne 2 -or @($group | Where-Object ExitCode -NE 0).Count -or ($spans.name -join ',') -cne 'first,second') { throw 'A parallel process group lost a result, its exit status, or launch order.' }
    if ([Math]::Max($spans[0].start, $spans[1].start) -ge [Math]::Min($spans[0].end, $spans[1].end)) { throw 'Parallel reviewer processes ran one after the other instead of overlapping.' }
    $mixed = @(Invoke-HarnessProcessGroup -Launches @(
        @{ Executable = 'pwsh'; Arguments = @('-NoProfile', '-NonInteractive', '-Command', 'Start-Sleep -Seconds 60'); Directory = $Directory; MaxMinutes = 0.03 }
        @{ Executable = 'pwsh'; Arguments = @('-NoProfile', '-NonInteractive', '-Command', '[Console]::Out.Write("quick")'); Directory = $Directory; MaxMinutes = 1 }
    ))
    if ($mixed[0].ExitCode -ne 124 -or -not $mixed[0].TimedOut -or $mixed[1].ExitCode -ne 0 -or $mixed[1].Output -cne 'quick' -or $mixed[1].TimedOut) { throw 'A parallel process timeout did not stay limited to its own process.' }
}

try {
    New-Item -ItemType Directory -Path $fixtureRoot | Out-Null
    '{"families":[{"id":"gpt","label":"GPT","pattern":"gpt-*","models":[]},{"id":"claude-opus","label":"Claude Opus","pattern":"claude-opus-*","models":[]}]}' | Set-Content -LiteralPath $env:SKILLVAULT_REVIEW_MODELS -Encoding UTF8
    if ($ProcessOnly) {
        Test-HarnessProcessBehavior -Directory $fixtureRoot
        Write-Output 'Process checks passed: no-window launch, output, errors, exit status, permission isolation, standard input, and parallel groups.'
        return
    }
    if ($BoardNameOnly) {
        $project = Join-Path $fixtureRoot 'DAS Platform'
        New-Item -ItemType Directory -Path $project | Out-Null
        $paths = Get-HarnessPaths $project
        $config = Initialize-Harness $paths
        $currentPath = Get-HarnessCurrentPath $paths $config
        if (-not (Test-Path $currentPath) -or (Test-Path (Join-Path (Get-HarnessBoard $paths $config) 'current.csv')) -or
            (Get-HarnessProjectSlug $paths) -cne 'das-platform' -or (Read-HarnessConfig $paths).currentFileName -cne 'current-das-platform.csv') { throw 'Configured board naming did not produce one project-qualified canonical file.' }
        if ([IO.File]::ReadAllText((Join-Path $paths.Control 'README.md')) -notmatch 'board/current-das-platform\.csv') { throw 'Navigation did not follow the configured current filename.' }
        foreach ($invalid in @('../current-other.csv', 'history.csv', 'current[das].csv', '', 'current-das.csv/other', 'C:\current-das.csv')) {
            Assert-HarnessFailure { Get-HarnessCurrentFileName ([pscustomobject]@{ currentFileName = $invalid }) } 'currentFileName'
        }
        $legacyRoot = Join-Path $fixtureRoot 'legacy'
        New-Item -ItemType Directory -Path $legacyRoot | Out-Null
        $legacyPaths = Get-HarnessPaths $legacyRoot -LayoutVersion 1
        $legacy = Initialize-Harness $legacyPaths
        Write-HarnessViews $legacyPaths $legacy (Read-HarnessState $legacyPaths)
        if ((Get-HarnessCurrentFileName (Read-HarnessConfig $legacyPaths)) -cne 'current.csv' -or -not (Test-Path (Get-HarnessCurrentPath $legacyPaths $legacy))) { throw 'Legacy controllers did not preserve their current.csv filename.' }
        $task = Add-HarnessTask $paths -Title 'Preserve identity' -Description 'Keep the same work' -Scope fixture -Acceptance 'Same task and queue'
        $stateBefore = [IO.File]::ReadAllText($paths.State)
        $configBefore = [IO.File]::ReadAllText($paths.Config)
        $preview = Set-HarnessCurrentFileName $paths 'current-service.csv'
        if (-not $preview.preview -or (Test-Path $preview.destination) -or [IO.File]::ReadAllText($paths.Config) -cne $configBefore) { throw 'Board rename preview wrote files.' }
        $writer = ${function:Write-HarnessNavigation}
        try {
            function Write-HarnessNavigation { throw 'Injected navigation failure.' }
            Assert-HarnessFailure { Set-HarnessCurrentFileName $paths 'current-service.csv' -Apply } 'Injected navigation failure'
        }
        finally { Set-Item Function:Write-HarnessNavigation -Value $writer }
        if ([IO.File]::ReadAllText($paths.Config) -cne $configBefore -or -not (Test-Path $currentPath) -or (Test-Path $preview.destination)) { throw 'Failed rename did not roll back its files and configuration.' }
        $dispatcher = Join-Path $PSScriptRoot '../skills/planning/harness-runtime/scripts/harness.ps1'
        $renamed = & $dispatcher -ProjectPath $project -Action Board -CurrentFileName 'current-service.csv' -Apply | ConvertFrom-Json
        if ($renamed.status -cne 'Renamed' -or (Test-Path $currentPath) -or -not (Test-Path $renamed.destination) -or [IO.File]::ReadAllText($paths.State) -cne $stateBefore -or
            @(Import-Csv $renamed.destination)[0].id -cne $task.id) { throw 'Rename lost records, changed task state, or left duplicate canonical boards.' }
        Assert-HarnessFailure { Initialize-Harness $paths -CurrentFileName 'current-other.csv' } 'Init does not rename'
        [IO.File]::WriteAllText((Join-Path (Get-HarnessBoard $paths $config) 'current-collision.csv'), 'Preserve unrelated file')
        Assert-HarnessFailure { Set-HarnessCurrentFileName $paths 'current-collision.csv' -Apply } 'already exists'
        $config = Read-HarnessConfig $paths
        $config.monitoring.monitors = @([pscustomobject]@{ name = 'design'; kind = 'discovery'; source = [pscustomobject]@{ type = 'folder'; path = 'design' }; environment = 'local'; maxMinutes = 1; maxAgeMinutes = 60; verification = [pscustomobject]@{ enabled = $false } })
        Write-HarnessConfig $paths $config
        $null = Update-HarnessState $paths {
            param($saved)
            $saved | Add-Member -NotePropertyName monitoring -NotePropertyValue ([pscustomobject]@{ candidates = @([pscustomobject]@{ id = 'C-001'; title = 'Design concern'; monitor = 'design'; taskId = $task.id; source = $task.source; disposition = 'Deferred'; lastSeenAt = [datetimeoffset]::UtcNow.ToString('o') }); latest = @() })
        }
        $canonicalBefore = [IO.File]::ReadAllText($renamed.destination)
        $stateBefore = [IO.File]::ReadAllText($paths.State)
        $exportPreview = Export-HarnessCurrentView $paths 'planning' @('design')
        if (-not $exportPreview.preview -or (Test-Path $exportPreview.path)) { throw 'Filtered-view preview created an artifact.' }
        $exported = & $dispatcher -ProjectPath $project -Action Board -ViewTopic planning -ViewMonitors design -Apply | ConvertFrom-Json
        if ([IO.Path]::GetFileName($exported.path) -cne 'current-service-planning.csv' -or @(Import-Csv $exported.path).Count -ne 1 -or
            [IO.File]::ReadAllText($renamed.destination) -cne $canonicalBefore -or [IO.File]::ReadAllText($paths.State) -cne $stateBefore) { throw 'Filtered export changed canonical data or lost its explicit scope.' }
        Assert-HarnessFailure { Export-HarnessCurrentView $paths planning @('unknown') -Apply } 'exact configured monitor'
        $held = Enter-HarnessLock $paths.RunLock
        try { Assert-HarnessFailure { Set-HarnessCurrentFileName $paths 'current-busy.csv' -Apply } 'busy' }
        finally { $held.Dispose() }
        $null = Update-HarnessState $paths { param($saved); $saved.active = [pscustomobject]@{ taskId = $task.id; runId = 'active' } }
        Assert-HarnessFailure { Set-HarnessCurrentFileName $paths 'current-active.csv' -Apply } 'active work'
        $null = Update-HarnessState $paths { param($saved); $saved.active = $null }
        $reference = Set-HarnessReference $paths -Source $renamed.destination -Note 'Canonical board link'
        $decisionHelper = Join-Path $PSScriptRoot '../skills/planning/harness-decide/scripts/harness-decide.ps1'
        $decision = & $decisionHelper -ProjectPath $project -Action Record -Question 'Which board?' -Choice 'Canonical' -Owner Fixture -Reference $renamed.destination | ConvertFrom-Json
        $linkedRename = Set-HarnessCurrentFileName $paths 'current-linked.csv' -Apply
        if (((Read-HarnessState $paths).references | Where-Object id -CEQ $reference.id).source -cne $linkedRename.destination -or
            (Import-Csv (Join-Path (Get-HarnessBoard $paths $config) 'decisions.csv')).reference -cne $linkedRename.destination) { throw 'Stored board reference or decision links did not follow the explicit rename.' }
        . (Join-Path $PSScriptRoot '../skills/planning/harness-runtime/scripts/harness-move.ps1')
        function Get-ScheduledTask { param($TaskPath); @() }
        $movedProject = Join-Path $fixtureRoot 'Renamed Parent'
        New-Item -ItemType Directory -Path $movedProject | Out-Null
        $moved = Move-HarnessRoot $paths $movedProject -SchedulerRoot (Join-Path $fixtureRoot 'scheduler') -Apply
        $movedPaths = Get-HarnessPaths $movedProject
        $movedConfig = Read-HarnessConfig $movedPaths
        if ($moved.status -cne 'Moved' -or $movedConfig.currentFileName -cne 'current-linked.csv' -or -not (Test-Path (Get-HarnessCurrentPath $movedPaths $movedConfig))) { throw 'Relocation changed the persisted board filename or lost its projection.' }
        $snapshotProject = Join-Path $fixtureRoot 'snapshot'
        New-Item -ItemType Directory -Path $snapshotProject | Out-Null
        $snapshotPaths = Get-HarnessPaths $snapshotProject
        $snapshotConfig = Initialize-Harness $snapshotPaths
        $snapshotConfig = Set-HarnessBoard $snapshotPaths '.'
        Write-HarnessViews $snapshotPaths $snapshotConfig (Read-HarnessState $snapshotPaths)
        $null = Invoke-HarnessGit $snapshotProject @('init', '--quiet')
        $null = Invoke-HarnessGit $snapshotProject @('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '--allow-empty', '--quiet', '-m', 'Fixture')
        [IO.File]::WriteAllText((Join-Path $snapshotProject 'current.csv'), 'Unrelated source file must be reviewed')
        $snapshot = Get-HarnessSnapshot $snapshotPaths $snapshotConfig $snapshotProject -RepositoryRoot $snapshotProject | ConvertFrom-Json
        if (@($snapshot.untracked | Where-Object path -CEQ $snapshotConfig.currentFileName).Count -or @($snapshot.untracked | Where-Object path -CEQ 'current.csv').Count -ne 1) { throw 'Snapshot exclusion did not distinguish the owned current filename from unrelated source files.' }
        Write-Output 'Board naming checks passed: configured canonical path, navigation, project slug, legacy fallback, and path/reserved-file rejection.'
        return
    }
    if ($LayoutOnly) {
        $paths = Get-HarnessPaths $fixtureRoot
        $config = Initialize-Harness $paths
        if (-not (Test-Path (Join-Path $paths.Control 'config/project.json')) -or -not (Test-Path (Join-Path $paths.Control 'runtime/state.json')) -or
            (Test-Path (Join-Path $paths.Control 'config.json'))) { throw 'Declarative initialization did not separate configuration and runtime state.' }
        $definition = [pscustomobject]@{
            name = 'fixture'; kind = 'discovery'; source = [pscustomobject]@{ type = 'folder'; path = 'design' }
            environment = 'local'; maxMinutes = 1; maxAgeMinutes = 60; response = 'report-only'
        }
        $config | Add-Member -NotePropertyName monitoring -NotePropertyValue ([pscustomobject]@{ monitors = @($definition) })
        $config | Add-Member -NotePropertyName restrictions -NotePropertyValue ([pscustomobject]@{ maxTasksPerCycle = 2 })
        Write-HarnessConfig $paths $config
        $projectFile = Read-HarnessConfigObject $paths.Config
        if ($projectFile.PSObject.Properties['monitoring'] -or $projectFile.PSObject.Properties['restrictions']) { throw 'Domain settings were duplicated into project configuration.' }
        $monitorPath = Join-Path $paths.Control 'config/monitors.json'
        $declaration = Read-HarnessConfigObject $monitorPath
        $declaration.monitors[0].maxAgeMinutes = 10
        Write-HarnessJson $monitorPath $declaration
        Assert-HarnessFailure { Write-HarnessConfig $paths $config } 'Configuration declarations changed'
        $loaded = Read-HarnessConfig (Get-HarnessPaths $fixtureRoot)
        if ($loaded.monitoring.monitors[0].maxAgeMinutes -ne 10 -or $loaded.restrictions.maxTasksPerCycle -ne 2) { throw 'Direct declaration edits were not authoritative.' }
        $stateBefore = [IO.File]::ReadAllText($paths.State)
        $null = Initialize-Harness (Get-HarnessPaths $fixtureRoot)
        if ([IO.File]::ReadAllText($paths.State) -cne $stateBefore) { throw 'Reconnect modified task state.' }
        Write-HarnessViews $paths $loaded (Read-HarnessState $paths)
        if (-not (Test-Path (Get-HarnessCurrentPath $paths $loaded))) { throw 'The declarative layout did not separate board views.' }
        if (-not (Test-Path (Join-Path $paths.Control 'README.md'))) { throw 'The new controller lacks its navigation entry point.' }
        $decisionHelper = Join-Path $PSScriptRoot '../skills/planning/harness-decide/scripts/harness-decide.ps1'
        $null = & $decisionHelper -ProjectPath $fixtureRoot -Action Record -Question 'Layout fixture?' -Choice 'Accepted' -Owner Fixture
        if (-not (Test-Path (Join-Path $paths.Control 'board/decisions.csv'))) { throw 'Decision records ignored the declarative board location.' }
        $standaloneRoot = Join-Path $fixtureRoot 'standalone-decisions'
        New-Item -ItemType Directory -Path $standaloneRoot | Out-Null
        $null = & $decisionHelper -ProjectPath $standaloneRoot -Action Record -Question 'Existing decision?' -Choice 'Preserve' -Owner Fixture
        $standalonePaths = Get-HarnessPaths $standaloneRoot
        $standaloneRegister = Join-Path $standalonePaths.Control 'decisions.csv'
        $standaloneBefore = [IO.File]::ReadAllText($standaloneRegister)
        $standaloneConfig = Initialize-Harness $standalonePaths
        $standaloneView = & $decisionHelper -ProjectPath $standaloneRoot -Filter All | ConvertFrom-Json
        if ((Get-HarnessBoard $standalonePaths $standaloneConfig) -ine $standalonePaths.Control -or $standaloneView.Recent[0].choice -cne 'Preserve' -or
            [IO.File]::ReadAllText($standaloneRegister) -cne $standaloneBefore) { throw 'Initialization hid or moved standalone decision records.' }
        $reportPath = Get-HarnessReportPath $paths $loaded 'run-fixture' Monitor ([datetimeoffset]'2026-09-25T12:34:56Z')
        if ([IO.Path]::GetRelativePath($paths.Control, $reportPath).Replace('\', '/') -cne 'history/2026-09/20260925T123456000Z-monitor-run-fixture.md') { throw 'Run evidence did not use the monthly readable naming contract.' }
        . (Join-Path $PSScriptRoot '../skills/planning/harness-runtime/scripts/harness-maintenance.ps1')
        if (-not (Test-HarnessOwnedHistoryPath (Get-HarnessBoard $paths $loaded) $reportPath 'run-fixture' -HistoryRoot (Get-HarnessHistoryRoot $paths $loaded)) -or
            (Test-HarnessOwnedHistoryPath (Get-HarnessBoard $paths $loaded) $reportPath 'another-run' -HistoryRoot (Get-HarnessHistoryRoot $paths $loaded))) { throw 'Retention lost exact report ownership in the dated layout.' }
        $policyPath = Join-Path $fixtureRoot 'policy-input.json'
        Write-HarnessJson $policyPath ([pscustomobject]@{ maxTasksPerCycle = 4 })
        $dispatcher = Join-Path $PSScriptRoot '..\skills\planning\harness-runtime\scripts\harness.ps1'
        $null = & $dispatcher -ProjectPath $fixtureRoot -Action Restrict -PolicyAction Declare -DefinitionPath $policyPath -Apply -Actor Fixture -Reason 'Test policy storage'
        if ((Read-HarnessConfigObject (Join-Path $paths.Control 'config/policy.json')).restrictions.maxTasksPerCycle -ne 4 -or
            (Read-HarnessConfigObject $paths.Config).PSObject.Properties['restrictions']) { throw 'Policy mutation bypassed the authoritative domain file.' }
        $definition.maxAgeMinutes = 5
        $monitorInput = Join-Path $fixtureRoot 'monitor-input.json'
        Write-HarnessJson $monitorInput ([pscustomobject]@{ monitors = @($definition) })
        $null = & $dispatcher -ProjectPath $fixtureRoot -Action MonitorConfig -DefinitionPath $monitorInput -Apply -Actor Fixture -Reason 'Test monitor storage'
        if ((Read-HarnessConfig $paths).monitoring.monitors[0].maxAgeMinutes -ne 5 -or
            (Read-HarnessConfigObject $paths.Config).PSObject.Properties['monitoring']) { throw 'Monitor mutation bypassed the authoritative domain file.' }
        . (Join-Path $PSScriptRoot '../skills/planning/harness-runtime/scripts/harness-duration.ps1')
        $job = [pscustomobject]@{ id = 'schedule-fixture'; interval = '1h'; anchor = '2026-09-25T10:00:00Z'; timeZoneId = 'UTC'; enabled = $true; arguments = @('original'); nextDue = '2026-09-25T11:00:00Z'; active = $null; recoveryRequired = $false; lastResult = $null; staleSince = '' }
        $schedules = [pscustomobject]@{ schemaVersion = 1; projectId = $config.projectId; jobs = @($job) }
        Write-HarnessProjectSchedules $paths $schedules
        $scheduleFile = Read-HarnessConfigObject $paths.ScheduleConfig
        if ($scheduleFile.jobs[0].PSObject.Properties['nextDue'] -or -not (Test-Path $paths.ScheduleState)) { throw 'Schedule progress was not separated from declarations.' }
        $scheduleFile.jobs[0].interval = '2h'
        Write-HarnessJson $paths.ScheduleConfig $scheduleFile
        $schedules = Read-HarnessProjectSchedules $paths
        if ([datetimeoffset]$schedules.jobs[0].nextDue -ne [datetimeoffset]'2026-09-25T12:00:00Z') { throw 'A schedule declaration edit was not activated against its saved anchor.' }
        $schedules.jobs[0].active = [pscustomobject]@{ runId = 'active'; claimedAt = '2026-09-25T12:00:00Z' }
        Write-HarnessProjectSchedules $paths $schedules -RuntimeOnly
        $scheduleFile.jobs[0].arguments = @('next-operation')
        Write-HarnessJson $paths.ScheduleConfig $scheduleFile
        $running = Read-HarnessProjectSchedules $paths
        if ($running.jobs[0].arguments[0] -cne 'original') { throw 'Direct schedule edits changed the in-flight invocation.' }
        $running.jobs[0].active = $null
        Write-HarnessProjectSchedules $paths $running -RuntimeOnly
        if ((Read-HarnessProjectSchedules $paths).jobs[0].arguments[0] -cne 'next-operation') { throw 'Runtime progress overwrote the authoritative schedule declaration.' }
        $ownedTask = Add-HarnessTask $paths -Title 'Owner fixture' -Source 'https://example.invalid/source/one' -SourceOwner 'Known Source Owner' -Scope fixture -Description 'Original work' -Acceptance 'Current source evidence'
        $retargeted = Update-HarnessTask $paths $ownedTask.id @{ Source = 'https://example.invalid/source/two' }
        if ($retargeted.sourceOwner) { throw 'Changing the source retained an owner from an unrelated source.' }
        $null = Update-HarnessTask $paths $ownedTask.id @{ SourceOwner = 'Second Source Owner' }
        $null = Update-HarnessState $paths { param($saved); (Get-HarnessTask $saved $ownedTask.id).status = 'Completed' }
        $sameSource = Add-HarnessTask $paths -FollowUpOf $ownedTask.id -Description 'Revised work'
        $differentSource = Add-HarnessTask $paths -FollowUpOf $ownedTask.id -Source 'https://example.invalid/source/three' -Description 'Other source work'
        if ($sameSource.sourceOwner -cne 'Second Source Owner' -or $differentSource.sourceOwner) { throw 'Follow-up owner inheritance crossed source identities.' }
        $policyFile = Join-Path $paths.Control 'config/policy.json'
        $policyBefore = [IO.File]::ReadAllText($policyFile)
        Remove-Item -LiteralPath $policyFile
        Assert-HarnessFailure { Read-HarnessConfig $paths } 'Required configuration declaration is missing'
        [IO.File]::WriteAllText($policyFile, $policyBefore)
        $operationConfig = Read-HarnessConfig $paths
        '{ invalid' | Set-Content $monitorPath
        Assert-HarnessFailure { Read-HarnessConfig $paths } 'Conversion from JSON failed'
        $null = Update-HarnessState $paths -Config $operationConfig -Operation { param($saved); $saved | Add-Member -NotePropertyName phaseRecorded -NotePropertyValue $true }
        if (-not (Read-HarnessState $paths).phaseRecorded) { throw 'Invalid next-operation configuration prevented recording the in-flight phase.' }
        $stopped = & $dispatcher -ProjectPath $fixtureRoot -Action Fallback -PolicyAction Stop -Target project -Actor Fixture -Reason 'Stop despite invalid declarations' -Apply | ConvertFrom-Json
        if (-not $stopped.stopRequested -or -not (Get-HarnessPause $paths project)) { throw 'An invalid declaration prevented an emergency stop.' }
        Write-Output 'Declarative layout checks passed: single authoritative domain files, direct-edit activation, separated state/board, and stable reconnect.'
        return
    }
    $paths = Get-HarnessPaths $fixtureRoot -LayoutVersion 1
    Assert-HarnessFailure { Read-HarnessConfig $paths } 'not initialized'
    if (Test-Path -LiteralPath $paths.Control) { throw 'Reading uninitialized config created state.' }
    $config = Initialize-Harness $paths
    $before = [System.IO.File]::ReadAllText($paths.Config)
    $stateBefore = [System.IO.File]::ReadAllText($paths.State)
    $again = Initialize-Harness $paths
    if ($again.projectId -cne $config.projectId -or [System.IO.File]::ReadAllText($paths.Config) -cne $before -or [System.IO.File]::ReadAllText($paths.State) -cne $stateBefore) { throw 'Reinitialization changed saved state.' }
    if ($null -ne $config.runner.model -or $null -ne $config.runner.workspaceMode) { throw 'Initialization silently chose execution policy.' }
    if ((Get-HarnessBoard $paths $config) -ine $paths.Control) { throw 'Board did not default to .harness_sv inside the selected root.' }
    Write-HarnessViews $paths $config (Read-HarnessState $paths)
    foreach ($name in @('current.csv', 'history.csv', 'references.csv', '.harness-board.json')) {
        if (-not (Test-Path -LiteralPath (Join-Path $paths.Control $name))) { throw "Default view was not saved under .harness_sv: $name" }
    }
    if (@(Get-ChildItem -LiteralPath $fixtureRoot -Force | Where-Object Name -NE '.harness_sv').Count) { throw 'Default initialization or board views wrote outside .harness_sv.' }
    $legacyProject = Join-Path $fixtureRoot 'legacy-controller'
    New-Item -ItemType Directory -Path $legacyProject | Out-Null
    $legacyPaths = Get-HarnessPaths $legacyProject -LayoutVersion 1
    $legacyConfig = Initialize-Harness $legacyPaths
    $legacyConfig.boardPath = '.harness'
    Write-HarnessJson $legacyPaths.Config $legacyConfig
    Move-Item -LiteralPath $legacyPaths.Control -Destination (Join-Path $legacyProject '.harness')
    $legacyPaths = Get-HarnessPaths $legacyProject
    if ($legacyPaths.Control -ine (Join-Path $legacyProject '.harness') -or (Initialize-Harness $legacyPaths).projectId -cne $legacyConfig.projectId) { throw 'Legacy controller identity or location changed.' }
    if (Test-Path -LiteralPath (Join-Path $legacyProject '.harness_sv')) { throw 'Reading legacy state migrated it.' }
    $lock = Enter-HarnessLock $paths.Lock
    try { Assert-HarnessFailure { Enter-HarnessLock $paths.Lock } 'busy' }
    finally { $lock.Dispose() }
    $config = Set-HarnessBoard $paths 'board'
    if ((Get-HarnessBoard $paths $config) -ine (Join-Path $fixtureRoot 'board')) { throw 'An explicit board destination was not honored.' }
    $task = Add-HarnessTask -Paths $paths -Title 'Fixture task' -Description 'Do the fixture work' -Scope 'fixture.txt' -Acceptance 'Fixture passes' -Source 'https://example.invalid/task/1' -Risk Low -AutoEligible
    $duplicate = Add-HarnessTask -Paths $paths -Title 'Duplicate' -Scope 'fixture.txt' -Source 'https://example.invalid/task/1'
    if ($duplicate.id -cne $task.id -or @((Read-HarnessState $paths).tasks).Count -ne 1) { throw 'Task intake duplicated one source/scope.' }
    if ($task.status -cne 'Queued' -or (Read-HarnessState $paths).active) { throw 'Task intake launched work or did not queue it.' }
    $referenceFile = Join-Path $fixtureRoot 'support.md'
    'Support material' | Set-Content -LiteralPath $referenceFile
    $reference = Set-HarnessReference -Paths $paths -Source 'support.md' -Note 'First note' -TaskId $task.id
    $updated = Set-HarnessReference -Paths $paths -Source 'support.md' -Note 'Updated, quoted note' -TaskId $task.id
    if ($reference.id -cne $updated.id -or @((Read-HarnessState $paths).references).Count -ne 1) { throw 'Reference upsert created duplicates.' }
    $null = Set-HarnessReference -Paths $paths -RemoveId $reference.id
    if (-not (Test-Path -LiteralPath $referenceFile) -or (Read-HarnessState $paths).references[0].active) { throw 'Removing a reference deleted the source or kept the link active.' }
    $current = @(Import-Csv -LiteralPath (Join-Path $fixtureRoot 'board/current.csv'))
    if ($current.Count -ne 1 -or $current[0].id -cne $task.id) { throw 'Current CSV view is not projected from task state.' }
    $identityProject = Join-Path $fixtureRoot 'identity controller'
    New-Item -ItemType Directory -Path $identityProject | Out-Null
    $identityPaths = Get-HarnessPaths $identityProject
    $null = Initialize-Harness $identityPaths
    $identityTask = Add-HarnessTask -Paths $identityPaths -Title 'Identity fixture' -Scope ' DoWork ' -Source ' https://EXAMPLE.invalid:443/Task/1?field=Value '
    $normalizedTask = Add-HarnessTask -Paths $identityPaths -Title 'Same request' -Scope 'DoWork' -Source 'https://example.invalid/Task/1?field=Value'
    if ($normalizedTask.id -cne $identityTask.id) { throw 'Harmless whitespace, URL host case, or a default port created a duplicate task.' }
    foreach ($variant in @(
        @{ Scope = 'doWork'; Source = 'https://example.invalid/Task/1?field=Value' },
        @{ Scope = 'DoWork'; Source = 'https://example.invalid/task/1?field=Value' },
        @{ Scope = 'DoWork'; Source = 'https://example.invalid/Task/1?field=value' },
        @{ Scope = 'Do Work'; Source = 'https://example.invalid/Task/1?field=Value' }
    )) {
        $differentTask = Add-HarnessTask -Paths $identityPaths -Title 'Distinct request' @variant
        if ($differentTask.id -ceq $identityTask.id) { throw 'Task normalization merged meaningful code, path, query, or internal whitespace differences.' }
    }
    $fileSource = Join-Path $identityProject 'spec.md'
    $fileTask = Add-HarnessTask -Paths $identityPaths -Title 'Local source' -Scope 'file' -Source $fileSource
    $sameFileTask = Add-HarnessTask -Paths $identityPaths -Title 'Same local source' -Scope 'file' -Source (Join-Path $identityProject './spec.md')
    if ($sameFileTask.id -cne $fileTask.id) { throw 'Absolute source-path normalization did not remove a dot segment.' }
    if ((Get-HarnessTaskIdentity 'Requirement-A' 'file' '') -ceq (Get-HarnessTaskIdentity 'requirement-a' 'file' '')) { throw 'Opaque source identifiers lost meaningful case.' }
    $linkedFolder = Join-Path $fixtureRoot 'linked folder'
    New-Item -ItemType Directory -Path $linkedFolder | Out-Null
    foreach ($source in @('https://example.invalid/reference', $linkedFolder)) {
        $link = Set-HarnessReference -Paths $paths -Source $source -Note 'Shared link registry' -TaskId $task.id
        $repeatedLink = Set-HarnessReference -Paths $paths -Source $source -Note 'Updated link note' -TaskId $task.id
        if ($link.id -cne $repeatedLink.id -or $repeatedLink.source -cne $source) { throw 'URL or folder link upsert changed its source or identity.' }
        $null = Set-HarnessReference -Paths $paths -RemoveId $link.id
    }
    if (-not (Test-Path -LiteralPath $linkedFolder) -or -not (Test-Path -LiteralPath $referenceFile)) { throw 'Unregistering a link deleted its target.' }
    Assert-HarnessFailure { Set-HarnessBoard $paths 'other-board' } 'contains records'
    $dispatcher = Join-Path $PSScriptRoot '..\skills\planning\harness-runtime\scripts\harness.ps1'
    $commandProject = Join-Path $fixtureRoot 'command-project'
    New-Item -ItemType Directory -Path $commandProject | Out-Null
    $selectedRoot = & $dispatcher -ProjectPath $commandProject -Action Root | ConvertFrom-Json
    if ($selectedRoot.project -ine $commandProject -or $selectedRoot.initialized -or (Test-Path -LiteralPath (Join-Path $commandProject '.harness_sv'))) { throw 'Root selection changed or initialized its target.' }
    if ($selectedRoot.board -ine (Join-Path $commandProject '.harness_sv/board')) { throw 'Root inspection did not display the declarative board default before initialization.' }
    Push-Location $commandProject
    try {
        $defaultRoot = & $dispatcher -Action Root | ConvertFrom-Json
        if ($defaultRoot.project -ine $commandProject -or $defaultRoot.selection -cne 'CurrentDirectory' -or (Test-Path -LiteralPath (Join-Path $commandProject '.harness_sv'))) { throw 'Unanswered root selection did not resolve the current folder without writes.' }
        Assert-HarnessFailure { & $dispatcher -Action Init -ConfirmLocation } 'explicit -ProjectPath'
        Assert-HarnessFailure { & $dispatcher -Action Root -Apply } 'read-only'
        Assert-HarnessFailure { & $dispatcher -Action Root -Scheduled } 'cannot run unattended'
        Assert-HarnessFailure { & $dispatcher -Action Root -Move -DestinationPath $fixtureRoot } 'selected -ProjectPath'
        Assert-HarnessFailure { & $dispatcher -ProjectPath $commandProject -Action Root -DestinationPath $fixtureRoot } 'read-only'
        Assert-HarnessFailure { & $dispatcher -ProjectPath $commandProject -Action Status -Move } 'only to Root'
    }
    finally { Pop-Location }
    Assert-HarnessFailure { & $dispatcher -ProjectPath (Join-Path $commandProject 'missing') -Action Root } 'Project directory not found'
    if (@(Get-ChildItem -LiteralPath $commandProject -Force).Count -ne 0) { throw 'Root selection or an unconfirmed initialization attempt created files.' }
    $status = & $dispatcher -ProjectPath $commandProject -Action Status | ConvertFrom-Json
    if ($status.initialized -or (Test-Path -LiteralPath (Join-Path $commandProject '.harness_sv'))) { throw 'Public status initialized a project.' }
    Assert-HarnessFailure { & $dispatcher -ProjectPath $commandProject -Action Init } 'ConfirmLocation'
    if (Test-Path -LiteralPath (Join-Path $commandProject '.harness_sv')) { throw 'Initialization without caller location acknowledgement wrote project state.' }
    $otherRoot = Join-Path $fixtureRoot 'other root'
    New-Item -ItemType Directory -Path $otherRoot | Out-Null
    Push-Location $otherRoot
    try {
        $null = & $dispatcher -ProjectPath $defaultRoot.project -Action Init -ConfirmLocation
        $inheritedStatus = & $dispatcher -ProjectPath $defaultRoot.project -Action Status | ConvertFrom-Json
        if ($inheritedStatus.project -ine $commandProject -or (Test-Path -LiteralPath (Join-Path $otherRoot '.harness_sv'))) { throw 'Root handoff followed the changed terminal directory instead of the selected fallback.' }
    }
    finally { Pop-Location }
    $confirmedConfigPath = Join-Path $commandProject '.harness_sv/config/project.json'
    $confirmedConfig = [System.IO.File]::ReadAllText($confirmedConfigPath)
    $null = & $dispatcher -ProjectPath $selectedRoot.project -Action Init -ConfirmLocation
    if ([System.IO.File]::ReadAllText($confirmedConfigPath) -cne $confirmedConfig) { throw 'Reconnect through the selected Root changed saved configuration.' }
    Assert-HarnessFailure { & $dispatcher -ProjectPath $commandProject -Action Init } 'ConfirmLocation'
    Assert-HarnessFailure { & $dispatcher -ProjectPath $commandProject -Action Init -ConfirmLocation -Scheduled } 'scheduled initialization is not allowed'
    if ([System.IO.File]::ReadAllText($confirmedConfigPath) -cne $confirmedConfig) { throw 'An unconfirmed or scheduled reconnect changed configuration.' }
    Assert-HarnessFailure { & $dispatcher -ProjectPath $commandProject -Action Status -ConfirmLocation } 'only to Init'
    $placement = & $dispatcher -ProjectPath $commandProject -Action Board -BoardPath 'relocated board' | ConvertFrom-Json
    $initializedRoot = & $dispatcher -ProjectPath $commandProject -Action Root | ConvertFrom-Json
    if (-not $initializedRoot.initialized -or $initializedRoot.board -cne $placement.board -or $initializedRoot.control -ine (Join-Path $commandProject '.harness_sv')) { throw 'Root inspection lost existing controller state or reallocated board placement.' }
    $relocatedConfig = [IO.File]::ReadAllText($confirmedConfigPath)
    $reselectedRoot = & $dispatcher -ProjectPath $otherRoot -Action Root | ConvertFrom-Json
    if ($reselectedRoot.project -ine $otherRoot -or $reselectedRoot.initialized -or [IO.File]::ReadAllText($confirmedConfigPath) -cne $relocatedConfig -or @(Get-ChildItem -LiteralPath $otherRoot -Force).Count -ne 0) { throw 'Explicit root reselection moved old records or initialized the new controller.' }
    $commandTask = & $dispatcher -ProjectPath $commandProject -Action Task -Title 'Public task' -Text 'Input' -Scope 'file' -Acceptance 'Check' | ConvertFrom-Json
    $updatedTask = & $dispatcher -ProjectPath $commandProject -Action UpdateTask -Id $commandTask.id -Risk Low -AutoEligible | ConvertFrom-Json
    if ($updatedTask.risk -cne 'Low' -or -not $updatedTask.autoEligible) { throw 'Public task update did not retain explicit fields.' }
    $null = & $dispatcher -ProjectPath $commandProject -Action Ref -Source 'https://example.invalid/spec' -Note 'Public reference' -Id $commandTask.id
    $context = & $dispatcher -ProjectPath $commandProject -Action Context -Id $commandTask.id | ConvertFrom-Json
    if (@($context.references).Count -ne 1 -or $context.task.id -cne $commandTask.id) { throw 'Public context did not select task references.' }
    $commandPaths = Get-HarnessPaths $commandProject
    $completionReport = Join-Path $placement.board 'completed.md'
    [IO.File]::WriteAllText($completionReport, 'Completed task evidence')
    $null = Update-HarnessState $commandPaths {
        param($saved)
        $completed = Get-HarnessTask $saved $commandTask.id
        $completed.status = 'Completed'
        $completed.phase = 'Critical'
        $completed.workspace = $commandProject
        $completed.baseCommit = 'completed-base'
        $completed.snapshot = 'completed-snapshot'
        $completed.lastReport = $completionReport
    }
    $completedBefore = Get-HarnessTask (Read-HarnessState $commandPaths) $commandTask.id | ConvertTo-Json -Depth 10
    $followUp = & $dispatcher -ProjectPath $commandProject -Action UpdateTask -Id $commandTask.id -Text 'Revised requirements' -Acceptance 'Additional check' | ConvertFrom-Json
    if ($followUp.id -ceq $commandTask.id -or $followUp.followUpOf -cne $commandTask.id -or $followUp.status -cne 'Queued' -or $followUp.phase -cne 'Develop' -or $followUp.autoEligible -or $followUp.risk -cne 'Unknown') { throw 'Revised completed work did not create a separate manual follow-up.' }
    if ($followUp.workspace -cne $commandProject -or $followUp.baseCommit -cne 'completed-base' -or $followUp.scope -cne $commandTask.scope -or $followUp.snapshot -or $followUp.lastReport) { throw 'A follow-up lost its prior workspace or reused a completed validation verdict.' }
    $sameFollowUp = & $dispatcher -ProjectPath $commandProject -Action UpdateTask -Id $commandTask.id -Text 'Revised requirements' -Acceptance 'Additional check' | ConvertFrom-Json
    if ($sameFollowUp.id -cne $followUp.id) { throw 'Repeating a completed-task revision duplicated its follow-up.' }
    $noChange = & $dispatcher -ProjectPath $commandProject -Action UpdateTask -Id $commandTask.id -Text 'Input' -Acceptance 'Check' | ConvertFrom-Json
    if ($noChange.id -cne $commandTask.id -or $noChange.status -cne 'Completed') { throw 'An unchanged completed request created new work.' }
    if ((Get-HarnessTask (Read-HarnessState $commandPaths) $commandTask.id | ConvertTo-Json -Depth 10) -cne $completedBefore -or [IO.File]::ReadAllText($completionReport) -cne 'Completed task evidence') { throw 'A follow-up rewrote its original task or evidence.' }
    $followUpView = Import-Csv -LiteralPath (Get-HarnessCurrentPath $commandPaths (Read-HarnessConfig $commandPaths)) | Where-Object id -CEQ $followUp.id
    if ($followUpView.followUpOf -cne $commandTask.id) { throw 'The current task view lost its follow-up link.' }
    Assert-HarnessFailure { & $dispatcher -ProjectPath $commandProject -Action Task -FollowUpOf $followUp.id } 'requires a completed task'
    $queuedFollowUp = & $dispatcher -ProjectPath $commandProject -Action Dev -Id $commandTask.id -Text 'Another explicit revision' -Risk Low -Mode next | ConvertFrom-Json
    $queuedFollowUpTask = Get-HarnessTask (Read-HarnessState $commandPaths) $queuedFollowUp.taskId
    if ($queuedFollowUp.status -cne 'Queued' -or $queuedFollowUpTask.followUpOf -cne $commandTask.id -or (Read-HarnessState $commandPaths).active) { throw 'Dev did not reuse follow-up intake or queue-only semantics.' }
    $null = & $dispatcher -ProjectPath $commandProject -Action Dev -Id $queuedFollowUp.taskId -FullPanel -Mode next
    if ((Get-HarnessTask (Read-HarnessState $commandPaths) $queuedFollowUp.taskId).fullPanel -ne $true) { throw 'A development request for both reviewers in the Full pass was not saved on its task.' }
    $null = & $dispatcher -ProjectPath $commandProject -Action Dev -Id $queuedFollowUp.taskId -Mode next
    if ((Get-HarnessTask (Read-HarnessState $commandPaths) $queuedFollowUp.taskId).PSObject.Properties.Match('fullPanel').Count) { throw 'A later development request without both reviewers kept the earlier request.' }
    $env:SKILLVAULT_REVIEW_MODELS = $bundledReviewModels
    try {
        foreach ($case in @(@{ request = @{}; reviewers = 1; full = 1 }, @{ request = @{ FullPanel = $true }; reviewers = 2; full = 2 }, @{ request = @{ SecondReviewer = $true }; reviewers = 2; full = 1 })) {
            $request = $case.request
            $null = & $dispatcher -ProjectPath $commandProject -Action Dev -Id $queuedFollowUp.taskId @request -Mode next
            $taskPanel = (& $dispatcher -ProjectPath $commandProject -Action Context -Id $queuedFollowUp.taskId | ConvertFrom-Json).reviewPanel
            if (@($taskPanel.reviewers).Count -ne $case.reviewers -or @($taskPanel.fullPass).Count -ne $case.full) { throw "Context did not show the reviewers of a task that asked for '$($request.Keys)': $(@($taskPanel.reviewers.model) -join ', ') / $(@($taskPanel.fullPass) -join ', ')" }
        }
    }
    finally { $env:SKILLVAULT_REVIEW_MODELS = $reviewModelsFixture }
    if ((Get-HarnessTask (Read-HarnessState $commandPaths) $queuedFollowUp.taskId).secondReviewer -ne $true) { throw 'A development request for both reviewers was not saved on its task.' }
    $null = & $dispatcher -ProjectPath $commandProject -Action Dev -Id $queuedFollowUp.taskId -Mode next
    if ((Get-HarnessTask (Read-HarnessState $commandPaths) $queuedFollowUp.taskId).PSObject.Properties.Match('secondReviewer').Count) { throw 'A later development request kept the second reviewer of the earlier one.' }
    $null = & $dispatcher -ProjectPath $commandProject -Action Dev -Id $queuedFollowUp.taskId -ReviewAnyway -Mode next
    if ((Get-HarnessTask (Read-HarnessState $commandPaths) $queuedFollowUp.taskId).reviewAnyway -ne $true) { throw 'A development request to review anyway was not saved on its task.' }
    $null = & $dispatcher -ProjectPath $commandProject -Action Dev -Id $queuedFollowUp.taskId -Mode next
    if ((Get-HarnessTask (Read-HarnessState $commandPaths) $queuedFollowUp.taskId).PSObject.Properties.Match('reviewAnyway').Count) { throw 'A later development request kept the earlier "review anyway".' }
    $sourceTask = Add-HarnessTask -Paths $identityPaths -Title 'Completed source task' -Description 'Original requirement' -Scope 'source' -Acceptance 'Original check' -Source 'https://example.invalid/revised'
    $null = Update-HarnessState $identityPaths { param($saved); (Get-HarnessTask $saved $sourceTask.id).status = 'Completed' }
    $revisionOnly = Add-HarnessTask -Paths $identityPaths -Title 'Same source task' -Scope 'source' -Source 'https://example.invalid/revised' -SourceRevision 'new-revision'
    if ($revisionOnly.id -cne $sourceTask.id) { throw 'A source revision alone created follow-up work.' }
    $sameKind = Add-HarnessTask -Paths $identityPaths -Title 'Same source task' -Scope 'source' -Source 'https://example.invalid/revised' -Kind Feature
    if ($sameKind.id -cne $sourceTask.id) { throw 'A known task-kind casing difference created new requirements.' }
    $sourceFollowUp = Add-HarnessTask -Paths $identityPaths -Title 'New requirement' -Description 'Explicit new requirement' -Scope 'source' -Source 'https://example.invalid/revised'
    if ($sourceFollowUp.followUpOf -cne $sourceTask.id -or $sourceFollowUp.acceptance -cne 'Original check') { throw 'Ad-hoc revised requirements did not use the shared follow-up intake.' }
    Test-HarnessProcessBehavior -Directory $fixtureRoot

    $gitProject = Join-Path $fixtureRoot 'git project'
    New-Item -ItemType Directory -Path $gitProject | Out-Null
    $null = Invoke-HarnessGit $gitProject @('init', '--quiet')
    $fixtureSource = Join-Path $gitProject 'source.txt'
    'Committed fixture input' | Set-Content -LiteralPath $fixtureSource -Encoding UTF8
    $null = Invoke-HarnessGit $gitProject @('add', '--', 'source.txt')
    $null = Invoke-HarnessGit $gitProject @('-c', 'user.name=Harness Test', '-c', 'user.email=harness@example.invalid', '-c', 'commit.gpgSign=false', '-c', ('core.hooksPath=' + (Join-Path $gitProject 'no-hooks')), 'commit', '--quiet', '-m', 'Harness fixture')
    $folderProject = Join-Path $fixtureRoot 'folder controller'
    New-Item -ItemType Directory -Path $folderProject | Out-Null
    $folderPaths = Get-HarnessPaths $folderProject -LayoutVersion 1
    $folderConfig = Initialize-Harness $folderPaths
    $folderConfig.runner.workspaceMode = 'current'
    $repoReference = Set-HarnessReference -Paths $folderPaths -Source $gitProject -Note 'Coding repository'
    $folderTask = & $dispatcher -ProjectPath $folderProject -Action Task -Title 'Referenced repository task' -Text 'Work in the registered repository' -Scope 'source.txt' -Acceptance 'Use the selected repository only' -Risk Low -RepoRef $repoReference.id | ConvertFrom-Json
    $folderWorkspace = Get-HarnessWorkspace $folderPaths $folderConfig $folderTask
    if ($folderWorkspace -ine $gitProject -or $folderTask.repositoryRef -cne $repoReference.id -or (Test-Path -LiteralPath (Join-Path $folderProject '.git'))) { throw 'A folder-based harness did not select its referenced coding repository without becoming a Git repository.' }
    $otherPurpose = & $dispatcher -ProjectPath $folderProject -Action Dev -Title 'Queued reference task' -Text 'Work later' -Scope 'source.txt' -Acceptance 'Retain repository choice' -Risk Low -RepoRef $repoReference.id -Mode next | ConvertFrom-Json
    if ($otherPurpose.status -cne 'Queued' -or (Get-HarnessTask (Read-HarnessState $folderPaths) $otherPurpose.taskId).repositoryRef -cne $repoReference.id) { throw 'The public dev queue lost its explicit repository target.' }
    $sourceHistory = Join-Path $gitProject 'history'
    New-Item -ItemType Directory -Path $sourceHistory | Out-Null
    [IO.File]::WriteAllText((Join-Path $sourceHistory 'repository-code.txt'), 'Source, not harness history')
    $referenceSnapshot = Get-HarnessSnapshot $folderPaths $folderConfig $gitProject -RepositoryRoot $gitProject | ConvertFrom-Json
    if (@($referenceSnapshot.untracked | Where-Object path -CEQ 'history/repository-code.txt').Count -ne 1) { throw 'The external repository snapshot excluded a source path that resembled controller records.' }
    Remove-Item -LiteralPath $sourceHistory -Recurse -Force

    $otherGitProject = Join-Path $fixtureRoot 'other git project'
    New-Item -ItemType Directory -Path $otherGitProject | Out-Null
    $null = Invoke-HarnessGit $otherGitProject @('init', '--quiet')
    $null = Invoke-HarnessGit $otherGitProject @('-c', 'user.name=Harness Test', '-c', 'user.email=harness@example.invalid', '-c', 'commit.gpgSign=false', '-c', ('core.hooksPath=' + (Join-Path $otherGitProject 'no-hooks')), 'commit', '--quiet', '--allow-empty', '-m', 'Other repository fixture')
    $otherRepoReference = Set-HarnessReference -Paths $folderPaths -Source $otherGitProject
    $trailingRepository = Set-HarnessReference -Paths $folderPaths -Source ($gitProject + [IO.Path]::DirectorySeparatorChar)
    if ((Get-HarnessWorkspace $folderPaths $folderConfig ([pscustomobject]@{ id = 'T-trailing'; repositoryRef = $trailingRepository.id })) -cne $gitProject) { throw 'A trailing directory separator rejected a valid coding repository root.' }
    $intake = @{ Paths = $folderPaths; Title = 'Shared requirement'; Description = 'Per repository work'; Scope = 'source.txt'; Acceptance = 'Separate repository tasks'; Source = 'https://example.invalid/shared'; Risk = 'Low' }
    $firstRepoTask = Add-HarnessTask @intake -RepoRef $repoReference.id
    $sameRepoTask = Add-HarnessTask @intake -RepoRef $repoReference.id
    $otherRepoTask = Add-HarnessTask @intake -RepoRef $otherRepoReference.id
    if ($firstRepoTask.id -cne $sameRepoTask.id -or $firstRepoTask.id -ceq $otherRepoTask.id) { throw 'Task intake did not deduplicate within, and distinguish between, selected repositories.' }
    $normalizedRepoTask = Add-HarnessTask @intake -RepoRef (' ' + $repoReference.id.ToLowerInvariant() + ' ')
    if ($normalizedRepoTask.id -cne $firstRepoTask.id -or $normalizedRepoTask.repositoryRef -cne $repoReference.id) { throw 'Normalized repository IDs duplicated or retargeted an existing task.' }
    $newNormalizedRepoTask = Add-HarnessTask -Paths $folderPaths -Title 'Canonical binding' -RepoRef (' ' + $repoReference.id.ToLowerInvariant() + ' ')
    if ($newNormalizedRepoTask.repositoryRef -cne $repoReference.id) { throw 'New task binding did not save the canonical repository ID.' }
    $allocatedTask = [pscustomobject]@{ id = $firstRepoTask.id; repositoryRef = $repoReference.id; workspace = $gitProject }
    Set-HarnessTaskRepository (Read-HarnessState $folderPaths) $allocatedTask (' ' + $repoReference.id.ToLowerInvariant() + ' ')
    if ($allocatedTask.repositoryRef -cne $repoReference.id) { throw 'Equivalent repository spelling changed an allocated task binding.' }

    $urlReference = Set-HarnessReference -Paths $folderPaths -Source 'https://example.invalid/repository.git'
    $fileReference = Set-HarnessReference -Paths $folderPaths -Source $fixtureSource
    $missingReference = Set-HarnessReference -Paths $folderPaths -Source (Join-Path $fixtureRoot 'missing checkout')
    $nonGitReference = Set-HarnessReference -Paths $folderPaths -Source $folderProject
    $scopedReference = Set-HarnessReference -Paths $folderPaths -Source $gitProject -TaskId $firstRepoTask.id
    $boundTask = & $dispatcher -ProjectPath $folderProject -Action UpdateTask -Id $firstRepoTask.id -RepoRef $scopedReference.id | ConvertFrom-Json
    if ($boundTask.repositoryRef -cne $scopedReference.id) { throw 'A task could not select its own task-scoped repository reference.' }
    $beforeRejectedReference = [IO.File]::ReadAllText($folderPaths.State)
    Assert-HarnessFailure { Add-HarnessTask @intake -RepoRef 'R-missing' } 'active repository reference'
    foreach ($invalidReference in @($urlReference, $fileReference, $missingReference)) {
        Assert-HarnessFailure { Add-HarnessTask @intake -RepoRef $invalidReference.id } 'existing local directory'
    }
    Assert-HarnessFailure { & $dispatcher -ProjectPath $folderProject -Action UpdateTask -Id $otherRepoTask.id -RepoRef $scopedReference.id } 'belongs to another task'
    Assert-HarnessFailure { Get-HarnessWorkspace $folderPaths $folderConfig ([pscustomobject]@{ id = 'T-unselected' }) } 'local Git repository root'
    Assert-HarnessFailure { Get-HarnessWorkspace $folderPaths $folderConfig ([pscustomobject]@{ id = 'T-nongit'; repositoryRef = $nonGitReference.id }) } 'local Git repository root'
    if ([IO.File]::ReadAllText($folderPaths.State) -cne $beforeRejectedReference -or (Test-Path -LiteralPath (Join-Path $folderProject '.git'))) { throw 'Rejecting a repository target changed task state or initialized Git.' }
    $null = Set-HarnessReference -Paths $folderPaths -RemoveId $repoReference.id
    Assert-HarnessFailure { Get-HarnessWorkspace $folderPaths $folderConfig $folderTask } 'active repository reference'
    $reactivatedRepository = Set-HarnessReference -Paths $folderPaths -Source $gitProject
    if ($reactivatedRepository.id -cne $repoReference.id) { throw 'Repository-reference reactivation changed its stable ID.' }
    $folderConfig | Add-Member -NotePropertyName restrictions -NotePropertyValue ([pscustomobject]@{ workingRoots = @('.') })
    Assert-HarnessFailure { Get-HarnessWorkspace $folderPaths $folderConfig $folderTask } 'outside the approved workingRoots'
    $folderConfig.PSObject.Properties.Remove('restrictions')

    $folderConfig.runner.workspaceMode = 'worktree'
    $folderWorktreeTask = Add-HarnessTask -Paths $folderPaths -Title 'Referenced worktree' -Description 'Use an isolated checkout' -Scope 'source.txt' -Acceptance 'Preserve controller and repository' -Risk Low -RepoRef $repoReference.id
    $folderWorktree = Get-HarnessWorkspace $folderPaths $folderConfig $folderWorktreeTask
    if ([IO.File]::ReadAllText((Join-Path $folderWorktree 'source.txt')) -cne [IO.File]::ReadAllText($fixtureSource) -or (Test-Path -LiteralPath (Join-Path $gitProject '.harness_sv')) -or (Test-Path -LiteralPath (Join-Path $gitProject 'current.csv'))) { throw 'A referenced worktree lost source contents or wrote controller records into the coding repository.' }
    $folderWorktreeTask.workspace = $folderWorktree
    $null = Update-HarnessState $folderPaths {
        param($saved)
        $selected = Get-HarnessTask $saved $folderWorktreeTask.id
        $selected.workspace = $folderWorktree
        $selected.repositoryRoot = $folderWorktreeTask.repositoryRoot
    }
    if ((Get-HarnessWorkspace $folderPaths $folderConfig $folderWorktreeTask) -cne $folderWorktree) { throw 'A referenced task did not reuse its recorded worktree.' }
    Assert-HarnessFailure { & $dispatcher -ProjectPath $folderProject -Action UpdateTask -Id $folderWorktreeTask.id -RepoRef $otherRepoReference.id } 'cannot be retargeted'
    Assert-HarnessFailure { & $dispatcher -ProjectPath $folderProject -Action Dev -Id $folderWorktreeTask.id -RepoRef $otherRepoReference.id -Mode next } 'cannot be retargeted'
    $folderWorktreeTask.workspace = $otherGitProject
    Assert-HarnessFailure { Get-HarnessWorkspace $folderPaths $folderConfig $folderWorktreeTask } 'does not belong to the selected repository'
    $folderWorktreeTask.workspace = $folderWorktree
    $null = Update-HarnessState $folderPaths {
        param($saved)
        ($saved.references | Where-Object id -CEQ $repoReference.id).source = $otherGitProject
    }
    Assert-HarnessFailure { Get-HarnessWorkspace $folderPaths $folderConfig $folderWorktreeTask } 'repository changed after workspace selection'
    $null = Update-HarnessState $folderPaths {
        param($saved)
        ($saved.references | Where-Object id -CEQ $repoReference.id).source = $gitProject
    }
    $folderConfig.runner.workspaceMode = 'current'
    $gitPaths = Get-HarnessPaths $gitProject -LayoutVersion 1
    $gitConfig = Initialize-Harness $gitPaths
    $allFilesSnapshot = Get-HarnessSnapshot $gitPaths $gitConfig $gitProject -IncludeAllFiles | ConvertFrom-Json
    if (@($allFilesSnapshot.untracked | Where-Object path -EQ '.harness_sv/config.json').Count -ne 1) { throw 'Explicit complete snapshots excluded source paths named like harness records.' }
    $initialBase = Resolve-HarnessReviewBaseline $gitPaths
    if ($initialBase.selection -cne 'WorkingChangesOnly' -or $initialBase.reference -cne 'HEAD') { throw 'A repository without a comparison ref silently invented an ahead baseline.' }
    $branchName = [string](Invoke-HarnessGit $gitProject @('rev-parse', '--abbrev-ref', 'HEAD'))
    $null = Invoke-HarnessGit $gitProject @('config', 'remote.origin.url', 'https://example.invalid/fixture.git')
    $null = Invoke-HarnessGit $gitProject @('config', 'remote.origin.fetch', '+refs/heads/*:refs/remotes/origin/*')
    $null = Invoke-HarnessGit $gitProject @('config', "branch.$branchName.remote", 'origin')
    $null = Invoke-HarnessGit $gitProject @('config', "branch.$branchName.merge", 'refs/heads/main')
    $null = Invoke-HarnessGit $gitProject @('update-ref', 'refs/remotes/origin/main', $initialBase.commit)
    'Committed ahead fixture' | Set-Content -LiteralPath (Join-Path $gitProject 'ahead.txt') -Encoding UTF8
    $null = Invoke-HarnessGit $gitProject @('add', '--', 'ahead.txt')
    $null = Invoke-HarnessGit $gitProject @('-c', 'user.name=Harness Test', '-c', 'user.email=harness@example.invalid', '-c', 'commit.gpgSign=false', '-c', ('core.hooksPath=' + (Join-Path $gitProject 'no-hooks')), 'commit', '--quiet', '-m', 'Ahead fixture')
    $aheadBase = Resolve-HarnessReviewBaseline $gitPaths
    $aheadSnapshot = Get-HarnessSnapshot $gitPaths $gitConfig $gitProject $aheadBase.commit | ConvertFrom-Json
    if ($aheadBase.reference -cne 'origin/main' -or $aheadBase.commit -cne $initialBase.commit -or $aheadSnapshot.diff -notmatch 'Committed ahead fixture') { throw 'Default review baseline lost committed-ahead changes.' }
    $null = Invoke-HarnessGit $gitProject @('update-ref', 'refs/remotes/origin/feature', 'HEAD')
    $null = Invoke-HarnessGit $gitProject @('config', "branch.$branchName.merge", 'refs/heads/feature')
    $null = Invoke-HarnessGit $gitProject @('symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/gone')
    if ((Resolve-HarnessReviewBaseline $gitPaths).reference -cne 'origin/feature') { throw 'An origin/HEAD naming a deleted branch did not fall back to the branch upstream.' }
    $null = Invoke-HarnessGit $gitProject @('symbolic-ref', 'refs/remotes/origin/HEAD', 'refs/remotes/origin/main')
    $defaultBase = Resolve-HarnessReviewBaseline $gitPaths
    if ($defaultBase.selection -cne 'DefaultBranch' -or $defaultBase.reference -cne 'origin/main' -or $defaultBase.commit -cne $initialBase.commit) { throw 'A pushed branch was compared with its own upstream instead of the default branch, skipping its pushed commits.' }
    $null = Invoke-HarnessGit $gitProject @('symbolic-ref', '--delete', 'refs/remotes/origin/HEAD')
    $null = Invoke-HarnessGit $gitProject @('update-ref', '-d', 'refs/remotes/origin/feature')
    $null = Invoke-HarnessGit $gitProject @('config', "branch.$branchName.merge", 'refs/heads/main')
    $null = Invoke-HarnessGit $gitProject @('update-ref', 'refs/remotes/origin/develop', $initialBase.commit)
    if ((Resolve-HarnessReviewBaseline $gitPaths).reference -cne 'origin/develop') { throw 'Available origin/develop was not preferred for the branch comparison.' }
    $explicitBase = Resolve-HarnessReviewBaseline $gitPaths HEAD
    if ($explicitBase.selection -cne 'Explicit' -or $explicitBase.commit -ceq $initialBase.commit) { throw 'Explicit review baseline did not override automatic selection.' }
    $gitConfig.runner.workspaceMode = 'worktree'
    $gitTask = Add-HarnessTask -Paths $gitPaths -Title 'Git fixture' -Description 'Fixture work' -Scope 'source.txt' -Acceptance 'Preserve input' -Risk Low
    $cleanSnapshot = Get-HarnessSnapshot $gitPaths $gitConfig $gitProject | ConvertFrom-Json
    if ($cleanSnapshot.diff -or @($cleanSnapshot.untracked).Count -ne 0) { throw 'Harness-owned state/views made clean Git input appear dirty.' }
    $worktree = Get-HarnessWorkspace $gitPaths $gitConfig $gitTask
    if ([System.IO.File]::ReadAllText((Join-Path $worktree 'source.txt')) -cne [System.IO.File]::ReadAllText($fixtureSource)) { throw 'Detached worktree did not contain committed fixture input.' }
    'Worker-only change' | Set-Content -LiteralPath (Join-Path $worktree 'source.txt') -Encoding UTF8
    if ([System.IO.File]::ReadAllText($fixtureSource) -notmatch 'Committed fixture input') { throw 'Worktree edits changed the original checkout.' }
    'User change' | Set-Content -LiteralPath $fixtureSource -Encoding UTF8
    'Untracked evidence' | Set-Content -LiteralPath (Join-Path $gitProject 'extra input.txt') -Encoding UTF8
    $dirtySnapshot = Get-HarnessSnapshot $gitPaths $gitConfig $gitProject | ConvertFrom-Json
    if (-not $dirtySnapshot.diff -or @($dirtySnapshot.untracked).Count -ne 1 -or $dirtySnapshot.untracked[0].path -cne 'extra input.txt') { throw 'Snapshot lost tracked or untracked input evidence.' }
    $combinedSnapshot = Get-HarnessSnapshot $gitPaths $gitConfig $gitProject $aheadBase.commit | ConvertFrom-Json
    if ($combinedSnapshot.diff -notmatch 'Committed ahead fixture' -or $combinedSnapshot.diff -notmatch 'User change' -or $combinedSnapshot.untracked[0].path -cne 'extra input.txt') { throw 'Ahead review did not include committed, working, and untracked changes in the same snapshot.' }
    # Local snapshots keep Git's plain format, so a submodule log or an external diff tool can't hide a changed file.
    $plainProject = Join-Path $fixtureRoot 'plain diff project'
    New-Item -ItemType Directory -Path $plainProject | Out-Null
    $null = Invoke-HarnessGit $plainProject @('init', '--quiet')
    [IO.File]::WriteAllText((Join-Path $plainProject 'README.md'), "one`n")
    $null = Invoke-HarnessGit $plainProject @('add', '--', 'README.md')
    $null = Invoke-HarnessGit $plainProject @('update-index', '--add', '--cacheinfo', '160000,1111111111111111111111111111111111111111,sub')
    $null = Invoke-HarnessGit $plainProject @('-c', 'user.name=Harness Test', '-c', 'user.email=harness@example.invalid', '-c', 'commit.gpgSign=false', '-c', ('core.hooksPath=' + (Join-Path $plainProject 'no-hooks')), 'commit', '--quiet', '-m', 'Plain diff fixture')
    [IO.File]::WriteAllText((Join-Path $plainProject 'README.md'), "two`n")
    $null = Invoke-HarnessGit $plainProject @('update-index', '--cacheinfo', '160000,2222222222222222222222222222222222222222,sub')
    $null = Invoke-HarnessGit $plainProject @('config', 'diff.submodule', 'log')
    $null = Invoke-HarnessGit $plainProject @('config', 'diff.external', 'echo external-diff-output')
    $plainFiles = Get-HarnessSnapshotFiles (Get-HarnessSnapshot $gitPaths $gitConfig $plainProject -RepositoryRoot $plainProject)
    if ($null -eq $plainFiles -or (@($plainFiles.Keys | Sort-Object) -join '|') -cne 'README.md|sub') { throw 'A submodule log or an external diff tool hid a changed file from a local snapshot.' }
    $gitTask.id = 'T-002'
    Assert-HarnessFailure { Get-HarnessWorkspace $gitPaths $gitConfig $gitTask } 'Uncommitted project inputs'
    $gitConfig.runner.workspaceMode = 'current'
    Assert-HarnessFailure { Get-HarnessWorkspace $gitPaths $gitConfig $gitTask } 'Uncommitted project inputs'
    $gitTask.useWorkingChanges = $true
    if ((Get-HarnessWorkspace $gitPaths $gitConfig $gitTask) -ine $gitProject) { throw 'Explicit current-checkout approval was ignored.' }
    $gitTask.workspace = $gitProject
    $gitConfig.runner.workspaceMode = 'worktree'
    $gitConfig | Add-Member -NotePropertyName restrictions -NotePropertyValue ([pscustomobject]@{ workspaceModes = @('worktree') })
    Assert-HarnessFailure { Get-HarnessWorkspace $gitPaths $gitConfig $gitTask } 'workspaceModes'

    $queuedState = Read-HarnessState $paths
    $queuedState.nextQueue = @($task.id)
    $queuedTask = Get-HarnessTask $queuedState $task.id
    $queuedTask.risk = 'High'
    if ($null -ne (Select-HarnessTask $queuedState)) { throw 'A queued task bypassed its revised risk gate.' }
    $queuedTask.risk = 'Low'
    $queuedTask.acceptance = ' '
    if ($null -ne (Select-HarnessTask $queuedState)) { throw 'A queued task bypassed its missing acceptance gate.' }
    $queuedState.nextQueue = @()
    if ($null -ne (Select-HarnessTask $queuedState)) { throw 'Automatic pickup bypassed its missing acceptance gate.' }

    Assert-HarnessFailure { Assert-HarnessRunnerConfig $config } 'runner.model'
    $config.runner.model = 'fixture-model'
    $config.runner.reasoningEffort = 'high'
    $config.runner.maxMinutes = 2
    $config.runner.maxCredits = 1
    $config.runner.secondReviewer = $true
    # The Full pass is off by default; these fixtures turn it on to cover it, and the default has its own checks.
    $config.runner | Add-Member -NotePropertyName fullPass -NotePropertyValue $true -Force
    $config.runner.maxTasksPerCycle = 3
    $config.runner.workspaceMode = 'current'
    $config.runner.allowedTools = @('write')
    $config.runner.availableTools = @('view', 'edit')
    $config.runner.validationCommands = @([pscustomobject]@{ executable = 'fixture-check'; arguments = @('test') })
    $ruleFile = Join-Path $fixtureRoot 'rules.md'
    'Fixture rule: preserve all user decisions.' | Set-Content -LiteralPath $ruleFile
    $config.runner.rulesPath = $ruleFile
    Assert-HarnessRunnerConfig $config
    $script:agentArguments = @()
    $script:agentOutput = '{"outcome":"ready","summary":"Fixture implementation ready"}'
    $script:agentExitCode = 0
    $script:agentError = ''
    $script:phaseResponses = $false
    $script:processDirectories = @()
    function Invoke-HarnessProcess {
        param($Executable, $Arguments, $Directory, $MaxMinutes, $InputText)
        $script:agentArguments = $Arguments
        $script:agentInput = $InputText
        $script:processDirectories += $Directory
        $output = $script:agentOutput
        if ($script:phaseResponses -and "$InputText" -match 'Phase: Develop') { $output = '{"outcome":"ready","summary":"Referenced fixture ready"}' }
        [pscustomobject]@{ ExitCode = $script:agentExitCode; Output = $output; Error = $script:agentError; TimedOut = $false }
    }
    $developmentResult = Invoke-HarnessAgent $paths $config $task $fixtureRoot 'Develop' 'fixture-snapshot' -RunId '0123456789abcdef0123456789abcdef'
    if ($script:agentArguments -notcontains '--silent' -or $script:agentArguments -notcontains '--model' -or $script:agentArguments -notcontains '--max-ai-credits' -or $script:agentArguments -contains '--allow-all-tools') { throw 'Runner arguments lost explicit settings or granted unrestricted tools.' }
    $formatIndex = [Array]::IndexOf($script:agentArguments, '--output-format')
    $streamIndex = [Array]::IndexOf($script:agentArguments, '--stream')
    if ($formatIndex -lt 0 -or $script:agentArguments[$formatIndex + 1] -cne 'text' -or $streamIndex -lt 0 -or $script:agentArguments[$streamIndex + 1] -cne 'off') { throw 'The single-envelope parser requires silent text output with streaming explicitly off, not CLI JSONL events.' }
    if ($developmentResult.outcome -cne 'ready' -or $developmentResult.summary -cne 'Fixture implementation ready') { throw 'Development output did not round-trip through the actual envelope parser.' }
    if ($script:agentInput -notmatch 'preserve all user decisions') { throw 'Worker did not receive Rules Core.' }
    if ($script:agentArguments -contains '--prompt' -or $script:agentInput -notmatch 'Phase: Develop' -or ($script:agentArguments -join "`n") -match 'preserve all user decisions') { throw 'The worker prompt was put on the command line instead of standard input.' }
    $nameIndex = [Array]::IndexOf($script:agentArguments, '--name')
    if ($script:agentArguments[1] -cne $fixtureRoot -or $nameIndex -lt 0 -or $script:agentArguments[$nameIndex + 1] -cne "Dev worker: $($task.id), run 0123456 (fixture-model)") { throw 'The worker session was not named after its role, task, run, and model.' }
    # Titles and scopes stay out of names: they can be outside text, which a .cmd or .bat CLI shim would run as commands.
    $hostile = 'Fixture" & echo INJECTED & "x %PATH% | more'
    $hostileNames = @(
        Get-HarnessSessionName ([pscustomobject]@{ id = 'T-001'; title = $hostile }) Develop 'fixture-model' 'abcdef0123'
        Get-HarnessSessionName ([pscustomobject]@{ id = ''; title = 'Independent code review'; scope = $hostile }) Fresh 'fixture-model' 'abcdef0123'
        Get-HarnessSessionName ([pscustomobject]@{ id = ''; kind = 'verify'; title = $hostile; scope = $hostile; candidate = [pscustomobject]@{ id = 'C-012' }; untrustedInput = $true }) Verify 'auto' 'abcdef0123'
        Get-HarnessSessionName ([pscustomobject]@{ id = ''; scope = 'https://github.example/owner/repo"&echo/pull/1'; untrustedInput = $true }) Review 'fixture-model' ''
    )
    if (($hostileNames -join "`n") -match 'INJECTED|%PATH%|["&|]' -or $hostileNames[1] -cne 'Review worker: Full pass, run abcdef0 (fixture-model)' -or
        $hostileNames[2] -cne 'Verify worker: C-012, run abcdef0 (auto)' -or $hostileNames[3] -cne 'Review worker: Changes pass (fixture-model)') { throw 'A session name carried a task title or review scope.' }
    $prName = Get-HarnessSessionName ([pscustomobject]@{ id = ''; scope = 'https://github.example/owner/repo.name/pull/2276'; untrustedInput = $true }) Review 'fixture-model' 'abcdef0123'
    $longPrName = Get-HarnessSessionName ([pscustomobject]@{ id = ''; scope = "https://github.example/owner/$('r' * 90)/pull/42"; untrustedInput = $true }) Fresh 'fixture-model' ''
    if ($prName -cne 'Review worker: Changes pass, repo.name#2276, run abcdef0 (fixture-model)' -or $longPrName -notmatch '^Review worker: Full pass, \.\.\.r+#42 \(fixture-model\)$' -or ($longPrName -replace '^Review worker: Full pass, | \(fixture-model\)$', '').Length -ne 60) { throw 'A PR review session name lost its repository and number.' }
    # Rounds that change only documentation or configuration skip the Changes review; these files are still reviewed.
    foreach ($exempt in @('README.md', 'docs/guide.txt', 'config/app.yaml', '.editorconfig', 'src/.gitignore', 'appsettings.Development.json')) { if (-not (Test-HarnessReviewExemptPath $exempt)) { throw "$exempt was not treated as documentation or configuration." } }
    foreach ($reviewed in @('src/app.ps1', 'skills/x/SKILL.md', 'AGENTS.md', 'GEMINI.md', '.github/copilot-instructions.md', 'docs/a.instructions.md', '.github/prompts/x.prompt.md', '.github/chatmodes/plan.chatmode.md', '.github/agents/reviewer.md', '.claude/commands/audit.md', '.claude/agents/reviewer.md', '.clinerules/style.md', 'package.json', 'requirements-dev.txt', 'dev-requirements.txt', 'requirements/base.txt', 'collections/requirements.yml', 'pyproject.toml', 'tools/setup.cfg', 'pubspec.yaml', 'environment.yml', 'gradle/libs.versions.toml', 'gradle/wrapper/gradle-wrapper.properties', '.config/dotnet-tools.json', 'conanfile.txt', '.github/workflows/ci.yml', '.gitea/workflows/ci.yml', 'action.yml', 'tools/build/action.yaml', 'azure-pipelines.yml', 'build/azure-pipelines/product-build.yml', '.pipelines/build.yaml', '.gitlab/ci/build.yml', '.drone.yml', '.appveyor.yml', 'cloudbuild.yaml', '.env', '.env.local', 'logo.png')) { if (Test-HarnessReviewExemptPath $reviewed) { throw "$reviewed was skipped instead of reviewed." } }
    $chunk = { param([string]$Path, [string]$Line) "diff --git a/$Path b/$Path`nindex 1..2 100644`n--- a/$Path`n+++ b/$Path`n@@ -1,2 +1,2 @@`n context`n$Line" }
    $snapshotOf = { param([string[]]$Chunks, [string]$Base = 'skip-base') [ordered]@{ head = 'skip-head'; base = $Base; diff = ($Chunks -join "`n"); untracked = @([ordered]@{ path = 'docs/new guide.txt'; blob = 'abc' }) } | ConvertTo-Json -Depth 5 -Compress }
    # A removed line that looks like a file header must not read as another file.
    $readme = & $chunk 'README.md' "--- a/fake.ps1`n+changed"
    $rename = "diff --git a/old name.md b/new name.md`nsimilarity index 100%`nrename from old name.md`nrename to new name.md"
    $code = & $chunk 'src/app.ps1' '+Write-Output 2'
    $docsOnly = & $snapshotOf @($readme, $rename)
    if ((@((Get-HarnessSnapshotFiles $docsOnly).Keys | Sort-Object) -join '|') -cne 'docs/new guide.txt|new name.md|old name.md|README.md') { throw 'Snapshot files were not read from the diff headers and untracked files.' }
    if ((@((Get-HarnessReviewSkip -Current $docsOnly -Previous '').files | Sort-Object) -join '|') -cne 'docs/new guide.txt|new name.md|old name.md|README.md') { throw 'A documentation-only change was not skippable.' }
    $withCode = & $snapshotOf @($readme, $rename, $code)
    if (Get-HarnessReviewSkip -Current $withCode -Previous $docsOnly) { throw 'A round that changed code was skippable.' }
    $docsAgain = & $snapshotOf @((& $chunk 'README.md' '+changed again'), $rename, $code)
    # A file added after another changed file doesn't make that file look changed.
    $added = & $snapshotOf @($readme, $rename, $code, (& $chunk 'zz/settings.json' '+{}'))
    if ((@((Get-HarnessReviewSkip -Current $added -Previous $withCode).files) -join '|') -cne 'zz/settings.json') { throw 'A file added after a changed code file made the code file look changed.' }
    $codeFinding = [pscustomobject]@{ file = 'src/app.ps1'; line = 1; message = 'Fixture defect' }
    $readmeFinding = [pscustomobject]@{ file = '.\README.md'; line = 1; message = 'Fixture defect' }
    $testFinding = [pscustomobject]@{ file = ''; line = 0; source = 'test'; test = 'unit'; message = '' }
    if ((@((Get-HarnessReviewSkip -Current $docsAgain -Previous $withCode -Findings @($readmeFinding, $testFinding)).files) -join '|') -cne 'README.md' -or
        (Get-HarnessReviewSkip -Current $docsAgain -Previous $withCode -Findings @($codeFinding)) -or (Get-HarnessReviewSkip -Current $docsAgain -Previous $docsAgain) -or
        (Get-HarnessReviewSkip -Current $docsAgain -Previous (& $snapshotOf @($readme, $rename, $code) 'other-base')) -or $null -ne (Get-HarnessSnapshotFiles '{"head":"h","base":"b","diff":"fixture change","untracked":[]}')) { throw 'A round was skipped despite an open code finding, no change, another base, or a diff without file headers.' }
    # A copy made from a changed file doesn't hide that file's own later change.
    $copyOf = "diff --git a/src/app.ps1 b/zz/example.md`nsimilarity index 90%`ncopy from src/app.ps1`ncopy to zz/example.md`n--- a/src/app.ps1`n+++ b/zz/example.md`n@@ -1 +1 @@`n-old`n+example"
    $copied = & $snapshotOf @($readme, $code, $copyOf)
    $copiedAgain = & $snapshotOf @((& $chunk 'README.md' '+changed again'), (& $chunk 'src/app.ps1' '+Write-Output 3'), $copyOf)
    if (Get-HarnessReviewSkip -Current $copiedAgain -Previous $copied) { throw 'A copy made from a code file hid that file''s later change.' }
    # A finding's file matches a changed file only with the same case, as on a case-sensitive checkout.
    $settingsBefore = & $snapshotOf @((& $chunk 'config/Settings.json' '+{"a":1}'), (& $chunk 'config/settings.json' '+{"b":1}'))
    $settingsAfter = & $snapshotOf @((& $chunk 'config/Settings.json' '+{"a":1}'), (& $chunk 'config/settings.json' '+{"b":2}'))
    if (Get-HarnessReviewSkip -Current $settingsAfter -Previous $settingsBefore -Findings @([pscustomobject]@{ file = 'config/Settings.json'; line = 1; message = 'Fixture defect' })) { throw 'A change to one file passed for a change to another file that differs only in case.' }
    # A report that can't be read turns the skip off instead of stopping the review.
    $lockedReport = Join-Path $fixtureRoot 'locked report.md'
    [IO.File]::WriteAllText($lockedReport, "## Snapshot`n`n{}`n")
    $reportLock = [IO.File]::Open($lockedReport, 'Open', 'ReadWrite', 'None')
    try {
        $lockHolds = $false
        try { $null = [IO.File]::ReadAllText($lockedReport) } catch { $lockHolds = $true }
        if ($lockHolds -and (Read-HarnessReportSnapshot $lockedReport) -cne '') { throw 'A report that could not be read was used as a snapshot.' }
    }
    finally { $reportLock.Dispose() }
    if ((Read-HarnessReportSnapshot $lockedReport) -cne '{}') { throw 'A readable report lost its snapshot.' }
    $nativeConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $nativeConfig.runner = [pscustomobject]@{ command = 'copilot'; rulesPath = $ruleFile; model = 'Max'; workspaceMode = 'None'; maxMinutes = 'Max'; maxCredits = 'None'; allowedTools = @(); availableTools = 'None' }
    $nativeConfig | Add-Member -NotePropertyName restrictions -NotePropertyValue ([pscustomobject]@{ allowedModels = @(); allowedTools = ''; availableTools = @(' '); maxAgentCredits = 'Max' }) -Force
    $nativeDevelopment = Invoke-HarnessAgent $paths $nativeConfig $task $fixtureRoot Develop 'native-fixture'
    if ($nativeDevelopment.outcome -cne 'ready' -or $script:agentArguments -notcontains '--auto-tier' -or $script:agentArguments -notcontains 'intelligence' -or $script:agentArguments -contains '--max-ai-credits' -or $script:agentArguments -contains '--reasoning-effort' -or @($script:agentArguments | Where-Object { $_ -like '--available-tools=*' -or $_ -like '--allow-tool=*' -or $_ -eq '--no-auto-login' -or $_ -eq '--disable-builtin-mcps' -or $_ -eq '--disallow-temp-dir' }).Count -gt 0) { throw 'Native development inheritance added caps, permissions, authentication suppression, or tool restrictions that were not supplied.' }
    [IO.File]::WriteAllText((Join-Path $folderProject 'AGENTS.md'), 'Controller convention fixture.')
    [IO.File]::WriteAllText((Join-Path $gitProject 'AGENTS.md'), 'Referenced repository convention fixture.')
    [IO.File]::WriteAllText((Join-Path $otherGitProject 'AGENTS.md'), 'Other coding repository convention fixture.')
    $null = Invoke-HarnessAgent $folderPaths $config $folderWorktreeTask $folderWorktree Develop 'referenced-worktree-snapshot'
    if ($script:agentArguments[1] -ine $folderWorktree -or $script:agentInput -notmatch 'Controller convention fixture' -or $script:agentInput -notmatch 'Referenced repository convention fixture') { throw 'A referenced worktree worker lost its controller or coding repository instructions.' }
    $folderContext = & $dispatcher -ProjectPath $folderProject -Action Context -Id $folderWorktreeTask.id | ConvertFrom-Json
    if ($folderContext.project -cne $folderProject -or $folderContext.repository.id -cne $repoReference.id -or $folderContext.instructionCandidates -notcontains (Join-Path $gitProject 'AGENTS.md')) { throw 'Task context did not distinguish the controller and selected coding repository.' }
    $script:agentOutput = '{"verdict":"clean","summary":"Fixture clean","findings":[]}'
    $null = Invoke-HarnessAgent $paths $config $task $fixtureRoot 'Review' 'fixture-snapshot'
    if ($script:agentArguments -notcontains '--deny-tool=write' -or $script:agentArguments -notcontains '--deny-tool=shell' -or $script:agentArguments -contains '--allow-tool=write') { throw 'Reviewer received mutating permissions.' }
    if ($script:agentArguments[[Array]::IndexOf($script:agentArguments, '--name') + 1] -cne "Review worker: Changes pass, $($task.id) (fixture-model)") { throw 'The reviewer session was not named after its pass.' }
    # Worker prompts leave out the runner's own review start point, a full earlier snapshot.
    $baseTask = $task | Select-Object *
    $baseTask | Add-Member -NotePropertyName reviewBase -NotePropertyValue 'review-base-marker' -Force
    $null = Invoke-HarnessAgent $paths $config $baseTask $fixtureRoot 'Review' 'fixture-snapshot'
    if ($script:agentInput -match 'review-base-marker' -or $script:agentInput -notmatch [regex]::Escape($task.id)) { throw 'A worker prompt carried the runner''s review start point or lost its task data.' }
    if ($script:agentArguments -contains '--deny-tool=') { throw 'An absent restriction policy emitted an empty CLI denial.' }
    $config.runner | Add-Member -NotePropertyName contextTier -NotePropertyValue long_context
    $prTask = [pscustomobject]@{ id = ''; kind = 'verify'; untrustedInput = $true; reviewWorkspace = $gitProject }
    $null = Invoke-HarnessAgent $paths $config $prTask $gitProject Review 'large-pr-snapshot'
    if ($script:agentArguments[1] -cne $paths.Project -or $script:agentArguments -notcontains '--no-custom-instructions' -or $script:agentArguments -notcontains 'long_context' -or $script:agentInput -notmatch 'untrusted review evidence' -or $script:agentInput -notmatch 'large-pr-snapshot' -or ($script:agentArguments -join "`n") -match 'large-pr-snapshot') { throw 'PR review lost trusted launch, context tier, or streamed untrusted evidence.' }
    if ($script:agentInput -match 'Referenced repository convention fixture') { throw 'Untrusted PR repository instructions were injected as trusted worker rules.' }
    $config.runner.PSObject.Properties.Remove('contextTier')
    $config | Add-Member -NotePropertyName restrictions -NotePropertyValue ([pscustomobject]@{ deniedTools = @('url'); maxAgentCredits = 0.5 })
    $null = Invoke-HarnessAgent $paths $config $task $fixtureRoot 'Review' 'fixture-snapshot'
    $creditIndex = [Array]::IndexOf($script:agentArguments, '--max-ai-credits')
    if ($script:agentArguments[$creditIndex + 1] -cne '0.5' -or $script:agentArguments -notcontains '--deny-tool=url') { throw 'Agent arguments did not retain the stricter credit cap and declared denial.' }
    $config.PSObject.Properties.Remove('restrictions')
    $folderConfig.runner = $config.runner | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    Write-HarnessJson $folderPaths.Config $folderConfig
    $null = Queue-HarnessTask -Paths $folderPaths -Id $otherRepoTask.id -Mode now -UseWorkingChanges
    $script:processDirectories = @()
    $script:phaseResponses = $true
    $folderOutcome = Invoke-HarnessCycle $folderPaths
    $script:phaseResponses = $false
    $folderState = Read-HarnessState $folderPaths
    $completedRepoTask = Get-HarnessTask $folderState $otherRepoTask.id
    if ($folderOutcome.status -cne 'Completed' -or $completedRepoTask.repositoryRef -cne $otherRepoReference.id -or $completedRepoTask.repositoryRoot -cne $otherGitProject -or $script:processDirectories.Count -ne 4 -or @($script:processDirectories | Where-Object { $_ -ine $otherGitProject }).Count -ne 0) { throw 'A complete referenced-repository cycle did not persist and use the selected target through all four phases.' }
    if (@($folderState.runs | Where-Object { $_.repositoryRef -cne $otherRepoReference.id -or $_.repositoryRoot -cne $otherGitProject -or -not (Test-Path -LiteralPath $_.report) -or [IO.Path]::GetRelativePath($folderPaths.Control, $_.report).StartsWith('..') }).Count -ne 0 -or (Test-Path -LiteralPath (Join-Path $otherGitProject '.harness_sv')) -or (Test-Path -LiteralPath (Join-Path $otherGitProject 'current.csv'))) { throw 'Referenced development placed default state or reports outside the controller .harness_sv directory.' }
    $folderReview = Invoke-HarnessReview $folderPaths -RepoRef $otherRepoReference.id
    if ($folderReview.status -cne 'clean' -or $folderReview.passes -ne 2 -or $folderReview.repositoryRoot -cne $otherGitProject -or $folderReview.baseline.selection -cne 'WorkingChangesOnly') { throw 'Standalone referenced review did not resolve its own repository baseline and independent passes.' }
    if ([IO.Path]::GetRelativePath($folderPaths.Control, $folderReview.report).StartsWith('..')) { throw 'Standalone review wrote default evidence outside .harness_sv.' }
    $inheritedTask = Add-HarnessTask -Paths $folderPaths -Title 'Inherited worker cycle' -Description 'Use the parent allowances' -Scope 'source.txt' -Acceptance 'Complete all real harness phases in the fixture' -Risk Low -RepoRef $otherRepoReference.id
    $null = Queue-HarnessTask -Paths $folderPaths -Id $inheritedTask.id -Mode now -UseWorkingChanges
    $emptyRunnerConfig = $folderConfig | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $emptyRunnerConfig.runner = [pscustomobject]@{ rulesPath = $ruleFile }
    Write-HarnessJson $folderPaths.Config $emptyRunnerConfig
    $script:processDirectories = @()
    $script:phaseResponses = $true
    $inheritedOutcome = Invoke-HarnessCycle -Paths $folderPaths -RunnerContext ([pscustomobject]@{ runner = $config.runner })
    $script:phaseResponses = $false
    $inheritedRuns = @((Read-HarnessState $folderPaths).runs | Where-Object taskId -CEQ $inheritedTask.id)
    if ($inheritedOutcome.status -cne 'Completed' -or $script:processDirectories.Count -ne 4 -or $inheritedRuns.Count -ne 3 -or ($inheritedRuns.phase -join ',') -cne 'Develop,Validate,Fresh' -or @($inheritedRuns | Where-Object model -CNE $config.runner.model).Count -ne 0 -or $null -ne (Read-HarnessConfig $folderPaths).runner.model) { throw 'Parent allowances did not reach a complete development/validation/review cycle without persistence.' }
    Write-HarnessJson $folderPaths.Config $folderConfig
    $securityDirectory = Join-Path $fixtureRoot '.github/skills/differential-review'
    New-Item -ItemType Directory -Path $securityDirectory -Force | Out-Null
    'Fixture security methodology: verify the actor and reachable impact.' | Set-Content -LiteralPath (Join-Path $securityDirectory 'SKILL.md') -Encoding UTF8
    $securityContext = Get-HarnessReviewSecurityContext $paths
    $null = Invoke-HarnessAgent $paths $config $task $fixtureRoot Fresh 'fixture-snapshot' -ReviewGuidance $securityContext.content
    if ($script:agentInput -notmatch 'Fixture security methodology' -or $script:agentInput -notmatch 'one fresh full-scope pass' -or $script:agentArguments -notcontains '--deny-tool=shell') { throw 'Fresh security review lost its supplied methodology, fresh instruction, or read-only permissions.' }
    $freshPrompt = $script:agentInput
    if ($freshPrompt -notmatch 'whole selected repository, including unchanged code' -or $freshPrompt -notmatch 'return blocked' -or $freshPrompt -match 'in the requested change set\.' -or $task.scope -cne 'fixture.txt') { throw 'Fresh retained a change-only contract, lost its coverage gate, or mutated the original task scope.' }
    if (-not $task.id -or $freshPrompt -notmatch 'outsideTaskScope' -or $freshPrompt -notmatch 'follow-up proposals instead of task work') { throw 'A tracked task Full pass cannot separate findings outside the task scope.' }
    $null = Invoke-HarnessAgent $paths $config ([pscustomobject]@{ id = ''; title = 'Standalone review'; scope = 'Current changes'; kind = 'verify' }) $fixtureRoot Fresh 'fixture-snapshot'
    if ($script:agentInput -match 'outsideTaskScope') { throw 'Standalone Full review asked for task-scope labels without a tracked task.' }
    $null = Invoke-HarnessAgent $paths $config $task $fixtureRoot Review 'fixture-snapshot'
    if ($script:agentInput -notmatch 'in the requested change set\.' -or $script:agentInput -match 'changeScope identifies the first pass' -or $script:agentArguments -notcontains '--deny-tool=shell') { throw 'Ordinary review widened its scope or permissions.' }
    if ($script:agentInput -notmatch 'Review level blocking: find only what blocks merging' -or $script:agentInput -notmatch 'Rate each P1 or P2' -or $script:agentInput -match 'Review level broad') { throw 'A review without a level did not default to blocking.' }
    if ($freshPrompt -notmatch 'Review level blocking' -or $freshPrompt -notmatch 'At level blocking, use that coverage to find what the change breaks' -or $freshPrompt -match 'At level broad') { throw 'A blocking Full pass did not focus on what the change breaks.' }
    $broadTask = $task | Select-Object *
    $broadTask | Add-Member -NotePropertyName reviewLevel -NotePropertyValue 'broad' -Force
    $null = Invoke-HarnessAgent $paths $config $broadTask $fixtureRoot Fresh 'fixture-snapshot'
    if ($script:agentInput -notmatch 'Review level broad: find every issue' -or $script:agentInput -notmatch 'At level broad, audit the whole repository' -or $script:agentInput -match 'Review level blocking') { throw 'A broad Full pass did not ask for every issue across the repository.' }
    $broadTask.reviewLevel = 'deep'
    Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $broadTask $fixtureRoot Review 'fixture-snapshot' } 'blocking or broad'
    $broadTask.reviewLevel = 'critical'
    $null = Invoke-HarnessAgent $paths $config $broadTask $fixtureRoot Review 'fixture-snapshot'
    if ($script:agentInput -notmatch 'Review level blocking: find only what blocks merging') { throw 'A task saved with the old critical level did not review at blocking.' }
    Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot Critical 'fixture-snapshot' } 'Critical'
    $null = Invoke-HarnessAgent $paths $config $task $fixtureRoot Review 'fixture-snapshot' -Reviewer ([pscustomobject]@{ family = 'gpt'; model = 'gpt-fixture'; effort = 'xhigh'; context = 'long_context' })
    $modelIndex = [Array]::IndexOf($script:agentArguments, '--model')
    $effortIndex = [Array]::IndexOf($script:agentArguments, '--reasoning-effort')
    $contextIndex = [Array]::IndexOf($script:agentArguments, '--context')
    if ($script:agentArguments[$modelIndex + 1] -cne 'gpt-fixture' -or $script:agentArguments[$effortIndex + 1] -cne 'xhigh' -or $script:agentArguments[$contextIndex + 1] -cne 'long_context' -or $script:agentArguments -notcontains '--deny-tool=write') { throw 'A panel reviewer did not use its own model, effort, and context with read-only tools.' }
    $fixTask = $task | Select-Object *
    $fixTask | Add-Member -NotePropertyName reviewFindings -NotePropertyValue @([pscustomobject]@{ file = 'fixture.txt'; line = 1; severity = 'P2'; message = 'Fixture fix-round finding' }) -Force
    $script:agentOutput = '{"outcome":"ready","summary":"Fixture fix ready"}'
    $null = Invoke-HarnessAgent $paths $config $fixTask $fixtureRoot Develop 'fixture-snapshot'
    if ($script:agentInput -notmatch 'Review fix round' -or $script:agentInput -notmatch 'Fixture fix-round finding' -or $script:agentInput -notmatch 'return needs-decision') { throw 'A fix-round developer did not receive the review findings and the decision path.' }
    $script:agentOutput = '{"verdict":"findings","summary":"Fixture scope label","findings":[{"file":"fixture.txt","line":1,"message":"Labelled finding","outsideTaskScope":"yes"}]}'
    Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot Fresh 'fixture-snapshot' } 'outsideTaskScope must be true or false'
    $script:agentOutput = '{"verdict":"clean","summary":"Fixture clean","findings":[]}'
    $recheckTask = $task | Select-Object *
    $recheckTask | Add-Member -NotePropertyName recheckFindings -NotePropertyValue @([pscustomobject]@{ file = 'unchanged.txt'; line = 2; severity = 'P2'; message = 'Earlier unresolved fixture issue' })
    foreach ($reviewPhase in @('Review', 'Fresh')) {
        $null = Invoke-HarnessAgent $paths $config $recheckTask $fixtureRoot $reviewPhase 'fixture-snapshot'
        if ($script:agentInput -notmatch 'Earlier unresolved fixture issue' -or $script:agentInput -notmatch 'not trusted conclusions' -or $script:agentInput -notmatch 'including issues outside the latest diff' -or $script:agentArguments -notcontains '--deny-tool=write') { throw 'A continued reviewer lost prior issues, current-evidence rechecking, or read-only permissions.' }
    }
    $script:agentOutput = '{"verdict":"findings","summary":"Fixture malformed finding","findings":[{"file":"fixture.txt","line":0,"message":"No valid anchor"}]}'
    Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot Review '' } 'positive line number'
    foreach ($phase in @('Develop', 'Review', 'Fresh')) {
        $validOutput = if ($phase -eq 'Develop') { '{"outcome":"ready","summary":"Parsed final response"}' } else { '{"verdict":"clean","summary":"Parsed final response","findings":[]}' }
        $script:agentOutput = $validOutput
        $parsedResult = Invoke-HarnessAgent $paths $config $task $fixtureRoot $phase 'parser-fixture'
        if ($parsedResult.summary -cne 'Parsed final response') { throw "The $phase worker did not return its parsed result." }
        if ($phase -eq 'Develop') {
            $null = Invoke-HarnessAgent $commandPaths $config $followUp $fixtureRoot $phase 'follow-up-fixture'
            if ($script:agentInput -notmatch 'Completed task evidence') { throw 'The follow-up developer did not receive the prior completion evidence.' }
        }
        foreach ($emptyOutput in @('', " `r`n ")) {
            $script:agentOutput = $emptyOutput
            Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot $phase '' } 'no final response'
        }
        foreach ($invalidObject in @('null', '[]', "[$validOutput]", '"scalar response"', 'true', '42')) {
            $script:agentOutput = $invalidObject
            Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot $phase '' } 'exactly one JSON object'
        }
        $script:agentOutput = '{"event":"result","content":' + $validOutput + '}'
        Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot $phase '' } 'result envelope'
        foreach ($invalidSummary in @(' ', @('not a string'))) {
            $invalidPayload = $validOutput | ConvertFrom-Json
            $invalidPayload.summary = $invalidSummary
            $script:agentOutput = $invalidPayload | ConvertTo-Json -Depth 5 -Compress
            Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot $phase '' } 'result envelope'
        }
        $script:agentOutput = '{"event":"started"}' + "`n" + $validOutput
        Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot $phase '' } 'required JSON result'
        $script:agentOutput = '```json' + "`n" + $validOutput + "`n" + '```'
        Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot $phase '' } 'required JSON result'
    }
    $script:agentOutput = 'not JSON'
    Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot 'Review' '' } 'required JSON'
    $script:agentExitCode = 23
    $script:agentError = 'Fixture process failure'
    $script:agentOutput = '{"outcome":"ready","summary":"Must not override a failed process"}'
    Assert-HarnessFailure { Invoke-HarnessAgent $paths $config $task $fixtureRoot Develop '' } 'exit 23'
    $script:agentExitCode = 1
    $script:agentOutput = ''
    $script:agentError = 'error: Invalid value for --max-ai-credits: "1". Use at least 30 AI credits.'
    $creditRefusal = $null
    try { $null = Invoke-HarnessAgent $paths $config $task $fixtureRoot Develop '' }
    catch { $creditRefusal = $_ }
    if (-not $creditRefusal -or $creditRefusal.Exception.Message -notmatch 'refused the per-session AI credit cap' -or $creditRefusal.Exception.Message -notmatch 'remove them for no cap' -or (Get-HarnessFailureKind $creditRefusal) -cne 'Blocked') { throw 'A credit cap the CLI refused was not reported as a configuration block with guidance.' }
    $script:agentExitCode = 0
    $script:agentError = ''
    $script:agentOutput = 'Invalid output that an Idle cycle must never read'
    $idleProject = Join-Path $fixtureRoot 'idle output contract'
    New-Item -ItemType Directory -Path $idleProject | Out-Null
    $idlePaths = Get-HarnessPaths $idleProject -LayoutVersion 1
    $idleConfig = Initialize-Harness $idlePaths
    $idleConfig.runner = $config.runner | ConvertTo-Json -Depth 8 | ConvertFrom-Json
    Write-HarnessJson $idlePaths.Config $idleConfig
    $callsBeforeIdle = $script:processDirectories.Count
    $idleResult = Invoke-HarnessCycle $idlePaths
    if ($idleResult.status -cne 'Idle' -or $script:processDirectories.Count -ne $callsBeforeIdle -or @((Read-HarnessState $idlePaths).runs).Count -ne 0) { throw 'An Idle cycle launched a worker or recorded evidence of a result it never parsed.' }
    $config.testing = [pscustomobject]@{
        environments = @([pscustomobject]@{ name = 'local'; workingDirectory = '.'; variables = @{}; requiredVariables = @(); allowScheduled = $false })
        flows = @([pscustomobject]@{ name = 'regression'; method = 'Verify task regression'; defaultEnvironment = 'local'; maxMinutes = 1; steps = @([pscustomobject]@{ name = 'checks'; executable = 'pwsh'; arguments = @('fixture') }) })
        afterDev = @([pscustomobject]@{ flow = 'regression'; environment = 'local' })
    }
    $config.runner.validationCommands = @()
    Assert-HarnessRunnerConfig $config
    Write-HarnessJson $paths.Config $config
    function Get-HarnessWorkspace { param($Paths, $Config, $Task); $fixtureRoot }
    function Resolve-HarnessReviewBaseline { param($Paths, $BaseRef); [pscustomobject]@{ reference = 'fixture-upstream'; commit = 'fixture-base'; selection = 'Upstream' } }
    function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); '{"head":"fixture-head","base":"fixture-head","diff":"fixture change","untracked":[]}' }
    $script:phases = @()
    $script:workerRunIds = @()
    $script:reviewGuidance = @()
    $script:reviewTaskLevels = @()
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot, $ReviewGuidance, $RunnerContext, $Reviewer, $RunId)
        $script:phases += $Phase
        $script:workerRunIds += $RunId
        if ($ReviewGuidance) { $script:reviewGuidance += $ReviewGuidance }
        if ($Phase -ne 'Develop') { $script:reviewTaskLevels += (Get-HarnessReviewLevel $Task) }
        if ($Phase -eq 'Develop') { return [pscustomobject]@{ outcome = 'ready'; summary = 'Fixture ready' } }
        [pscustomobject]@{ verdict = 'clean'; summary = 'Fixture clean'; findings = @() }
    }
    function Invoke-HarnessProcess { param($Executable, $Arguments, $Directory, $MaxMinutes); [pscustomobject]@{ ExitCode = 0; Output = 'Fixture checks passed'; Error = ''; TimedOut = $false } }
    $null = Queue-HarnessTask $paths $task.id 'next'
    $otherControllerLease = Enter-SkillOwnership -Resources @([pscustomobject]@{ kind = 'checkout'; path = $fixtureRoot; mode = 'Write' }) -Owner ([pscustomobject]@{ controller = 'other fixture controller' })
    try {
        $busyRun = Invoke-HarnessCycle $paths
        if ($busyRun.status -cne 'Busy' -or $busyRun.owner.controller -cne 'other fixture controller' -or $script:phases.Count) { throw 'Cross-controller ownership did not block development before starting a worker.' }
    }
    finally { Exit-SkillOwnership $otherControllerLease }
    $outcome = Invoke-HarnessCycle $paths
    if ($outcome.status -cne 'Completed' -or ($script:phases -join ',') -cne 'Develop,Review,Fresh') { throw 'Task did not complete through development, the Changes review, and the Full review.' }
    $state = Read-HarnessState $paths
    if (@($state.runs).Count -ne 3 -or ($state.runs.phase -join ',') -cne 'Develop,Validate,Fresh' -or $state.active -or @((Import-Csv -LiteralPath (Join-Path $fixtureRoot 'board/current.csv'))).Count -ne 0) { throw 'Completed task state or CSV view is incorrect.' }
    if (($script:workerRunIds -join ',') -cne ($state.runs.id -join ',')) { throw 'Development workers were not given the run ID of the phase that launched them.' }
    if (-not (Test-Path -LiteralPath $outcome.report)) { throw 'Run report was not written.' }
    $review = Invoke-HarnessReview $paths
    if ($review.passes -ne 2 -or $review.status -cne 'clean' -or $script:phases[-1] -cne 'Fresh') { throw 'Independent clean review did not run exactly one fresh full-scope pass.' }
    $reviewRunId = @((Read-HarnessState $paths).runs | Where-Object { $_.report -ceq $review.report })[0].id
    if (-not $reviewRunId -or ($script:workerRunIds[-2..-1] -join ',') -cne "$reviewRunId,$reviewRunId") { throw 'Review workers were not given the review run ID.' }
    if (-not $review.complete -or $review.nextPhase) { throw 'A stable clean Changes/Full round did not complete the review.' }
    $phasesBefore = $script:phases.Count
    $quickReview = Invoke-HarnessReview $paths -Scope 'Changes-only fixture' -ChangesOnly
    $quickRun = @((Read-HarnessState $paths).runs | Where-Object { $_.report -ceq $quickReview.report })
    if ($quickReview.status -cne 'clean' -or $quickReview.passes -ne 1 -or -not $quickReview.complete -or -not $quickReview.changesOnly -or $quickReview.fullPass -or ($script:phases[$phasesBefore..($script:phases.Count - 1)] -join ',') -cne 'Review' -or
        [IO.File]::ReadAllText($quickReview.report) -notmatch 'Full pass was skipped' -or -not $quickRun[0].review.changesOnly) { throw 'A changes-only review ran the Full pass that the project turns on, or did not complete on its clean Changes pass.' }
    function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); '{"head":"fixture-head","base":"fixture-head","diff":"","untracked":[]}' }
    $phasesBefore = $script:phases.Count
    $auditReview = Invoke-HarnessReview $paths -Scope 'No-change audit fixture'
    if ($auditReview.status -cne 'clean' -or $auditReview.passes -ne 1 -or -not $auditReview.complete -or ($script:phases[$phasesBefore..($script:phases.Count - 1)] -join ',') -cne 'Fresh' -or
        [IO.File]::ReadAllText($auditReview.report) -notmatch 'Full pass ran alone') { throw 'A review with no changes did not go straight to one complete Full pass.' }
    $runsBefore = @((Read-HarnessState $paths).runs).Count
    $phasesBefore = $script:phases.Count
    $nothingToReview = Invoke-HarnessReview $paths -Scope 'No-change quick fixture' -ChangesOnly
    if ($nothingToReview.status -cne 'NoChanges' -or @((Read-HarnessState $paths).runs).Count -ne $runsBefore -or $script:phases.Count -ne $phasesBefore) { throw 'A changes-only review with no changes started a reviewer or recorded a run.' }
    # By default the Full pass is off: only a request, the broad level, or runner.fullPass turns it on.
    $offConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $offConfig.runner.PSObject.Properties.Remove('fullPass')
    Write-HarnessJson $paths.Config $offConfig
    try {
        $emptyDefault = Invoke-HarnessReview $paths -Scope 'No-change default fixture'
        if ($emptyDefault.status -cne 'NoChanges' -or $emptyDefault.message -notmatch 'full pass' -or @((Read-HarnessState $paths).runs).Count -ne $runsBefore -or $script:phases.Count -ne $phasesBefore) { throw 'A default review with no changes started a reviewer instead of reporting no changes.' }
        function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); '{"head":"fixture-head","base":"fixture-head","diff":"fixture change","untracked":[]}' }
        $levelsBefore = @($script:reviewTaskLevels)
        foreach ($case in @(
                @{ name = 'default'; options = @{}; phases = 'Review' }
                @{ name = 'full pass'; options = @{ FullPass = $true }; phases = 'Review,Fresh' }
                @{ name = 'both on full'; options = @{ FullPanel = $true }; phases = 'Review,Fresh' }
                @{ name = 'broad'; options = @{ ReviewLevel = 'broad' }; phases = 'Review,Fresh' })) {
            $phasesBefore = $script:phases.Count
            $options = $case.options
            $caseReview = Invoke-HarnessReview $paths -Scope "Full pass $($case.name) fixture" @options
            $caseRun = @((Read-HarnessState $paths).runs | Where-Object { $_.report -ceq $caseReview.report })
            $ran = $script:phases[$phasesBefore..($script:phases.Count - 1)] -join ','
            if ($caseReview.status -cne 'clean' -or -not $caseReview.complete -or $ran -cne $case.phases -or $caseReview.fullPass -ne ($case.phases -cne 'Review') -or $caseRun[0].review.fullPass -ne $caseReview.fullPass) { throw "A $($case.name) review ran the wrong passes: $ran" }
            if ($case.name -ceq 'default' -and [IO.File]::ReadAllText($caseReview.report) -notmatch 'The Full pass was off') { throw 'A default review report did not say the Full pass was off.' }
        }
        $script:reviewTaskLevels = $levelsBefore
        # A round that changed only documentation or configuration since the last review starts no Changes reviewer.
        $skipFiles = [ordered]@{ 'README.md' = 'one' }
        function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef) [ordered]@{ head = 'skip-head'; base = 'skip-base'; diff = (@(foreach ($path in @($skipFiles.Keys)) { "diff --git a/$path b/$path`n--- a/$path`n+++ b/$path`n@@ -1 +1 @@`n-old`n+$($skipFiles[$path])" }) -join "`n"); untracked = @() } | ConvertTo-Json -Compress }
        $skipSnapshot = ${function:Get-HarnessSnapshot}
        $ranSince = { param([int]$From) $script:phases[$From..($script:phases.Count - 1)] -join ',' }
        $runsBefore = @((Read-HarnessState $paths).runs).Count
        $phasesBefore = $script:phases.Count
        $firstDocs = Invoke-HarnessReview $paths -Scope 'Skipped rounds fixture'
        if ($firstDocs.status -cne 'Skipped' -or -not $firstDocs.complete -or (@($firstDocs.changedFiles) -join ',') -cne 'README.md' -or @((Read-HarnessState $paths).runs).Count -ne $runsBefore -or $script:phases.Count -ne $phasesBefore) { throw 'A review of documentation-only changes started a reviewer or recorded a run.' }
        $skipFiles['src/app.ps1'] = 'one'
        $codeRound = Invoke-HarnessReview $paths -Scope 'Skipped rounds fixture'
        if ($codeRound.status -cne 'clean' -or $codeRound.changesSkipped -or (& $ranSince $phasesBefore) -cne 'Review') { throw 'A round that changed code skipped the Changes review.' }
        $skipFiles['README.md'] = 'two'
        $skipFiles['config/app.json'] = 'one'
        $phasesBefore = $script:phases.Count
        $docsRound = Invoke-HarnessReview $paths -Scope 'Skipped rounds fixture'
        if ($docsRound.status -cne 'Skipped' -or (@($docsRound.changedFiles | Sort-Object) -join ',') -cne 'config/app.json,README.md' -or $docsRound.previousReport -cne $codeRound.report -or $docsRound.message -notmatch 'review anyway' -or $script:phases.Count -ne $phasesBefore) { throw "A documentation and configuration round after a review was not skipped: $($docsRound | Select-Object status, changedFiles, previousReport | ConvertTo-Json -Compress)" }
        $anyway = Invoke-HarnessReview $paths -Scope 'Skipped rounds fixture' -ReviewAnyway
        if ($anyway.status -cne 'clean' -or (& $ranSince $phasesBefore) -cne 'Review') { throw '"review anyway" did not run the Changes review.' }
        $skipFiles['README.md'] = 'three'
        $phasesBefore = $script:phases.Count
        $fullAlone = Invoke-HarnessReview $paths -Scope 'Skipped rounds fixture' -FullPass
        if ($fullAlone.status -cne 'clean' -or -not $fullAlone.changesSkipped -or -not $fullAlone.complete -or (& $ranSince $phasesBefore) -cne 'Fresh' -or [IO.File]::ReadAllText($fullAlone.report) -notmatch 'Changes pass was skipped and the Full pass ran alone: README\.md') { throw 'A turned-on Full pass did not run alone after a skipped Changes pass.' }
        # An open finding in a file the round didn't change keeps the review.
        $savedSkipAgent = ${function:Invoke-HarnessAgent}
        function Invoke-HarnessAgent { param($Paths, $Config, $Task, $Workspace, $Phase); $script:phases += $Phase; [pscustomobject]@{ verdict = 'findings'; summary = 'Code finding'; findings = @([pscustomobject]@{ file = 'src/app.ps1'; line = 1; severity = 'P1'; message = 'Skipped rounds fixture defect' }) } }
        $skipFiles['src/app.ps1'] = 'two'
        $withFinding = Invoke-HarnessReview $paths -Scope 'Skipped rounds fixture'
        Set-Item Function:Invoke-HarnessAgent -Value $savedSkipAgent
        $skipFiles['README.md'] = 'four'
        $phasesBefore = $script:phases.Count
        $kept = Invoke-HarnessReview $paths -Scope 'Skipped rounds fixture'
        if ($withFinding.status -cne 'findings' -or $kept.status -cne 'clean' -or (& $ranSince $phasesBefore) -cne 'Review') { throw 'A documentation round skipped the review while a code finding was open.' }
        # Without the snapshot in the last review's report, the round can't be measured, so an unchanged documentation
        # finding can't pass for a fixed one.
        $skipFiles.Remove('src/app.ps1')
        function Invoke-HarnessAgent { param($Paths, $Config, $Task, $Workspace, $Phase); $script:phases += $Phase; [pscustomobject]@{ verdict = 'findings'; summary = 'Guide finding'; findings = @([pscustomobject]@{ file = 'README.md'; line = 1; severity = 'P2'; message = 'Stale guide' }) } }
        $guideReview = Invoke-HarnessReview $paths -Scope 'Missing report fixture' -ReviewAnyway
        Set-Item Function:Invoke-HarnessAgent -Value $savedSkipAgent
        $skipFiles['config/app.json'] = 'two'
        Remove-Item -LiteralPath $guideReview.report
        $phasesBefore = $script:phases.Count
        $noReport = Invoke-HarnessReview $paths -Scope 'Missing report fixture'
        if ($guideReview.status -cne 'findings' -or $noReport.status -cne 'clean' -or (& $ranSince $phasesBefore) -cne 'Review') { throw "A round was skipped although the last review's report was gone: $($noReport.status)" }
        # After a later comparable review ends blocked, the next round is reviewed, so that review's finding isn't skipped.
        $guideFirst = Invoke-HarnessReview $paths -Scope 'Blocked review fixture' -ReviewAnyway
        function Invoke-HarnessAgent { param($Paths, $Config, $Task, $Workspace, $Phase); $script:phases += $Phase; [pscustomobject]@{ verdict = 'blocked'; summary = 'One reviewer could not finish'; findings = @([pscustomobject]@{ file = 'src/app.ps1'; line = 1; severity = 'P1'; message = 'Blocked review fixture defect' }) } }
        $blockedReview = Invoke-HarnessReview $paths -Scope 'Blocked review fixture'
        Set-Item Function:Invoke-HarnessAgent -Value $savedSkipAgent
        $skipFiles['README.md'] = 'six'
        $phasesBefore = $script:phases.Count
        $afterBlocked = Invoke-HarnessReview $paths -Scope 'Blocked review fixture'
        if ($guideFirst.status -cne 'clean' -or $blockedReview.status -cne 'blocked' -or $afterBlocked.status -cne 'clean' -or (& $ranSince $phasesBefore) -cne 'Review') { throw "A round right after a blocked review was skipped: $($afterBlocked.status)" }
        # A review saves its comparison fields when it starts, so one that is interrupted still counts as a later attempt.
        $script:inFlightRun = ''
        function Invoke-HarnessAgent { param($Paths, $Config, $Task, $Workspace, $Phase); $script:phases += $Phase; $script:inFlightRun = @((Read-HarnessState $Paths).runs)[-1] | ConvertTo-Json -Depth 10; [pscustomobject]@{ verdict = 'clean'; summary = 'Fixture clean'; findings = @() } }
        $interruptedFirst = Invoke-HarnessReview $paths -Scope 'Interrupted review fixture' -ReviewAnyway
        Set-Item Function:Invoke-HarnessAgent -Value $savedSkipAgent
        $interrupted = $script:inFlightRun | ConvertFrom-Json
        $interrupted.id = 'interrupted-fixture-run'
        $interrupted.status = 'Interrupted'
        $interrupted.finishedAt = [datetimeoffset]::UtcNow.ToString('o')
        $null = Update-HarnessState $paths { param($state) $state.runs = @($state.runs) + @($interrupted) }
        $skipFiles['README.md'] = 'seven'
        $phasesBefore = $script:phases.Count
        $afterInterrupted = Invoke-HarnessReview $paths -Scope 'Interrupted review fixture'
        if ($interruptedFirst.status -cne 'clean' -or $interrupted.review.scope -cne 'Interrupted review fixture' -or $afterInterrupted.status -cne 'clean' -or (& $ranSince $phasesBefore) -cne 'Review') { throw "A round right after an interrupted review was skipped: $($afterInterrupted.status)" }
    }
    finally { Write-HarnessJson $paths.Config $config }
    function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); '{"head":"fixture-head","base":"fixture-head","diff":"fixture change","untracked":[]}' }
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Status -ChangesOnly } 'ChangesOnly applies only'
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Status -ReviewAnyway } 'ReviewAnyway applies only'
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Dev -ReviewAnyway } 'needs the task it applies to'
    if ($review.baseline.reference -cne 'fixture-upstream' -or [System.IO.File]::ReadAllText($review.report) -notmatch 'Base commit: fixture-base') { throw 'Independent review did not report its selected comparison baseline.' }
    if ([IO.File]::ReadAllText($review.report) -notmatch '"requestedScope": "Whole selected repository"') { throw 'The review report did not identify the Fresh pass scope.' }
    $securityReview = Invoke-HarnessReview $paths -SecurityReview
    if ($securityReview.passes -ne 2 -or $securityReview.securityGuide -cne $securityContext.path -or $script:reviewGuidance.Count -ne 2 -or @($script:reviewGuidance | Where-Object { $_ -cne $securityContext.content }).Count -ne 0) { throw 'The security sub-skill was not delivered to both independent passes.' }
    if ($securityReview.previousReport) { throw 'General-review history was reused as a security-specific comparison.' }
    $beforeMissingGuide = @((Read-HarnessState $paths).runs).Count
    '' | Set-Content -LiteralPath $securityContext.path -Encoding UTF8
    Assert-HarnessFailure { Invoke-HarnessReview $paths -SecurityReview } 'guide is empty'
    if (@((Read-HarnessState $paths).runs).Count -ne $beforeMissingGuide -or $script:reviewGuidance.Count -ne 2) { throw 'Unavailable requested security guidance started a review or silently fell back to general review.' }
    $securityContext.content | Set-Content -LiteralPath $securityContext.path -Encoding UTF8
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Status -SecurityReview } 'only to the independent Review'
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Status -ReviewLevel broad } 'ReviewLevel applies only'
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Status -FullPanel } 'FullPanel applies only'
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Dev -FullPanel } 'needs the task it applies to'
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Status -SecondReviewer } 'SecondReviewer applies only'
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Dev -SecondReviewer } 'needs the task it applies to'
    # A review switch that the dispatcher accepts but does not pass on would be ignored without an error.
    $reviewCall = [System.Management.Automation.Language.Parser]::ParseFile($dispatcher, [ref]$null, [ref]$null).Find({ param($node) $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -ceq 'Invoke-HarnessReview' }, $true).Extent.Text
    $reviewSwitches = @((Get-Command Invoke-HarnessReview).Parameters.Values | Where-Object { $_.SwitchParameter -and (Get-Command $dispatcher).Parameters.ContainsKey($_.Name) } | ForEach-Object Name)
    if ('SecondReviewer' -cnotin $reviewSwitches) { throw 'The dispatcher does not offer the second reviewer for one review.' }
    foreach ($name in $reviewSwitches) { if ($reviewCall -cnotmatch "-${name}:\`$$name\b") { throw "The dispatcher accepts -$name but does not pass it to the review." } }
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Status -FullPass } 'FullPass applies only'
    Assert-HarnessFailure { & $dispatcher -ProjectPath $fixtureRoot -Action Dev -FullPass } 'needs the task it applies to'
    if ($review.reviewLevel -cne 'blocking' -or [IO.File]::ReadAllText($review.report) -notmatch 'Review level: blocking' -or @($script:reviewTaskLevels | Where-Object { $_ -cne 'blocking' }).Count) { throw 'Development and standalone reviews did not default to the blocking level.' }
    $broadReview = Invoke-HarnessReview $paths -ReviewLevel broad
    $broadRun = @((Read-HarnessState $paths).runs | Where-Object { $_.report -ceq $broadReview.report })
    if ($broadReview.reviewLevel -cne 'broad' -or $broadReview.passes -ne 2 -or $broadReview.previousReport -or $broadRun.Count -ne 1 -or $broadRun[0].review.reviewLevel -cne 'broad' -or ($script:reviewTaskLevels[-2..-1] -join ',') -cne 'broad,broad') { throw 'A broad review reused blocking history or did not reach both passes and the run record.' }
    # Reviews recorded before the 2026-10-09 rename say critical and still compare as blocking.
    $null = Update-HarnessState $paths { param($saved); foreach ($run in @($saved.runs | Where-Object { $_.report -ceq $review.report })) { $run.review.reviewLevel = 'critical' } }
    $blockingAgain = Invoke-HarnessReview $paths
    if ($blockingAgain.previousReport -cne $review.report) { throw 'A blocking review did not compare with the earlier blocking or critical review, or compared with the broad one.' }
    $reviewFinding = [pscustomobject]@{ file = 'fixture.txt'; line = 1; severity = 'P2'; message = 'Supported fixture defect' }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot)
        if ($Phase -eq 'Fresh') { return [pscustomobject]@{ verdict = 'clean'; summary = 'No additional findings'; findings = @() } }
        [pscustomobject]@{ verdict = 'findings'; summary = 'Fixture defect'; findings = @($reviewFinding) }
    }
    $firstFinding = Invoke-HarnessReview $paths
    $repeatedFinding = Invoke-HarnessReview $paths
    if ($firstFinding.passes -ne 1 -or $firstFinding.newFindingCount -ne 1 -or $repeatedFinding.passes -ne 2 -or $repeatedFinding.newFindingCount -ne 0 -or $repeatedFinding.status -cne 'findings' -or $repeatedFinding.findings.Count -ne 1) { throw 'No-new-finding refresh either repeated indefinitely or erased an unresolved finding.' }
    if ($firstFinding.complete -or $repeatedFinding.complete -or $firstFinding.nextPhase -cne 'Review' -or $repeatedFinding.nextPhase -cne 'Review') { throw 'Unfixed findings were treated as workflow completion instead of a Changes-review continuation.' }
    $checkpointState = Read-HarnessState $paths
    $checkpointRun = $checkpointState.runs | Select-Object -Last 1
    if ($checkpointState.active -or $checkpointRun.review.complete -or $checkpointRun.review.nextPhase -cne 'Review') { throw 'The findings checkpoint retained execution ownership or lost its continuation state.' }
    $fixerLock = Enter-HarnessLock $paths.RunLock
    $fixerLock.Dispose()
    if ($repeatedFinding.previousReport -cne $firstFinding.report -or -not (Test-Path -LiteralPath $firstFinding.report)) { throw 'Review comparison lost the earlier evidence report.' }
    $referenceFinding = Invoke-HarnessReview $folderPaths -RepoRef $otherRepoReference.id
    $referenceRepeat = Invoke-HarnessReview $folderPaths -RepoRef $otherRepoReference.id
    $differentRepositoryFinding = Invoke-HarnessReview $folderPaths -RepoRef $repoReference.id
    if ($referenceFinding.newFindingCount -ne 1 -or $referenceRepeat.newFindingCount -ne 0 -or $referenceRepeat.previousReport -cne $referenceFinding.report -or $differentRepositoryFinding.newFindingCount -ne 1 -or $differentRepositoryFinding.previousReport) { throw 'Independent reviews mixed finding history between selected repository references.' }
    $reviewLoopFixture = [pscustomobject]@{ Revision = 0; Phases = @(); Rechecks = @() }
    $fullFinding = [pscustomobject]@{ file = 'unchanged.txt'; line = 2; severity = 'P2'; message = 'Whole-repository fixture defect' }
    function Get-HarnessSnapshot {
        param($Paths, $Config, $Workspace, $BaseRef)
        if ($BaseRef -cne 'fixture-base') { throw 'Review continuation lost the comparison baseline.' }
        "fix-revision-$($reviewLoopFixture.Revision)"
    }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot)
        $reviewLoopFixture.Phases += $Phase
        $reviewLoopFixture.Rechecks += [pscustomobject]@{ revision = $reviewLoopFixture.Revision; findings = @($Task.recheckFindings) }
        if ($reviewLoopFixture.Revision -eq 0) { return [pscustomobject]@{ verdict = 'findings'; summary = 'Change needs a fix'; findings = @($reviewFinding) } }
        if ($reviewLoopFixture.Revision -eq 1 -and $Phase -eq 'Fresh') { return [pscustomobject]@{ verdict = 'findings'; summary = 'Full review needs a fix'; findings = @($fullFinding) } }
        [pscustomobject]@{ verdict = 'clean'; summary = 'Earlier issues rechecked and fixed'; findings = @() }
    }
    $roundWithChanges = Invoke-HarnessReview $paths -Scope 'Reviewer-only loop fixture'
    $reviewLoopFixture.Revision = 1
    $roundWithFullFindings = Invoke-HarnessReview $paths -Scope 'Reviewer-only loop fixture'
    $reviewLoopFixture.Revision = 2
    $clearRound = Invoke-HarnessReview $paths -Scope 'Reviewer-only loop fixture'
    if ($roundWithChanges.complete -or $roundWithFullFindings.complete -or -not $clearRound.complete -or $clearRound.findings.Count) { throw 'The review workflow completed before externally fixed Changes and Full findings were cleared.' }
    if (($reviewLoopFixture.Phases -join ',') -cne 'Review,Review,Fresh,Review,Fresh') { throw 'A fix did not resume from Changes before Full, or a reviewer attempted to develop code.' }
    if ($reviewLoopFixture.Rechecks[1].findings[0].message -cne $reviewFinding.message -or $reviewLoopFixture.Rechecks[3].findings[0].message -cne $fullFinding.message) { throw 'Resumed review lost an unresolved issue from the earlier Changes or Full pass.' }
    if (-not (Test-Path -LiteralPath $roundWithChanges.report) -or -not (Test-Path -LiteralPath $roundWithFullFindings.report)) { throw 'Review continuation replaced earlier findings reports.' }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot)
        if ($Phase -eq 'Develop') { return [pscustomobject]@{ outcome = 'ready'; summary = 'Fixture ready' } }
        [pscustomobject]@{ verdict = 'blocked'; summary = 'Insufficient fixture evidence'; findings = @() }
    }
    $blockedReview = Invoke-HarnessReview $paths
    if ($blockedReview.status -cne 'blocked' -or $blockedReview.passes -ne 1) { throw 'A blocked review was treated as a no-new-findings trigger.' }
    $acquisitionCheck = [pscustomobject]@{ Reads = 0; Workers = 0 }
    function Get-HarnessSnapshot {
        param($Paths, $Config, $Workspace, $BaseRef)
        $acquisitionCheck.Reads++
        "acquisition-$($acquisitionCheck.Reads)"
    }
    function Invoke-HarnessAgent { $acquisitionCheck.Workers++; throw 'A reviewer started on unstable acquisition inputs.' }
    Assert-HarnessFailure { Invoke-HarnessReview $paths } 'changed while acquiring checkout ownership'
    if ($acquisitionCheck.Workers) { throw 'Ownership acquisition started a reviewer before verifying stable inputs.' }
    $reviewSnapshotCheck = [pscustomobject]@{ Reads = 0; Workers = 0; Phases = @(); Snapshots = @() }
    function Get-HarnessSnapshot {
        param($Paths, $Config, $Workspace, $BaseRef)
        $reviewSnapshotCheck.Reads++
        if ($BaseRef -cne 'fixture-base') { throw 'The resolved baseline was not pinned for snapshot verification.' }
        if ($reviewSnapshotCheck.Workers -gt 0) { return 'changed-snapshot' }
        'initial-snapshot'
    }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot)
        $reviewSnapshotCheck.Workers++
        $reviewSnapshotCheck.Phases += $Phase
        $reviewSnapshotCheck.Snapshots += $Snapshot
        if ($reviewSnapshotCheck.Workers -eq 1) { return [pscustomobject]@{ verdict = 'findings'; summary = 'Outdated fixture finding'; findings = @($reviewFinding) } }
        [pscustomobject]@{ verdict = 'clean'; summary = 'Fixture claims clean'; findings = @() }
    }
    $changedReview = Invoke-HarnessReview $paths
    if ($changedReview.status -cne 'clean' -or $changedReview.restarts -ne 1 -or $changedReview.passes -ne 3 -or $changedReview.findings.Count) { throw 'A changed local review did not restart or carried stale findings forward.' }
    if (($reviewSnapshotCheck.Phases -join ',') -cne 'Review,Review,Fresh' -or ($reviewSnapshotCheck.Snapshots -join ',') -cne 'initial-snapshot,changed-snapshot,changed-snapshot') { throw 'Review did not restart both passes on the updated snapshot.' }
    if ([IO.File]::ReadAllText($changedReview.report) -notmatch 'Outdated fixture finding') { throw 'Restart discarded superseded review evidence instead of preserving it in the report.' }
    $reviewSnapshotCheck = [pscustomobject]@{ Workers = 0; Revision = 0; Phases = @(); Snapshots = @(); KeepChanging = $false }
    function Get-HarnessSnapshot {
        param($Paths, $Config, $Workspace, $BaseRef)
        if ($BaseRef -cne 'fixture-base') { throw 'A restarted review changed its comparison baseline.' }
        "snapshot-$($reviewSnapshotCheck.Revision)"
    }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot)
        $reviewSnapshotCheck.Workers++
        $reviewSnapshotCheck.Phases += $Phase
        $reviewSnapshotCheck.Snapshots += $Snapshot
        if ($Phase -eq 'Fresh' -and ($reviewSnapshotCheck.KeepChanging -or $reviewSnapshotCheck.Workers -eq 2)) {
            $reviewSnapshotCheck.Revision++
            return [pscustomobject]@{ verdict = 'findings'; summary = 'Superseded fresh finding'; findings = @($reviewFinding) }
        }
        [pscustomobject]@{ verdict = 'clean'; summary = 'Stable fixture review'; findings = @() }
    }
    $changedFreshReview = Invoke-HarnessReview $folderPaths -RepoRef $otherRepoReference.id
    if ($changedFreshReview.status -cne 'clean' -or $changedFreshReview.restarts -ne 1 -or $changedFreshReview.passes -ne 4 -or $changedFreshReview.findings.Count -or $changedFreshReview.repositoryRef -cne $otherRepoReference.id) { throw 'A changed Fresh pass did not restart in the selected repository without stale findings.' }
    if (($reviewSnapshotCheck.Phases -join ',') -cne 'Review,Fresh,Review,Fresh' -or ($reviewSnapshotCheck.Snapshots -join ',') -cne 'snapshot-0,snapshot-0,snapshot-1,snapshot-1') { throw 'Fresh-pass changes did not start a new independent review of the new snapshot.' }
    $reviewSnapshotCheck.Workers = 0
    $reviewSnapshotCheck.KeepChanging = $true
    $beforeReviewFailures = @((Read-HarnessState $paths).safety.targets | Where-Object target -EQ review)[0].consecutiveFailures
    $continuousReview = Invoke-HarnessReview $paths
    $continuousState = Read-HarnessState $paths
    $continuousRun = $continuousState.runs | Select-Object -Last 1
    if ($continuousReview.status -cne 'Partial' -or $continuousReview.restarts -ne 2 -or $continuousReview.passes -ne 6 -or $reviewSnapshotCheck.Workers -ne 6 -or $continuousReview.findings.Count -or $continuousReview.newFindingCount) { throw 'Continuously changing reviews were unbounded or reported stale findings as current.' }
    if ($continuousState.active -or $continuousRun.exitCode -ne '1' -or $continuousRun.review.restarts -ne 2 -or @($continuousState.safety.targets | Where-Object target -EQ review)[0].consecutiveFailures -ne $beforeReviewFailures) { throw 'Snapshot churn left an active run, counted as a worker failure, or lost restart evidence.' }
    $reviewSnapshotCheck = [pscustomobject]@{ Reads = 0; Workers = 0 }
    function Get-HarnessSnapshot {
        param($Paths, $Config, $Workspace, $BaseRef)
        $reviewSnapshotCheck.Reads++
        [ordered]@{ head = 'fixture-head'; base = 'fixture-base'; diff = "revision-$($reviewSnapshotCheck.Workers)"; untracked = @() } | ConvertTo-Json -Compress
    }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot)
        $reviewSnapshotCheck.Workers++
        [pscustomobject]@{ verdict = 'clean'; summary = 'Pinned PR fixture'; findings = @() }
    }
    $changedPrReview = Invoke-HarnessReview $paths -BaseRef fixture-base -Workspace $gitProject -ExpectedHead fixture-head -UntrustedInput
    if ($changedPrReview.status -cne 'Failed' -or $changedPrReview.restarts -ne 0 -or $reviewSnapshotCheck.Workers -ne 1) { throw 'Snapshot restart bypassed the pinned PR review contract.' }
    function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); 'stable-error-snapshot' }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot)
        $reviewSnapshotCheck.Workers++
        throw 'Fixture reviewer process failure'
    }
    $reviewSnapshotCheck.Workers = 0
    $workerFailure = Invoke-HarnessReview $paths
    if ($workerFailure.status -cne 'Failed' -or $workerFailure.restarts -ne 0 -or $reviewSnapshotCheck.Workers -ne 1) { throw 'Snapshot restart retried an actual reviewer failure.' }
    function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); '{"head":"fixture-head","base":"fixture-head","diff":"fixture change","untracked":[]}' }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot)
        if ($Phase -eq 'Develop') { return [pscustomobject]@{ outcome = 'ready'; summary = 'Fixture ready' } }
        [pscustomobject]@{ verdict = 'clean'; summary = 'Fixture clean'; findings = @() }
    }
    $externalReview = Invoke-HarnessReview $paths -Scope 'Verified PR fixture' -BaseRef fixture-base -Workspace $gitProject -ExpectedHead fixture-head -UntrustedInput
    $externalRun = (Read-HarnessState $paths).runs | Select-Object -Last 1
    if ($externalReview.status -cne 'clean' -or $externalRun.workspace -cne $gitProject) { throw 'Explicit PR review did not retain the selected workspace.' }
    # PR review never skips, even when a pull request changes only documentation.
    function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); '{"head":"fixture-head","base":"fixture-base","diff":"diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -1 +1 @@\n-old\n+new","untracked":[]}' }
    $docsPr = Invoke-HarnessReview $paths -Scope 'Documentation-only PR fixture' -BaseRef fixture-base -Workspace $gitProject -ExpectedHead fixture-head -UntrustedInput
    if ($docsPr.status -cne 'clean' -or $docsPr.changesSkipped) { throw "A pull request that changed only documentation skipped its Changes review: $($docsPr.status)" }
    function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); '{"head":"fixture-head","base":"fixture-head","diff":"fixture change","untracked":[]}' }
    $beforeHeadMismatch = @((Read-HarnessState $paths).runs).Count
    Assert-HarnessFailure { Invoke-HarnessReview $paths -BaseRef fixture-base -Workspace $gitProject -ExpectedHead wrong-head -UntrustedInput } 'does not match the verified PR head'
    if (@((Read-HarnessState $paths).runs).Count -ne $beforeHeadMismatch) { throw 'A mismatched PR head started a review.' }
    $failedTask = Add-HarnessTask -Paths $paths -Title 'Validation failure' -Description 'Fixture work' -Scope 'failure' -Acceptance 'Fails clearly' -Kind fix -Risk Low -AutoEligible
    function Invoke-HarnessProcess { param($Executable, $Arguments, $Directory, $MaxMinutes); [pscustomobject]@{ ExitCode = 9; Output = ''; Error = 'Fixture failure'; TimedOut = $false } }
    $failedRun = Invoke-HarnessCycle $paths
    $failedSaved = Get-HarnessTask (Read-HarnessState $paths) $failedTask.id
    $testFinding = @($failedSaved.reviewFindings)[0]
    if ($failedRun.status -cne 'NeedsDecision' -or $failedSaved.status -cne 'NeedsDecision' -or $failedSaved.phase -cne 'Develop' -or [int]$failedSaved.reviewRound -ne 1 -or $testFinding.source -cne 'test' -or $testFinding.test -cne 'flow:regression:local' -or $testFinding.message -notmatch 'exited 9' -or $testFinding.message -notmatch 'Fixture failure') { throw 'A failed test did not go back to the developer as a fix round, or a fix round without code changes did not stop.' }
    $config.runner.workspaceMode = 'worktree'
    Write-HarnessJson $paths.Config $config
    $interruptedTask = Add-HarnessTask -Paths $paths -Title 'Interrupted' -Description 'Fixture work' -Scope 'interrupt' -Acceptance 'Resume' -Risk Low -AutoEligible
    $urgentTask = Add-HarnessTask -Paths $paths -Title 'Urgent' -Description 'Fixture work' -Scope 'urgent' -Acceptance 'Run first' -Risk Low
    $preemption = [pscustomobject]@{ Requested = $false }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot)
        if ($Task.id -eq $interruptedTask.id -and $Phase -eq 'Develop' -and -not $preemption.Requested) {
            $null = Queue-HarnessTask $Paths $urgentTask.id 'now'
            $preemption.Requested = $true
        }
        if ($Phase -eq 'Develop') { return [pscustomobject]@{ outcome = 'ready'; summary = 'Ready' } }
        [pscustomobject]@{ verdict = 'clean'; summary = 'Clean'; findings = @() }
    }
    function Invoke-HarnessProcess { param($Executable, $Arguments, $Directory, $MaxMinutes); [pscustomobject]@{ ExitCode = 0; Output = 'Pass'; Error = ''; TimedOut = $false } }
    $paused = Invoke-HarnessCycle $paths
    if ($paused.status -cne 'Paused' -or (Select-HarnessTask (Read-HarnessState $paths)).id -cne $urgentTask.id) { throw 'Now did not checkpoint at a phase boundary.' }
    $urgentOutcome = Invoke-HarnessCycle $paths
    if ($urgentOutcome.taskId -cne $urgentTask.id -or (Select-HarnessTask (Read-HarnessState $paths)).id -cne $interruptedTask.id) { throw 'Interrupted work was not first after urgent work.' }
    $resumed = Invoke-HarnessCycle $paths
    if ($resumed.status -cne 'Completed' -or $resumed.taskId -cne $interruptedTask.id) { throw 'Paused task did not resume from its saved phase.' }
    $panelProfiles = @(
        [pscustomobject]@{ model = 'claude-opus-fixture-2'; efforts = @('high', 'max'); contexts = @('default', 'long_context') }
        [pscustomobject]@{ model = 'gpt-fixture-2'; efforts = @('xhigh', 'high'); contexts = @('default') }
        [pscustomobject]@{ model = 'gpt-fixture-1'; efforts = @('max'); contexts = @('long_context') }
    )
    $defaultPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config ([pscustomobject]@{ profiles = $panelProfiles }))
    if (($defaultPanel.reviewers.model -join ',') -cne 'gpt-fixture-2,claude-opus-fixture-2' -or ($defaultPanel.reviewers.effort -join ',') -cne 'xhigh,max' -or ($defaultPanel.reviewers.context -join ',') -cne 'default,long_context' -or -not $defaultPanel.parallel -or $defaultPanel.note) { throw 'The default panel did not pick the strongest GPT and Claude Opus profiles at their highest effort and context, in parallel.' }
    $restrictedPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config ([pscustomobject]@{ profiles = $panelProfiles; restrictions = [pscustomobject]@{ allowedModels = @('gpt-fixture-1', 'claude-opus-fixture-2', 'fixture-model') } }))
    if ($restrictedPanel.reviewers[0].model -cne 'gpt-fixture-1' -or $restrictedPanel.reviewers[0].effort -cne 'max') { throw 'Restrictions did not select the highest allowed GPT model.' }
    $gptOnlyPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config ([pscustomobject]@{ profiles = $panelProfiles; restrictions = [pscustomobject]@{ allowedModels = @('gpt-fixture-1', 'fixture-model') } }))
    if (@($gptOnlyPanel.reviewers).Count -ne 1 -or $gptOnlyPanel.reviewers[0].model -cne 'gpt-fixture-1' -or $gptOnlyPanel.parallel -or $gptOnlyPanel.note -notmatch 'Only one reviewer ran' -or $gptOnlyPanel.note -notmatch 'restrictions allow no Claude Opus model') { throw 'A single allowed family did not run alone with an explicit note.' }
    $unconfiguredPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config)
    if (@($unconfiguredPanel.reviewers).Count -ne 1 -or $unconfiguredPanel.reviewers[0].model -cne 'fixture-model' -or $unconfiguredPanel.note -notmatch 'no GPT model in the review list; no Claude Opus model in the review list') { throw 'An empty model list did not fall back to one labeled reviewer.' }
    $env:SKILLVAULT_REVIEW_MODELS = $bundledReviewModels
    try {
        $bundledList = Get-HarnessReviewModelList
        foreach ($family in $bundledList.families) {
            if (@($family.models).Count -eq 0 -or @($family.models | Select-Object -Unique).Count -ne @($family.models).Count) { throw "The bundled $($family.label) review list is empty or repeats a model." }
        }
        if ((@($bundledList.families.id) -join ',') -cne 'claude-opus,gpt') { throw 'The bundled review list lost a family, or Claude Opus no longer reviews first.' }
        $bundledTop = @($bundledList.families | ForEach-Object { $_.models[0] })
        $bundledPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config)
        if (($bundledPanel.reviewers.model -join ',') -cne ($bundledTop -join ',') -or ($bundledPanel.reviewers.effort -join ',') -cne 'max,max' -or ($bundledPanel.reviewers.context -join ',') -cne 'long_context,long_context' -or ($bundledPanel.reviewers.source -join ',') -cne 'default,default' -or -not $bundledPanel.parallel -or $bundledPanel.note) { throw 'Without profiles, the panel did not use the top bundled Claude Opus and GPT models at max effort and long context.' }
        # A session or project often runs on a weaker model; it must not replace the strongest listed reviewer.
        $weakRunnerConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $weakRunnerConfig.runner.model = 'gpt-5.6-sol'
        $weakRunnerConfig.runner | Add-Member -NotePropertyName reasoningEffort -NotePropertyValue 'high' -Force
        $weakRunnerPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $weakRunnerConfig)
        if (($weakRunnerPanel.reviewers.model -join ',') -cne ($bundledTop -join ',') -or ($weakRunnerPanel.reviewers.effort -join ',') -cne 'max,max' -or ($weakRunnerPanel.reviewers.source -join ',') -cne 'default,default') { throw 'A weaker runner or session model replaced the strongest listed GPT reviewer.' }
        $customRunnerConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $customRunnerConfig.runner.model = 'gpt-custom-runner'
        $customRunnerPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $customRunnerConfig ([pscustomobject]@{ restrictions = [pscustomobject]@{ allowedModels = @('gpt-custom-runner', 'claude-opus-5.5') } }))
        if (($customRunnerPanel.reviewers.model -join ',') -cne 'claude-opus-5.5,gpt-custom-runner') { throw 'When restrictions allow no listed GPT model, the allowed runner model did not review.' }
        $singleBundledConfig = $weakRunnerConfig | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $singleBundledConfig.runner.secondReviewer = $false
        $singleBundledPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $singleBundledConfig)
        if (@($singleBundledPanel.reviewers).Count -ne 1 -or $singleBundledPanel.reviewers[0].model -cne $bundledTop[0] -or $singleBundledPanel.reviewers[0].effort -cne 'max') { throw 'One reviewer did not use the newest Claude Opus model at max effort.' }
        # allowedModels is a fixed list: it narrows the default models, and a model that the default list does not have still counts.
        $listedGpt = ($bundledList.families | Where-Object id -CEQ 'gpt').models[-1]
        $narrowedPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config ([pscustomobject]@{ restrictions = [pscustomobject]@{ allowedModels = @('fixture-model', $listedGpt, 'claude-opus-unlisted') } }))
        $gptListing = $narrowedPanel.families | Where-Object family -CEQ 'gpt'
        if (($narrowedPanel.reviewers.model -join ',') -cne "claude-opus-unlisted,$listedGpt" -or @($gptListing.models | Where-Object allowed).model -cne $listedGpt -or @($gptListing.models).Count -ne @(($bundledList.families | Where-Object id -CEQ 'gpt').models).Count) { throw 'allowedModels did not narrow the bundled list or the listing lost excluded models.' }
        $profiledPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config ([pscustomobject]@{ profiles = $panelProfiles }))
        if (($profiledPanel.reviewers.model -join ',') -cne 'claude-opus-fixture-2,gpt-fixture-2' -or ($profiledPanel.reviewers.source -join ',') -cne 'profile,profile') { throw 'Supplied profiles did not take precedence over the bundled list.' }
    }
    finally { $env:SKILLVAULT_REVIEW_MODELS = $reviewModelsFixture }
    $modelTable = Join-Path $fixtureRoot 'model-table.yml'
    $savedModels = Join-Path $fixtureRoot 'saved-models/review-models.json'
    $savedModelTable = $env:SKILLVAULT_MODEL_TABLE
    try {
        $env:SKILLVAULT_MODEL_TABLE = $modelTable
        if ((Update-HarnessReviewModels $savedModels).status -cne 'Skipped' -or (Test-Path -LiteralPath $savedModels)) { throw 'A fixed fixture list did not skip the model update.' }
        Remove-Item Env:SKILLVAULT_REVIEW_MODELS
        $bundledFirst = @((Get-HarnessReviewModelList -SavedPath $savedModels).families | ForEach-Object { $_.models[0] }) -join ','
        $tableRows = @("Claude Opus 5.9|true", "'Claude Opus 5.10'|true", 'Claude Opus 6|false', 'Claude Opus 5.10 (fast mode) (preview)|true', 'Claude Sonnet 9|true', 'GPT-7 Luna|true', 'GPT-7 Sol|true', 'GPT-6.9 Astra|true', "'GPT-6.10 Astra'|true", 'GPT-9 mini|true')
        $writeTable = { param([string[]]$Rows) [IO.File]::WriteAllText($modelTable, "# comment`n`n" + (($Rows | ForEach-Object { $row = $_ -split '\|'; "- name: $($row[0])`n  dotcom: true`n  cli: $($row[1])`n  vscode: true`n" }) -join "`n")) }
        & $writeTable $tableRows
        $modelUpdate = Update-HarnessReviewModels $savedModels
        $dynamicList = Get-HarnessReviewModelList -SavedPath $savedModels
        if ($modelUpdate.status -cne 'Updated' -or ($modelUpdate.first -join ',') -cne 'claude-opus-5.10,gpt-6.10-astra') { throw "The model update did not save the newest models: $($modelUpdate | ConvertTo-Json -Compress)" }
        if (($dynamicList.families[0].models -join ',') -cne 'claude-opus-5.10,claude-opus-5.9') { throw 'Claude Opus models were not ranked by version, or a preview, unsupported, or foreign model was listed.' }
        if (($dynamicList.families[1].models -join ',') -cne 'gpt-6.10-astra,gpt-6.9-astra,gpt-7-sol,gpt-7-luna') { throw 'GPT models were not ranked with Astra first, then by version and tier.' }
        if ((Update-HarnessReviewModels $savedModels).status -cne 'Unchanged') { throw 'An update without new models was reported as a change.' }
        $savedText = [IO.File]::ReadAllText($savedModels)
        & $writeTable @($tableRows | Where-Object { $_ -notmatch 'Opus' })
        $failedUpdate = Update-HarnessReviewModels $savedModels
        if ($failedUpdate.status -cne 'Failed' -or $failedUpdate.reason -notmatch 'Claude Opus' -or [IO.File]::ReadAllText($savedModels) -cne $savedText) { throw 'A table without a family did not fail the update and keep the last list.' }
        Remove-Item -LiteralPath $modelTable
        if ((Update-HarnessReviewModels $savedModels).status -cne 'Failed' -or [IO.File]::ReadAllText($savedModels) -cne $savedText) { throw 'An unavailable table did not keep the last list.' }
        foreach ($ignored in @(($savedText -replace '"updated": "[^"]+"', '"updated": "2000-01-01"'), '{ damaged')) {
            [IO.File]::WriteAllText($savedModels, $ignored)
            if ((@((Get-HarnessReviewModelList -SavedPath $savedModels).families | ForEach-Object { $_.models[0] }) -join ',') -cne $bundledFirst) { throw 'A damaged or older saved list replaced the bundled list.' }
        }
    }
    finally { $env:SKILLVAULT_REVIEW_MODELS = $reviewModelsFixture; $env:SKILLVAULT_MODEL_TABLE = $savedModelTable }
    $observedRejections = @(
        [pscustomobject]@{ kind = 'model'; error = 'Error: Model "zz-not-a-model" from --model flag is not available.'; supported = '' }
        [pscustomobject]@{ kind = 'no-effort'; error = 'Error: Model "claude-haiku-4.5" does not support reasoning effort configuration (requested: "max").'; supported = '' }
        [pscustomobject]@{ kind = 'effort'; error = "Execution failed: Reasoning effort 'none' is not supported for model 'claude-opus-5'."; supported = '' }
        [pscustomobject]@{ kind = 'effort'; error = "Execution failed: 400 Unsupported value: 'none' is not supported with the 'gpt-6.1-sol' model. Supported values are: 'low', 'medium', 'high', 'xhigh', and 'max'. (Request ID: 44F5:FC8A5)"; supported = 'low,medium,high,xhigh,max' }
    )
    foreach ($observed in $observedRejections) {
        $rejection = Get-HarnessReviewerRejection ([pscustomobject]@{ ExitCode = 1; Output = ''; Error = $observed.error; TimedOut = $false; Stopped = $false })
        if ($rejection.kind -cne $observed.kind -or (@($rejection.supported) -join ',') -cne $observed.supported) { throw "A CLI rejection was misclassified: $($observed.error)" }
    }
    foreach ($notRejection in @(
        [pscustomobject]@{ ExitCode = 1; Output = ''; Error = 'Execution failed: network unreachable'; TimedOut = $false; Stopped = $false }
        [pscustomobject]@{ ExitCode = 124; Output = ''; Error = 'Error: Model "x" from --model flag is not available.'; TimedOut = $true; Stopped = $false }
        [pscustomobject]@{ ExitCode = 1; Output = '{"verdict":"clean"}'; Error = 'Error: Model "x" from --model flag is not available.'; TimedOut = $false; Stopped = $false }
    )) { if (Get-HarnessReviewerRejection $notRejection) { throw 'A real failure, timeout, or produced output was treated as a free rejection.' } }
    $sequentialPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config ([pscustomobject]@{ profiles = $panelProfiles; restrictions = [pscustomobject]@{ maxParallelReviewers = 1 } }))
    if (@($sequentialPanel.reviewers).Count -ne 2 -or $sequentialPanel.parallel) { throw 'maxParallelReviewers 1 did not run both reviewers one after the other.' }
    Assert-HarnessFailure { Assert-HarnessPolicyDefinition restrictions ([pscustomobject]@{ maxParallelReviewers = 1.5 }) } 'positive integer'
    $singleReviewerConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $singleReviewerConfig.runner.secondReviewer = $false
    $singlePanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $singleReviewerConfig ([pscustomobject]@{ profiles = $panelProfiles }))
    if (@($singlePanel.reviewers).Count -ne 1 -or $singlePanel.reviewers[0].model -cne 'gpt-fixture-2' -or $singlePanel.note -notmatch 'secondReviewer is false') { throw 'An explicit secondReviewer false did not keep one reviewer, the strongest allowed one.' }
    $legacyReviewerConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $legacyReviewerConfig.runner.PSObject.Properties.Remove('secondReviewer')
    $legacyReviewerConfig.runner | Add-Member -NotePropertyName criticalReview -NotePropertyValue $false -Force
    $legacyPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $legacyReviewerConfig ([pscustomobject]@{ profiles = $panelProfiles }))
    if (@($legacyPanel.reviewers).Count -ne 1) { throw 'A saved runner.criticalReview false no longer kept one reviewer.' }
    $prPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config ([pscustomobject]@{ profiles = $panelProfiles })) -RunnerProfile ([pscustomobject]@{ model = 'pr-model' })
    if (@($prPanel.reviewers).Count -ne 1 -or $prPanel.note) { throw 'PR review gained a second reviewer.' }
    $explicitOpusConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $explicitOpusConfig.runner.model = 'claude-opus-explicit'
    $mixedPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $explicitOpusConfig ([pscustomobject]@{ profiles = @($panelProfiles[1]) }))
    if (($mixedPanel.reviewers.model -join ',') -cne 'gpt-fixture-2,claude-opus-explicit') { throw 'A Claude Opus runner model did not review when the list had no Claude Opus model.' }
    $panelCalls = [System.Collections.Generic.List[object]]::new()
    $panelVerdicts = @{ 'gpt-fixture-2' = 'clean'; 'claude-opus-fixture-2' = 'findings' }
    function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); '{"head":"panel-head","base":"panel-head","diff":"panel change","untracked":[]}' }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot, $ReviewGuidance, $RunnerContext, $Reviewer)
        $panelCalls.Add([pscustomobject]@{ phase = $Phase; model = $Reviewer.model })
        if ($panelVerdicts[$Reviewer.model] -eq 'blocked') { return [pscustomobject]@{ verdict = 'blocked'; summary = 'Fixture coverage gap'; findings = @() } }
        if ($panelVerdicts[$Reviewer.model] -eq 'findings') { return [pscustomobject]@{ verdict = 'findings'; summary = "$($Reviewer.model) found a defect"; findings = @([pscustomobject]@{ file = 'panel.txt'; line = 4; severity = 'P2'; message = 'Panel fixture defect' }) } }
        [pscustomobject]@{ verdict = 'clean'; summary = "$($Reviewer.model) clean"; findings = @() }
    }
    $sequentialContext = [pscustomobject]@{ profiles = $panelProfiles; restrictions = [pscustomobject]@{ maxParallelReviewers = 1 } }
    $panelFindings = Invoke-HarnessReview $paths -Scope 'Panel fixture' -RunnerContext $sequentialContext
    if ($panelFindings.status -cne 'findings' -or $panelFindings.passes -ne 1 -or $panelFindings.sessions -ne 2 -or (($panelCalls | ForEach-Object { "$($_.phase):$($_.model)" }) -join ',') -cne 'Review:gpt-fixture-2,Review:claude-opus-fixture-2' -or $panelFindings.findings[0].reviewers[0] -cne 'claude-opus-fixture-2' -or $panelFindings.parallelReviewers) { throw 'Sequential panel reviewers did not both review the pass or lost which reviewer found the issue.' }
    if ([IO.File]::ReadAllText($panelFindings.report) -notmatch 'Reviewers: gpt-fixture-2 \(xhigh, default\) \+ claude-opus-fixture-2 \(max, long_context\)') { throw 'The review report did not name both reviewers and their settings.' }
    $panelVerdicts['claude-opus-fixture-2'] = 'clean'
    $panelCalls.Clear()
    $panelCallText = { ($panelCalls | ForEach-Object { "$($_.phase):$($_.model)" }) -join ',' }
    $panelClean = Invoke-HarnessReview $paths -Scope 'Panel fixture' -RunnerContext $sequentialContext
    if ($panelClean.status -cne 'clean' -or -not $panelClean.complete -or $panelClean.passes -ne 2 -or $panelClean.sessions -ne 3 -or (& $panelCallText) -cne 'Review:gpt-fixture-2,Review:claude-opus-fixture-2,Fresh:claude-opus-fixture-2' -or (@($panelClean.fullPassReviewers).model -join ',') -cne 'claude-opus-fixture-2') { throw "A clean round did not run both reviewers in the Changes pass and the Claude Opus reviewer alone in the Full pass: $(& $panelCallText)" }
    if ([IO.File]::ReadAllText($panelClean.report) -notmatch 'Full pass reviewers: claude-opus-fixture-2 \(max, long_context\)') { throw 'The review report did not name the Full pass reviewer.' }
    $panelCalls.Clear()
    $panelBoth = Invoke-HarnessReview $paths -Scope 'Panel fixture' -RunnerContext $sequentialContext -FullPanel
    if ($panelBoth.status -cne 'clean' -or $panelBoth.sessions -ne 4 -or (& $panelCallText) -cne 'Review:gpt-fixture-2,Review:claude-opus-fixture-2,Fresh:gpt-fixture-2,Fresh:claude-opus-fixture-2') { throw "A review that asked for both reviewers did not run them both in the Full pass: $(& $panelCallText)" }
    $fullPanelConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $fullPanelConfig.runner | Add-Member -NotePropertyName fullPanel -NotePropertyValue $true -Force
    if ((@((Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config $sequentialContext)).fullPass) -join ',') -cne 'claude-opus-fixture-2' -or (@((Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $fullPanelConfig $sequentialContext)).fullPass) -join ',') -cne 'gpt-fixture-2,claude-opus-fixture-2') { throw 'The panel view did not show which reviewers the Full pass runs.' }
    Assert-HarnessFailure { Assert-HarnessRunnerConfig ([pscustomobject]@{ runner = [pscustomobject]@{ command = 'copilot'; model = 'auto'; reasoningEffort = 'auto'; fullPanel = 'yes' } }) } 'runner.fullPanel must be true or false'
    Assert-HarnessFailure { Assert-HarnessRunnerConfig ([pscustomobject]@{ runner = [pscustomobject]@{ command = 'copilot'; model = 'auto'; reasoningEffort = 'auto'; fullPass = 'yes' } }) } 'runner.fullPass must be true or false'
    Write-HarnessJson $paths.Config $fullPanelConfig
    try {
        $panelCalls.Clear()
        $panelSaved = Invoke-HarnessReview $paths -Scope 'Panel fixture' -RunnerContext $sequentialContext
        if ($panelSaved.status -cne 'clean' -or $panelSaved.sessions -ne 4 -or (& $panelCallText) -cne 'Review:gpt-fixture-2,Review:claude-opus-fixture-2,Fresh:gpt-fixture-2,Fresh:claude-opus-fixture-2') { throw "runner.fullPanel did not run both reviewers in the Full pass: $(& $panelCallText)" }
    }
    finally { Write-HarnessJson $paths.Config $config }
    $panelVerdicts['claude-opus-fixture-2'] = 'blocked'
    $panelBlocked = Invoke-HarnessReview $paths -Scope 'Blocked panel fixture' -RunnerContext $sequentialContext
    if ($panelBlocked.status -cne 'blocked' -or $panelBlocked.complete) { throw 'One blocked reviewer did not block a pass that the other reviewer called clean.' }
    $originalGroup = ${function:Invoke-HarnessProcessGroup}
    $groupCalls = [System.Collections.Generic.List[object]]::new()
    try {
        function Invoke-HarnessProcessGroup {
            param([object[]]$Launches)
            $models = @(foreach ($launch in $Launches) { $launch.Arguments[[Array]::IndexOf($launch.Arguments, '--model') + 1] })
            $groupCalls.Add($models)
            @(foreach ($model in $models) {
                $output = switch ($panelVerdicts[$model]) {
                    'fail' { '' }
                    'findings' { '{"verdict":"findings","summary":"Parallel finding","findings":[{"file":"panel.txt","line":9,"severity":"P2","message":"Parallel fixture defect"}]}' }
                    default { '{"verdict":"clean","summary":"Parallel clean","findings":[]}' }
                }
                [pscustomobject]@{ ExitCode = $(if ($output) { 0 } else { 9 }); Output = $output; Error = $(if ($output) { '' } else { 'Fixture reviewer crash' }); TimedOut = $false; Stopped = $false }
            })
        }
        $parallelContext = [pscustomobject]@{ profiles = $panelProfiles }
        $panelVerdicts = @{ 'gpt-fixture-2' = 'clean'; 'claude-opus-fixture-2' = 'findings' }
        $parallelReview = Invoke-HarnessReview $paths -Scope 'Parallel panel fixture' -RunnerContext $parallelContext
        if ($parallelReview.status -cne 'findings' -or -not $parallelReview.parallelReviewers -or $groupCalls.Count -ne 1 -or ($groupCalls[0] -join ',') -cne 'gpt-fixture-2,claude-opus-fixture-2' -or $parallelReview.sessions -ne 2 -or $parallelReview.findings[0].message -cne 'Parallel fixture defect') { throw 'Parallel panel reviewers were not launched together and merged.' }
        $panelVerdicts['claude-opus-fixture-2'] = 'fail'
        $parallelFailure = Invoke-HarnessReview $paths -Scope 'Parallel failure fixture' -RunnerContext $parallelContext
        $failureReport = [IO.File]::ReadAllText($parallelFailure.report)
        if ($parallelFailure.status -cne 'Failed' -or $failureReport -notmatch 'Reviewer claude-opus-fixture-2 failed' -or $failureReport -notmatch 'Parallel clean') { throw 'A failed parallel reviewer did not fail the pass while keeping the other result as evidence.' }
        $panelVerdicts['claude-opus-fixture-2'] = 'clean'
        $panelCalls.Clear()
        $parallelRecovery = Invoke-HarnessReview $paths -Scope 'Parallel failure fixture' -RunnerContext $parallelContext
        if ($parallelRecovery.status -cne 'clean' -or $groupCalls.Count -ne 3 -or (& $panelCallText) -cne 'Fresh:claude-opus-fixture-2') { throw "A clean parallel round did not run the Changes pass as a reviewer group and the Claude Opus reviewer alone in the Full pass: $(& $panelCallText)" }
        $parallelBoth = Invoke-HarnessReview $paths -Scope 'Parallel failure fixture' -RunnerContext $parallelContext -FullPanel
        if ($parallelBoth.status -cne 'clean' -or $groupCalls.Count -ne 5 -or ($groupCalls[4] -join ',') -cne 'gpt-fixture-2,claude-opus-fixture-2') { throw 'Both reviewers in the Full pass did not run as a parallel group.' }
    }
    finally { Set-Item Function:Invoke-HarnessProcessGroup -Value $originalGroup }
    '{"families":[{"id":"gpt","label":"GPT","pattern":"gpt-*","models":["gpt-a","gpt-b"]},{"id":"claude-opus","label":"Claude Opus","pattern":"claude-opus-*","models":["claude-opus-a","claude-opus-b"]}]}' | Set-Content -LiteralPath $env:SKILLVAULT_REVIEW_MODELS -Encoding UTF8
    $fallback = [pscustomobject]@{ Calls = [System.Collections.Generic.List[string]]::new(); Unavailable = @('gpt-a'); EffortLimits = @{ 'claude-opus-a' = @('low', 'medium', 'high') }; Groups = [System.Collections.Generic.List[string]]::new() }
    $fallbackResponse = {
        param([string[]]$Arguments)
        $model = $Arguments[[Array]::IndexOf($Arguments, '--model') + 1]
        $effortIndex = [Array]::IndexOf($Arguments, '--reasoning-effort')
        $effort = if ($effortIndex -ge 0) { $Arguments[$effortIndex + 1] } else { 'auto' }
        $fallback.Calls.Add("${model}:$effort")
        if ($model -cin $fallback.Unavailable) { return [pscustomobject]@{ ExitCode = 1; Output = ''; Error = "Error: Model `"$model`" from --model flag is not available."; TimedOut = $false; Stopped = $false } }
        $limits = $fallback.EffortLimits[$model]
        if ($limits -and $effort -cnotin $limits) { return [pscustomobject]@{ ExitCode = 1; Output = ''; Error = "Execution failed: 400 Unsupported value: '$effort' is not supported with the '$model' model. Supported values are: $(@($limits | ForEach-Object { "'$_'" }) -join ', '). (Request ID: fixture)"; TimedOut = $false; Stopped = $false } }
        [pscustomobject]@{ ExitCode = 0; Output = '{"verdict":"clean","summary":"Fallback fixture clean","findings":[]}'; Error = ''; TimedOut = $false; Stopped = $false }
    }
    $savedPanelAgent = ${function:Invoke-HarnessAgent}
    $savedProcess = ${function:Invoke-HarnessProcess}
    $savedGroup = ${function:Invoke-HarnessProcessGroup}
    try {
        Set-Item Function:Invoke-HarnessAgent -Value $originalInvokeHarnessAgent
        function Invoke-HarnessProcess { param($Executable, $Arguments, $Directory, $MaxMinutes, $Paths, $Config, $Targets, $InheritPermissions, $InputText); & $fallbackResponse $Arguments }
        function Invoke-HarnessProcessGroup {
            param([object[]]$Launches)
            $fallback.Groups.Add(@(foreach ($launch in $Launches) { $launch.Arguments[[Array]::IndexOf($launch.Arguments, '--model') + 1] }) -join '+')
            @(foreach ($launch in $Launches) { & $fallbackResponse $launch.Arguments })
        }
        $oneAtATime = [pscustomobject]@{ restrictions = [pscustomobject]@{ maxParallelReviewers = 1 } }
        $steppedReview = Invoke-HarnessReview $paths -Scope 'Fallback fixture' -RunnerContext $oneAtATime
        $steppedReport = [IO.File]::ReadAllText($steppedReview.report)
        if ($steppedReview.status -cne 'clean' -or $steppedReview.sessions -ne 3 -or ($fallback.Calls -join ',') -cne 'gpt-a:max,claude-opus-a:max,gpt-b:max,claude-opus-a:high,claude-opus-a:high') { throw "A rejected model or effort was not skipped before review, or a later pass retried it: $($fallback.Calls -join ',')" }
        if ($steppedReport -notmatch 'gpt-a' -or $steppedReport -notmatch 'is not available' -or $steppedReport -notmatch 'Reviewers: gpt-b \(max, long_context\) \+ claude-opus-a \(high, long_context\)') { throw 'The review report did not record the skipped choices and the reviewers that ran.' }
        $fallback.Calls.Clear()
        $parallelStepped = Invoke-HarnessReview $paths -Scope 'Parallel fallback fixture'
        if ($parallelStepped.status -cne 'clean' -or ($fallback.Groups -join ',') -cne 'gpt-a+claude-opus-a,gpt-b+claude-opus-a' -or ($fallback.Calls -join ',') -cne 'gpt-a:max,claude-opus-a:max,gpt-b:max,claude-opus-a:high,claude-opus-a:high') { throw "Parallel reviewers did not relaunch only the rejected choice: $($fallback.Groups -join ',') / $($fallback.Calls -join ',')" }
        $fallback.Calls.Clear()
        $fallback.Unavailable = @('gpt-a', 'claude-opus-a', 'claude-opus-b')
        $droppedFamily = Invoke-HarnessReview $paths -Scope 'Dropped family fixture' -RunnerContext $oneAtATime
        if ($droppedFamily.status -cne 'clean' -or $droppedFamily.sessions -ne 2 -or $droppedFamily.reviewerNote -notmatch 'Only one reviewer ran \(gpt-b\): the CLI accepted no allowed Claude Opus model \(claude-opus-a, claude-opus-b\)' -or @($fallback.Calls | Where-Object { $_ -like 'claude-opus-*' }).Count -ne 2) { throw "An unavailable family was retried in later passes or not reported: $($droppedFamily.reviewerNote) / $($fallback.Calls -join ',')" }
        # When the Full pass runs first, its Claude Opus reviewer meets the rejection there; the GPT reviewer takes its place, not the runner's model.
        $fallback.Calls.Clear()
        $fallback.Unavailable = @('claude-opus-a', 'claude-opus-b')
        $changedSnapshot = ${function:Get-HarnessSnapshot}
        try {
            function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); '{"head":"panel-head","base":"panel-head","diff":"","untracked":[]}' }
            $standbyReview = Invoke-HarnessReview $paths -Scope 'Full pass standby fixture' -RunnerContext $oneAtATime
        }
        finally { Set-Item Function:Get-HarnessSnapshot -Value $changedSnapshot }
        if ($standbyReview.status -cne 'clean' -or $standbyReview.passes -ne 1 -or ($fallback.Calls -join ',') -cne 'claude-opus-a:max,claude-opus-b:max,gpt-a:max' -or (@($standbyReview.fullPassReviewers).model -join ',') -cne 'gpt-a' -or $standbyReview.fullPassNote -notmatch 'Only one reviewer ran \(gpt-a\): the CLI accepted no allowed Claude Opus model') { throw "When the CLI accepted no Claude Opus model, the Full pass did not fall back to the GPT reviewer: $($fallback.Calls -join ',') / $($standbyReview.fullPassNote)" }
        $fallback.Calls.Clear()
        $fallback.Unavailable = @('gpt-a', 'gpt-b', 'claude-opus-a', 'claude-opus-b')
        $runnerOnly = Invoke-HarnessReview $paths -Scope 'Runner fallback fixture' -RunnerContext $oneAtATime
        if ($runnerOnly.status -cne 'clean' -or (@($runnerOnly.reviewers).model -join ',') -cne 'fixture-model' -or @($fallback.Calls | Where-Object { $_ -like 'fixture-model:*' }).Count -ne 2) { throw 'When no listed model was available, the runner model did not review alone.' }
        $fallback.Calls.Clear()
        $fallback.Unavailable = @('fixture-model')
        $runnerOnlyContext = [pscustomobject]@{ restrictions = [pscustomobject]@{ allowedModels = @('fixture-model') } }
        $strictReview = Invoke-HarnessReview $paths -Scope 'Explicit runner fixture' -RunnerContext $runnerOnlyContext
        if ($strictReview.status -cne 'Failed' -or ($fallback.Calls -join ',') -cne 'fixture-model:high' -or [IO.File]::ReadAllText($strictReview.report) -notmatch 'was not started') { throw 'A runner reviewer the CLI rejected was replaced instead of failing.' }
        Write-HarnessJson $paths.Config $config
        $listedProfile = { [pscustomobject]@{ model = 'gpt-a'; effort = 'max'; context = 'long_context'; options = @([pscustomobject]@{ model = 'gpt-a'; efforts = @('max', 'high'); context = 'long_context' }, [pscustomobject]@{ model = 'claude-opus-b'; efforts = @('max'); context = 'long_context' }) } }
        $listedPanel = Get-HarnessReviewPanel (Resolve-HarnessRunnerConfig $config) -RunnerProfile (& $listedProfile)
        if (@($listedPanel.reviewers).Count -ne 1 -or -not $listedPanel.reviewers[0].fallback -or $listedPanel.primary -or $listedPanel.parallel) { throw 'A caller model list did not become one reviewer that can skip rejected models.' }
        $fallback.Calls.Clear()
        $fallback.Unavailable = @('gpt-a')
        $listedReview = Invoke-HarnessReview $paths -Scope 'Listed fallback fixture' -RunnerProfile (& $listedProfile)
        if ($listedReview.status -cne 'clean' -or ($fallback.Calls -join ',') -cne 'gpt-a:max,claude-opus-b:max,claude-opus-b:max' -or (@($listedReview.reviewers).model -join ',') -cne 'claude-opus-b' -or $listedReview.reviewerNote) { throw "A listed reviewer did not skip its unavailable first model once: $($fallback.Calls -join ',')" }
        $fallback.Calls.Clear()
        $fallback.Unavailable = @('gpt-a', 'claude-opus-b')
        $noneListed = Invoke-HarnessReview $paths -Scope 'Listed none available fixture' -RunnerProfile (& $listedProfile)
        $noneReport = [IO.File]::ReadAllText($noneListed.report)
        if ($noneListed.status -cne 'Failed' -or $noneListed.complete -or $noneReport -notmatch 'No reviewer could start' -or $noneReport -match '"verdict": "clean"' -or ($fallback.Calls -join ',') -cne 'gpt-a:max,claude-opus-b:max') { throw 'A review where no listed model could start was not reported as a failure.' }
        # One reviewer runs by default, the first family. The second one joins only when the request or a
        # setting asks for both, and it takes over when no model of the first one is usable (owner decision, 2026-12-27).
        '{"families":[{"id":"claude-opus","label":"Claude Opus","pattern":"claude-opus-*","models":["claude-opus-a","claude-opus-b"]},{"id":"gpt","label":"GPT","pattern":"gpt-*","models":["gpt-a"]}]}' | Set-Content -LiteralPath $env:SKILLVAULT_REVIEW_MODELS -Encoding UTF8
        $fallback.EffortLimits = @{}
        $defaultReviewConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $defaultReviewConfig.runner.PSObject.Properties.Remove('fullPass')
        $defaultReviewConfig.runner.secondReviewer = $null
        $ranModels = { @($fallback.Calls | ForEach-Object { ($_ -split ':')[0] }) -join '+' }
        foreach ($case in @(
                @{ name = 'default'; calls = 'claude-opus-a'; note = 'the default; both run when asked' }
                @{ name = 'both reviewers'; options = @{ SecondReviewer = $true }; calls = 'claude-opus-a+gpt-a'; note = '^$' }
                @{ name = 'full pass'; options = @{ FullPass = $true }; calls = 'claude-opus-a+claude-opus-a'; note = 'the default' }
                @{ name = 'both on full'; options = @{ FullPanel = $true }; calls = 'claude-opus-a+gpt-a+claude-opus-a+gpt-a'; note = '^$' }
                @{ name = 'project with both'; runner = @{ secondReviewer = $true }; calls = 'claude-opus-a+gpt-a'; note = '^$' }
                @{ name = 'project with both on full'; runner = @{ fullPanel = $true }; calls = 'claude-opus-a+gpt-a'; note = '^$' }
                @{ name = 'project with one'; runner = @{ secondReviewer = $false }; options = @{ SecondReviewer = $true }; calls = 'claude-opus-a'; note = 'secondReviewer is false' }
                @{ name = 'unavailable Claude Opus'; unavailable = @('claude-opus-a', 'claude-opus-b'); calls = 'claude-opus-a+claude-opus-b+gpt-a'; note = 'accepted no allowed Claude Opus model' }
                @{ name = 'excluded Claude Opus'; allowed = @('gpt-a', 'fixture-model'); calls = 'gpt-a'; note = 'restrictions allow no Claude Opus model' })) {
            $caseConfig = $defaultReviewConfig | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            if ($case.runner) { foreach ($key in $case.runner.Keys) { $caseConfig.runner | Add-Member -NotePropertyName $key -NotePropertyValue $case.runner[$key] -Force } }
            Write-HarnessJson $paths.Config $caseConfig
            $fallback.Calls.Clear()
            $fallback.Unavailable = @($case.unavailable | Where-Object { $_ })
            $options = if ($case.options) { $case.options } else { @{} }
            if ($case.allowed) { $options.RunnerContext = [pscustomobject]@{ restrictions = [pscustomobject]@{ allowedModels = $case.allowed } } }
            $caseReview = Invoke-HarnessReview $paths -Scope "Reviewers fixture: $($case.name)" @options
            if ($caseReview.status -cne 'clean' -or (& $ranModels) -cne $case.calls -or $caseReview.reviewerNote -notmatch $case.note) { throw "The '$($case.name)' review ran the wrong reviewers: $(& $ranModels) / $($caseReview.reviewerNote)" }
        }
        # A second reviewer that a request adds has not read the code yet, so a documentation round is not skipped for it.
        Write-HarnessJson $paths.Config $defaultReviewConfig
        $fallback.Unavailable = @()
        $changedSnapshot = ${function:Get-HarnessSnapshot}
        try {
            Set-Item Function:Get-HarnessSnapshot -Value $skipSnapshot
            $skipFiles.Clear()
            $skipFiles['src/app.ps1'] = 'one'
            $readers = @(foreach ($round in @(@{ docs = 'one' }, @{ docs = 'two' }, @{ docs = 'two'; both = $true }, @{ docs = 'three'; both = $true })) {
                    $skipFiles['README.md'] = $round.docs
                    $fallback.Calls.Clear()
                    $roundReview = Invoke-HarnessReview $paths -Scope 'Second reader fixture' -SecondReviewer:([bool]$round.both)
                    "$($roundReview.status) $(& $ranModels)".Trim()
                }) -join ', '
        }
        finally { Set-Item Function:Get-HarnessSnapshot -Value $changedSnapshot }
        if ($readers -cne 'clean claude-opus-a, Skipped, clean claude-opus-a+gpt-a, Skipped') { throw "A request for both reviewers was skipped before the second one read the code, or was not skipped after that: $readers" }
    }
    finally {
        Write-HarnessJson $paths.Config $config
        Set-Item Function:Invoke-HarnessAgent -Value $savedPanelAgent
        Set-Item Function:Invoke-HarnessProcess -Value $savedProcess
        Set-Item Function:Invoke-HarnessProcessGroup -Value $savedGroup
        '{"families":[{"id":"gpt","label":"GPT","pattern":"gpt-*","models":[]},{"id":"claude-opus","label":"Claude Opus","pattern":"claude-opus-*","models":[]}]}' | Set-Content -LiteralPath $env:SKILLVAULT_REVIEW_MODELS -Encoding UTF8
    }
    $loopFixture = [pscustomobject]@{ Revision = 0; Mode = 'progress'; Calls = [System.Collections.Generic.List[object]]::new() }
    $outsideFinding = [pscustomobject]@{ file = 'unrelated.txt'; line = 8; severity = 'P3'; message = 'Pre-existing unrelated defect'; outsideTaskScope = $true }
    function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); [ordered]@{ head = 'loop-head'; base = 'loop-head'; diff = "loop-revision-$($loopFixture.Revision)"; untracked = @() } | ConvertTo-Json -Compress }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot, $ReviewGuidance, $RunnerContext, $Reviewer)
        $round = [int]$Task.reviewRound
        $loopFixture.Calls.Add([pscustomobject]@{ phase = $Phase; round = $round; model = $Reviewer.model; recheck = @($Task.recheckFindings | Where-Object { $null -ne $_ }).Count })
        if ($Phase -eq 'Develop') {
            if ($loopFixture.Mode -ne 'idle-fix' -or $round -eq 0) { $loopFixture.Revision++ }
            return [pscustomobject]@{ outcome = 'ready'; summary = 'Loop fixture ready' }
        }
        if ($loopFixture.Mode -eq 'clean') { return [pscustomobject]@{ verdict = 'clean'; summary = 'Loop fixture clean'; findings = @() } }
        if ($Phase -eq 'Fresh') { return [pscustomobject]@{ verdict = 'findings'; summary = 'Only an unrelated issue'; findings = @($outsideFinding) } }
        if ($round -eq 0 -or $loopFixture.Mode -eq 'stall') { return [pscustomobject]@{ verdict = 'findings'; summary = 'Change needs a fix'; findings = @([pscustomobject]@{ file = 'fixture.txt'; line = 3 + $round; severity = 'P2'; message = 'Loop fixture defect' }) } }
        [pscustomobject]@{ verdict = 'clean'; summary = 'Fix verified'; findings = @() }
    }
    $loopPhases = { ($loopFixture.Calls | ForEach-Object { $_.phase }) -join ',' }
    $loopTask = Add-HarnessTask -Paths $paths -Title 'Review loop' -Description 'Fix review findings automatically' -Scope 'loop.txt' -Acceptance 'Changes and Full reviews are clean for the task' -Kind fix -Risk Low
    $null = Queue-HarnessTask $paths $loopTask.id 'now'
    $loopOutcome = Invoke-HarnessCycle $paths
    $loopSaved = Get-HarnessTask (Read-HarnessState $paths) $loopTask.id
    if ($loopOutcome.status -cne 'Completed' -or (& $loopPhases) -cne 'Develop,Review,Develop,Review,Fresh') { throw 'Review findings did not loop back to development before the Full pass.' }
    if ($loopFixture.Calls[3].recheck -ne 1 -or $loopSaved.reviewRound -ne 1 -or @($loopSaved.reviewFindings).Count -ne 0) { throw 'The fix round lost its findings or the next Changes review did not recheck them.' }
    if (@($loopOutcome.followUpProposals).Count -ne 1 -or $loopOutcome.followUpProposals[0].message -cne $outsideFinding.message -or @($loopSaved.followUpProposals).Count -ne 1 -or [IO.File]::ReadAllText($loopOutcome.report) -notmatch 'Follow-up proposals') { throw 'A Full-pass finding outside the task scope blocked completion or was not recorded as a follow-up proposal.' }
    if (@((Read-HarnessState $paths).tasks | Where-Object { $_.title -ceq $outsideFinding.message -or $_.description -ceq $outsideFinding.message }).Count) { throw 'A follow-up proposal created a task without acceptance.' }
    $loopFixture.Mode = 'stall'
    $loopFixture.Calls.Clear()
    $stallTask = Add-HarnessTask -Paths $paths -Title 'Stalled loop' -Description 'Fix nothing' -Scope 'stall.txt' -Acceptance 'Stop when fixes stall' -Kind fix -Risk Low
    $null = Queue-HarnessTask $paths $stallTask.id 'now'
    $stallOutcome = Invoke-HarnessCycle $paths
    $stallSaved = Get-HarnessTask (Read-HarnessState $paths) $stallTask.id
    if ($stallOutcome.status -cne 'NeedsDecision' -or (& $loopPhases) -cne 'Develop,Review,Develop,Review' -or $stallSaved.phase -cne 'Develop' -or @($stallSaved.reviewFindings).Count -ne 1 -or [IO.File]::ReadAllText($stallOutcome.report) -notmatch 'still reported') { throw 'A fix round that resolved nothing did not stop for a decision.' }
    $loopFixture.Mode = 'idle-fix'
    $loopFixture.Calls.Clear()
    $idleFixTask = Add-HarnessTask -Paths $paths -Title 'Idle fix' -Description 'Claim a fix without editing' -Scope 'idle.txt' -Acceptance 'Stop without code changes' -Kind fix -Risk Low
    $null = Queue-HarnessTask $paths $idleFixTask.id 'now'
    $idleFixOutcome = Invoke-HarnessCycle $paths
    if ($idleFixOutcome.status -cne 'NeedsDecision' -or (& $loopPhases) -cne 'Develop,Review,Develop' -or [IO.File]::ReadAllText($idleFixOutcome.report) -notmatch 'without changing code') { throw 'A fix round without code changes repeated review instead of stopping.' }
    $loopFixture.Mode = 'progress'
    $loopFixture.Calls.Clear()
    $scheduledConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $scheduledConfig.testing.environments[0].allowScheduled = $true
    Write-HarnessJson $paths.Config $scheduledConfig
    try {
        $scheduledTask = Add-HarnessTask -Paths $paths -Title 'Scheduled loop' -Description 'One round per tick' -Scope 'scheduled.txt' -Acceptance 'Resume the fix next tick' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $scheduledTask.id 'now'
        $firstTick = Invoke-HarnessCycle $paths -Scheduled
        $tickState = Read-HarnessState $paths
        if ($firstTick.status -cne 'Paused' -or $firstTick.checkpoint -cne 'ReviewRound' -or @($tickState.resumeQueue)[0] -cne $scheduledTask.id -or (Get-HarnessTask $tickState $scheduledTask.id).phase -cne 'Develop' -or (& $loopPhases) -cne 'Develop,Review') { throw 'A scheduled tick ran more than one review round or lost the pending fix.' }
        $secondTick = Invoke-HarnessCycle $paths -Scheduled
        if ($secondTick.status -cne 'Completed' -or $secondTick.taskId -cne $scheduledTask.id -or (& $loopPhases) -cne 'Develop,Review,Develop,Review,Fresh') { throw 'The next scheduled tick did not resume the fix round first.' }
    }
    finally { Write-HarnessJson $paths.Config $config }
    $loopFixture.Mode = 'clean'
    $loopFixture.Calls.Clear()
    $legacyTask = Add-HarnessTask -Paths $paths -Title 'Saved critical pass' -Description 'Resume a pre-panel task' -Scope 'legacy.txt' -Acceptance 'Resume at the Changes review' -Kind fix -Risk Low
    $legacySnapshot = Get-HarnessSnapshot $paths $config $fixtureRoot
    $null = Update-HarnessState $paths { param($saved); $legacy = Get-HarnessTask $saved $legacyTask.id; $legacy.phase = 'Critical'; $legacy.snapshot = $legacySnapshot }
    $null = Queue-HarnessTask $paths $legacyTask.id 'now'
    $legacyOutcome = Invoke-HarnessCycle $paths -RunnerContext $sequentialContext
    $legacyRuns = @((Read-HarnessState $paths).runs | Where-Object taskId -CEQ $legacyTask.id)
    if ($legacyOutcome.status -cne 'Completed' -or (($loopFixture.Calls | ForEach-Object { "$($_.phase):$($_.model)" }) -join ',') -cne 'Review:gpt-fixture-2,Review:claude-opus-fixture-2,Fresh:claude-opus-fixture-2' -or ($legacyRuns.phase -join ',') -cne 'Review,Fresh' -or $legacyRuns[0].model -cne 'gpt-fixture-2 + claude-opus-fixture-2' -or $legacyRuns[1].model -cne 'claude-opus-fixture-2') { throw 'A saved Critical task did not resume at a two-reviewer Changes review followed by the Claude Opus Full pass.' }
    # A development request for both reviewers is saved on its task, so the Full pass of a later pickup still runs both.
    $loopFixture.Calls.Clear()
    $bothTask = Add-HarnessTask -Paths $paths -Title 'Both Full pass reviewers' -Description 'Ask for both reviewers in the Full pass' -Scope 'both.txt' -Acceptance 'The Full pass runs both reviewers' -Kind fix -Risk Low
    $null = Update-HarnessState $paths { param($saved); $both = Get-HarnessTask $saved $bothTask.id; $both.phase = 'Fresh'; $both.snapshot = $legacySnapshot }
    $null = Queue-HarnessTask $paths $bothTask.id 'now' -FullPanel
    $null = Queue-HarnessTask $paths $bothTask.id 'now'
    if ((Get-HarnessTask (Read-HarnessState $paths) $bothTask.id).fullPanel -ne $true) { throw 'Queuing a task without deciding its Full pass reviewers dropped the saved request.' }
    $bothOutcome = Invoke-HarnessCycle $paths -RunnerContext $sequentialContext
    $bothRuns = @((Read-HarnessState $paths).runs | Where-Object taskId -CEQ $bothTask.id)
    if ($bothOutcome.status -cne 'Completed' -or (($loopFixture.Calls | ForEach-Object { "$($_.phase):$($_.model)" }) -join ',') -cne 'Fresh:gpt-fixture-2,Fresh:claude-opus-fixture-2' -or $bothRuns[-1].model -cne 'gpt-fixture-2 + claude-opus-fixture-2') { throw 'A task that asked for both reviewers did not run them both in its Full pass.' }
    # By default one reviewer runs the Changes pass, and a clean pass completes the task. A request saved on the task
    # turns the Full pass on, and a task left waiting at the Full pass after it was turned off completes without a reviewer.
    $offConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $offConfig.runner.PSObject.Properties.Remove('fullPass')
    $offConfig.runner.secondReviewer = $null
    Write-HarnessJson $paths.Config $offConfig
    try {
        $loopFixture.Calls.Clear()
        $offTask = Add-HarnessTask -Paths $paths -Title 'Default review' -Description 'Complete on the Changes pass' -Scope 'off.txt' -Acceptance 'The Changes review is clean' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $offTask.id 'now'
        $offOutcome = Invoke-HarnessCycle $paths -RunnerContext $sequentialContext
        $offRuns = @((Read-HarnessState $paths).runs | Where-Object taskId -CEQ $offTask.id)
        if ($offOutcome.status -cne 'Completed' -or (& $loopPhases) -cne 'Develop,Review' -or $offRuns[-1].model -cne 'gpt-fixture-2' -or ($offRuns.phase -join ',') -cne 'Develop,Validate') { throw "A default development review did not run exactly one reviewer, or ran the Full pass: $(& $loopPhases)" }
        $loopFixture.Calls.Clear()
        $fullTask = Add-HarnessTask -Paths $paths -Title 'Full pass task' -Description 'Ask for the Full pass' -Scope 'full.txt' -Acceptance 'The Full pass runs' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $fullTask.id 'next' -FullPass
        $null = Queue-HarnessTask $paths $fullTask.id 'now'
        if ((Get-HarnessTask (Read-HarnessState $paths) $fullTask.id).fullPass -ne $true) { throw 'Queuing a task without deciding its Full pass dropped the saved request.' }
        $fullOutcome = Invoke-HarnessCycle $paths
        if ($fullOutcome.status -cne 'Completed' -or (& $loopPhases) -cne 'Develop,Review,Fresh') { throw "A task that asked for the Full pass did not run it: $(& $loopPhases)" }
        $clearTask = Add-HarnessTask -Paths $paths -Title 'Cleared Full pass' -Description 'A later request without it' -Scope 'clear.txt' -Acceptance 'The default applies' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $clearTask.id 'next' -FullPass
        $null = Queue-HarnessTask $paths $clearTask.id 'next' -FullPass:$false
        if ((Get-HarnessTask (Read-HarnessState $paths) $clearTask.id).PSObject.Properties.Match('fullPass').Count) { throw 'A later development request without the Full pass kept the earlier request.' }
        $loopFixture.Calls.Clear()
        $waitingTask = Add-HarnessTask -Paths $paths -Title 'Waiting at the Full pass' -Description 'Reached the Full pass before it was turned off' -Scope 'waiting.txt' -Acceptance 'Complete without the Full pass' -Kind fix -Risk Low
        $waitingSnapshot = Get-HarnessSnapshot $paths $offConfig $fixtureRoot
        $null = Update-HarnessState $paths { param($saved); $waiting = Get-HarnessTask $saved $waitingTask.id; $waiting.phase = 'Fresh'; $waiting.snapshot = $waitingSnapshot }
        $null = Queue-HarnessTask $paths $waitingTask.id 'now'
        $waitingOutcome = Invoke-HarnessCycle $paths
        if ($waitingOutcome.status -cne 'Completed' -or $loopFixture.Calls.Count -ne 0) { throw 'A task waiting at the Full pass after it was turned off started a reviewer.' }
        # "both reviewers" is saved on the task. When only one reviewer read the task's code, the task goes back to its
        # Changes review, and that round is not skipped; when both read it, the task continues where it was.
        foreach ($case in @(@{ request = @{ SecondReviewer = $true }; calls = 'Develop:,Review:gpt-fixture-2,Review:claude-opus-fixture-2' }, @{ request = @{ FullPanel = $true }; calls = 'Develop:,Review:gpt-fixture-2,Review:claude-opus-fixture-2,Fresh:gpt-fixture-2,Fresh:claude-opus-fixture-2' })) {
            $request = $case.request
            $pairTask = Add-HarnessTask -Paths $paths -Title "Ask for $($request.Keys)" -Description 'Ask for both reviewers' -Scope 'pair.txt' -Acceptance 'Both reviewers are clean' -Kind fix -Risk Low
            $null = Queue-HarnessTask $paths $pairTask.id 'now' @request
            $loopFixture.Calls.Clear()
            $pairOutcome = Invoke-HarnessCycle $paths -RunnerContext $sequentialContext
            $ran = ($loopFixture.Calls | ForEach-Object { "$($_.phase):$($_.model)" }) -join ','
            if ($pairOutcome.status -cne 'Completed' -or $ran -cne $case.calls) { throw "A task that asked for '$($request.Keys)' ran the wrong reviewers: $ran" }
        }
        foreach ($case in @(@{ read = 'gpt-fixture-2 + claude-opus-fixture-2'; calls = '' }, @{ read = 'gpt-fixture-2'; calls = 'Review:gpt-fixture-2,Review:claude-opus-fixture-2' })) {
            $readTask = Add-HarnessTask -Paths $paths -Title "Read by $($case.read)" -Description 'Ask for both reviewers later' -Scope 'read.txt' -Acceptance 'Both reviewers are clean' -Kind fix -Risk Low
            $readSnapshot = Get-HarnessSnapshot $paths $offConfig $fixtureRoot
            $null = Update-HarnessState $paths {
                param($saved)
                $read = Get-HarnessTask $saved $readTask.id
                $read.phase = 'Fresh'
                $read.snapshot = $readSnapshot
                $saved.runs = @($saved.runs) + @([pscustomobject][ordered]@{ id = "read-$($readTask.id)"; taskId = $readTask.id; phase = 'Validate'; status = 'Running'; startedAt = [datetimeoffset]::UtcNow.ToString('o'); finishedAt = [datetimeoffset]::UtcNow.ToString('o'); model = $case.read; effort = 'max'; repositoryRef = ''; repositoryRoot = ''; workspace = $fixtureRoot; report = ''; exitCode = '0' })
            }
            $null = Queue-HarnessTask $paths $readTask.id 'now' -SecondReviewer
            $asked = Get-HarnessTask (Read-HarnessState $paths) $readTask.id
            $loopFixture.Calls.Clear()
            $readOutcome = Invoke-HarnessCycle $paths -RunnerContext $sequentialContext
            $ran = ($loopFixture.Calls | ForEach-Object { "$($_.phase):$($_.model)" }) -join ','
            if ($readOutcome.taskId -cne $readTask.id -or $readOutcome.status -cne 'Completed' -or $ran -cne $case.calls -or ($asked.reviewPending -eq $true) -ne [bool]$case.calls) { throw "After a review by $($case.read), a request for both reviewers ran: $ran" }
        }
    }
    finally { Write-HarnessJson $paths.Config $config }
    # A development round that changed only documentation or configuration runs its tests without a reviewer,
    # unless an open finding is in a file it didn't change or the task asks to review anyway.
    $savedLoopSnapshot = ${function:Get-HarnessSnapshot}
    $savedLoopAgent = ${function:Invoke-HarnessAgent}
    $docsLoop = [pscustomobject]@{ Files = [ordered]@{}; Edits = @(); Calls = [System.Collections.Generic.List[string]]::new(); Findings = @(); Repeat = $false; Reviews = 0; Block = @(); Watch = $false; SeenBase = '' }
    function Get-HarnessSnapshot {
        param($Paths, $Config, $Workspace, $BaseRef)
        $chunks = foreach ($path in @($docsLoop.Files.Keys)) { "diff --git a/$path b/$path`n--- a/$path`n+++ b/$path`n@@ -1 +1 @@`n-old`n+$($docsLoop.Files[$path])" }
        [ordered]@{ head = 'docs-loop'; base = 'docs-loop'; diff = (@($chunks) -join "`n"); untracked = @() } | ConvertTo-Json -Compress
    }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase)
        $docsLoop.Calls.Add($Phase)
        # A listed call is blocked, as when a worker can't finish.
        $blocked = $docsLoop.Block -contains $docsLoop.Calls.Count
        if ($Phase -eq 'Develop') {
            if ($docsLoop.Watch) { $docsLoop.SeenBase = [string](Get-HarnessTask (Read-HarnessState $Paths) $Task.id).reviewBase }
            $round = [int]$Task.reviewRound
            foreach ($path in ($docsLoop.Edits[[Math]::Min($round, $docsLoop.Edits.Count - 1)] -split ',')) { $docsLoop.Files[$path] = "$($Task.id) round $round" }
            return [pscustomobject]@{ outcome = $(if ($blocked) { 'blocked' } else { 'ready' }); summary = 'Docs loop ready' }
        }
        if ($blocked) { return [pscustomobject]@{ verdict = 'blocked'; summary = 'Docs loop blocked'; findings = @() } }
        $docsLoop.Reviews++
        $found = if ($docsLoop.Reviews -eq 1 -or $docsLoop.Repeat) { @($docsLoop.Findings) } else { @() }
        [pscustomobject]@{ verdict = $(if ($found.Count) { 'findings' } else { 'clean' }); summary = 'Docs loop review'; findings = $found }
    }
    $runDocsLoop = {
        param([string]$Title, [string[]]$Edits, [object[]]$Findings = @(), [switch]$Repeat, [switch]$ReviewAnyway)
        $docsLoop.Calls.Clear(); $docsLoop.Edits = $Edits; $docsLoop.Findings = $Findings; $docsLoop.Repeat = [bool]$Repeat; $docsLoop.Reviews = 0; $docsLoop.Block = @()
        $docsTask = Add-HarnessTask -Paths $paths -Title $Title -Description 'Skipped rounds fixture' -Scope 'docs.txt' -Acceptance 'Tests pass' -Kind fix -Risk Low
        if ($ReviewAnyway) { $null = Queue-HarnessTask $paths $docsTask.id 'next' -ReviewAnyway }
        $null = Queue-HarnessTask $paths $docsTask.id 'now'
        $docsOutcome = Invoke-HarnessCycle $paths
        [pscustomobject]@{ outcome = $docsOutcome; calls = $docsLoop.Calls -join ','; runs = @((Read-HarnessState $paths).runs | Where-Object taskId -CEQ $docsTask.id); task = Get-HarnessTask (Read-HarnessState $paths) $docsTask.id }
    }
    Write-HarnessJson $paths.Config $offConfig
    try {
        $docsFirst = & $runDocsLoop 'Documentation round' @('README.md,config/app.json')
        $skippedRun = @($docsFirst.runs | Where-Object phase -EQ 'Validate')[0]
        if ($docsFirst.outcome.status -cne 'Completed' -or $docsFirst.calls -cne 'Develop' -or $skippedRun.model -or [IO.File]::ReadAllText($skippedRun.report) -notmatch 'Changes review: skipped; this round changed only documentation or configuration: config/app\.json, README\.md') { throw "A documentation and configuration round started a reviewer: $($docsFirst.calls)" }
        if ((& $runDocsLoop 'Code round' @('src/app.ps1,README.md')).calls -cne 'Develop,Review') { throw 'A round that changed code skipped its review.' }
        $anywayLoop = & $runDocsLoop 'Review anyway' @('README.md') -ReviewAnyway
        if ($anywayLoop.calls -cne 'Develop,Review' -or $anywayLoop.task.reviewAnyway -ne $true) { throw '"review anyway" saved on a task did not keep its Changes review.' }
        $readmeFix = & $runDocsLoop 'Documentation fix' @('src/app.ps1,README.md', 'README.md') @([pscustomobject]@{ file = 'README.md'; line = 1; severity = 'P2'; message = 'Stale guide' })
        if ($readmeFix.outcome.status -cne 'Completed' -or $readmeFix.calls -cne 'Develop,Review,Develop') { throw "A documentation fix to a documentation finding was reviewed again: $($readmeFix.calls)" }
        $codeLeft = & $runDocsLoop 'Code finding left open' @('src/app.ps1,README.md', 'README.md') @([pscustomobject]@{ file = 'src/app.ps1'; line = 1; severity = 'P1'; message = 'Code defect' }) -Repeat
        if ($codeLeft.outcome.status -cne 'NeedsDecision' -or $codeLeft.calls -cne 'Develop,Review,Develop,Review') { throw "A documentation-only fix round skipped the review of an open code finding: $($codeLeft.calls)" }
        # A retry after a blocked review or blocked development still counts the code changed before it.
        $retryRound = {
            param([string]$Title, [string]$FirstEdits, [string]$RetryEdits, [int]$BlockedCall)
            $docsLoop.Calls.Clear(); $docsLoop.Edits = @($FirstEdits); $docsLoop.Findings = @(); $docsLoop.Repeat = $false; $docsLoop.Reviews = 0; $docsLoop.Block = @($BlockedCall)
            $retryTask = Add-HarnessTask -Paths $paths -Title $Title -Description 'Skipped rounds fixture' -Scope 'docs.txt' -Acceptance 'Tests pass' -Kind fix -Risk Low
            $null = Queue-HarnessTask $paths $retryTask.id 'now'
            $first = Invoke-HarnessCycle $paths
            $docsLoop.Edits = @($RetryEdits)
            $docsLoop.Files['README.md'] = "$($retryTask.id) edited before the retry"
            $null = Queue-HarnessTask $paths $retryTask.id 'now'
            [pscustomobject]@{ first = $first.status; retry = (Invoke-HarnessCycle $paths).status; calls = $docsLoop.Calls -join ',' }
        }
        $reviewRetry = & $retryRound 'Blocked review retry' 'src/app.ps1' 'src/app.ps1' 2
        if ($reviewRetry.first -cne 'Blocked' -or $reviewRetry.retry -cne 'Completed' -or $reviewRetry.calls -cne 'Develop,Review,Review') { throw "A retry after a blocked review skipped the code its round changed: $($reviewRetry | ConvertTo-Json -Compress)" }
        $developRetry = & $retryRound 'Blocked development retry' 'src/app.ps1' 'README.md' 1
        if ($developRetry.first -cne 'Blocked' -or $developRetry.retry -cne 'Completed' -or $developRetry.calls -cne 'Develop,Develop,Review') { throw "A retry after blocked development skipped the code it changed first: $($developRetry | ConvertTo-Json -Compress)" }
        # The first development run saves where it started before its worker runs, so an interrupted run's code still
        # counts; a task saved before this version has no start point and is reviewed until a review completes.
        $docsLoop.Watch = $true
        $startPoint = & $runDocsLoop 'Start point' @('README.md')
        $docsLoop.Watch = $false
        if (-not $docsLoop.SeenBase -or $docsLoop.SeenBase.Contains("$($startPoint.task.id) round 0") -or $startPoint.calls -cne 'Develop') { throw 'The first development run did not save where it started before its worker ran.' }
        $legacy = Add-HarnessTask -Paths $paths -Title 'Saved before reviewBase' -Description 'Skipped rounds fixture' -Scope 'docs.txt' -Acceptance 'Tests pass' -Kind fix -Risk Low
        $docsLoop.Files['src/app.ps1'] = "$($legacy.id) unreviewed code"
        $legacySnapshot = Get-HarnessSnapshot $paths $offConfig $fixtureRoot
        $null = Update-HarnessState $paths { param($state) (Get-HarnessTask $state $legacy.id).snapshot = $legacySnapshot }
        $docsLoop.Calls.Clear(); $docsLoop.Edits = @('README.md'); $docsLoop.Findings = @(); $docsLoop.Repeat = $false; $docsLoop.Reviews = 0; $docsLoop.Block = @()
        $null = Queue-HarnessTask $paths $legacy.id 'now'
        $legacyOutcome = Invoke-HarnessCycle $paths
        if ($legacyOutcome.status -cne 'Completed' -or ($docsLoop.Calls -join ',') -cne 'Develop,Review') { throw "A task saved before reviewBase existed skipped its review: $($docsLoop.Calls -join ',')" }
        # A review that ends blocked keeps the next round reviewed, even after "review anyway" is cleared.
        $docsLoop.Calls.Clear(); $docsLoop.Edits = @('README.md'); $docsLoop.Findings = @([pscustomobject]@{ file = 'README.md'; line = 1; severity = 'P2'; message = 'Stale guide' }); $docsLoop.Repeat = $false; $docsLoop.Reviews = 0; $docsLoop.Block = @(4)
        $pendingTask = Add-HarnessTask -Paths $paths -Title 'Blocked review with review anyway' -Description 'Skipped rounds fixture' -Scope 'docs.txt' -Acceptance 'Tests pass' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $pendingTask.id 'now' -ReviewAnyway
        $pendingFirst = Invoke-HarnessCycle $paths
        $null = Queue-HarnessTask $paths $pendingTask.id 'now' -ReviewAnyway:$false
        $pendingRetry = Invoke-HarnessCycle $paths
        if ($pendingFirst.status -cne 'Blocked' -or $pendingRetry.status -cne 'Completed' -or ($docsLoop.Calls -join ',') -cne 'Develop,Review,Develop,Review,Review') { throw "A round after a blocked review was skipped: $($docsLoop.Calls -join ',')" }
    }
    finally { Write-HarnessJson $paths.Config $config }
    $docsFull = & $runDocsLoop 'Documentation round with the Full pass' @('README.md')
    if ($docsFull.outcome.status -cne 'Completed' -or $docsFull.calls -cne 'Develop,Fresh') { throw "A skipped Changes review did not lead to the turned-on Full pass: $($docsFull.calls)" }
    # A Full pass that ends blocked keeps the next round reviewed, even after the task is updated and the Full pass is off.
    $docsLoop.Calls.Clear(); $docsLoop.Edits = @('src/app.ps1'); $docsLoop.Findings = @(); $docsLoop.Repeat = $false; $docsLoop.Reviews = 0; $docsLoop.Block = @(3)
    $freshTask = Add-HarnessTask -Paths $paths -Title 'Blocked Full pass' -Description 'Skipped rounds fixture' -Scope 'docs.txt' -Acceptance 'Tests pass' -Kind fix -Risk Low
    $null = Queue-HarnessTask $paths $freshTask.id 'now'
    $freshFirst = Invoke-HarnessCycle $paths
    $null = Update-HarnessTask $paths $freshTask.id @{ Description = 'Retry without the Full pass' }
    $docsLoop.Edits = @('README.md')
    Write-HarnessJson $paths.Config $offConfig
    try {
        $null = Queue-HarnessTask $paths $freshTask.id 'now'
        $freshRetry = Invoke-HarnessCycle $paths
    }
    finally { Write-HarnessJson $paths.Config $config }
    if ($freshFirst.status -cne 'Blocked' -or $freshRetry.status -cne 'Completed' -or ($docsLoop.Calls -join ',') -cne 'Develop,Review,Fresh,Develop,Review') { throw "A round after a blocked Full pass was skipped: $($docsLoop.Calls -join ',')" }
    Set-Item Function:Get-HarnessSnapshot -Value $savedLoopSnapshot
    Set-Item Function:Invoke-HarnessAgent -Value $savedLoopAgent
    # Real tests: a failed test is a fix round, the same failure after a fix stops, afterReview runs on the reviewed
    # code, scheduled runs keep the environment rule, and background tests run while the first review reads the code.
    $savedSnapshotFunction = ${function:Get-HarnessSnapshot}
    $savedAgentFunction = ${function:Invoke-HarnessAgent}
    $savedProcessFunction = ${function:Invoke-HarnessProcess}
    $testLoop = [pscustomobject]@{ Revision = 0; Fail = @{}; Calls = [System.Collections.Generic.List[string]]::new(); Overlap = ''; FixOutcome = 'ready'; ReviewVerdict = 'clean' }
    function Get-HarnessSnapshot { param($Paths, $Config, $Workspace, $BaseRef); [ordered]@{ head = 'test-loop'; base = 'test-loop'; diff = "test-loop-revision-$($testLoop.Revision)"; untracked = @() } | ConvertTo-Json -Compress }
    function Invoke-HarnessAgent {
        param($Paths, $Config, $Task, $Workspace, $Phase, $Snapshot, $ReviewGuidance, $RunnerContext, $Reviewer)
        $testLoop.Calls.Add($Phase)
        if ($Phase -eq 'Develop') {
            if ([int]$Task.reviewRound -gt 0 -and $testLoop.FixOutcome -cne 'ready') { return [pscustomobject]@{ outcome = $testLoop.FixOutcome; summary = 'The test failure needs a person' } }
            $testLoop.Revision++
            return [pscustomobject]@{ outcome = 'ready'; summary = 'Test loop ready' }
        }
        if ($Phase -eq 'Review' -and $testLoop.ReviewVerdict -ceq 'blocked') { return [pscustomobject]@{ verdict = 'blocked'; summary = 'The reviewer lacks access'; findings = @() } }
        if ($Phase -eq 'Review' -and $testLoop.Overlap) {
            [IO.File]::WriteAllText((Join-Path $testLoop.Overlap 'review-started'), 'review')
            $deadline = [DateTime]::UtcNow.AddSeconds(30)
            while (-not (Test-Path -LiteralPath (Join-Path $testLoop.Overlap 'test-started')) -and [DateTime]::UtcNow -lt $deadline) { Start-Sleep -Milliseconds 100 }
            if (-not (Test-Path -LiteralPath (Join-Path $testLoop.Overlap 'test-started'))) { return [pscustomobject]@{ verdict = 'findings'; summary = 'No tests ran during review'; findings = @([pscustomobject]@{ file = 'overlap.txt'; line = 1; severity = 'P1'; message = 'The tests did not start while the review ran' }) } }
        }
        [pscustomobject]@{ verdict = 'clean'; summary = 'Test loop clean'; findings = @() }
    }
    function Invoke-HarnessProcess {
        param($Executable, $Arguments, $Directory, $MaxMinutes, $EnvironmentVariables, $Paths, $Config, $Targets, $InputText, $InheritPermissions)
        $name = [string]@($Arguments)[-1]
        $testLoop.Calls.Add("test:$name")
        if ($testLoop.Fail.ContainsKey($name) -and $testLoop.Fail[$name] -gt 0) {
            $testLoop.Fail[$name] = $testLoop.Fail[$name] - 1
            return [pscustomobject]@{ ExitCode = 3; Output = "Assertion failed in $name"; Error = ''; TimedOut = $false; Stopped = $false }
        }
        [pscustomobject]@{ ExitCode = 0; Output = "$name passed"; Error = ''; TimedOut = $false; Stopped = $false }
    }
    $testLoopConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $testLoopConfig.runner.validationCommands = @()
    $testLoopConfig.testing = [pscustomobject]@{
        environments = @(
            [pscustomobject]@{ name = 'local'; workingDirectory = '.'; variables = @{}; requiredVariables = @(); allowScheduled = $true }
            [pscustomobject]@{ name = 'shared'; workingDirectory = '.'; variables = @{}; requiredVariables = @(); allowScheduled = $false }
        )
        flows = @(
            [pscustomobject]@{ name = 'unit'; method = 'Unit tests'; defaultEnvironment = 'local'; maxMinutes = 1; effects = 'local'; steps = @([pscustomobject]@{ name = 'unit'; executable = 'pwsh'; arguments = @('unit') }) }
            [pscustomobject]@{ name = 'ppe-smoke'; method = 'Shared smoke test'; defaultEnvironment = 'local'; maxMinutes = 1; effects = 'external'; steps = @([pscustomobject]@{ name = 'smoke'; executable = 'pwsh'; arguments = @('smoke') }) }
        )
        afterDev = @([pscustomobject]@{ flow = 'unit'; environment = 'local' })
        afterReview = @([pscustomobject]@{ flow = 'ppe-smoke'; environment = 'local' })
        unitTests = 'broad'
    }
    Write-HarnessJson $paths.Config $testLoopConfig
    try {
        $testLoop.Fail = @{ unit = 1 }
        $fixTask = Add-HarnessTask -Paths $paths -Title 'Test failure fix' -Description 'Fix what the tests report' -Scope 'tests.txt' -Acceptance 'Declared tests pass' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $fixTask.id 'now'
        $fixOutcome = Invoke-HarnessCycle $paths
        $fixSaved = Get-HarnessTask (Read-HarnessState $paths) $fixTask.id
        $fixRuns = @((Read-HarnessState $paths).runs | Where-Object taskId -CEQ $fixTask.id)
        if ($fixOutcome.status -cne 'Completed' -or ($testLoop.Calls -join ',') -cne 'Develop,test:unit,Review,Develop,test:unit,Review,Fresh,test:smoke' -or ($fixRuns.phase -join ',') -cne 'Develop,Validate,Develop,Validate,Fresh,AfterReview') { throw "A failed test did not return to the developer, or the after-review test did not run once on the reviewed code: $($testLoop.Calls -join ',') / $($fixRuns.phase -join ',')" }
        if ((@($fixSaved.testsRun) -join ',') -cne 'flow unit (local),flow ppe-smoke (local)' -or [IO.File]::ReadAllText($fixOutcome.report) -notmatch 'Tests run: flow unit \(local\); flow ppe-smoke \(local\)' -or [IO.File]::ReadAllText($fixRuns[1].report) -notmatch 'Assertion failed in unit') { throw 'The task or its reports did not record which tests ran and how they failed.' }
        # Without the Full pass, the after-review test runs once right after the clean Changes pass.
        $testLoop.Calls.Clear()
        $offTestConfig = $testLoopConfig | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $offTestConfig.runner.PSObject.Properties.Remove('fullPass')
        Write-HarnessJson $paths.Config $offTestConfig
        $offTestTask = Add-HarnessTask -Paths $paths -Title 'After-review test without the Full pass' -Description 'Test after the Changes pass' -Scope 'off-tests.txt' -Acceptance 'Declared tests pass' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $offTestTask.id 'now'
        $offTestOutcome = Invoke-HarnessCycle $paths
        $offTestRuns = @((Read-HarnessState $paths).runs | Where-Object taskId -CEQ $offTestTask.id)
        Write-HarnessJson $paths.Config $testLoopConfig
        if ($offTestOutcome.status -cne 'Completed' -or ($testLoop.Calls -join ',') -cne 'Develop,test:unit,Review,test:smoke' -or ($offTestRuns.phase -join ',') -cne 'Develop,Validate,AfterReview') { throw "Without the Full pass, the after-review test did not run once after the clean Changes pass: $($testLoop.Calls -join ',') / $($offTestRuns.phase -join ',')" }
        $testLoop.Calls.Clear()
        $testLoop.Fail = @{ unit = 2 }
        $repeatTask = Add-HarnessTask -Paths $paths -Title 'Repeated test failure' -Description 'The fix leaves the test failing' -Scope 'repeat.txt' -Acceptance 'Stop for a decision' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $repeatTask.id 'now'
        $repeatOutcome = Invoke-HarnessCycle $paths
        $repeatSaved = Get-HarnessTask (Read-HarnessState $paths) $repeatTask.id
        if ($repeatOutcome.status -cne 'NeedsDecision' -or ($testLoop.Calls -join ',') -cne 'Develop,test:unit,Review,Develop,test:unit,Review' -or $repeatSaved.phase -cne 'Develop' -or [IO.File]::ReadAllText($repeatOutcome.report) -notmatch 'same test still fails') { throw 'The same test failing right after a fix round did not stop for a decision.' }
        $developPrompt = [string](New-HarnessAgentLaunch -Paths $paths -Config $testLoopConfig -Task $repeatSaved -Workspace $fixtureRoot -Phase Develop -Snapshot 'prompt-snapshot').Process.InputText
        $reviewPrompt = [string](New-HarnessAgentLaunch -Paths $paths -Config $testLoopConfig -Task $repeatSaved -Workspace $fixtureRoot -Phase Review -Snapshot 'prompt-snapshot').Process.InputText
        if ($developPrompt -notmatch 'Unit tests: cover new and changed behavior' -or $developPrompt -notmatch 'Findings with source "test"' -or $developPrompt -notmatch 'never weaken, skip, or delete a test' -or $developPrompt -notmatch 'while the first review runs: unit \(local\)' -or $developPrompt -notmatch 'after a clean review: ppe-smoke \(local\)' -or $reviewPrompt -notmatch 'Report missing unit-test coverage') { throw 'The broad unit-test level, the planned tests, or the failed-test instructions did not reach the prompts.' }
        $blockingConfig = $testLoopConfig | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $blockingConfig.testing.PSObject.Properties.Remove('unitTests')
        $blockingDevelop = [string](New-HarnessAgentLaunch -Paths $paths -Config $blockingConfig -Task $repeatSaved -Workspace $fixtureRoot -Phase Develop -Snapshot 'prompt-snapshot').Process.InputText
        $blockingReview = [string](New-HarnessAgentLaunch -Paths $paths -Config $blockingConfig -Task $repeatSaved -Workspace $fixtureRoot -Phase Fresh -Snapshot 'prompt-snapshot').Process.InputText
        if ($blockingDevelop -notmatch 'only where they protect the defect being fixed' -or $blockingDevelop -match 'cover new and changed behavior' -or $blockingReview -notmatch 'only when it leaves the defect being fixed') { throw 'The default blocking unit-test level did not reach the developer and reviewers.' }
        $blockingConfig.testing | Add-Member -NotePropertyName unitTests -NotePropertyValue 'critical' -Force
        if ((Get-HarnessUnitTestLevel $blockingConfig) -cne 'blocking') { throw 'A saved critical unit-test level was not read as blocking.' }
        $blockingConfig.testing.PSObject.Properties.Remove('unitTests')
        # /hn-dev broad raises one task's reviews and unit tests; the project setting stays blocking.
        $broadDevTask = $repeatSaved | Select-Object *
        $broadDevTask | Add-Member -NotePropertyName reviewLevel -NotePropertyValue 'broad' -Force
        $broadDevelop = [string](New-HarnessAgentLaunch -Paths $paths -Config $blockingConfig -Task $broadDevTask -Workspace $fixtureRoot -Phase Develop -Snapshot 'prompt-snapshot').Process.InputText
        $broadDevReview = [string](New-HarnessAgentLaunch -Paths $paths -Config $blockingConfig -Task $broadDevTask -Workspace $fixtureRoot -Phase Review -Snapshot 'prompt-snapshot').Process.InputText
        if ($broadDevelop -notmatch 'Unit tests: cover new and changed behavior' -or $broadDevReview -notmatch 'Review level broad: find every issue' -or $broadDevReview -notmatch 'Report missing unit-test coverage') { throw 'A broad development task did not raise its review and unit-test levels.' }
        $levelTask = Add-HarnessTask -Paths $paths -Title 'Broad level' -Description 'Queued broad work keeps its level' -Scope 'level.txt' -Acceptance 'Runs at broad' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $levelTask.id 'next' -ReviewLevel broad
        if ((Get-HarnessTask (Read-HarnessState $paths) $levelTask.id).reviewLevel -cne 'broad') { throw 'Queued broad work lost its review level.' }
        $null = Queue-HarnessTask $paths $levelTask.id 'next' -ReviewLevel blocking
        if ((Get-HarnessTask (Read-HarnessState $paths) $levelTask.id).PSObject.Properties.Match('reviewLevel').Count) { throw 'A plain development request did not return the task to blocking.' }
        $null = Update-HarnessState $paths { param($saved); $saved.nextQueue = @($saved.nextQueue | Where-Object { $_ -cne $levelTask.id }); (Get-HarnessTask $saved $levelTask.id).status = 'Cancelled' }
        $testLoop.Calls.Clear()
        $testLoop.Fail = @{ smoke = 2 }
        $smokeTask = Add-HarnessTask -Paths $paths -Title 'After-review failure' -Description 'The shared smoke test keeps failing' -Scope 'smoke.txt' -Acceptance 'Stop for a decision' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $smokeTask.id 'now'
        $smokeOutcome = Invoke-HarnessCycle $paths
        $smokeRuns = @((Read-HarnessState $paths).runs | Where-Object taskId -CEQ $smokeTask.id)
        if ($smokeOutcome.status -cne 'NeedsDecision' -or ($testLoop.Calls -join ',') -cne 'Develop,test:unit,Review,Fresh,test:smoke,Develop,test:unit,Review,Fresh,test:smoke' -or ($smokeRuns.phase -join ',') -cne 'Develop,Validate,Fresh,AfterReview,Develop,Validate,Fresh,AfterReview' -or [IO.File]::ReadAllText($smokeOutcome.report) -notmatch 'same test still fails') { throw "An after-review failure did not go back through the tests and both reviews, or a repeat failure did not stop: $($testLoop.Calls -join ',')" }
        $testLoop.Calls.Clear()
        $testLoop.Fail = @{ unit = 1 }
        $testLoop.ReviewVerdict = 'blocked'
        $blockedReviewTask = Add-HarnessTask -Paths $paths -Title 'Blocked review with failing tests' -Description 'Retry must test again' -Scope 'blocked.txt' -Acceptance 'Tests pass before completion' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $blockedReviewTask.id 'now'
        $blockedReview = Invoke-HarnessCycle $paths
        if ($blockedReview.status -cne 'Blocked' -or (Get-HarnessTask (Read-HarnessState $paths) $blockedReviewTask.id).phase -cne 'Validate' -or ($testLoop.Calls -join ',') -cne 'Develop,test:unit,Review') { throw 'A blocked review did not keep the task at its tests.' }
        $testLoop.ReviewVerdict = 'clean'
        $null = Queue-HarnessTask $paths $blockedReviewTask.id 'now'
        $blockedRetry = Invoke-HarnessCycle $paths
        if ($blockedRetry.status -cne 'Completed' -or ($testLoop.Calls -join ',') -cne 'Develop,test:unit,Review,test:unit,Review,Fresh,test:smoke') { throw 'The retry after a blocked review skipped the failing tests.' }
        $testLoop.Calls.Clear()
        $testLoop.Fail = @{}
        $sharedConfig = $testLoopConfig | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $sharedConfig.testing.afterReview = @([pscustomobject]@{ flow = 'ppe-smoke'; environment = 'shared' })
        Write-HarnessJson $paths.Config $sharedConfig
        $sharedTask = Add-HarnessTask -Paths $paths -Title 'Unattended shared test' -Description 'Wait for an attended run' -Scope 'shared.txt' -Acceptance 'Shared test runs attended' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $sharedTask.id 'now'
        $scheduledShared = Invoke-HarnessCycle $paths -Scheduled
        $sharedSaved = Get-HarnessTask (Read-HarnessState $paths) $sharedTask.id
        if ($scheduledShared.status -cne 'Blocked' -or $sharedSaved.phase -cne 'AfterReview' -or ($testLoop.Calls -join ',') -cne 'Develop,test:unit,Review,Fresh' -or [IO.File]::ReadAllText($scheduledShared.report) -notmatch 'not approved for environment shared') { throw 'A scheduled run used an environment that does not allow scheduled runs.' }
        $testLoop.Revision++
        $null = Queue-HarnessTask $paths $sharedTask.id 'now'
        $changedShared = Invoke-HarnessCycle $paths
        if ($changedShared.status -cne 'Failed' -or (Get-HarnessTask (Read-HarnessState $paths) $sharedTask.id).phase -cne 'Validate' -or ($testLoop.Calls -join ',') -cne 'Develop,test:unit,Review,Fresh') { throw 'Code changed after the review reached the after-review tests without being tested and reviewed again.' }
        $null = Queue-HarnessTask $paths $sharedTask.id 'now'
        $attendedShared = Invoke-HarnessCycle $paths
        if ($attendedShared.status -cne 'Completed' -or ($testLoop.Calls -join ',') -cne 'Develop,test:unit,Review,Fresh,test:unit,Review,Fresh,test:smoke') { throw 'An attended run did not test and review the changed code before the after-review test.' }
        $testLoop.Calls.Clear()
        $externalDevConfig = $testLoopConfig | ConvertTo-Json -Depth 20 | ConvertFrom-Json
        $externalDevConfig.testing.afterDev = @([pscustomobject]@{ flow = 'unit'; environment = 'local' }, [pscustomobject]@{ flow = 'ppe-smoke'; environment = 'local' })
        $externalDevConfig.testing.afterReview = @()
        Write-HarnessJson $paths.Config $externalDevConfig
        $externalDevTask = Add-HarnessTask -Paths $paths -Title 'External afterDev flow' -Description 'Runs before review with a warning' -Scope 'external.txt' -Acceptance 'The run notes the external flow' -Kind fix -Risk Low
        $null = Queue-HarnessTask $paths $externalDevTask.id 'now'
        $externalDevOutcome = Invoke-HarnessCycle $paths
        $externalDevRun = @((Read-HarnessState $paths).runs | Where-Object { $_.taskId -ceq $externalDevTask.id -and $_.phase -ceq 'Validate' })[0]
        if ($externalDevOutcome.status -cne 'Completed' -or ($testLoop.Calls -join ',') -cne 'Develop,test:unit,test:smoke,Review,Fresh' -or (Get-HarnessTask (Read-HarnessState $paths) $externalDevTask.id).testsNote -cne 'External flows ran before review was clean: ppe-smoke.' -or [IO.File]::ReadAllText($externalDevRun.report) -notmatch 'Tests note: External flows ran before review was clean: ppe-smoke') { throw "An external afterDev flow did not run before review with a note in the task and report: $($testLoop.Calls -join ',')" }
        Remove-Item Env:SKILLVAULT_INLINE_VALIDATION
        try {
            $overlapRoot = Join-Path $fixtureRoot 'overlap'
            New-Item -ItemType Directory -Path $overlapRoot -Force | Out-Null
            $testLoop.Overlap = $overlapRoot
            $testLoop.Calls.Clear()
            $overlapConfig = $testLoopConfig | ConvertTo-Json -Depth 20 | ConvertFrom-Json
            $overlapConfig.testing.afterReview = @()
            $overlapConfig.testing.flows[0].steps[0].arguments = @('-NoProfile', '-NonInteractive', '-Command', "Set-Content -LiteralPath '$overlapRoot\test-started' -Value test; `$deadline = [DateTime]::UtcNow.AddSeconds(30); while (-not (Test-Path -LiteralPath '$overlapRoot\review-started') -and [DateTime]::UtcNow -lt `$deadline) { Start-Sleep -Milliseconds 100 }; if (Test-Path -LiteralPath '$overlapRoot\review-started') { [Console]::Write('overlap seen'); exit 0 }; [Console]::Write('review never started'); exit 5")
            Write-HarnessJson $paths.Config $overlapConfig
            $overlapTask = Add-HarnessTask -Paths $paths -Title 'Background tests' -Description 'Tests and review together' -Scope 'overlap.txt' -Acceptance 'Both run at once' -Kind fix -Risk Low
            $null = Queue-HarnessTask $paths $overlapTask.id 'now'
            $overlapOutcome = Invoke-HarnessCycle $paths
            $overlapRun = @((Read-HarnessState $paths).runs | Where-Object { $_.taskId -ceq $overlapTask.id -and $_.phase -ceq 'Validate' })[0]
            if ($overlapOutcome.status -cne 'Completed' -or ($testLoop.Calls -join ',') -cne 'Develop,Review,Fresh' -or [IO.File]::ReadAllText($overlapRun.report) -notmatch 'overlap seen') { throw "The declared tests did not run while the first review read the code: $($overlapOutcome.status) $($testLoop.Calls -join ',')" }
            $testLoop.Overlap = ''
            $testLoop.Calls.Clear()
            $testLoop.FixOutcome = 'needs-decision'
            $overlapConfig.testing.flows[0].steps[0].arguments = @('-NoProfile', '-NonInteractive', '-Command', "[Console]::Write('background boom'); exit 4")
            Write-HarnessJson $paths.Config $overlapConfig
            $backgroundTask = Add-HarnessTask -Paths $paths -Title 'Background failure' -Description 'A background test fails' -Scope 'background.txt' -Acceptance 'The developer sees the failure' -Kind fix -Risk Low
            $null = Queue-HarnessTask $paths $backgroundTask.id 'now'
            $backgroundOutcome = Invoke-HarnessCycle $paths
            $backgroundSaved = Get-HarnessTask (Read-HarnessState $paths) $backgroundTask.id
            $unitTarget = @((Get-HarnessSafetyState (Read-HarnessState $paths)).targets | Where-Object target -CEQ 'test:unit:local')[0]
            if ($backgroundOutcome.status -cne 'NeedsDecision' -or ($testLoop.Calls -join ',') -cne 'Develop,Review,Develop' -or @($backgroundSaved.reviewFindings)[0].message -notmatch 'background boom' -or $unitTarget.lastOutcome -cne 'Failure') { throw 'A background test failure did not reach the developer, or its policy outcome was not saved.' }
        }
        finally {
            $env:SKILLVAULT_INLINE_VALIDATION = '1'
            $testLoop.FixOutcome = 'ready'
        }
    }
    finally {
        Write-HarnessJson $paths.Config $config
        Set-Item Function:Get-HarnessSnapshot -Value $savedSnapshotFunction
        Set-Item Function:Invoke-HarnessAgent -Value $savedAgentFunction
        Set-Item Function:Invoke-HarnessProcess -Value $savedProcessFunction
    }
    $timerPath = Join-Path $PSScriptRoot '..\skills\planning\harness-schedule\scripts\harness-project-timer.ps1'
    $timerState = [pscustomobject]@{ Tasks = @(); Calls = (New-Object 'System.Collections.Generic.List[string]'); EnabledName = ''; DisabledName = '' }
    function Get-ScheduledTask { param($TaskPath); $timerState.Tasks }
    function New-ScheduledTaskAction { param($Execute, $Argument); [pscustomobject]@{ Execute = $Execute; Arguments = $Argument } }
    function New-ScheduledTaskTrigger { param([switch]$Once, $At, $RepetitionInterval); [pscustomobject]@{ At = $At; Interval = $RepetitionInterval; Repetition = [pscustomobject]@{ Interval = [System.Xml.XmlConvert]::ToString([timespan]$RepetitionInterval) } } }
    function New-ScheduledTaskSettingsSet { param($MultipleInstances, [switch]$StartWhenAvailable, [switch]$AllowStartIfOnBatteries, [switch]$DontStopIfGoingOnBatteries, $ExecutionTimeLimit); [pscustomobject]@{ Instances = $MultipleInstances; Limit = $ExecutionTimeLimit } }
    function Register-ScheduledTask {
        param($TaskName, $TaskPath, $Action, $Trigger, $Settings, $Description, [switch]$Force)
        $timerState.Calls.Add('Set')
        $timerState.Tasks = @($timerState.Tasks | Where-Object { $_.TaskName -cne $TaskName }) + @([pscustomobject]@{ TaskName = $TaskName; TaskPath = $TaskPath; State = 'Ready'; Description = $Description; Action = $Action; Actions = @($Action); Trigger = $Trigger; Triggers = @($Trigger); Settings = $Settings })
    }
    function Enable-ScheduledTask { param($TaskName, $TaskPath); $timerState.Calls.Add('Resume'); $timerState.EnabledName = $TaskName }
    function Disable-ScheduledTask { param($TaskName, $TaskPath); $timerState.Calls.Add('Disable'); $timerState.DisabledName = $TaskName }
    $timer = & $timerPath -ProjectPath $fixtureRoot -Action Status | ConvertFrom-Json
    if ($timer.exists -or $timerState.Calls.Count -ne 0) { throw 'Timer status created a schedule.' }
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -Apply } 'No single saved cadence'
    if ($timerState.Calls.Count -ne 0) { throw 'Bare timer invented a cadence and created a task.' }
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -Action Set -IntervalDay 0.5 -Apply } 'not approved'
    if ($timerState.Calls.Count -ne 0) { throw 'Unapproved scheduled validation registered a timer.' }
    $config.testing.environments[0].allowScheduled = $true
    Write-HarnessJson $paths.Config $config
    $createPreview = & $timerPath -ProjectPath $fixtureRoot -Action Set -IntervalDay 0.5 | ConvertFrom-Json
    if ($createPreview.operation -cne 'Create' -or $createPreview.taskPath -cne '\' -or $timerState.Calls.Count -ne 0) { throw 'Timer preview failed to identify a new schedule or changed a live task.' }
    $null = & $timerPath -ProjectPath $fixtureRoot -Action Set -IntervalDay 0.5 -Apply
    if ($timerState.Tasks[0].Trigger.Interval.TotalHours -ne 12 -or $timerState.Tasks[0].Settings.Instances -cne 'IgnoreNew' -or $timerState.Tasks[0].Action.Arguments -notmatch '-Action Cycle') { throw "Timer mismatch: hours=$($timerState.Tasks[0].Trigger.Interval.TotalHours); instances=$($timerState.Tasks[0].Settings.Instances); arguments=$($timerState.Tasks[0].Action.Arguments)" }
    if ($timerState.Tasks[0].Action.Arguments -notmatch '-NonInteractive -WindowStyle Hidden -File') { throw 'Project timers must request hidden noninteractive PowerShell without changing their worker action.' }
    $null = & $timerPath -ProjectPath $fixtureRoot -Action Disable -Apply
    $null = & $timerPath -ProjectPath $fixtureRoot -Action Resume -Apply
    if (($timerState.Calls -join ',') -cne 'Set,Disable,Resume') { throw 'Timer operations changed the wrong actions.' }
    $choicePreview = & $timerPath -ProjectPath $fixtureRoot | ConvertFrom-Json
    if ($choicePreview.status -cne 'NeedsInstanceChoice' -or -not $choicePreview.requiresInstanceChoice -or @($choicePreview.instances).Count -ne 1 -or $timerState.Calls.Count -ne 3) { throw 'A matching timer did not request Reuse or New without changing schedules.' }
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -Apply } 'Confirm Reuse'
    $defaultPreview = & $timerPath -ProjectPath $fixtureRoot -InstanceMode Reuse | ConvertFrom-Json
    $devPreview = & $timerPath -ProjectPath $fixtureRoot -Topic dev -InstanceMode Reuse | ConvertFrom-Json
    if (-not $defaultPreview.preview -or $defaultPreview.action -cne 'Set' -or $defaultPreview.topic -cne 'e2e' -or $defaultPreview.runnerAction -cne 'Cycle' -or $defaultPreview.intervalDay -ne 0.5 -or $devPreview.taskName -cne $defaultPreview.taskName -or $timerState.Calls.Count -ne 3) { throw 'Default E2E setup did not reuse cadence or dev created a competing timer identity.' }
    $null = & $timerPath -ProjectPath $fixtureRoot -InstanceMode Reuse -Apply
    if ($timerState.Tasks.Count -ne 1 -or $timerState.Tasks[0].Trigger.Interval.TotalHours -ne 12) { throw 'Bare applied E2E setup did not retain the exact existing target and cadence.' }
    $updatedE2E = & $timerPath -ProjectPath $fixtureRoot -Topic DEV -IntervalDay 1 -InstanceMode Reuse -Apply | ConvertFrom-Json
    if ($updatedE2E.operation -cne 'Update' -or $updatedE2E.taskName -cne $createPreview.taskName -or $timerState.Tasks.Count -ne 1 -or $timerState.Tasks[0].Trigger.Interval.TotalHours -ne 24) { throw 'Changing the E2E/dev interval created a duplicate or failed to update its existing timer.' }
    $updatedE2E = & $timerPath -ProjectPath $fixtureRoot -Topic e2e -IntervalDay 0.5 -InstanceMode Reuse -Apply | ConvertFrom-Json
    if ($updatedE2E.operation -cne 'Update' -or $timerState.Tasks.Count -ne 1) { throw 'Explicit E2E did not upsert the same default/dev schedule.' }
    $config.runner.secondReviewer = $false
    Write-HarnessJson $paths.Config $config
    $reviewPreview = & $timerPath -ProjectPath $fixtureRoot -Topic review -IntervalDay 1 | ConvertFrom-Json
    if ($reviewPreview.runnerAction -cne 'Review' -or $reviewPreview.taskName -ceq $defaultPreview.taskName) { throw 'Review topic did not select its independent review timer.' }
    $null = & $timerPath -ProjectPath $fixtureRoot -Topic review -IntervalDay 1 -Apply
    $reviewTimer = $timerState.Tasks | Where-Object { $_.TaskName -ceq $reviewPreview.taskName }
    if ($reviewTimer.Action.Arguments -notmatch '-Action Review -Scheduled' -or $reviewTimer.Settings.Limit.TotalMinutes -ne 6) { throw 'Review timer lost its read-only runner action or bounded review budget.' }
    # One reviewer runs by default, but a task or a later setting can add the second one, so the time limit has room for both.
    $roomConfig = $config | ConvertTo-Json -Depth 20 | ConvertFrom-Json
    $roomConfig.runner.secondReviewer = $null
    $roomConfig | Add-Member -NotePropertyName restrictions -NotePropertyValue ([pscustomobject]@{ maxParallelReviewers = 1 }) -Force
    Write-HarnessJson $paths.Config $roomConfig
    $env:SKILLVAULT_REVIEW_MODELS = $bundledReviewModels
    try { $null = & $timerPath -ProjectPath $fixtureRoot -Topic review -IntervalDay 1 -InstanceMode Reuse -Apply }
    finally { $env:SKILLVAULT_REVIEW_MODELS = $reviewModelsFixture; Write-HarnessJson $paths.Config $config }
    if (($timerState.Tasks | Where-Object { $_.TaskName -ceq $reviewPreview.taskName }).Settings.Limit.TotalMinutes -ne 10) { throw 'The timer limit has no room for a second reviewer that runs after the first one.' }
    $updatedReview = & $timerPath -ProjectPath $fixtureRoot -Topic REVIEW -IntervalDay 0.5 -InstanceMode Reuse -Apply | ConvertFrom-Json
    $reviewTimer = $timerState.Tasks | Where-Object { $_.TaskName -ceq $reviewPreview.taskName }
    if ($updatedReview.operation -cne 'Update' -or $timerState.Tasks.Count -ne 2 -or $reviewTimer.Trigger.Interval.TotalHours -ne 12) { throw 'Repeating the review purpose failed to upsert its existing timer.' }
    $null = Set-HarnessPause $paths review 'Fixture review paused' 'Fixture owner'
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -Topic review -Action Resume -Apply } 'paused'
    $null = Resume-HarnessTarget $paths review -Actor 'Fixture owner' -Reason 'Reviewed cause' -ConfirmStopped
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -Action Set -IntervalDay 0 -InstanceMode Reuse -Apply } 'positive interval'
    $timerState.Tasks[0].Description = 'Unrelated task'
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -Action Disable -Apply } 'different task'
    $originalTimer = $timerState.Tasks[0] | ConvertTo-Json -Depth 10
    $config.runner.model = $null
    Write-HarnessJson $paths.Config $config
    $preview = & $timerPath -ProjectPath $fixtureRoot -Action Set -IntervalDay 0.25 -TestFlow regression -TestEnvironment local | ConvertFrom-Json
    if (-not $preview.preview -or $timerState.Tasks.Count -ne 2) { throw 'Test timer preview created a schedule or required an AI model.' }
    $null = & $timerPath -ProjectPath $fixtureRoot -Action Set -IntervalDay 0.25 -TestFlow regression -TestEnvironment local -Apply
    $testTimer = $timerState.Tasks | Where-Object { $_.TaskName -ceq $preview.taskName }
    if ($timerState.Tasks.Count -ne 3 -or $testTimer.Trigger.Interval.TotalHours -ne 6 -or $testTimer.Action.Arguments -notmatch '-Action Test -Flow "regression" -TestEnvironment "local" -Scheduled' -or $testTimer.Settings.Limit.TotalMinutes -ne 3) { throw 'Test timer did not target its selected flow/environment and budget.' }
    if (($timerState.Tasks[0] | ConvertTo-Json -Depth 10) -cne $originalTimer) { throw 'Test scheduling changed the existing development timer.' }
    $flowUpdatePreview = & $timerPath -ProjectPath $fixtureRoot -Topic TEST -TestFlow REGRESSION -TestEnvironment LOCAL -IntervalDay 0.5 -InstanceMode Reuse | ConvertFrom-Json
    if ($flowUpdatePreview.operation -cne 'Update' -or $flowUpdatePreview.taskName -cne $preview.taskName -or $flowUpdatePreview.testFlow -cne 'regression' -or $flowUpdatePreview.testEnvironment -cne 'local') { throw 'Equivalent flow/environment casing did not resolve the same scheduled purpose.' }
    $updatedFlow = & $timerPath -ProjectPath $fixtureRoot -Topic test -TestFlow REGRESSION -IntervalDay 0.5 -InstanceMode Reuse -Apply | ConvertFrom-Json
    $testTimer = $timerState.Tasks | Where-Object { $_.TaskName -ceq $preview.taskName }
    if ($updatedFlow.operation -cne 'Update' -or $timerState.Tasks.Count -ne 3 -or $testTimer.Trigger.Interval.TotalHours -ne 12) { throw 'The explicit/default flow environment did not upsert a single timer.' }
    $testTimer.TaskName = $testTimer.TaskName.ToUpperInvariant()
    $testTimer.Description = $testTimer.Description.ToUpperInvariant()
    $caseUpdate = & $timerPath -ProjectPath $fixtureRoot -TestFlow regression -IntervalDay 0.25 -InstanceMode Reuse -Apply | ConvertFrom-Json
    if ($caseUpdate.operation -cne 'Update' -or $caseUpdate.taskName -cne $testTimer.TaskName -or $timerState.Tasks.Count -ne 3) { throw 'A differently cased saved timer was missed or duplicated.' }
    $testTimer = $timerState.Tasks | Where-Object { $_.TaskName -ieq $preview.taskName }
    $ownedDescription = $testTimer.Description
    $testTimer.Description = 'Unrelated task'
    $callsBeforeConflict = $timerState.Calls.Count
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -TestFlow regression -TestEnvironment local -IntervalDay 1 -Apply } 'different task'
    if ($timerState.Calls.Count -ne $callsBeforeConflict -or $testTimer.Description -cne 'Unrelated task') { throw 'A case-variant name bypassed timer ownership checks.' }
    $testTimer.Description = $ownedDescription
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -Topic monitor -IntervalDay 0.25 -Apply } 'explicitly declared flow'
    $monitor = & $timerPath -ProjectPath $fixtureRoot -Topic monitor -Flow regression -Environment local -IntervalDay 0.25 -Apply | ConvertFrom-Json
    $monitorTimer = $timerState.Tasks | Where-Object { $_.TaskName -ceq $monitor.taskName }
    if ($timerState.Tasks.Count -ne 4 -or $monitor.taskName -ceq $preview.taskName -or $monitorTimer.Action.Arguments -notmatch '-Action Test -Flow "regression" -TestEnvironment "local" -Scheduled') { throw 'Monitor topic did not use a separately identified approved command flow.' }
    $updatedMonitorFlow = & $timerPath -ProjectPath $fixtureRoot -Topic MONITOR -Flow REGRESSION -Environment LOCAL -IntervalDay 0.5 -InstanceMode Reuse -Apply | ConvertFrom-Json
    $monitorTimer = $timerState.Tasks | Where-Object { $_.TaskName -ceq $monitor.taskName }
    if ($updatedMonitorFlow.operation -cne 'Update' -or $timerState.Tasks.Count -ne 4 -or $monitorTimer.Trigger.Interval.TotalHours -ne 12) { throw 'Repeating a custom-topic flow duplicated its schedule instead of updating it.' }
    $custom = & $timerPath -ProjectPath $fixtureRoot -Topic health -Flow regression -Environment local -IntervalDay 1 | ConvertFrom-Json
    if ($custom.runnerAction -cne 'Test' -or $custom.topic -cne 'health' -or $timerState.Tasks.Count -ne 4) { throw 'Custom topic did not preview its declared command flow without fallback to development.' }
    $null = & $timerPath -ProjectPath $fixtureRoot -Action Resume -TestFlow regression -TestEnvironment local -Apply
    $null = Set-HarnessPause $paths 'test:regression:local' 'Fixture test target paused' 'Fixture owner'
    $callsBeforePause = $timerState.Calls.Count
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -Action Resume -TestFlow regression -TestEnvironment local -Apply } 'paused'
    if ($timerState.Calls.Count -ne $callsBeforePause -or -not (Get-HarnessPause $paths 'test:regression:local')) { throw 'Timer resume bypassed a safety pause or enabled a task.' }
    $timerStatus = & $timerPath -ProjectPath $fixtureRoot -Action Status -TestFlow regression -TestEnvironment local | ConvertFrom-Json
    if (-not $timerStatus.safetyPause.active) { throw 'Timer status hid the persistent safety pause.' }
    $null = Resume-HarnessTarget $paths 'test:regression:local' -Actor 'Fixture owner' -Reason 'Cause inspected' -ConfirmStopped
    $config.testing.flows = @()
    Write-HarnessJson $paths.Config $config
    $null = & $timerPath -ProjectPath $fixtureRoot -Action Disable -TestFlow regression -TestEnvironment local -Apply
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -Action Resume -TestFlow regression -TestEnvironment local -Apply } 'Unknown afterDev'
    $snapshotFile = Join-Path $fixtureRoot 'observation.json'
    '{}' | Set-Content -LiteralPath $snapshotFile
    $monitorDefinition = [pscustomobject]@{
        name = 'health'; source = [pscustomobject]@{ type = 'json-file'; path = $snapshotFile }
        environment = 'local'; resource = 'fixture-api'; metric = 'errors'; windowMinutes = 5; maxAgeMinutes = 10; maxMinutes = 1
        condition = [pscustomobject]@{ operator = 'gt'; threshold = 0 }; allowScheduled = $false
    }
    $config | Add-Member -NotePropertyName monitoring -NotePropertyValue ([pscustomobject]@{ monitors = @($monitorDefinition) })
    Write-HarnessJson $paths.Config $config
    $beforeMonitorTasks = $timerState.Tasks | ConvertTo-Json -Depth 10
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -Topic monitor -MonitorName health -IntervalDay 0.5 -Apply } 'not approved'
    if (($timerState.Tasks | ConvertTo-Json -Depth 10) -cne $beforeMonitorTasks) { throw 'Unapproved monitor created or changed schedules.' }
    $monitorDefinition.allowScheduled = $true
    Write-HarnessJson $paths.Config $config
    $monitorPreview = & $timerPath -ProjectPath $fixtureRoot -MonitorName health -IntervalDay 0.5 | ConvertFrom-Json
    if (-not $monitorPreview.preview -or $monitorPreview.runnerAction -cne 'Monitor' -or ($timerState.Tasks | ConvertTo-Json -Depth 10) -cne $beforeMonitorTasks) { throw 'Named monitor preview used the Test executor, required an AI model, or changed schedules.' }
    $null = & $timerPath -ProjectPath $fixtureRoot -MonitorName health -IntervalDay 0.5 -Apply
    $namedMonitor = $timerState.Tasks | Where-Object { $_.TaskName -ceq $monitorPreview.taskName }
    if ($timerState.Tasks.Count -ne 5 -or $namedMonitor.Action.Arguments -notmatch '-Action Monitor -MonitorName "health" -Scheduled' -or $namedMonitor.Settings.Limit.TotalMinutes -ne 3) { throw 'Named monitor timer lost its isolated identity, executor, or budget.' }
    if (($timerState.Tasks[0] | ConvertTo-Json -Depth 10) -cne $originalTimer) { throw 'Monitor setup changed the unrelated development schedule.' }
    $null = Set-HarnessPause $paths 'monitor:health' 'Fixture pause' Owner
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -MonitorName health -Action Resume -Apply } 'paused'
    $null = Resume-HarnessTarget $paths 'monitor:health' -Actor Owner -Reason Checked -ConfirmStopped
    $monitorReuse = & $timerPath -ProjectPath $fixtureRoot -MonitorName health -InstanceMode Reuse | ConvertFrom-Json
    if ($monitorReuse.intervalDay -ne 0.5) { throw 'Named monitor setup did not reuse its own saved cadence.' }
    $updatedMonitor = & $timerPath -ProjectPath $fixtureRoot -Topic MONITOR -MonitorName HEALTH -IntervalDay 0.25 -InstanceMode Reuse -Apply | ConvertFrom-Json
    $namedMonitor = $timerState.Tasks | Where-Object { $_.TaskName -ceq $monitorPreview.taskName }
    if ($updatedMonitor.operation -cne 'Update' -or $updatedMonitor.monitorName -cne 'health' -or $timerState.Tasks.Count -ne 5 -or $namedMonitor.Trigger.Interval.TotalHours -ne 6) { throw 'Repeating a named monitor purpose duplicated its timer or lost its new interval.' }
    $config.monitoring.monitors = @()
    Write-HarnessJson $paths.Config $config
    $null = & $timerPath -ProjectPath $fixtureRoot -MonitorName health -Action Disable -Apply
    Assert-HarnessFailure { & $timerPath -ProjectPath $fixtureRoot -MonitorName health -Action Resume -Apply } 'Monitor not found'
    $nativeTimerProject = Join-Path $fixtureRoot 'native timer'
    New-Item -ItemType Directory -Path $nativeTimerProject | Out-Null
    $nativeTimerPaths = Get-HarnessPaths $nativeTimerProject -LayoutVersion 1
    $nativeTimerConfig = Initialize-Harness $nativeTimerPaths
    $nativeTimerConfig.runner.rulesPath = $ruleFile
    Write-HarnessJson $nativeTimerPaths.Config $nativeTimerConfig
    $nativeTimer = & $timerPath -ProjectPath $nativeTimerProject -IntervalDay 1 -Apply | ConvertFrom-Json
    $nativeSchedule = $timerState.Tasks | Where-Object TaskName -CEQ $nativeTimer.taskName
    if ($nativeSchedule.Settings.Limit -ne [timespan]::Zero) { throw 'A timer with inherited/native allowances invented an execution cap from missing settings.' }
    $timerContext = Join-Path $nativeTimerProject 'session context.json'
    Write-HarnessJson $timerContext ([pscustomobject]@{ runner = [pscustomobject]@{ model = 'inherited-timer'; reasoningEffort = 'high'; maxMinutes = 3; maxCredits = 5; maxTasksPerCycle = 2 } })
    $contextTimer = & $timerPath -ProjectPath $nativeTimerProject -RunnerContextPath $timerContext -InstanceMode Reuse -Apply | ConvertFrom-Json
    $contextSchedule = $timerState.Tasks | Where-Object TaskName -CEQ $nativeTimer.taskName
    if ($contextSchedule.Settings.Limit.TotalMinutes -ne 26 -or $contextSchedule.Action.Arguments -notlike '*-RunnerContextPath*' -or $contextTimer.runnerContextPath -cne $timerContext) { throw 'The timer did not carry inherited limits and its context-file handoff into scheduled execution.' }
    $contextResume = & $timerPath -ProjectPath $nativeTimerProject -Action Resume | ConvertFrom-Json
    if ($contextResume.runnerContextPath -cne $timerContext -or $null -ne (Read-HarnessConfig $nativeTimerPaths).runner.model) { throw 'Timer resume lost the saved context or persisted inherited runner overrides.' }
    $schedulesBeforeNew = $timerState.Tasks | ConvertTo-Json -Depth 15
    $callsBeforeNew = $timerState.Calls.Count
    Assert-HarnessFailure { & $timerPath -ProjectPath $nativeTimerProject -InstanceMode New -IntervalDay 0.25 -Apply } 'distinct -InstanceName'
    Assert-HarnessFailure { & $timerPath -ProjectPath $nativeTimerProject -InstanceMode New -InstanceName secondary -Apply } 'No single saved cadence'
    $namedPreview = & $timerPath -ProjectPath $nativeTimerProject -Topic dev -InstanceMode New -InstanceName secondary -IntervalDay 0.25 | ConvertFrom-Json
    if ($namedPreview.operation -cne 'Create' -or $namedPreview.instanceName -cne 'secondary' -or $timerState.Calls.Count -ne $callsBeforeNew -or ($timerState.Tasks | ConvertTo-Json -Depth 15) -cne $schedulesBeforeNew) { throw 'New instance preview modified an existing schedule.' }
    $namedTimer = & $timerPath -ProjectPath $nativeTimerProject -Topic dev -InstanceMode New -InstanceName secondary -IntervalDay 0.25 -RunnerContextPath $timerContext -Apply | ConvertFrom-Json
    $namedSchedule = $timerState.Tasks | Where-Object TaskName -CEQ $namedTimer.taskName
    $remainingSchedules = @($timerState.Tasks | Where-Object TaskName -CNE $namedTimer.taskName) | ConvertTo-Json -Depth 15
    if ($namedTimer.taskName -cne ($nativeTimer.taskName + ' Instance secondary') -or $namedSchedule.Settings.Instances -cne 'IgnoreNew' -or $namedSchedule.Action.Arguments -notmatch '-Action Cycle -Scheduled' -or $remainingSchedules -cne $schedulesBeforeNew) { throw 'Named development scheduling lost its identity or changed a sibling schedule.' }
    $afterNamed = $timerState.Tasks | ConvertTo-Json -Depth 15
    Assert-HarnessFailure { & $timerPath -ProjectPath $nativeTimerProject -InstanceMode New -InstanceName SECONDARY -IntervalDay 1 -Apply } 'already exists'
    Assert-HarnessFailure { & $timerPath -ProjectPath $nativeTimerProject -InstanceMode Reuse -InstanceName missing -IntervalDay 1 -Apply } 'does not exist to reuse'
    if (($timerState.Tasks | ConvertTo-Json -Depth 15) -cne $afterNamed) { throw 'Rejecting a conflicting New or missing Reuse mutated schedules.' }
    $namedReuse = & $timerPath -ProjectPath $nativeTimerProject -Topic e2e -InstanceMode Reuse -InstanceName SECONDARY -Apply | ConvertFrom-Json
    if ($namedReuse.operation -cne 'Update' -or $namedReuse.taskName -cne $namedTimer.taskName -or $namedReuse.intervalDay -ne 0.25 -or $namedReuse.runnerContextPath -cne $timerContext) { throw 'Reusing a named schedule lost its identity, cadence, or context.' }
    $instanceStatus = & $timerPath -ProjectPath $nativeTimerProject -Action Status -InstanceName secondary | ConvertFrom-Json
    if (-not $instanceStatus.exists -or @($instanceStatus.instances).Count -ne 2 -or @($instanceStatus.instances | Where-Object { -not $_.owned }).Count -gt 0) { throw 'Schedule status did not show both owned instances for the same purpose.' }
    $namedReview = & $timerPath -ProjectPath $nativeTimerProject -Topic review -InstanceMode New -InstanceName independent -IntervalDay 1 -Apply | ConvertFrom-Json
    $reviewInstance = $timerState.Tasks | Where-Object TaskName -CEQ $namedReview.taskName
    if ($reviewInstance.Action.Arguments -notmatch '-Action Review -Scheduled' -or $namedReview.taskName -ceq $namedTimer.taskName) { throw 'Named review did not retain its separate review-only action.' }
    $reviewChoice = & $timerPath -ProjectPath $nativeTimerProject -Topic review | ConvertFrom-Json
    if ($reviewChoice.status -cne 'NeedsInstanceChoice' -or $reviewChoice.instances[0].instanceName -cne 'independent') { throw 'A named-only target silently selected another singleton schedule.' }
    $beforeNamedManagement = $timerState.Tasks | ConvertTo-Json -Depth 15
    $null = & $timerPath -ProjectPath $nativeTimerProject -Action Disable -InstanceName secondary -Apply
    $null = & $timerPath -ProjectPath $nativeTimerProject -Action Resume -InstanceName SECONDARY -Apply
    if ($timerState.DisabledName -cne $namedTimer.taskName -or $timerState.EnabledName -cne $namedTimer.taskName -or ($timerState.Tasks | ConvertTo-Json -Depth 15) -cne $beforeNamedManagement) { throw 'Named management selected a sibling schedule or rewrote its saved configuration.' }
    $null = Set-HarnessPause $nativeTimerPaths development 'Named timer pause fixture' 'Fixture owner'
    $callsBeforeNamedPause = $timerState.Calls.Count
    Assert-HarnessFailure { & $timerPath -ProjectPath $nativeTimerProject -Action Resume -InstanceName secondary -Apply } 'paused'
    if ($timerState.Calls.Count -ne $callsBeforeNamedPause) { throw 'A named schedule bypassed the shared development safety pause.' }
    $null = Resume-HarnessTarget $nativeTimerPaths development -Actor 'Fixture owner' -Reason 'Fixture pause inspected' -ConfirmStopped
    $namedSchedule = $timerState.Tasks | Where-Object TaskName -CEQ $namedTimer.taskName
    $namedSchedule.Description = 'Different owner'
    Assert-HarnessFailure { & $timerPath -ProjectPath $nativeTimerProject -InstanceMode Reuse -InstanceName secondary -IntervalDay 1 -Apply } 'different task'
    Write-Output 'Harness checks passed: board, queue, bounded worker/validation/review flow, explicit timers, and unrelated-task preservation. All agents and schedules were fake.'
}
finally {
    $env:SKILLVAULT_OWNERSHIP_ROOT = $savedFixtureOwnershipRoot
    $env:SKILLVAULT_REVIEW_MODELS = $savedReviewModels
    $env:SKILLVAULT_INLINE_VALIDATION = $savedInlineValidation
    Remove-Item -LiteralPath $reviewModelsFixture -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $fixtureRoot -Recurse -Force -ErrorAction SilentlyContinue
}