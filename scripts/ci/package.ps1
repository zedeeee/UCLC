[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($env:AHK64_PATH) -or -not (Test-Path -LiteralPath $env:AHK64_PATH -PathType Leaf)) {
    throw "AHK64_PATH is missing or invalid: '$($env:AHK64_PATH)'."
}
if ([string]::IsNullOrWhiteSpace($env:AHK2EXE_PATH) -or -not (Test-Path -LiteralPath $env:AHK2EXE_PATH -PathType Leaf)) {
    throw "AHK2EXE_PATH is missing or invalid: '$($env:AHK2EXE_PATH)'."
}
if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
    throw 'RUNNER_TEMP environment variable is not set.'
}
if ([string]::IsNullOrWhiteSpace($env:GITHUB_ENV)) {
    throw 'GITHUB_ENV environment variable is not set.'
}

function Invoke-CapturedGuiTool {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$ArgumentList,
        [Parameter(Mandatory = $true)][string]$WorkingDirectory,
        [Parameter(Mandatory = $true)][string]$TempDir,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $runId = [Guid]::NewGuid().ToString('N')
    $stdoutLog = Join-Path $TempDir "$Label-stdout-$runId.log"
    $stderrLog = Join-Path $TempDir "$Label-stderr-$runId.log"
    try {
        $proc = Start-Process -FilePath $FilePath `
            -ArgumentList $ArgumentList `
            -WorkingDirectory $WorkingDirectory `
            -Wait -NoNewWindow -PassThru `
            -RedirectStandardOutput $stdoutLog `
            -RedirectStandardError $stderrLog

        if (Test-Path -LiteralPath $stdoutLog -PathType Leaf) {
            $outText = [System.IO.File]::ReadAllText($stdoutLog, [System.Text.Encoding]::UTF8)
            if (-not [string]::IsNullOrWhiteSpace($outText)) {
                Write-Host $outText.TrimEnd()
            }
        }
        if (Test-Path -LiteralPath $stderrLog -PathType Leaf) {
            $errText = [System.IO.File]::ReadAllText($stderrLog, [System.Text.Encoding]::UTF8)
            if (-not [string]::IsNullOrWhiteSpace($errText)) {
                [Console]::Error.WriteLine($errText.TrimEnd())
            }
        }
        if ($proc.ExitCode -ne 0) {
            throw "$Label failed with exit code $($proc.ExitCode)."
        }
    } finally {
        Remove-Item -LiteralPath $stdoutLog, $stderrLog -Force -ErrorAction SilentlyContinue
    }
}

function Copy-WhitelistedLicenses {
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot,
        [Parameter(Mandatory = $true)][string]$StageDir
    )
    $whitelistedLicenses = @('bifrost', 'yyjson')
    $stageLicensesDir = Join-Path $StageDir 'licenses'
    New-Item -ItemType Directory -Path $stageLicensesDir -Force | Out-Null
    foreach ($licName in $whitelistedLicenses) {
        $srcDir = Join-Path $RepoRoot (Join-Path 'licenses' $licName)
        if (-not (Test-Path -LiteralPath $srcDir -PathType Container)) {
            throw "Required license directory missing: 'licenses/$licName'."
        }
        $srcLicFile = Join-Path $srcDir 'LICENSE.txt'
        if (-not (Test-Path -LiteralPath $srcLicFile -PathType Leaf)) {
            throw "Required license file missing: 'licenses/$licName/LICENSE.txt'."
        }
        $destDir = Join-Path $stageLicensesDir $licName
        if (Test-Path -LiteralPath $destDir) {
            Remove-Item -LiteralPath $destDir -Recurse -Force
        }
        Copy-Item -LiteralPath $srcDir -Destination $destDir -Recurse -Force
    }
}

function Copy-NativeCoreBinary {
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot,
        [Parameter(Mandatory = $true)][string]$StageDir
    )
    $srcBin = Join-Path $RepoRoot 'bin\uclc-core.exe'
    if (-not (Test-Path -LiteralPath $srcBin -PathType Leaf)) {
        throw "Required native core binary missing: '$srcBin'."
    }
    $destBinDir = Join-Path $StageDir 'bin'
    New-Item -ItemType Directory -Path $destBinDir -Force | Out-Null
    Copy-Item -LiteralPath $srcBin -Destination (Join-Path $destBinDir 'uclc-core.exe') -Force
}

function Assert-StageContents {
    param(
        [Parameter(Mandatory = $true)][string]$StageDir,
        [Parameter(Mandatory = $true)][string[]]$RequiredFiles,
        [Parameter(Mandatory = $true)][string[]]$ForbiddenEntries,
        [Parameter(Mandatory = $true)][string]$EditionLabel
    )
    foreach ($req in $RequiredFiles) {
        $reqPath = Join-Path $StageDir $req
        if (-not (Test-Path -LiteralPath $reqPath -PathType Leaf)) {
            throw "Staging assertion failed ($EditionLabel): required file missing '$req'."
        }
    }
    foreach ($forb in $ForbiddenEntries) {
        $forbPath = Join-Path $StageDir $forb
        if (Test-Path -LiteralPath $forbPath) {
            throw "Staging assertion failed ($EditionLabel): forbidden entry present '$forb'."
        }
    }
    $leakedArtifacts = @(
        Get-ChildItem -LiteralPath $StageDir -Recurse -File -Force | Where-Object {
            $_.Extension -in @('.pdb', '.ilk', '.exp', '.lib') -or
            $_.Name -ieq 'uclc_core_tests.exe'
        }
    )
    if ($leakedArtifacts.Count -ne 0) {
        $leakedList = ($leakedArtifacts | ForEach-Object { $_.FullName }) -join ', '
        throw "Staging assertion failed ($EditionLabel): found unexpected native build/test artifact(s): $leakedList"
    }
}

$version = if ($null -ne $env:RESOLVED_VERSION) { $env:RESOLVED_VERSION.Trim() } else { '' }
if ([string]::IsNullOrEmpty($version)) {
    throw 'RESOLVED_VERSION is empty.'
}
if ($version -notmatch '^[A-Za-z0-9._+-]+$' -or $version.Contains('..')) {
    throw "Invalid resolved version label '$version'."
}

$repoRoot = (Get-Location).Path
$distDir = Join-Path $repoRoot 'dist'
if (Test-Path -LiteralPath $distDir) {
    Remove-Item -LiteralPath $distDir -Recurse -Force
}
New-Item -ItemType Directory -Path $distDir -Force | Out-Null

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)

$forbiddenEntries = @(
    '.git',
    'user-config',
    'docs',
    'scripts',
    'test',
    'tests',
    'scratch',
    '.agents',
    '.agmux-worktrees',
    '.gitattributes',
    'deps.lock.json',
    'Lib/Version.ahk',
    'native',
    'native/third_party',
    'native/deps.lock.json',
    'bin/uclc_core_tests.exe',
    'uclc_core_tests.exe',
    'licenses/doctest',
    'licenses/doctest/LICENSE.txt'
)

# --- A. Script Edition (UCLC-<version>-win-x64-ahk.zip) ---
$pkgAhkName = "UCLC-$version-win-x64-ahk"
$ahkStage = Join-Path $distDir $pkgAhkName
New-Item -ItemType Directory -Path $ahkStage -Force | Out-Null

$ahkCopyItems = @(
    'UCLC.ahk',
    'Lib',
    'Actions',
    'data',
    'icon',
    'LICENSE',
    'THIRD_PARTY_NOTICES.md'
)
foreach ($item in $ahkCopyItems) {
    $srcPath = Join-Path $repoRoot $item
    if (-not (Test-Path -LiteralPath $srcPath)) {
        throw "Required release source item missing: '$item'."
    }
    Copy-Item -LiteralPath $srcPath -Destination $ahkStage -Recurse -Force
}

$srcShellDir = Join-Path $repoRoot 'src\shell'
$hasSrcShell = Test-Path -LiteralPath $srcShellDir -PathType Container
if ($hasSrcShell) {
    $ahkSrcParent = Join-Path $ahkStage 'src'
    New-Item -ItemType Directory -Path $ahkSrcParent -Force | Out-Null
    $ahkSrcShellDest = Join-Path $ahkSrcParent 'shell'
    if (Test-Path -LiteralPath $ahkSrcShellDest) {
        Remove-Item -LiteralPath $ahkSrcShellDest -Recurse -Force
    }
    Copy-Item -LiteralPath $srcShellDir -Destination $ahkSrcShellDest -Recurse -Force
}

Copy-NativeCoreBinary -RepoRoot $repoRoot -StageDir $ahkStage
Copy-WhitelistedLicenses -RepoRoot $repoRoot -StageDir $ahkStage

$coreAhkPath = Join-Path $ahkStage 'Lib/UCLC_Core.ahk'
$coreContent = [System.IO.File]::ReadAllText($coreAhkPath, [System.Text.Encoding]::UTF8)
$anchorPattern = '(?m)^([ \t]*static _BUILD_VERSION := )"[^"]*"( ; @CI_INJECT_VERSION\r?)$'
$anchorMatches = [regex]::Matches($coreContent, $anchorPattern)
if ($anchorMatches.Count -ne 1) {
    throw "Version injection failed: expected exactly 1 @CI_INJECT_VERSION anchor in Lib/UCLC_Core.ahk, found $($anchorMatches.Count)."
}
$safeVersion = $version.Replace('$', '$$')
$injected = [regex]::Replace($coreContent, $anchorPattern, "`${1}`"$safeVersion`"`${2}", 1)
[System.IO.File]::WriteAllText($coreAhkPath, $injected, $utf8NoBom)

$ahkRequiredFiles = @(
    'UCLC.ahk',
    'Lib/UCLC_Core.ahk',
    'Lib/Bifrost/Bifrost64.dll',
    'Lib/Bifrost/Bifrost.ahk',
    'bin/uclc-core.exe',
    'Actions/catia_edge_advisor/vbs/common.vbs',
    'Actions/catia_edge_advisor/vbs/scan_edges.vbs',
    'Actions/catia_edge_advisor/vbs/ensure_faces.vbs',
    'Actions/catia_edge_advisor/vbs/apply_selection.vbs',
    'LICENSE',
    'THIRD_PARTY_NOTICES.md',
    'licenses/bifrost/LICENSE.txt',
    'licenses/bifrost/NOTICE.txt',
    'licenses/yyjson/LICENSE.txt'
)
if ($hasSrcShell) {
    $ahkRequiredFiles += 'src/shell/RpcClient.ahk'
}
Assert-StageContents -StageDir $ahkStage -RequiredFiles $ahkRequiredFiles -ForbiddenEntries @($forbiddenEntries + 'UCLC.exe') -EditionLabel 'ahk'

$stagedEntryAhk = Join-Path $ahkStage 'UCLC.ahk'
Invoke-CapturedGuiTool `
    -FilePath $env:AHK64_PATH `
    -ArgumentList @('/validate', '/ErrorStdOut=UTF-8', ('"' + $stagedEntryAhk + '"')) `
    -WorkingDirectory $ahkStage `
    -TempDir $env:RUNNER_TEMP `
    -Label 'ahk-stage-validate'
Write-Host "[OK] Validated injected staging script '$stagedEntryAhk'"

$zipAhkName = "$pkgAhkName.zip"
$zipAhkRel = "dist/$zipAhkName"
$zipAhkAbs = Join-Path $distDir $zipAhkName
Compress-Archive -LiteralPath $ahkStage -DestinationPath $zipAhkAbs -Force

# --- B. Portable Compiled Edition (UCLC-<version>-win-x64-exe.zip) ---
$pkgExeName = "UCLC-$version-win-x64-exe"
$exeStage = Join-Path $distDir $pkgExeName
$exeBifrostDir = Join-Path $exeStage 'Lib/Bifrost'
New-Item -ItemType Directory -Path $exeBifrostDir -Force | Out-Null

$compileSrc = Join-Path $env:RUNNER_TEMP 'uclc-compile-src'
if (Test-Path -LiteralPath $compileSrc) {
    Remove-Item -LiteralPath $compileSrc -Recurse -Force
}
New-Item -ItemType Directory -Path $compileSrc -Force | Out-Null

try {
    Get-ChildItem -LiteralPath $ahkStage -Force | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $compileSrc -Recurse -Force
    }

    if ($version -match '^v?(\d+)\.(\d+)\.(\d+)') {
        $winFileVer = "$($Matches[1]).$($Matches[2]).$($Matches[3]).0"
    } else {
        $runNum = 0
        if (-not [int]::TryParse($env:GITHUB_RUN_NUMBER, [ref]$runNum)) {
            $runNum = 0
        }
        $clampedRun = [Math]::Max(0, [Math]::Min(65535, $runNum))
        $winFileVer = "0.0.0.$clampedRun"
    }

    $compileEntry = Join-Path $compileSrc 'UCLC.ahk'
    $entryContent = [System.IO.File]::ReadAllText($compileEntry, [System.Text.Encoding]::UTF8)
    $entryNewline = if ($entryContent.Contains("`r`n")) { "`r`n" } else { "`n" }
    $directivesHeader = ";@Ahk2Exe-SetFileVersion $winFileVer$entryNewline;@Ahk2Exe-SetProductVersion $version$entryNewline"
    [System.IO.File]::WriteAllText($compileEntry, $directivesHeader + $entryContent, $utf8NoBom)

    $compileIcon = Join-Path $compileSrc 'icon/UCLC.ico'
    if (-not (Test-Path -LiteralPath $compileIcon -PathType Leaf)) {
        throw "Required compiler icon missing: '$compileIcon'."
    }

    $exeOut = Join-Path $exeStage 'UCLC.exe'
    $ahk2ExeArgs = @(
        '/in', ('"' + $compileEntry + '"'),
        '/out', ('"' + $exeOut + '"'),
        '/icon', ('"' + $compileIcon + '"'),
        '/base', ('"' + $env:AHK64_PATH + '"'),
        '/ahk', ('"' + $env:AHK64_PATH + '"'),
        '/silent', 'verbose'
    )
    Invoke-CapturedGuiTool `
        -FilePath $env:AHK2EXE_PATH `
        -ArgumentList $ahk2ExeArgs `
        -WorkingDirectory $compileSrc `
        -TempDir $env:RUNNER_TEMP `
        -Label 'ahk2exe-compile'

    if (-not (Test-Path -LiteralPath $exeOut -PathType Leaf)) {
        throw "Compilation assertion failed: '$exeOut' was not produced."
    }

    $exeVerInfo = (Get-Item -LiteralPath $exeOut).VersionInfo
    Write-Host "[INFO] Compiled UCLC.exe metadata: FileVersion='$($exeVerInfo.FileVersion)' ProductVersion='$($exeVerInfo.ProductVersion)'"
    if ($exeVerInfo.FileVersion -ne $winFileVer) {
        throw "Compiled UCLC.exe FileVersion mismatch: expected '$winFileVer', got '$($exeVerInfo.FileVersion)'."
    }
    if ($exeVerInfo.ProductVersion -ne $version) {
        throw "Compiled UCLC.exe ProductVersion mismatch: expected '$version', got '$($exeVerInfo.ProductVersion)'."
    }
} finally {
    if (Test-Path -LiteralPath $compileSrc) {
        Remove-Item -LiteralPath $compileSrc -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$srcBifrostDll = Join-Path $repoRoot 'Lib/Bifrost/Bifrost64.dll'
if (-not (Test-Path -LiteralPath $srcBifrostDll -PathType Leaf)) {
    throw "Required runtime DLL missing: '$srcBifrostDll'."
}
Copy-Item -LiteralPath $srcBifrostDll -Destination (Join-Path $exeBifrostDir 'Bifrost64.dll') -Force

Copy-NativeCoreBinary -RepoRoot $repoRoot -StageDir $exeStage

$exeCopyItems = @(
    'data',
    'icon',
    'LICENSE',
    'THIRD_PARTY_NOTICES.md'
)
foreach ($item in $exeCopyItems) {
    $srcPath = Join-Path $repoRoot $item
    if (-not (Test-Path -LiteralPath $srcPath)) {
        throw "Required release source item missing for exe edition: '$item'."
    }
    Copy-Item -LiteralPath $srcPath -Destination $exeStage -Recurse -Force
}

Copy-WhitelistedLicenses -RepoRoot $repoRoot -StageDir $exeStage

$exeVbsSrc = Join-Path $repoRoot 'Actions/catia_edge_advisor/vbs'
if (-not (Test-Path -LiteralPath $exeVbsSrc -PathType Container)) {
    throw "Required release source item missing for exe edition: 'Actions/catia_edge_advisor/vbs'."
}
$exeVbsParent = Join-Path $exeStage 'Actions/catia_edge_advisor'
New-Item -ItemType Directory -Path $exeVbsParent -Force | Out-Null
Copy-Item -LiteralPath $exeVbsSrc -Destination (Join-Path $exeVbsParent 'vbs') -Recurse -Force

$exeRequiredFiles = @(
    'UCLC.exe',
    'Lib/Bifrost/Bifrost64.dll',
    'bin/uclc-core.exe',
    'Actions/catia_edge_advisor/vbs/common.vbs',
    'Actions/catia_edge_advisor/vbs/scan_edges.vbs',
    'Actions/catia_edge_advisor/vbs/ensure_faces.vbs',
    'Actions/catia_edge_advisor/vbs/apply_selection.vbs',
    'data/commands.example.json',
    'icon/UCLC.ico',
    'icon/UCLC_gray.ico',
    'LICENSE',
    'THIRD_PARTY_NOTICES.md',
    'licenses/bifrost/LICENSE.txt',
    'licenses/bifrost/NOTICE.txt',
    'licenses/yyjson/LICENSE.txt'
)
Assert-StageContents -StageDir $exeStage -RequiredFiles $exeRequiredFiles -ForbiddenEntries $forbiddenEntries -EditionLabel 'exe'

$leakedAhk = @(Get-ChildItem -LiteralPath $exeStage -Filter '*.ahk' -Recurse)
if ($leakedAhk.Count -ne 0) {
    $leakedList = ($leakedAhk | ForEach-Object { $_.FullName }) -join ', '
    throw "Staging assertion failed (exe): found unexpected .ahk files: $leakedList"
}

$zipExeName = "$pkgExeName.zip"
$zipExeRel = "dist/$zipExeName"
$zipExeAbs = Join-Path $distDir $zipExeName
Compress-Archive -LiteralPath $exeStage -DestinationPath $zipExeAbs -Force

# --- C. Unified SHA256SUMS.txt & GITHUB_ENV ---
$hashAhk = (Get-FileHash -LiteralPath $zipAhkAbs -Algorithm SHA256).Hash.ToLowerInvariant()
$hashExe = (Get-FileHash -LiteralPath $zipExeAbs -Algorithm SHA256).Hash.ToLowerInvariant()
$sumsPath = Join-Path $distDir 'SHA256SUMS.txt'
$sumsContent = "$hashAhk  $zipAhkName`n$hashExe  $zipExeName`n"
[System.IO.File]::WriteAllText($sumsPath, $sumsContent, $utf8NoBom)

$envLines = @(
    "VERSION=$version",
    "ZIP_AHK_NAME=$zipAhkName",
    "ZIP_AHK_PATH=$zipAhkRel",
    "ZIP_EXE_NAME=$zipExeName",
    "ZIP_EXE_PATH=$zipExeRel"
) -join "`n"
[System.IO.File]::AppendAllText($env:GITHUB_ENV, "$envLines`n", $utf8NoBom)

Write-Host "[OK] Packaged $zipAhkRel (SHA-256: $hashAhk)"
Write-Host "[OK] Packaged $zipExeRel (SHA-256: $hashExe)"
