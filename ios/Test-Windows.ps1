# Run from a Windows x64 Developer PowerShell with Swift 6.1.2, SDKROOT,
# INCLUDE and LIB set. This does not need SwiftPM, MSBuild, Xcode or a network.
$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
# Prefer an already configured developer environment. The workspace-local
# fallback uses an extracted toolchain and SDK; nothing is installed globally.
$local = if ($env:PRISM_SWIFT_ROOT) { $env:PRISM_SWIFT_ROOT } else { Join-Path $PSScriptRoot '.local' }
if (!$env:SDKROOT -and (Test-Path "$local\tool\Platforms\6.1.2")) {
    $dev = "$local\tool\Platforms\6.1.2\Windows.platform\Developer"
    $env:SDKROOT = "$dev\SDKs\Windows.sdk"
    $env:Path = "$local\tool;$local\tool\Toolchains\6.1.2+Asserts\usr\bin;$env:Path"
    $vs = "$local\vs\Contents\VC\Tools\MSVC\14.44.35207"
    $inc = "$local\win\c\Include\10.0.26100.0"
    $lib = "$local\win\c"
    $env:INCLUDE = "$vs\include;$inc\ucrt;$inc\shared;$inc\um;$inc\winrt"
    $env:LIB = "$vs\lib\x64;$vs\lib\onecore\x64;$lib\ucrt\x64;$lib\um\x64"
}
swiftc --version
$out = Join-Path $PSScriptRoot '.local\tests'
New-Item -ItemType Directory -Force $out | Out-Null
$env:TEMP = $env:TMP = $out
$xc = Join-Path $env:SDKROOT '..\..\Library\XCTest-development\usr'
$env:PATH = "$xc\bin64;$out;$env:PATH"
$xcLib = "$xc\lib\swift\windows"
$flags = @('-module-cache-path', "$out\cache", '-use-ld=lld', '-swift-version', '5')
$sources = (Get-ChildItem PrismCloudDriveKit\Sources\PrismCloudDriveKit -Recurse -Filter *.swift).FullName
swiftc @flags -enable-testing -emit-module -emit-module-path "$out\PrismCloudDriveKit.swiftmodule" -module-name PrismCloudDriveKit -emit-library $sources -o "$out\PrismCloudDriveKit.dll"
if ($LASTEXITCODE) { throw 'PrismCloudDriveKit library build failed' }

$tests = (Get-ChildItem PrismCloudDriveKit\Tests\PrismCloudDriveKitTests -Filter *.swift).FullName
$runner = @('import XCTest', 'XCTMain([')
foreach ($file in $tests) {
    $lines = Get-Content $file -Encoding utf8
    $current = $null
    $entries = @()
    foreach ($line in $lines) {
        $m = [regex]::Match($line, 'class (\w+)\s*:\s*XCTestCase')
        if ($m.Success) { $current = $m.Groups[1].Value; continue }
        $t = [regex]::Match($line, '^\s*func (test\w+)\(\)\s*(async)?')
        if ($t.Success -and $current) {
            $name = $t.Groups[1].Value
            $entry = "$current.$name"
            if ($t.Groups[2].Success) { $entry = "asyncTest($entry)" }
            $entries += "(`"$name`", $entry),"
        }
    }
    if ($entries.Count -gt 0) {
        $runner += 'testCase(['
        $runner += $entries
        $runner += ']),'
    }
}
$runner += '])'
$runner | Set-Content "$out\main.swift" -Encoding ASCII
swiftc @flags -enable-testing -I $xcLib -L "$xcLib\x86_64" -I $out -L $out -lPrismCloudDriveKit $tests "$out\main.swift" -o "$out\KitRunner.exe"
if ($LASTEXITCODE) { throw 'XCTest build failed' }
& "$out\KitRunner.exe"
if ($LASTEXITCODE) { throw 'XCTest failed' }

$flags += @('-I', $out, '-L', $out, '-lPrismCloudDriveKit')
$files = (Get-ChildItem Prism4K/Core/*.swift,Prism4K/CloudDrive/*.swift -Exclude Pan115.swift).FullName
$files += (Get-ChildItem Prism4K/Core/*/*.swift).FullName
$files += (Get-ChildItem Prism4K/Player/Stream.swift,Prism4K/Player/MagnetBridge.swift,Prism4K/Player/Subtitles.swift).FullName
swiftc @flags -enable-testing -emit-module -emit-module-path "$out\Prism4K.swiftmodule" -module-name Prism4K -emit-library $files -o "$out\Prism4K.dll"
if ($LASTEXITCODE) { throw 'Swift library build failed' }
# One XCTestCase class per test file. Keep the runner out of the iOS test target.
$tests = (Get-ChildItem Prism4KTests/*.swift).FullName
$runner = @('import XCTest','XCTMain([')
foreach($file in $tests) {
    $s = [IO.File]::ReadAllText($file)
    $cls = [regex]::Match($s,'class (\w+)\s*:\s*XCTestCase').Groups[1].Value
    if (!$cls) { throw "Missing test class in $file" }
    $runner += 'testCase(['
    foreach($test in [regex]::Matches($s,'func (test\w+)\(\)\s*(async)?')) {
        $name = $test.Groups[1].Value
        $entry = "$cls.$name"
        if ($test.Groups[2].Success) { $entry = "asyncTest($entry)" }
        $runner += "(`"$name`", $entry),"
    }
    $runner += ']),'
}
$runner += '])'
$runner | Set-Content "$out\main.swift" -Encoding ASCII
swiftc @flags -I $xcLib -L "$xcLib\x86_64" -I $out -L $out -lPrism4K $tests "$out\main.swift" -o "$out\XCTestRunner.exe"
if ($LASTEXITCODE) { throw 'XCTest build failed' }
& "$out\XCTestRunner.exe"
if ($LASTEXITCODE) { throw 'XCTest failed' }
$all = (Get-ChildItem Prism4K,Prism4KTests,Prism4KUITests -Recurse -Filter *.swift).FullName
swift-frontend -parse $all
if ($LASTEXITCODE) { throw 'Swift syntax check failed' }
Write-Host "Parsed $($all.Count) Swift source files."
