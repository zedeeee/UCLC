[CmdletBinding()]
param(
    [string]$AhkPath = '',
    [switch]$SkipUnitTests,
    [switch]$StrictCatch,
    [switch]$SkipModal,
    [switch]$WithNative,
    [switch]$SkipNative
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$script:LastAhkOutput = @()

if ([string]::IsNullOrWhiteSpace($AhkPath)) {
    $candidates = @()
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\AutoHotkey\v2\AutoHotkey64.exe')
    }
    $candidates += 'C:\Program Files\AutoHotkey\v2\AutoHotkey64.exe'
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $AhkPath = $candidate
            break
        }
    }
    if ([string]::IsNullOrWhiteSpace($AhkPath)) {
        throw "AutoHotkey64.exe not found. Searched: $($candidates -join '; '). Pass -AhkPath explicitly."
    }
} else {
    if (-not (Test-Path -LiteralPath $AhkPath -PathType Leaf)) {
        throw "AutoHotkey64.exe not found at -AhkPath: $AhkPath"
    }
}

$env:PYTHONUTF8 = '1'
$env:PYTHONIOENCODING = 'utf-8'

function Invoke-Ahk {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$WorkDir,
        [Parameter(Mandatory = $true)][string]$Label
    )
    $stdoutPath = [System.IO.Path]::GetTempFileName()
    $stderrPath = [System.IO.Path]::GetTempFileName()
    try {
        $proc = Start-Process -FilePath $FilePath -ArgumentList $Arguments -WorkingDirectory $WorkDir -Wait -NoNewWindow -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        $exitCode = $proc.ExitCode
        $stdout = $null
        $stderr = $null
        if (Test-Path -LiteralPath $stdoutPath) {
            $stdout = Get-Content -LiteralPath $stdoutPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $stderrPath) {
            $stderr = Get-Content -LiteralPath $stderrPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        }
        $lines = @()
        if ($null -ne $stdout) {
            $lines += @($stdout -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        }
        if ($null -ne $stderr) {
            $lines += @($stderr -split '\r?\n' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        }
        $script:LastAhkOutput = $lines
        foreach ($line in $lines) {
            Write-Host $line
        }
        if ($null -eq $exitCode) {
            $exitCode = 1
        }
        return [int]$exitCode
    } finally {
        Remove-Item -LiteralPath $stdoutPath -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $stderrPath -Force -ErrorAction SilentlyContinue
    }
}

Write-Host '[STEP 1] text hygiene'
$hygieneArgs = @("$repoRoot\scripts\check_text_hygiene.py", '--root', $repoRoot)
if ($StrictCatch) {
    $hygieneArgs += '--strict-catch'
}
& python @hygieneArgs
if ($LASTEXITCODE -ne 0) {
    Write-Host "[FAIL] verify.ps1: text hygiene failed (exit $LASTEXITCODE)"
    exit 1
}

if ($SkipModal) {
    Write-Host '[STEP 2] modal audit skipped (-SkipModal)'
} else {
    Write-Host '[STEP 2] modal audit'
    & python "$repoRoot\scripts\check_modal_audit.py"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[FAIL] verify.ps1: modal audit failed (exit $LASTEXITCODE)"
        exit 1
    }
}

Write-Host '[STEP 3] binding lock'
& python "$repoRoot\scripts\check_binding_lock.py" --root "$repoRoot"
if ($LASTEXITCODE -ne 0) {
    Write-Host "[FAIL] verify.ps1: binding lock failed (exit $LASTEXITCODE)"
    exit 1
}

if ($SkipNative) {
    Write-Host '[STEP 4] native core skipped (-SkipNative)'
} elseif ($WithNative) {
    Write-Host '[STEP 4] native core build & CTest'
    $buildNativeScript = Join-Path $PSScriptRoot 'build-native.ps1'
    & $buildNativeScript
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[FAIL] verify.ps1: native core build/test failed (exit $LASTEXITCODE)"
        exit 1
    }
} else {
    $nativeBuildDir = Join-Path $repoRoot 'native\core\build'
    $ctestFile = Join-Path $nativeBuildDir 'CTestTestfile.cmake'
    if ((Test-Path -LiteralPath $ctestFile -PathType Leaf) -and ($null -ne (Get-Command 'ctest' -ErrorAction SilentlyContinue))) {
        Write-Host '[STEP 4] native core CTest'
        & ctest --test-dir $nativeBuildDir --output-on-failure
        if ($LASTEXITCODE -ne 0) {
            Write-Host "[FAIL] verify.ps1: native core CTest failed (exit $LASTEXITCODE)"
            exit 1
        }
    } else {
        Write-Host '[STEP 4] native core skipped (not built; pass -WithNative to build and test)'
    }
}

Write-Host '[STEP 5] AutoHotkey /validate'
$validateTargets = @(
    'UCLC.ahk',
    'scripts\pe_factory_cli.ahk',
    'tests\probes\test_select_parallel_edges.ahk',
    'src\shell\RpcClient.ahk',
    'src\shell\CoreBridge.ahk',
    'src\shell\ShellBootstrap.ahk',
    'src\shell\CatiaIntelClient.ahk',
    'src\shell\EdgeAdvisorClient.ahk',
    'src\kernel\EventBus.ahk',
    'src\kernel\ModuleHost.ahk',
    'src\modules\desktop_extras\DesktopExtrasModule.ahk',
    'src\shell\overlay\GdipRuntime.ahk',
    'src\shell\overlay\LayeredOverlayHost.ahk',
    'src\ui\UiCommon.ahk'
)
foreach ($target in $validateTargets) {
    $targetPath = Join-Path $repoRoot $target
    if (-not (Test-Path -LiteralPath $targetPath -PathType Leaf)) {
        if ($target -eq 'UCLC.ahk') {
            Write-Host "[FAIL] verify.ps1: required file missing: $target"
            exit 1
        }
        Write-Host "[SKIP] /validate $target (not found)"
        continue
    }
    $ahkArgs = @('/validate', '/ErrorStdOut=UTF-8', ('"' + $target + '"'))
    $code = Invoke-Ahk -FilePath $AhkPath -Arguments $ahkArgs -WorkDir $repoRoot -Label "/validate $target"
    if ($code -ne 0) {
        Write-Host "[FAIL] verify.ps1: /validate failed for $target (exit $code)"
        exit 1
    }
    Write-Host "[PASS] /validate $target"
}

if ($SkipUnitTests) {
    Write-Host '[STEP 6] unit tests skipped (-SkipUnitTests)'
} else {
    Write-Host '[STEP 6] unit tests (tests\unit\**\test_*.ahk)'
    $unitDir = Join-Path $repoRoot 'tests\unit'
    $tests = @()
    if (Test-Path -LiteralPath $unitDir -PathType Container) {
        $tests = @(
            Get-ChildItem -LiteralPath $unitDir -Recurse -File -Filter 'test_*.ahk' |
                Where-Object {
                    ($_.Name -like 'test_*.ahk') -and
                    ($_.FullName -notmatch '[\\/]hud[\\/]core[\\/]')
                } |
                Sort-Object FullName
        )
    }
    $passed = 0
    $failed = 0
    $hadRequireLiveCore = Test-Path -LiteralPath 'Env:UCLC_REQUIRE_LIVE_CORE'
    $prevRequireLiveCore = if ($hadRequireLiveCore) { $env:UCLC_REQUIRE_LIVE_CORE } else { $null }
    try {
        if ($WithNative -and -not $SkipNative) {
            $env:UCLC_REQUIRE_LIVE_CORE = '1'
        }
        foreach ($testFile in $tests) {
            $rel = $testFile.FullName.Substring($repoRoot.Length + 1).Replace('\', '/')
            $testArgs = @('/ErrorStdOut=UTF-8', ('"' + $testFile.FullName + '"'))
            $code = Invoke-Ahk -FilePath $AhkPath -Arguments $testArgs -WorkDir $repoRoot -Label $rel
            $lastMatch = ''
            foreach ($line in $script:LastAhkOutput) {
                if ($line -match 'PASS:|\[SUMMARY\]|\[FAIL\]|\[ERROR\]') {
                    $lastMatch = $line.Trim()
                }
            }
            if ($code -eq 0) {
                $passed++
                if ($lastMatch.Length -gt 0) {
                    Write-Host "[PASS] $rel (exit 0) :: $lastMatch"
                } else {
                    Write-Host "[PASS] $rel (exit 0)"
                }
            } else {
                $failed++
                if ($lastMatch.Length -gt 0) {
                    Write-Host "[FAIL] $rel (exit $code) :: $lastMatch"
                } else {
                    Write-Host "[FAIL] $rel (exit $code)"
                }
            }
        }
    } finally {
        if ($hadRequireLiveCore) {
            $env:UCLC_REQUIRE_LIVE_CORE = $prevRequireLiveCore
        } else {
            Remove-Item -LiteralPath 'Env:UCLC_REQUIRE_LIVE_CORE' -ErrorAction SilentlyContinue
        }
    }
    Write-Host "[SUMMARY] unit tests: $passed passed, $failed failed, $($tests.Count) total"
    if ($failed -gt 0) {
        Write-Host "[FAIL] verify.ps1: $failed unit test(s) failed"
        exit 1
    }
}

Write-Host '[PASS] verify.ps1'
exit 0
