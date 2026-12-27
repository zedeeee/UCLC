[CmdletBinding()]
param(
    [ValidateSet('resolve', 'publish')]
    [Parameter(Mandatory = $true)]
    [string]$Action
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-AutoDevRelease {
    param($Release)
    if ($null -eq $Release) { return $false }
    $tagProp = $Release.PSObject.Properties['tag_name']
    $preProp = $Release.PSObject.Properties['prerelease']
    $draftProp = $Release.PSObject.Properties['draft']
    if ($null -eq $tagProp -or $null -eq $preProp -or $null -eq $draftProp) { return $false }
    if ($preProp.Value -ne $true) { return $false }
    if ($draftProp.Value -ne $false) { return $false }
    return ([string]$tagProp.Value -match '^v\d+\.\d+\.\d+-0\.dev\.\d+\.g[0-9a-f]{7,}$')
}

function Get-ReleaseSortKey {
    param($Release)
    $ts = ''
    $pubProp = $Release.PSObject.Properties['published_at']
    if ($null -ne $pubProp -and -not [string]::IsNullOrWhiteSpace([string]$pubProp.Value)) {
        $ts = [string]$pubProp.Value
    } else {
        $createdProp = $Release.PSObject.Properties['created_at']
        if ($null -ne $createdProp -and -not [string]::IsNullOrWhiteSpace([string]$createdProp.Value)) {
            $ts = [string]$createdProp.Value
        }
    }
    if ([string]::IsNullOrWhiteSpace($ts)) {
        return [DateTimeOffset]::MinValue
    }
    return [DateTimeOffset]::Parse($ts, [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-AutoDevReleases {
    $raw = & gh api --paginate "repos/$env:GITHUB_REPOSITORY/releases?per_page=100" --jq '.[] | {tag_name, prerelease, draft, published_at, created_at, target_commitish} | @json'
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to query releases via gh api (exit code $LASTEXITCODE)."
    }
    $all = New-Object System.Collections.Generic.List[object]
    foreach ($line in @($raw)) {
        $text = [string]$line
        if (-not [string]::IsNullOrWhiteSpace($text)) {
            $all.Add(($text | ConvertFrom-Json))
        }
    }
    $matched = @($all | Where-Object { Test-AutoDevRelease $_ })
    $sorted = @($matched | Sort-Object -Property @{ Expression = { Get-ReleaseSortKey $_ } } -Descending)
    return $sorted
}

function Write-MetaOutput {
    param(
        [Parameter(Mandatory = $true)][string]$ShouldRun,
        [Parameter(Mandatory = $true)][string]$Mode,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Version
    )
    $lines = "should_run=$ShouldRun`npublish_mode=$Mode`nversion=$Version`n"
    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::AppendAllText($env:GITHUB_OUTPUT, $lines, $utf8NoBom)
}

function Resolve-ReleaseMeta {
    if ([string]::IsNullOrWhiteSpace($env:GITHUB_OUTPUT)) {
        throw 'GITHUB_OUTPUT environment variable is not set.'
    }

    $shouldRun = 'true'
    $publishMode = ''
    $version = ''

    if ($env:GITHUB_EVENT_NAME -eq 'push' -and $env:GITHUB_REF.StartsWith('refs/tags/v')) {
        $publishMode = 'tag'
        $version = $env:GITHUB_REF_NAME
        $shouldRun = 'true'
    } elseif ($env:GITHUB_EVENT_NAME -eq 'schedule' -or ($env:GITHUB_EVENT_NAME -eq 'workflow_dispatch' -and $env:PUBLISH_PRERELEASE -eq 'true')) {
        $publishMode = 'auto-dev'
        $sha7 = $env:GITHUB_SHA.Substring(0, 7).ToLowerInvariant()
        $autoDevReleases = @(Get-AutoDevReleases)
        $headSha = $env:GITHUB_SHA.ToLowerInvariant()

        if ($env:GITHUB_EVENT_NAME -eq 'schedule' -and $autoDevReleases.Count -ge 1) {
            $latest = $autoDevReleases[0]
            $latestTag = [string]$latest.tag_name
            $latestSha = ''

            $prevEap = $ErrorActionPreference
            $ErrorActionPreference = 'Continue'
            $revListOut = & git rev-list -n 1 "refs/tags/$latestTag" 2>$null
            if ($LASTEXITCODE -eq 0) {
                $revFirst = @($revListOut) | Select-Object -First 1
                $candidate = ([string]$revFirst).Trim().ToLowerInvariant()
                if ($candidate -match '^[0-9a-f]{40}$') {
                    $latestSha = $candidate
                }
            }
            $ErrorActionPreference = $prevEap

            if ([string]::IsNullOrEmpty($latestSha)) {
                $tciProp = $latest.PSObject.Properties['target_commitish']
                if ($null -ne $tciProp -and ([string]$tciProp.Value -match '^[0-9a-fA-F]{40}$')) {
                    $latestSha = ([string]$tciProp.Value).ToLowerInvariant()
                }
            }
            if ([string]::IsNullOrEmpty($latestSha)) {
                if ($latestTag -match '\.g([0-9a-f]{7,})$') {
                    $suffix = [string]$Matches[1]
                    if ($headSha.StartsWith($suffix, [System.StringComparison]::Ordinal)) {
                        $latestSha = $headSha
                    }
                }
            }

            if (-not [string]::IsNullOrEmpty($latestSha) -and $latestSha -eq $headSha) {
                Write-Host "[SKIP] v3-dev HEAD $headSha already published as auto dev pre-release '$latestTag'."
                Write-MetaOutput -ShouldRun 'false' -Mode 'auto-dev' -Version ''
                return
            }
        }

        $best = $null
        $bestTag = ''
        $tagsOut = & git tag --list 'v*'
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to list local git tags (exit code $LASTEXITCODE)."
        }
        foreach ($rawTag in @($tagsOut)) {
            $tagName = ([string]$rawTag).Trim()
            if ($tagName -match '^v(\d+)\.(\d+)\.(\d+)$') {
                $maj = [int]$Matches[1]
                $min = [int]$Matches[2]
                $pat = [int]$Matches[3]
                if ($null -eq $best -or
                    $maj -gt $best.Major -or
                    ($maj -eq $best.Major -and ($min -gt $best.Minor -or ($min -eq $best.Minor -and $pat -gt $best.Patch)))) {
                    $best = [pscustomobject]@{ Major = $maj; Minor = $min; Patch = $pat }
                    $bestTag = $tagName
                }
            }
        }
        if ($null -eq $best) {
            $best = [pscustomobject]@{ Major = 0; Minor = 1; Patch = 0 }
        }
        $nextMinor = "$($best.Major).$($best.Minor + 1).0"

        if ([string]::IsNullOrEmpty($bestTag)) {
            $aheadOut = & git rev-list --count HEAD
        } else {
            $aheadOut = & git rev-list --count "$bestTag..HEAD"
        }
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to count commits ahead of '$bestTag' (exit code $LASTEXITCODE)."
        }
        $ahead = ([string](@($aheadOut) | Select-Object -First 1)).Trim()
        if ($ahead -notmatch '^\d+$') {
            throw "Invalid commit count '$ahead' from git rev-list --count."
        }
        $version = "v$nextMinor-0.dev.$ahead.g$sha7"

        if ($env:GITHUB_REF -ne 'refs/heads/v3-dev') {
            Write-Host "[INFO] Dry-run auto-dev mode on non-v3-dev ref '$env:GITHUB_REF'; publish and cleanup will be skipped."
        }
        $shouldRun = 'true'
    } else {
        $publishMode = 'ci'
        $shouldRun = 'true'
        $inputVer = if ($null -ne $env:INPUT_VERSION) { $env:INPUT_VERSION.Trim() } else { '' }
        if ($inputVer.Length -gt 0) {
            if ($inputVer -notmatch '^[A-Za-z0-9._-]+$' -or $inputVer.Contains('..')) {
                throw "Invalid version input '$inputVer': only [A-Za-z0-9._-] without '..' is allowed."
            }
            $version = $inputVer
        } else {
            $version = "ci-$($env:GITHUB_RUN_NUMBER)-$($env:GITHUB_SHA.Substring(0, 7))"
        }
    }

    Write-MetaOutput -ShouldRun $shouldRun -Mode $publishMode -Version $version
    Write-Host "[OK] mode=$publishMode should_run=$shouldRun version=$version"
}

function Publish-Release {
    $tag = $env:VERSION
    $zipExePath = $env:ZIP_EXE_PATH
    $zipAhkPath = $env:ZIP_AHK_PATH
    $sumsPath = 'dist/SHA256SUMS.txt'
    $notesFile = "docs/releases/$tag.md"
    $hasNotesFile = Test-Path -LiteralPath $notesFile -PathType Leaf

    $exists = $false
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    & gh release view $tag *> $null
    if ($LASTEXITCODE -eq 0) {
        $exists = $true
    }
    $ErrorActionPreference = $prevEap

    if ($exists) {
        Write-Host "[INFO] Release '$tag' already exists; uploading assets with --clobber..."
        & gh release upload $tag $zipExePath $zipAhkPath $sumsPath --clobber
        if ($LASTEXITCODE -ne 0) {
            throw "gh release upload failed with exit code $LASTEXITCODE."
        }
        if ($hasNotesFile) {
            Write-Host "[INFO] Updating release notes from '$notesFile'..."
            & gh release edit $tag --notes-file $notesFile
            if ($LASTEXITCODE -ne 0) {
                throw "gh release edit failed with exit code $LASTEXITCODE."
            }
        }
    } else {
        $argsList = @(
            'release', 'create', $tag,
            $zipExePath, $zipAhkPath, $sumsPath,
            '--title', "UCLC $tag"
        )
        if ($hasNotesFile) {
            Write-Host "[INFO] Using curated release notes from '$notesFile'."
            $argsList += @('--notes-file', $notesFile)
        } else {
            Write-Host "[INFO] No '$notesFile' found; falling back to --generate-notes."
            $argsList += '--generate-notes'
        }
        if ($tag.Contains('-')) {
            $argsList += '--prerelease'
        }
        if ($env:PUBLISH_MODE -eq 'auto-dev') {
            $argsList += @('--target', $env:GITHUB_SHA)
        }
        & gh @argsList
        if ($LASTEXITCODE -ne 0) {
            throw "gh release create failed with exit code $LASTEXITCODE."
        }
    }

    if ($env:PUBLISH_MODE -eq 'auto-dev') {
        $autoDevReleases = @(Get-AutoDevReleases)
        $expiredReleases = @($autoDevReleases | Select-Object -Skip 5 | Where-Object { [string]$_.tag_name -ne $tag })
        foreach ($oldRelease in $expiredReleases) {
            $oldTag = [string]$oldRelease.tag_name
            & gh release delete $oldTag --yes --cleanup-tag
            if ($LASTEXITCODE -ne 0) {
                throw "gh release delete failed for '$oldTag' with exit code $LASTEXITCODE."
            }
            Write-Host "[CLEANUP] Deleted expired auto dev pre-release '$oldTag' and tag."
        }
    }
}

switch ($Action) {
    'resolve' { Resolve-ReleaseMeta }
    'publish' { Publish-Release }
}
