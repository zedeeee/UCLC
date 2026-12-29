[CmdletBinding()]
param(
    [ValidateSet('Release', 'Debug')]
    [string]$Config = 'Release',
    [ValidateSet('Auto', 'MinGW', 'MSVC')]
    [string]$Toolchain = 'Auto',
    [switch]$SkipFetch,
    [switch]$SkipTest,
    [switch]$Clean
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$nativeCore = Join-Path $repoRoot 'native\core'
$buildDir = Join-Path $nativeCore 'build'
$lockFile = Join-Path $repoRoot 'native\deps.lock.json'
$binExe = Join-Path $repoRoot 'bin\uclc-core.exe'

# Step 1: Fetch native third-party dependencies
if ($SkipFetch) {
    Write-Host '[STEP 1] fetch native deps skipped (-SkipFetch)'
} else {
    Write-Host '[STEP 1] fetch native deps'
    $fetchScript = Join-Path $PSScriptRoot 'fetch-deps.ps1'
    if (-not (Test-Path -LiteralPath $fetchScript -PathType Leaf)) {
        Write-Host "[FAIL] build-native.ps1: fetch-deps.ps1 not found: $fetchScript"
        exit 1
    }
    & powershell -NoProfile -ExecutionPolicy Bypass -File $fetchScript -Arch win-x64 -LockFile $lockFile -ExportLicenses
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[FAIL] build-native.ps1: fetch-deps.ps1 failed (exit $LASTEXITCODE)"
        exit 1
    }
}

# Step 2: Clean build directory if requested
if ($Clean) {
    if (Test-Path -LiteralPath $buildDir) {
        Write-Host "[STEP 2] clean build directory: $buildDir"
        Remove-Item -LiteralPath $buildDir -Recurse -Force
    } else {
        Write-Host '[STEP 2] clean skipped (build directory absent)'
    }
}

# Step 3: Validate tools and resolve toolchain
Write-Host '[STEP 3] validate toolchain'
if ($null -eq (Get-Command 'cmake' -ErrorAction SilentlyContinue)) {
    Write-Host '[FAIL] build-native.ps1: cmake not found in PATH'
    exit 1
}
if ($null -eq (Get-Command 'ninja' -ErrorAction SilentlyContinue)) {
    Write-Host '[FAIL] build-native.ps1: ninja not found in PATH'
    exit 1
}

$resolvedToolchain = $Toolchain
if ($resolvedToolchain -eq 'Auto') {
    if ($null -ne (Get-Command 'cl' -ErrorAction SilentlyContinue)) {
        $resolvedToolchain = 'MSVC'
    } elseif ($null -ne (Get-Command 'g++' -ErrorAction SilentlyContinue)) {
        $resolvedToolchain = 'MinGW'
    } else {
        Write-Host '[FAIL] build-native.ps1: no C++ toolchain found in PATH (checked: cl, g++)'
        exit 1
    }
}

if ($resolvedToolchain -eq 'MSVC') {
    if ($null -eq (Get-Command 'cl' -ErrorAction SilentlyContinue)) {
        Write-Host '[FAIL] build-native.ps1: MSVC compiler (cl) not found in PATH'
        exit 1
    }
    $cCompiler = 'cl'
    $cxxCompiler = 'cl'
} else {
    if ($null -eq (Get-Command 'gcc' -ErrorAction SilentlyContinue)) {
        Write-Host '[FAIL] build-native.ps1: MinGW C compiler (gcc) not found in PATH'
        exit 1
    }
    if ($null -eq (Get-Command 'g++' -ErrorAction SilentlyContinue)) {
        Write-Host '[FAIL] build-native.ps1: MinGW C++ compiler (g++) not found in PATH'
        exit 1
    }
    $cCompiler = 'gcc'
    $cxxCompiler = 'g++'
}
Write-Host "[INFO] toolchain=$resolvedToolchain config=$Config C=$cCompiler CXX=$cxxCompiler"

# Step 4: Configure and build with CMake + Ninja
Write-Host '[STEP 4] cmake configure & build'
if (-not (Test-Path -LiteralPath $nativeCore -PathType Container)) {
    Write-Host "[FAIL] build-native.ps1: native core directory not found: $nativeCore"
    exit 1
}

$cmakeConfigureArgs = @(
    '-S', $nativeCore,
    '-B', $buildDir,
    '-G', 'Ninja',
    "-DCMAKE_BUILD_TYPE=$Config",
    '-DBUILD_TESTING=ON',
    "-DCMAKE_C_COMPILER=$cCompiler",
    "-DCMAKE_CXX_COMPILER=$cxxCompiler"
)
& cmake @cmakeConfigureArgs
if ($LASTEXITCODE -ne 0) {
    Write-Host "[FAIL] build-native.ps1: cmake configure failed (exit $LASTEXITCODE)"
    exit 1
}

& cmake --build $buildDir
if ($LASTEXITCODE -ne 0) {
    Write-Host "[FAIL] build-native.ps1: cmake build failed (exit $LASTEXITCODE)"
    exit 1
}

# Step 5: Run CTest
if ($SkipTest) {
    Write-Host '[STEP 5] ctest skipped (-SkipTest)'
} else {
    Write-Host '[STEP 5] ctest'
    if ($null -eq (Get-Command 'ctest' -ErrorAction SilentlyContinue)) {
        Write-Host '[FAIL] build-native.ps1: ctest not found in PATH'
        exit 1
    }
    & ctest --test-dir $buildDir --output-on-failure
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[FAIL] build-native.ps1: ctest failed (exit $LASTEXITCODE)"
        exit 1
    }
}

# Step 6: Verify output binary
Write-Host '[STEP 6] verify output binary'
if (-not (Test-Path -LiteralPath $binExe -PathType Leaf)) {
    Write-Host "[FAIL] build-native.ps1: expected binary not found: $binExe"
    exit 1
}

$binInfo = Get-Item -LiteralPath $binExe
$sizeKB = [Math]::Round($binInfo.Length / 1KB, 2)
Write-Host "[INFO] binary: $binExe ($sizeKB KB)"

& $binExe --version
if ($LASTEXITCODE -ne 0) {
    Write-Host "[FAIL] build-native.ps1: binary --version failed (exit $LASTEXITCODE)"
    exit 1
}

Write-Host '[PASS] build-native.ps1'
exit 0
