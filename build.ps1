# LMI 锁屏运营商修复模块 —— 一键构建脚本
#
# 依赖（PowerShell 5.1+ / Windows）：
#   - JDK8+（编译用 ecj，只需 java.exe）
#   - Android SDK：platforms/android-35/android.jar、build-tools 的 aapt2 / d8 / apksigner / zipalign
#   - ecj.jar（Eclipse 编译器，随仓库 tools/ 或本机任意位置）
#
# 用法：
#   .\build.ps1                                  # 全部走自动探测
#   .\build.ps1 -AndroidJar <path> -Aapt2 <path>  # 手工指定工具
#
param(
    [string]$AndroidJar,
    [string]$Aapt2,
    [string]$D8,
    [string]$Zipalign,
    [string]$Apksigner,
    [string]$Ecj,
    [string]$Keystore,
    [string]$KsPass = 'android',
    [string]$Alias = 'carrierfix',
    [string]$OutApk
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$mod = if (Test-Path (Join-Path $root 'module')) { Join-Path $root 'module' } else { Join-Path $root 'mod' }
$dist = Join-Path $root 'dist'

# ---------- 工具探测 ----------
function First($candidates) {
    foreach ($c in $candidates) { if ($c -and (Test-Path -LiteralPath $c)) { return (Get-Item -LiteralPath $c).FullName } }
    return $null
}
function Find-BuildTool($name) {
    $roots = @($env:ANDROID_SDK_ROOT, $env:ANDROID_HOME, "$env:LOCALAPPDATA\Android\Sdk") | Where-Object { $_ }
    foreach ($r in $roots) {
        $bt = Join-Path $r 'build-tools'
        if (Test-Path -LiteralPath $bt) {
            $hit = Get-ChildItem -LiteralPath $bt -Directory | Sort-Object Name -Descending |
                ForEach-Object { Join-Path $_.FullName $name } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
            if ($hit) { return (Get-Item -LiteralPath $hit).FullName }
        }
    }
    return $null
}
function Find-Java {
    if ($env:JAVA_HOME) { $j = Join-Path $env:JAVA_HOME 'bin\java.exe'; if (Test-Path -LiteralPath $j) { return $j } }
    $cmd = Get-Command java -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    $j = 'C:\Program Files\Java\jre1.8.0_513\bin\java.exe'
    if (Test-Path -LiteralPath $j) { return $j }
    throw ' 找不到 java.exe，请设置 JAVA_HOME 或用 -Java 指定（本脚本用 $env:JAVA_HOME）'
}

$java = Find-Java
$androidJar = First @($AndroidJar, $env:ANDROID_JAR,
    (Join-Path $root 'pf\android-35\android.jar'),
    (Join-Path $root '..\pf\android-35\android.jar'),
    $(if ($env:ANDROID_SDK_ROOT) { Join-Path $env:ANDROID_SDK_ROOT 'platforms\android-35\android.jar' }),
    $(if ($env:ANDROID_HOME) { Join-Path $env:ANDROID_HOME 'platforms\android-35\android.jar' }))
$aapt2 = First @($Aapt2, (Join-Path $root 'bt\android-14\aapt2.exe'), (Find-BuildTool 'aapt2.exe'))
$zipalign = First @($Zipalign, (Join-Path $root 'bt\android-14\zipalign.exe'), (Find-BuildTool 'zipalign.exe'))
$d8 = First @($D8, (Join-Path $root 'bt30\android-11\lib\d8.jar'), (Join-Path $root '..\bt30\android-11\lib\d8.jar'))
$apksigner = First @($Apksigner, (Join-Path $root 'bt28\android-9\lib\apksigner.jar'), (Join-Path $root '..\bt28\android-9\lib\apksigner.jar'))
$ecj = First @($Ecj, (Join-Path $root 'ecj.jar'), (Join-Path $root 'tools\ecj.jar'), (Join-Path $root '..\ecj.jar'))

foreach ($p in @(@('android.jar', $androidJar), @('aapt2', $aapt2), @('zipalign', $zipalign), @('d8.jar', $d8), @('apksigner.jar', $apksigner), @('ecj.jar', $ecj))) {
    if (-not $p[1]) { throw " 缺少 $($p[0])，请用参数指定路径" }
}
if (-not $Keystore) { $Keystore = Join-Path $mod 'debug.keystore' }
if (-not (Test-Path -LiteralPath $Keystore)) { throw " 找不到签名库 $Keystore（请用 -Keystore 指定自己的 keystore）" }
if (-not $OutApk) { New-Item -ItemType Directory $dist -Force | Out-Null; $OutApk = Join-Path $dist 'LMI锁屏运营商修复.apk' }

function Step($name, [scriptblock]$body) {
    Write-Host "==> $name"
    & $body
    if ($LASTEXITCODE -ne 0 -and $null -ne $LASTEXITCODE) { throw "$name 失败，退出码 $LASTEXITCODE" }
}

# ---------- 1. 清理 ----------
foreach ($d in 'out', 'dex', 'stubout', 'rescomp') {
    Remove-Item (Join-Path $mod $d) -Recurse -Force -ErrorAction SilentlyContinue
    New-Item -ItemType Directory (Join-Path $mod $d) | Out-Null
}

# ---------- 2. 编译 Xposed API 桩 ----------
# 桩类只作 classpath，绝不能进 dex：打进 APK 会被 LSPosed 判为
# "The Xposed API classes are compiled into the module's APK" 而拒绝加载
$stubSrcs = @(Get-ChildItem (Join-Path $mod 'stubs') -Recurse -Filter *.java -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
if (-not $stubSrcs) { $stubSrcs = @(Get-ChildItem (Join-Path $mod 'stub') -Recurse -Filter *.java | ForEach-Object { $_.FullName }) }
Step 'ecj 编译桩' { & $java -jar $ecj -1.8 -nowarn -cp $androidJar -d (Join-Path $mod 'stubout') $stubSrcs }

# ---------- 3. 编译模块源码 ----------
$srcs = @(Get-ChildItem (Join-Path $mod 'src') -Recurse -Filter *.java | ForEach-Object { $_.FullName })
Step 'ecj 编译模块' { & $java -jar $ecj -1.8 -nowarn -cp "$androidJar;$(Join-Path $mod 'stubout')" -d (Join-Path $mod 'out') $srcs }

# ---------- 4. dex ----------
$classes = @(Get-ChildItem (Join-Path $mod 'out') -Recurse -Filter *.class | ForEach-Object { $_.FullName })
Step 'd8 生成 dex' { & $java -cp $d8 com.android.tools.r8.D8 --release --min-api 29 --lib $androidJar --output (Join-Path $mod 'dex') $classes }

# ---------- 5. 编译 + 链接资源（含 launcher 图标） ----------
$resDir = Join-Path $mod 'res'
$flats = @()
if (Test-Path -LiteralPath $resDir) {
    Step 'aapt2 compile' { & $aapt2 compile --dir $resDir -o (Join-Path $mod 'rescomp') }
    $flats = @(Get-ChildItem (Join-Path $mod 'rescomp') -Recurse -Filter *.flat | ForEach-Object { $_.FullName })
}
$baseApk = Join-Path $mod 'base.apk'
Step 'aapt2 link' {
    if ($flats.Count -gt 0) {
        & $aapt2 link -I $androidJar --manifest (Join-Path $mod 'AndroidManifest.xml') -o $baseApk --auto-add-overlay @flats
    } else {
        & $aapt2 link -I $androidJar --manifest (Join-Path $mod 'AndroidManifest.xml') -o $baseApk --auto-add-overlay
    }
}

# ---------- 6. 塞 classes.dex + assets/xposed_init ----------
Add-Type -AssemblyName System.IO.Compression.FileSystem
$unsigned = Join-Path $mod 'unsigned.apk'
Copy-Item $baseApk $unsigned -Force
$zip = [System.IO.Compression.ZipFile]::Open($unsigned, 'Update')
try {
    $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $mod 'dex\classes.dex'), 'classes.dex', 'Optimal')
    $null = [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $mod 'assets\xposed_init'), 'assets/xposed_init', 'Optimal')
} finally { $zip.Dispose() }
Write-Host "==> 打包完成 $((Get-Item $unsigned).Length) 字节"

# ---------- 7. 对齐 + 签名 ----------
$aligned = Join-Path $mod 'aligned.apk'
Step 'zipalign' { & $zipalign -f 4 $unsigned $aligned }
Step 'apksigner 签名' {
    & $java -jar $apksigner sign --ks $Keystore --ks-key-alias $Alias --ks-pass "pass:$KsPass" `
        --key-pass "pass:$KsPass" --v1-signing-enabled true --v2-signing-enabled true --out $OutApk $aligned
}

Write-Host "==> 产物：$OutApk  $((Get-Item -LiteralPath $OutApk).Length) 字节"
