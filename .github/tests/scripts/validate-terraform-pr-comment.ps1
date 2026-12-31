param()

$ErrorActionPreference = 'Stop'
Import-Module powershell-yaml -ErrorAction Stop

$repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '../../..')).Path
$pipelineRoot = Join-Path $repositoryRoot 'alz/azuredevops/pipelines/terraform'
$helperPath = Join-Path $pipelineRoot 'templates/helpers/terraform-pr-comment.yaml'
$counter = [scriptblock]::Create('')
$publisher = [scriptblock]::Create('')
if (Test-Path -LiteralPath $helperPath) {
    $helperSource = Get-Content -LiteralPath $helperPath -Raw
    $helper = $helperSource | ConvertFrom-Yaml
    $counter = [scriptblock]::Create($helper.steps[0].pwsh)
    $publisher = [scriptblock]::Create($helper.steps[1].pwsh)
}

function Assert-Condition {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw "Validation failed: $Message"
    }
}

function Invoke-CountCase {
    param([string]$PlanJson, [int]$ExitCode = 0, [string]$PlanDir = '$(alzPlanDir)', [string]$ExpectedPlan = 'tfplan')

    function terraform {
        $global:LASTEXITCODE = if ($args[-1] -eq $ExpectedPlan) { $ExitCode } else { 1 }
        return $PlanJson
    }

    $env:ALZ_ROOT_MODULE = '.'
    $env:ALZ_PLAN_DIR = $PlanDir
    try {
        return (@(& $counter *>&1) -join "`n")
    } finally {
        Remove-Item -LiteralPath 'Env:ALZ_ROOT_MODULE', 'Env:ALZ_PLAN_DIR'
        $global:LASTEXITCODE = 0
    }
}

$planFixture = @'
{"format_version":"1.2","resource_changes":[
  {"mode":"managed","change":{"actions":["create"],"after":{"password":"private-plan-fixture","tags":{"Env":"a","env":"b"}}}},
  {"mode":"managed","change":{"actions":["create"]}},
  {"mode":"managed","change":{"actions":["update"]}},
  {"mode":"managed","change":{"actions":["delete"]}},
  {"mode":"managed","change":{"actions":["delete","create"]}},
  {"mode":"managed","change":{"actions":["create","delete"]}},
  {"mode":"managed","change":{"actions":["no-op"]}},
  {"mode":"data","change":{"actions":["read"]}}
]}
'@
$output = Invoke-CountCase -PlanJson $planFixture
Assert-Condition ($output -match 'variable=alzPlanAdd\]4' -and $output -match 'variable=alzPlanChange\]1' -and $output -match 'variable=alzPlanDelete\]3') 'Counts must match the Terraform plan line, with replacements counted as add and delete.'
Assert-Condition ($output -notmatch 'private-') 'Counting must not print plan content.'

$output = Invoke-CountCase -PlanJson '{"format_version":"1.2"}' -PlanDir 'plan-dir' -ExpectedPlan (Join-Path 'plan-dir' 'tfplan')
Assert-Condition ($output -match 'variable=alzPlanAdd\]0' -and $output -match 'variable=alzPlanDelete\]0') 'A plan without changes in the plan directory must report zero.'

foreach ($case in @(@{ Json = 'private-plan-fixture'; Exit = 0 }, @{ Json = $planFixture; Exit = 1 }, @{ Json = ''; Exit = 0 })) {
    $output = Invoke-CountCase -PlanJson $case.Json -ExitCode $case.Exit
    Assert-Condition ($output -match 'logissue type=warning' -and $output -notmatch 'setvariable|private-') 'An unreadable plan must warn without counts or plan content.'
}

function Invoke-PublisherCase {
    param(
        [hashtable]$Overrides = @{},
        [object[]]$Threads = @(),
        [string]$FailMethod = ''
    )

    $context = @{
        ALZ_BUILD_REASON = 'PullRequest'
        ALZ_REPOSITORY_PROVIDER = 'TfsGit'
        ALZ_PR_IS_FORK = 'False'
        ALZ_PLAN_STARTED = 'true'
        ALZ_JOB_STATUS = 'Succeeded'
        ALZ_COLLECTION_URI = 'https://dev.azure.com/example/'
        ALZ_PROJECT_ID = '11111111-1111-1111-1111-111111111111'
        ALZ_REPOSITORY_ID = '22222222-2222-2222-2222-222222222222'
        ALZ_PR_ID = '7'
        ALZ_BUILD_ID = '42'
        ALZ_DEFINITION_ID = '9'
        ALZ_PLAN_ADD = '4'
        ALZ_PLAN_CHANGE = '1'
        ALZ_PLAN_DELETE = '3'
        ALZ_PR_COMMIT = 'abcdef0123456789abcdef0123456789abcdef01'
        SYSTEM_ACCESSTOKEN = 'private-token-fixture'
        TF_LOG = 'private-plan-fixture'
    }
    foreach ($entry in $Overrides.GetEnumerator()) {
        $context[$entry.Key] = $entry.Value
    }

    $previous = @{}
    $caseState = @{
        Requests = [System.Collections.Generic.List[object]]::new()
        Threads = $Threads
        Failure = $null
        Output = @()
    }

    function Invoke-RestMethod {
        param($Uri, $Method, $Headers, $Body, $ContentType, $ErrorAction, $MaximumRedirection, $TimeoutSec)
        $caseState.Requests.Add(@{ Uri = [string]$Uri; Method = [string]$Method; Body = $Body; Headers = $Headers })
        if ($Method -eq $FailMethod) {
            throw 'private-response-fixture private-token-fixture private-plan-fixture'
        }
        if ($Method -eq 'Get' -and $Uri -like '*_apis/connectionData*') {
            return @{ authenticatedUser = @{ id = '33333333-3333-3333-3333-333333333333' } }
        }
        if ($Method -eq 'Get' -and $Uri -like '*/threads?api-version=7.1') {
            return @{ count = $caseState.Threads.Count; value = $caseState.Threads }
        }
        if ($Method -in @('Post', 'Patch') -and $Uri -like '*pullRequests/7/threads*') {
            return @{ id = 12 }
        }
        throw 'Unexpected API request.'
    }

    function terraform {
        throw 'The summary publisher must not read Terraform plan data.'
    }

    try {
        foreach ($entry in $context.GetEnumerator()) {
            $previous[$entry.Key] = [Environment]::GetEnvironmentVariable($entry.Key, 'Process')
            [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, 'Process')
        }
        try {
            $caseState.Output = @(& $publisher *>&1)
        } catch {
            $caseState.Failure = $_.Exception.Message
        }
    } finally {
        foreach ($entry in $previous.GetEnumerator()) {
            if ($null -eq $entry.Value) {
                Remove-Item -LiteralPath "Env:$($entry.Key)" -ErrorAction SilentlyContinue
            } else {
                [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, 'Process')
            }
        }
    }
    return $caseState
}

$result = Invoke-PublisherCase
$writes = @($result.Requests | Where-Object { $_.Method -in @('Post', 'Patch') })
Assert-Condition ($null -eq $result.Failure) 'An enabled PR summary must not fail.'
Assert-Condition ($writes.Count -eq 1) 'An enabled PR plan must publish exactly one summary.'
$payload = $writes[0].Body | ConvertFrom-Json
Assert-Condition ($writes[0].Method -eq 'Post') 'The first summary must create a thread.'
Assert-Condition ($payload.comments[0].content -match 'Succeeded') 'The summary must report success.'
Assert-Condition ($payload.comments[0].content -like '*Add: 4, Change: 1, Delete: 3*') 'The summary must show the plan counts.'
Assert-Condition ($payload.status -eq 'closed') 'The summary thread must not require comment resolution.'
Assert-Condition ($payload.comments[0].content -match 'Commit abcdef01, \d{4}-\d{2}-\d{2} \d{2}:\d{2} UTC') 'The summary must name the PR commit and time.'
Assert-Condition ($payload.comments[0].content -like '*https://dev.azure.com/example/11111111-1111-1111-1111-111111111111/_build/results?buildId=42*') 'The summary must link to the current run.'
Assert-Condition ($writes[0].Body -notmatch 'private-') 'The summary must not contain tokens or plan data.'

foreach ($override in @(
    @{ ALZ_BUILD_REASON = 'Manual' },
    @{ ALZ_BUILD_REASON = 'IndividualCI' },
    @{ ALZ_REPOSITORY_PROVIDER = 'GitHub' },
    @{ ALZ_PR_IS_FORK = 'True' },
    @{ ALZ_PR_IS_FORK = '' },
    @{ ALZ_PLAN_STARTED = '' },
    @{ ALZ_JOB_STATUS = 'Canceled' }
)) {
    $result = Invoke-PublisherCase -Overrides $override
    Assert-Condition ($result.Requests.Count -eq 0 -and $null -eq $result.Failure) 'Disabled, untrusted or incomplete runs must make no API requests.'
}

$result = Invoke-PublisherCase -Overrides @{ ALZ_JOB_STATUS = 'Failed' }
$write = @($result.Requests | Where-Object Method -eq 'Post')
Assert-Condition ($write.Count -eq 1 -and $null -eq $result.Failure) 'A failed plan must still publish its outcome.'
$payload = $write[0].Body | ConvertFrom-Json
Assert-Condition ($payload.comments[0].content -match 'Failed') 'A failed plan must never be reported as succeeded.'
Assert-Condition ($payload.comments[0].content -notmatch 'Add:') 'A failed plan must not show counts.'

$result = Invoke-PublisherCase -Overrides @{ ALZ_PR_COMMIT = 'private-plan-fixture' }
$write = @($result.Requests | Where-Object Method -eq 'Post')
Assert-Condition ($write.Count -eq 1 -and $write[0].Body -notmatch 'private-|Commit ') 'An invalid commit ID must be left out.'

$result = Invoke-PublisherCase -Overrides @{ ALZ_PLAN_ADD = '$(alzPlanAdd)'; ALZ_PLAN_CHANGE = 'private-plan-fixture' }
$write = @($result.Requests | Where-Object Method -eq 'Post')
$payload = $write[0].Body | ConvertFrom-Json
Assert-Condition ($payload.comments[0].content -match 'counts are unavailable' -and $write[0].Body -notmatch 'private-') 'Missing or invalid counts must be reported as unavailable.'

$ownedThread = @{
    id = 12
    isDeleted = $false
    comments = @(@{
        id = 1
        parentCommentId = 0
        commentType = 'text'
        isDeleted = $false
        author = @{ id = '33333333-3333-3333-3333-333333333333' }
        content = "<!-- alz-terraform-plan:9 -->`nTerraform plan: Succeeded`n[Pipeline run](https://dev.azure.com/example/11111111-1111-1111-1111-111111111111/_build/results?buildId=41)"
    })
}
$humanThread = @{
    id = 13
    comments = @(@{
        id = 1
        parentCommentId = 0
        author = @{ id = '44444444-4444-4444-4444-444444444444' }
        content = $ownedThread.comments[0].content
    })
}
$result = Invoke-PublisherCase -Threads @($humanThread, $ownedThread)
$writes = @($result.Requests | Where-Object { $_.Method -in @('Post', 'Patch') })
Assert-Condition ($writes.Count -eq 1 -and $writes[0].Method -eq 'Patch') 'A rerun must update an existing summary instead of creating another.'
Assert-Condition ($writes[0].Uri -like '*/threads/12/comments/1?api-version=7.1') 'A rerun must update only its own marked comment.'
$updated = ($writes[0].Body | ConvertFrom-Json).content
Assert-Condition ($updated -like '*Add: 4, Change: 1, Delete: 3*Commit abcdef01,*buildId=42)*') 'A rerun must write the new counts, commit and run link.'

$otherPipeline = @{
    id = 14
    comments = @(@{
        id = 1
        author = @{ id = '33333333-3333-3333-3333-333333333333' }
        content = $ownedThread.comments[0].content.Replace('alz-terraform-plan:9', 'alz-terraform-plan:99')
    })
}
$result = Invoke-PublisherCase -Threads @($otherPipeline)
Assert-Condition (@($result.Requests | Where-Object Method -eq 'Patch').Count -eq 0) 'Another pipeline''s summary must not be edited.'

$result = Invoke-PublisherCase -Overrides @{ ALZ_JOB_STATUS = 'SucceededWithIssues'; ALZ_PLAN_ADD = '$(alzPlanAdd)' }
$write = @($result.Requests | Where-Object Method -eq 'Post')
Assert-Condition ($write.Count -eq 1 -and ($write[0].Body | ConvertFrom-Json).comments[0].content -like '*Terraform plan: Succeeded*counts are unavailable*') 'A failed count step must still report the successful plan.'

$result = Invoke-PublisherCase -Threads @($humanThread)
Assert-Condition (@($result.Requests | Where-Object Method -eq 'Post').Count -eq 1) 'A copied marker must not permit editing a human comment.'

$ownedThread.comments[0].content = $ownedThread.comments[0].content.Replace('buildId=41', 'buildId=43')
$result = Invoke-PublisherCase -Threads @($ownedThread)
Assert-Condition (@($result.Requests | Where-Object { $_.Method -in @('Post', 'Patch') }).Count -eq 0) 'An older build must not overwrite a newer summary.'

foreach ($override in @(
    @{ SYSTEM_ACCESSTOKEN = '' },
    @{ ALZ_PR_ID = '$(System.PullRequest.PullRequestId)' },
    @{ ALZ_BUILD_ID = '42&redirect=private-token-fixture' },
    @{ ALZ_PROJECT_ID = '../other-project' },
    @{ ALZ_COLLECTION_URI = 'http://dev.azure.com/example/' },
    @{ ALZ_JOB_STATUS = 'private-plan-fixture' }
)) {
    $result = Invoke-PublisherCase -Overrides $override
    Assert-Condition ($null -ne $result.Failure -and $result.Requests.Count -eq 0) 'Invalid context must fail before making any API request.'
    Assert-Condition ($result.Failure -notmatch 'private-') 'Validation failures must not print untrusted values.'
}

foreach ($method in @('Get', 'Post')) {
    $result = Invoke-PublisherCase -FailMethod $method
    Assert-Condition ($null -ne $result.Failure) 'API failures must remain failures.'
    Assert-Condition ($result.Failure -notmatch 'private-') 'API failures must not expose response details or token values.'
    Assert-Condition (@($result.Requests | Where-Object Method -eq 'Post').Count -le 1) 'An ambiguous write must not be retried.'
}

Assert-Condition ($helperSource -notmatch '(?<!\$)\$\{|(?<!%)%\{') 'The helper is rendered by templatefile, so it must not contain unescaped sequences.'
$condition = '$${{ if eq(parameters.post_plan_summary, true) }}'
$entry = Get-Content -LiteralPath (Join-Path $pipelineRoot 'main/ci.yaml') -Raw | ConvertFrom-Yaml
$parameter = @($entry.parameters | Where-Object { $_.name -eq 'post_plan_summary' })
Assert-Condition ($parameter.Count -eq 1 -and $parameter[0].type -eq 'boolean' -and $parameter[0].default -eq $false) 'The entry pipeline must expose a default-off boolean.'
Assert-Condition ($entry.extends.parameters.post_plan_summary -eq '$${{ parameters.post_plan_summary }}') 'The entry pipeline must forward the opt-in.'
$template = Get-Content -LiteralPath (Join-Path $pipelineRoot 'templates/ci-template.yaml') -Raw | ConvertFrom-Yaml
$parameter = @($template.parameters | Where-Object { $_.name -eq 'post_plan_summary' })
Assert-Condition ($parameter.Count -eq 1 -and $parameter[0].type -eq 'boolean' -and $parameter[0].default -eq $false) 'The CI template must default the opt-in to off.'
$steps = @($template.stages[0].jobs[1].strategy.runOnce.deploy.steps)
$planIndex = [array]::IndexOf(@($steps | ForEach-Object { $_.template }), 'helpers/terraform-plan.yaml')
Assert-Condition ($planIndex -gt 0 -and $steps[$planIndex - 1][$condition][0].pwsh -match 'variable=alzPlanStarted\]true') 'Opted-in runs must mark the plan start immediately before the plan.'
Assert-Condition ($steps[$planIndex + 1][$condition][0].template -eq 'helpers/terraform-pr-comment.yaml') 'Opted-in runs must post the summary immediately after the plan.'
Assert-Condition (-not $helper.steps[0].env.Contains('SYSTEM_ACCESSTOKEN')) 'The count step must not receive the job token.'
Assert-Condition ($helper.steps[0].continueOnError -eq $true) 'A crash while counting must not fail a successful plan.'

Write-Host 'Validation passed: plan counts, safe PR summaries, opt-in wiring, ownership, reruns and API failures.'
