#requires -Version 7.0
# Execute the real orchestration against synthetic build/package boundaries.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$fixture = Join-Path ([IO.Path]::GetTempPath()) ('pocket-ci-release-' + [guid]::NewGuid().ToString('N'))
$repo = Join-Path $fixture 'repo'
$scripts = Join-Path $repo 'scripts'
[void][IO.Directory]::CreateDirectory($scripts)
[void][IO.Directory]::CreateDirectory((Join-Path $repo 'android'))
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'ci-release.ps1') -Destination $scripts
function Put($Path, $Text) { [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false)) }
Put (Join-Path $repo 'android/gradlew.bat') @'
@echo android %*>>"%~dp0..\calls.log"
@exit /b 0
'@
Put (Join-Path $scripts 'build-release.ps1') @'
param($SigningDirectory,$OutputDirectory,$UpdateTrustPath,$OnDeviceRuntime,[string[]]$OnDeviceAbis,[switch]$SkipTests)
Add-Content -LiteralPath $global:ciReleaseCallLog -Value 'build-release'
if($env:POCKET_SIGNING_KEY_BASE64 -or $env:POCKET_UPDATE_PRIVATE_KEY_PEM -or $env:POCKET_SIGNING_PASSWORD){throw 'Secrets inherited by build boundary'}
if(!(Test-Path -LiteralPath (Join-Path $SigningDirectory 'release.jks'))){throw 'Signing material not supplied'}
if($global:failBuild){throw 'fixture build failure'}
[void][IO.Directory]::CreateDirectory($OutputDirectory)
$scriptResult=@{runtime=$OnDeviceRuntime;abis=$OnDeviceAbis;runtimeBound=$PSBoundParameters.ContainsKey('OnDeviceRuntime');abisBound=$PSBoundParameters.ContainsKey('OnDeviceAbis');skipTests=[bool]$SkipTests;testHost=$env:MANAGED_RUNTIME_TEST_HOST;signing=$SigningDirectory;feed=(Get-Content $UpdateTrustPath -Raw|ConvertFrom-Json).feed}
$scriptResult|ConvertTo-Json -Depth 4|Set-Content (Join-Path $OutputDirectory 'call.json')
$signer=if($global:wrongSigner){'b'*64}else{$env:POCKET_EXPECTED_SIGNER}
@{build=@{apkSignerSha256=$signer}}|ConvertTo-Json -Depth 3|Set-Content (Join-Path $OutputDirectory 'release-manifest.json')
$global:LASTEXITCODE=0
'@
Put (Join-Path $scripts 'package-windows-release.ps1') @'
param($ReleaseDirectory,$PrivateKeyPath,$TrustPath,$AssetBase)
Add-Content -LiteralPath $global:ciReleaseCallLog -Value 'package-windows-release'
if(!(Test-Path -LiteralPath $PrivateKeyPath)){throw 'Update signing material missing'}
$expectedFeed=if($AssetBase -like 'https://github.com/znjhahaha/Codex-Pocket/releases/download/*'){'https://github.com/znjhahaha/Codex-Pocket/releases/latest/download/windows-update.json'}else{$AssetBase+'/windows-update.json'}
if((Get-Content -LiteralPath $TrustPath -Raw|ConvertFrom-Json).feed -ne $expectedFeed){throw 'Update trust inputs changed'}
if($global:failUpdateSignature){throw 'Payload signature failed'}
if($global:failPackage){$global:LASTEXITCODE=7;return}
[IO.File]::WriteAllText((Join-Path $ReleaseDirectory 'CodexPocketManager-win-Setup.exe'),'synthetic setup; never execute')
[IO.File]::WriteAllText((Join-Path $ReleaseDirectory 'windows-update.json'),'synthetic signed update feed')
$global:LASTEXITCODE=0
'@
Put (Join-Path $scripts 'package-source.ps1') @'
param($OutputDirectory)
Add-Content -LiteralPath $global:ciReleaseCallLog -Value 'package-source'
[void][IO.Directory]::CreateDirectory($OutputDirectory)
[IO.File]::WriteAllText((Join-Path $OutputDirectory 'source.zip'),'synthetic source')
'@
function cargo {
    Add-Content -LiteralPath $global:ciReleaseCallLog -Value ('cargo '+($args -join ' '))
    $global:LASTEXITCODE = 0
}
function Assert($Condition,$Message) { if(!$Condition){throw $Message} }
$passed=0
function Test($Name,[scriptblock]$Body) { & $Body; $script:passed++; Write-Output "PASS $Name" }
$names=@('POCKET_SIGNING_KEY_BASE64','POCKET_SIGNING_PASSWORD','POCKET_EXPECTED_SIGNER','POCKET_UPDATE_PRIVATE_KEY_PEM','POCKET_UPDATE_TRUST_JSON','POCKET_UPDATE_ASSET_BASE','MANAGED_RUNTIME_TEST_HOST')
$saved=@{}
foreach($name in $names){$saved[$name]=[Environment]::GetEnvironmentVariable($name,'Process')}
function Inputs {
    $env:POCKET_SIGNING_KEY_BASE64=[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('synthetic keystore'))
    $env:POCKET_SIGNING_PASSWORD='fixture password'
    $env:POCKET_EXPECTED_SIGNER='a'*64
    $env:POCKET_UPDATE_PRIVATE_KEY_PEM='synthetic update signing input'
    $env:POCKET_UPDATE_TRUST_JSON='{"publicKey":"synthetic","allowedHosts":["github.com"],"feed":"https://github.com/old"}'
    $env:POCKET_UPDATE_ASSET_BASE='https://github.com/fixture/project/releases/download/v1.2.3-rc.1'
    $env:MANAGED_RUNTIME_TEST_HOST='original-host-sentinel'
    $global:failBuild=$false; $global:failPackage=$false; $global:wrongSigner=$false; $global:failUpdateSignature=$false
    $global:ciReleaseCallLog=Join-Path $repo 'calls.log'
    Put $global:ciReleaseCallLog ''
}
try {
    Test 'Pocket packages discover the next stable release instead of pinning themselves' {
        Inputs
        $env:POCKET_UPDATE_ASSET_BASE='https://github.com/znjhahaha/Codex-Pocket/releases/download/v1.0.5'
        $out=Join-Path $fixture 'stable-feed'
        & (Join-Path $scripts 'ci-release.ps1') -OutputDirectory $out -SkipTests
        $call=Get-Content (Join-Path $out 'call.json') -Raw|ConvertFrom-Json
        Assert ($call.feed -eq 'https://github.com/znjhahaha/Codex-Pocket/releases/latest/download/windows-update.json') 'Pocket update discovery is pinned to one version'
    }
    Test 'legacy CI entry completes without on-device requirements and removes temporary signing inputs' {
        Inputs
        $out=Join-Path $fixture 'legacy'
        & (Join-Path $scripts 'ci-release.ps1') -OutputDirectory $out
        $call=Get-Content (Join-Path $out 'call.json') -Raw|ConvertFrom-Json
        Assert (!$call.runtimeBound -and !$call.abisBound) 'Legacy call gained runtime requirements'
        Assert (!$call.skipTests) 'Legacy call skipped frontend tests'
        Assert ($call.testHost -eq (Join-Path $repo 'crates/runtime-host/target/debug/pocket-runtime-host.exe')) 'Runtime tests lost the isolated host fixture'
        $expected=@(
            'cargo fetch --locked --manifest-path crates/runtime-host/Cargo.toml'
            'cargo fetch --locked --manifest-path crates/runtime-ipc/Cargo.toml'
            'cargo build --locked --manifest-path crates/runtime-host/Cargo.toml --all-features --bins --target-dir crates/runtime-host/target'
            'cargo test --locked --workspace'
            'cargo test --locked --manifest-path desktop/Cargo.toml -p pocket-desktop-runtime'
            'android -p android :wire:test :app:testDebugUnitTest :app:lintDebug --no-daemon'
            'build-release'
            'cargo test --locked --manifest-path desktop/Cargo.toml -p pocket-desktop'
            'package-windows-release'
            'package-source'
        )
        Assert (((Get-Content -LiteralPath $global:ciReleaseCallLog) -join "`n") -eq ($expected -join "`n")) 'Default release no longer runs the complete checks and packaging sequence'
        Assert ($call.feed -eq ($env:POCKET_UPDATE_ASSET_BASE+'/windows-update.json')) 'Feed tag was not propagated'
        Assert (!(Test-Path -LiteralPath $call.signing)) 'Temporary signing material retained'
        Assert ($env:MANAGED_RUNTIME_TEST_HOST -eq 'original-host-sentinel') 'Test host was not restored'
        Assert (Test-Path -LiteralPath (Join-Path $out 'SHA256SUMS.txt')) 'Final asset inventory missing'
    }
    Test 'optional runtime path and ABI selection reach the release builder intact' {
        Inputs
        Push-Location $fixture
        try { & (Join-Path $scripts 'ci-release.ps1') -OutputDirectory 'runtime-output' -OnDeviceRuntime 'ARM64 stage with spaces' -OnDeviceAbis @('arm64-v8a') }
        finally { Pop-Location }
        $call=Get-Content (Join-Path $fixture 'runtime-output/call.json') -Raw|ConvertFrom-Json
        Assert ($call.runtime -eq (Join-Path $fixture 'ARM64 stage with spaces')) 'Runtime path resolved against the wrong directory'
        Assert (@($call.abis).Count -eq 1 -and $call.abis[0] -eq 'arm64-v8a') 'ABI selection changed'
    }
    Test 'SkipTests omits all test steps and still builds and packages the signed release' {
        Inputs
        $out=Join-Path $fixture 'skip-tests'
        & (Join-Path $scripts 'ci-release.ps1') -OutputDirectory $out -SkipTests
        $call=Get-Content (Join-Path $out 'call.json') -Raw|ConvertFrom-Json
        Assert $call.skipTests 'SkipTests did not reach the release builder'
        Assert ($call.testHost -eq 'original-host-sentinel') 'SkipTests configured a debug Runtime Host fixture'
        $expected=@(
            'cargo fetch --locked --manifest-path crates/runtime-host/Cargo.toml'
            'cargo fetch --locked --manifest-path crates/runtime-ipc/Cargo.toml'
            'build-release'
            'package-windows-release'
            'package-source'
        )
        Assert (((Get-Content -LiteralPath $global:ciReleaseCallLog) -join "`n") -eq ($expected -join "`n")) 'SkipTests ran test/debug build steps or omitted release build/packaging'
        foreach($asset in @('CodexPocketManager-win-Setup.exe','windows-update.json','source.zip','SHA256SUMS.txt')) {
            Assert (Test-Path -LiteralPath (Join-Path $out $asset)) "SkipTests omitted release asset: $asset"
        }
        Assert (!(Test-Path -LiteralPath $call.signing)) 'SkipTests retained temporary signing material'
        Assert ($env:MANAGED_RUNTIME_TEST_HOST -eq 'original-host-sentinel') 'SkipTests changed the caller test host'
    }
    foreach($skipTests in @($false,$true)) {
        Test "build failure cannot reach packaging or change the caller test host (SkipTests=$skipTests)" {
            Inputs; $global:failBuild=$true
            $out=Join-Path $fixture "failed-build-$skipTests"; $rejected=$false
            try { & (Join-Path $scripts 'ci-release.ps1') -OutputDirectory $out -SkipTests:$skipTests } catch { $rejected=$_.Exception.Message -eq 'fixture build failure' }
            Assert $rejected 'Build failure did not propagate'
            Assert ((Get-Content -LiteralPath $global:ciReleaseCallLog) -notcontains 'package-windows-release') 'Failed build reached packaging'
            Assert (!(Test-Path -LiteralPath $out)) 'Failed build published output'
            Assert ($env:MANAGED_RUNTIME_TEST_HOST -eq 'original-host-sentinel') 'Failure lost test-host setting'
        }
        Test "APK signer mismatch blocks packaging (SkipTests=$skipTests)" {
            Inputs; $global:wrongSigner=$true
            $out=Join-Path $fixture "wrong-signer-$skipTests"; $rejected=$false
            try { & (Join-Path $scripts 'ci-release.ps1') -OutputDirectory $out -SkipTests:$skipTests } catch { $rejected=$_.Exception.Message -eq 'APK signer differs from the approved original certificate.' }
            Assert $rejected 'APK signer mismatch was accepted'
            Assert ((Get-Content -LiteralPath $global:ciReleaseCallLog) -notcontains 'package-windows-release') 'Unapproved signer reached packaging'
            Assert (!(Test-Path -LiteralPath (Join-Path $out 'SHA256SUMS.txt'))) 'Unapproved signer published final inventory'
        }
        Test "update signature failure blocks source packaging and final inventory (SkipTests=$skipTests)" {
            Inputs; $global:failUpdateSignature=$true
            $out=Join-Path $fixture "failed-update-signature-$skipTests"; $rejected=$false
            try { & (Join-Path $scripts 'ci-release.ps1') -OutputDirectory $out -SkipTests:$skipTests } catch { $rejected=$_.Exception.Message -eq 'Payload signature failed' }
            Assert $rejected 'Update signature failure did not propagate'
            Assert ((Get-Content -LiteralPath $global:ciReleaseCallLog) -notcontains 'package-source') 'Failed update signature reached source packaging'
            Assert (!(Test-Path -LiteralPath (Join-Path $out 'SHA256SUMS.txt'))) 'Failed update signature published final inventory'
        }
        Test "nonzero packaging exit cannot produce a final release inventory (SkipTests=$skipTests)" {
            Inputs; $global:failPackage=$true
            $out=Join-Path $fixture "failed-package-$skipTests"; $rejected=$false
            try { & (Join-Path $scripts 'ci-release.ps1') -OutputDirectory $out -SkipTests:$skipTests } catch { $rejected=$_.Exception.Message -eq 'Windows installer creation failed.' }
            Assert $rejected 'Packager failure did not propagate'
            Assert ((Get-Content -LiteralPath $global:ciReleaseCallLog) -notcontains 'package-source') 'Failed packaging reached source packaging'
            Assert (!(Test-Path -LiteralPath (Join-Path $out 'SHA256SUMS.txt'))) 'Failed packaging published final inventory'
        }
    }
} finally {
    foreach($name in $names){[Environment]::SetEnvironmentVariable($name,$saved[$name],'Process')}
    Remove-Variable failBuild,failPackage,wrongSigner,failUpdateSignature,ciReleaseCallLog -Scope Global -ErrorAction SilentlyContinue
}
Write-Output "$passed CI release orchestration fixtures passed; retained at $fixture"
$global:LASTEXITCODE=0
