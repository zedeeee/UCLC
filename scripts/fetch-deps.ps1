[CmdletBinding()]
param(
    [string]$Arch = 'win-x64',
    [switch]$Force,
    [switch]$VerifyAttestation,
    [switch]$ExportLicenses,
    [string]$LockFile = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Enable TLS 1.2 for Windows PowerShell 5.1 compatibility
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    # Ignore on runtimes where ServicePointManager is unavailable
}

Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-JsonProp {
    param(
        [Parameter(Mandatory = $true)]$Object,
        [Parameter(Mandatory = $true)][string]$Name,
        $Default = $null
    )
    if ($null -eq $Object) {
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($null -eq $prop) {
        return $Default
    }
    return $prop.Value
}

function Assert-ValidSha256 {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Hash,
        [Parameter(Mandatory = $true)][string]$Label
    )
    if ([string]::IsNullOrWhiteSpace($Hash) -or ($Hash -notmatch '^[0-9a-fA-F]{64}$')) {
        throw "Invalid SHA-256 for ${Label}: '$Hash' (expected 64 hex characters)."
    }
    return $Hash.ToLowerInvariant()
}

function Assert-SafeHttpsUrl {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$Url,
        [Parameter(Mandatory = $true)][string]$Label,
        [switch]$ForbidLatestRelease
    )
    if ([string]::IsNullOrWhiteSpace($Url)) {
        throw "Empty URL for ${Label}."
    }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url, [UriKind]::Absolute, [ref]$parsed)) {
        throw "Invalid URL for ${Label}: '$Url'."
    }
    if ($parsed.Scheme -ne 'https') {
        throw "URL for ${Label} must use https:// scheme: '$Url'."
    }
    if ([string]::IsNullOrWhiteSpace($parsed.Host)) {
        throw "URL for ${Label} has an empty host: '$Url'."
    }
    if ($ForbidLatestRelease -and ($Url -imatch 'releases/latest')) {
        throw "URL for ${Label} must not reference 'releases/latest': '$Url'."
    }
    return $Url
}

function Assert-SafeArchivePath {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$ArchivePath
    )
    if ([string]::IsNullOrWhiteSpace($ArchivePath)) {
        throw 'Archive path must not be empty.'
    }
    if ($ArchivePath.IndexOf([char]0) -ge 0) {
        throw "Archive path contains NUL character: '$ArchivePath'."
    }
    if ($ArchivePath.StartsWith('/') -or $ArchivePath.StartsWith('\')) {
        throw "Archive path must not start with '/' or '\': '$ArchivePath'."
    }
    if ($ArchivePath.Contains(':')) {
        throw "Archive path must not contain ':': '$ArchivePath'."
    }

    $normalized = $ArchivePath.Replace('\', '/')
    if ($normalized.EndsWith('/')) {
        throw "Archive path must reference a file, not a directory: '$ArchivePath'."
    }

    $segments = $normalized.Split('/')
    foreach ($seg in $segments) {
        if ([string]::IsNullOrEmpty($seg) -or $seg -eq '.' -or $seg -eq '..') {
            throw "Unsafe archive path segment '$seg' in '$ArchivePath'."
        }
    }
    return $normalized
}

function Resolve-RepoTargetPath {
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string]$TargetPath
    )
    if ([string]::IsNullOrWhiteSpace($TargetPath)) {
        throw 'Target path must not be empty.'
    }
    if ($TargetPath.IndexOf([char]0) -ge 0) {
        throw "Target path contains NUL character: '$TargetPath'."
    }
    if ($TargetPath.StartsWith('/') -or $TargetPath.StartsWith('\')) {
        throw "Target path must be relative to repository root: '$TargetPath'."
    }
    if ($TargetPath.Contains(':') -or [IO.Path]::IsPathRooted($TargetPath)) {
        throw "Target path must not be rooted or contain drive letters: '$TargetPath'."
    }

    $normalizedRel = $TargetPath.Replace('\', '/')
    foreach ($seg in $normalizedRel.Split('/')) {
        if ([string]::IsNullOrEmpty($seg) -or $seg -eq '.' -or $seg -eq '..') {
            throw "Unsafe target path segment '$seg' in '$TargetPath'."
        }
    }

    $fullRoot = [IO.Path]::GetFullPath($RepoRoot).TrimEnd([IO.Path]::DirectorySeparatorChar, [IO.Path]::AltDirectorySeparatorChar)
    $rootPrefix = $fullRoot + [IO.Path]::DirectorySeparatorChar
    $combined = Join-Path $fullRoot ($normalizedRel.Replace('/', [IO.Path]::DirectorySeparatorChar))
    $fullTarget = [IO.Path]::GetFullPath($combined)

    if (-not $fullTarget.StartsWith($rootPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Target path escapes repository root: '$TargetPath' -> '$fullTarget'."
    }
    return $fullTarget
}

function Get-FileSha256 {
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = $null
    try {
        $stream = [IO.File]::OpenRead($Path)
        $hashBytes = $sha.ComputeHash($stream)
        return ([BitConverter]::ToString($hashBytes).Replace('-', '')).ToLowerInvariant()
    } finally {
        if ($null -ne $stream) { $stream.Dispose() }
        $sha.Dispose()
    }
}

function Test-NoProxyMatch {
    param(
        [Parameter(Mandatory = $true)][string]$TargetHost
    )
    $noProxyRaw = $env:NO_PROXY
    if ([string]::IsNullOrWhiteSpace($noProxyRaw)) {
        $noProxyRaw = $env:no_proxy
    }
    if ([string]::IsNullOrWhiteSpace($noProxyRaw)) {
        return $false
    }

    foreach ($entry in $noProxyRaw.Split(',')) {
        $pattern = $entry.Trim()
        if ([string]::IsNullOrWhiteSpace($pattern)) { continue }
        if ($pattern -eq '*') { return $true }
        $clean = $pattern.TrimStart('.')
        if ($TargetHost.Equals($clean, [StringComparison]::OrdinalIgnoreCase) -or
            $TargetHost.EndsWith('.' + $clean, [StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }
    return $false
}

function Get-ProxyForUri {
    param(
        [Parameter(Mandatory = $true)][Uri]$Uri
    )
    if (Test-NoProxyMatch -TargetHost $Uri.Host) {
        return $null
    }

    $proxy = $null
    if ($Uri.Scheme -eq 'https') {
        $proxy = $env:HTTPS_PROXY
        if ([string]::IsNullOrWhiteSpace($proxy)) {
            $proxy = $env:https_proxy
        }
    } elseif ($Uri.Scheme -eq 'http') {
        $proxy = $env:HTTP_PROXY
        if ([string]::IsNullOrWhiteSpace($proxy)) {
            $proxy = $env:http_proxy
        }
    }

    if ([string]::IsNullOrWhiteSpace($proxy)) {
        return $null
    }
    return $proxy.Trim()
}

function Invoke-SafeDownload {
    param(
        [Parameter(Mandatory = $true)][string]$Url,
        [Parameter(Mandatory = $true)][string]$OutFile
    )
    $parsedUri = [Uri]$Url
    $proxyUrl = Get-ProxyForUri -Uri $parsedUri

    $params = @{
        Uri     = $Url
        OutFile = $OutFile
    }
    if ($PSVersionTable.PSVersion.Major -lt 6) {
        $params['UseBasicParsing'] = $true
    }
    if ($null -ne $proxyUrl) {
        $params['Proxy'] = $proxyUrl
    }

    $prevProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        Invoke-WebRequest @params | Out-Null
    } finally {
        $ProgressPreference = $prevProgress
    }
}

function Invoke-GhAttestationVerify {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string]$Repo
    )
    if ($null -eq (Get-Command 'gh' -ErrorAction SilentlyContinue)) {
        throw "GitHub CLI ('gh') is required for -VerifyAttestation when attestation is enabled in lockfile."
    }
    if ([string]::IsNullOrWhiteSpace($Repo)) {
        throw 'Lockfile dependency repo is empty; cannot run gh attestation verify.'
    }

    Write-Host "[INFO] Verifying attestation for '$FilePath' against repo '$Repo'..."
    & gh attestation verify $FilePath -R $Repo
    if ($LASTEXITCODE -ne 0) {
        throw "gh attestation verify failed for '$FilePath' (repo: '$Repo', exit code: $LASTEXITCODE)."
    }
}

function Extract-ZipEntryToFile {
    param(
        [Parameter(Mandatory = $true)][System.IO.Compression.ZipArchiveEntry]$Entry,
        [Parameter(Mandatory = $true)][string]$DestinationPath
    )
    $inStream = $null
    $outStream = $null
    try {
        $inStream = $Entry.Open()
        $outStream = [IO.File]::Create($DestinationPath)
        $inStream.CopyTo($outStream)
    } finally {
        if ($null -ne $outStream) { $outStream.Dispose() }
        if ($null -ne $inStream) { $inStream.Dispose() }
    }
}

function Move-FileAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$StageFile,
        [Parameter(Mandatory = $true)][string]$TargetPath,
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$TempTracker
    )
    $parentDir = [IO.Path]::GetDirectoryName($TargetPath)
    if (-not (Test-Path -LiteralPath $parentDir)) {
        New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
    }

    $tmpName = '.' + [IO.Path]::GetFileName($TargetPath) + '.tmp.' + [Guid]::NewGuid().ToString('N')
    $tmpTarget = Join-Path $parentDir $tmpName
    $TempTracker.Add($tmpTarget)

    [IO.File]::Copy($StageFile, $tmpTarget, $true)
    if (Test-Path -LiteralPath $TargetPath) {
        [IO.File]::Replace($tmpTarget, $TargetPath, [NullString]::Value, $true)
    } else {
        [IO.File]::Move($tmpTarget, $TargetPath)
    }
    [void]$TempTracker.Remove($tmpTarget)
}

try {
    $repoRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    if ([string]::IsNullOrWhiteSpace($LockFile)) {
        $resolvedLockFile = Join-Path $repoRoot 'deps.lock.json'
    } else {
        $resolvedLockFile = [IO.Path]::GetFullPath($LockFile)
    }

    if (-not (Test-Path -LiteralPath $resolvedLockFile -PathType Leaf)) {
        throw "Lockfile not found: '$resolvedLockFile'."
    }

    $rawJson = [IO.File]::ReadAllText($resolvedLockFile, [System.Text.Encoding]::UTF8)
    $lock = $rawJson | ConvertFrom-Json

    $schemaVersion = Get-JsonProp -Object $lock -Name 'schema_version'
    if ($schemaVersion -ne 1) {
        throw "Unsupported lockfile schema_version: '$schemaVersion' (expected 1)."
    }

    $dependencies = @(Get-JsonProp -Object $lock -Name 'dependencies' -Default @())
    if ($dependencies.Count -eq 0) {
        throw "Lockfile contains no dependencies: '$resolvedLockFile'."
    }

    $cacheRoot = Join-Path $repoRoot '.deps-cache'

    foreach ($dep in $dependencies) {
        $depName = [string](Get-JsonProp -Object $dep -Name 'name' -Default '')
        $depVersion = [string](Get-JsonProp -Object $dep -Name 'version' -Default '')
        $depRepo = [string](Get-JsonProp -Object $dep -Name 'repo' -Default '')
        if ([string]::IsNullOrWhiteSpace($depName) -or [string]::IsNullOrWhiteSpace($depVersion)) {
            throw 'Dependency entry must specify non-empty name and version.'
        }

        $artifactsObj = Get-JsonProp -Object $dep -Name 'artifacts'
        if ($null -eq $artifactsObj) {
            throw "Dependency '$depName' is missing 'artifacts'."
        }
        $artifact = Get-JsonProp -Object $artifactsObj -Name $Arch
        if ($null -eq $artifact) {
            throw "Dependency '$depName' ($depVersion) has no artifact defined for arch '$Arch'."
        }

        $zipUrl = Assert-SafeHttpsUrl -Url ([string](Get-JsonProp -Object $artifact -Name 'zip_url' -Default '')) -Label "$depName.artifacts.$Arch.zip_url" -ForbidLatestRelease
        $expectedZipSha = Assert-ValidSha256 -Hash ([string](Get-JsonProp -Object $artifact -Name 'zip_sha256' -Default '')) -Label "$depName.artifacts.$Arch.zip_sha256"

        $attObj = Get-JsonProp -Object $dep -Name 'attestation'
        $attEnabled = [bool](Get-JsonProp -Object $attObj -Name 'enabled' -Default $false)
        $attTarget = [string](Get-JsonProp -Object $attObj -Name 'target' -Default 'zip')
        if ($attTarget -notin @('zip', 'extract', 'both')) {
            throw "Dependency '$depName' has unsupported attestation.target '$attTarget' (expected zip, extract, or both)."
        }

        $extractRaw = @(Get-JsonProp -Object $artifact -Name 'extract' -Default @())
        if ($extractRaw.Count -eq 0) {
            throw "Dependency '$depName' ($Arch) must declare at least one extract entry."
        }

        $plannedItems = New-Object System.Collections.Generic.List[object]
        $seenTargets = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)

        foreach ($entry in $extractRaw) {
            $safeArchPath = Assert-SafeArchivePath -ArchivePath ([string](Get-JsonProp -Object $entry -Name 'archive_path' -Default ''))
            $targetRel = [string](Get-JsonProp -Object $entry -Name 'target_path' -Default '')
            $resolvedTarget = Resolve-RepoTargetPath -RepoRoot $repoRoot -TargetPath $targetRel
            if (-not $seenTargets.Add($resolvedTarget)) {
                throw "Duplicate target_path in lockfile for '$depName': '$targetRel'."
            }
            $expectedSha = Assert-ValidSha256 -Hash ([string](Get-JsonProp -Object $entry -Name 'sha256' -Default '')) -Label "$depName.extract($targetRel).sha256"

            $plannedItems.Add([PSCustomObject]@{
                Kind         = 'extract'
                Name         = $safeArchPath
                SourceType   = 'archive'
                ArchivePath  = $safeArchPath
                RawUrl       = ''
                TargetRel    = $targetRel
                TargetPath   = $resolvedTarget
                ExpectedSha  = $expectedSha
                StageFile    = ''
            })
        }

        if ($ExportLicenses) {
            $licenseRaw = @(Get-JsonProp -Object $dep -Name 'license_files' -Default @())
            foreach ($lic in $licenseRaw) {
                $licName = [string](Get-JsonProp -Object $lic -Name 'name' -Default 'license')
                $sourceType = [string](Get-JsonProp -Object $lic -Name 'source_type' -Default 'archive')
                if ($sourceType -notin @('archive', 'archive_or_raw', 'raw')) {
                    throw "Unsupported license_files.source_type '$sourceType' for '$depName/$licName'."
                }

                $safeArchPath = ''
                if ($sourceType -in @('archive', 'archive_or_raw')) {
                    $safeArchPath = Assert-SafeArchivePath -ArchivePath ([string](Get-JsonProp -Object $lic -Name 'archive_path' -Default ''))
                }

                $rawUrlVal = [string](Get-JsonProp -Object $lic -Name 'raw_url' -Default '')
                if ($sourceType -eq 'raw' -or (-not [string]::IsNullOrWhiteSpace($rawUrlVal))) {
                    $rawUrlVal = Assert-SafeHttpsUrl -Url $rawUrlVal -Label "$depName.license_files($licName).raw_url"
                }

                $targetRel = [string](Get-JsonProp -Object $lic -Name 'target_path' -Default '')
                $resolvedTarget = Resolve-RepoTargetPath -RepoRoot $repoRoot -TargetPath $targetRel
                if (-not $seenTargets.Add($resolvedTarget)) {
                    throw "Duplicate target_path in lockfile for '$depName': '$targetRel'."
                }
                $expectedSha = Assert-ValidSha256 -Hash ([string](Get-JsonProp -Object $lic -Name 'sha256' -Default '')) -Label "$depName.license_files($licName).sha256"

                $plannedItems.Add([PSCustomObject]@{
                    Kind         = 'license'
                    Name         = $licName
                    SourceType   = $sourceType
                    ArchivePath  = $safeArchPath
                    RawUrl       = $rawUrlVal
                    TargetRel    = $targetRel
                    TargetPath   = $resolvedTarget
                    ExpectedSha  = $expectedSha
                    StageFile    = ''
                })
            }
        }

        # Idempotent check before downloading
        if (-not $Force) {
            $allUpToDate = $true
            foreach ($item in $plannedItems) {
                if (-not (Test-Path -LiteralPath $item.TargetPath -PathType Leaf)) {
                    $allUpToDate = $false
                    break
                }
                $actualSha = Get-FileSha256 -Path $item.TargetPath
                if ($actualSha -ne $item.ExpectedSha) {
                    $allUpToDate = $false
                    break
                }
            }
            if ($allUpToDate) {
                Write-Host "[OK] $depName ($depVersion, $Arch) up-to-date, skipped download"
                continue
            }
        }

        $tempDir = Join-Path $cacheRoot ('tmp-' + [Guid]::NewGuid().ToString('N'))
        $stageDir = Join-Path $tempDir 'stage'
        $zipArchive = $null
        $createdTmpTargets = New-Object System.Collections.Generic.List[string]

        try {
            New-Item -ItemType Directory -Path $stageDir -Force | Out-Null
            $zipPath = Join-Path $tempDir 'artifact.zip'

            Write-Host "[INFO] Downloading $depName ($depVersion, $Arch)..."
            Invoke-SafeDownload -Url $zipUrl -OutFile $zipPath

            # Level 1 verification: Zip SHA-256
            $actualZipSha = Get-FileSha256 -Path $zipPath
            if ($actualZipSha -ne $expectedZipSha) {
                throw "Zip SHA-256 mismatch for $depName ($depVersion, $Arch). Expected: $expectedZipSha, Actual: $actualZipSha."
            }
            Write-Host "[OK] Zip SHA-256 verified for $depName ($depVersion, $Arch)"

            # Optional attestation verification (zip stage)
            if ($VerifyAttestation) {
                if ($attEnabled) {
                    if ($attTarget -in @('zip', 'both')) {
                        Invoke-GhAttestationVerify -FilePath $zipPath -Repo $depRepo
                    }
                } else {
                    Write-Host "[INFO] Attestation disabled in lockfile for $depName@$depVersion, skipping gh attestation verify."
                }
            }

            # Open zip and build strict normalized path index (no full extraction, Zip Slip immune)
            $zipArchive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
            $entryIndex = @{}
            $duplicateEntries = New-Object System.Collections.Generic.HashSet[string] ([StringComparer]::Ordinal)

            foreach ($zEntry in $zipArchive.Entries) {
                $rawFullName = $zEntry.FullName
                if ([string]::IsNullOrEmpty($rawFullName) -or $rawFullName.EndsWith('/') -or $rawFullName.EndsWith('\')) {
                    continue
                }
                $normFullName = $rawFullName.Replace('\', '/')
                if ($entryIndex.ContainsKey($normFullName)) {
                    [void]$duplicateEntries.Add($normFullName)
                } else {
                    $entryIndex[$normFullName] = $zEntry
                }
            }

            # Whitelist extraction + Level 2 SHA-256 verification into staging directory
            $idx = 0
            foreach ($item in $plannedItems) {
                $stageFile = Join-Path $stageDir ("item-$idx.bin")
                $idx++
                $item.StageFile = $stageFile

                if ($item.SourceType -eq 'raw') {
                    Write-Host "[INFO] Downloading raw license file '$($item.Name)' for $depName..."
                    Invoke-SafeDownload -Url $item.RawUrl -OutFile $stageFile
                } else {
                    if ($duplicateEntries.Contains($item.ArchivePath)) {
                        throw "Archive contains duplicate entries for whitelisted path '$($item.ArchivePath)' in $depName."
                    }

                    if ($entryIndex.ContainsKey($item.ArchivePath)) {
                        $matchedEntry = $entryIndex[$item.ArchivePath]
                        [void](Assert-SafeArchivePath -ArchivePath $matchedEntry.FullName)
                        Extract-ZipEntryToFile -Entry $matchedEntry -DestinationPath $stageFile
                    } elseif ($item.SourceType -eq 'archive_or_raw' -and (-not [string]::IsNullOrWhiteSpace($item.RawUrl))) {
                        Write-Host "[INFO] '$($item.ArchivePath)' not found in archive; falling back to raw_url for '$($item.Name)'..."
                        Invoke-SafeDownload -Url $item.RawUrl -OutFile $stageFile
                    } else {
                        throw "Whitelisted archive entry not found: '$($item.ArchivePath)' in $depName ($depVersion, $Arch)."
                    }
                }

                $actualItemSha = Get-FileSha256 -Path $stageFile
                if ($actualItemSha -ne $item.ExpectedSha) {
                    throw "SHA-256 mismatch for '$($item.TargetRel)' ($depName). Expected: $($item.ExpectedSha), Actual: $actualItemSha."
                }
            }

            # Optional attestation verification (extract stage, before atomic commit)
            if ($VerifyAttestation -and $attEnabled -and ($attTarget -in @('extract', 'both'))) {
                foreach ($item in $plannedItems) {
                    if ($item.Kind -eq 'extract') {
                        Invoke-GhAttestationVerify -FilePath $item.StageFile -Repo $depRepo
                    }
                }
            }

            # All verifications passed; atomically commit every staged file to target_path
            foreach ($item in $plannedItems) {
                if ((-not $Force) -and (Test-Path -LiteralPath $item.TargetPath -PathType Leaf)) {
                    $existingSha = Get-FileSha256 -Path $item.TargetPath
                    if ($existingSha -eq $item.ExpectedSha) {
                        Write-Host "[OK] $($item.TargetRel) already up-to-date, skipped overwrite"
                        continue
                    }
                }
                Move-FileAtomic -StageFile $item.StageFile -TargetPath $item.TargetPath -TempTracker $createdTmpTargets
                Write-Host "[OK] Verified and installed $($item.TargetRel)"
            }
        } finally {
            if ($null -ne $zipArchive) {
                $zipArchive.Dispose()
            }
            foreach ($leftover in @($createdTmpTargets)) {
                if (Test-Path -LiteralPath $leftover) {
                    Remove-Item -LiteralPath $leftover -Force -ErrorAction SilentlyContinue
                }
            }
            if (Test-Path -LiteralPath $tempDir) {
                Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
            }
            if (Test-Path -LiteralPath $cacheRoot) {
                $remaining = @(Get-ChildItem -LiteralPath $cacheRoot -Force -ErrorAction SilentlyContinue)
                if ($remaining.Count -eq 0) {
                    Remove-Item -LiteralPath $cacheRoot -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
} catch {
    [Console]::Error.WriteLine("[ERROR] $($_.Exception.Message)")
    exit 1
}
