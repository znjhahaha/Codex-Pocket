#requires -Version 5.1
<# Runs only init/prepare-state against new disposable directories. Does not read keys. #>
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$AgentPath,
    [Parameter(Mandatory=$true)][string]$FixtureRoot
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$AgentPath = (Resolve-Path -LiteralPath $AgentPath).Path
$FixtureRoot = [IO.Path]::GetFullPath($FixtureRoot)
if (Test-Path -LiteralPath $FixtureRoot) { throw 'FixtureRoot must be absent.' }
[void][IO.Directory]::CreateDirectory($FixtureRoot)
$repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $repo 'scripts/windows-install.ps1')
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$unicodeName = [string][char]0x4e2d + [char]0x6587

function Assert($Condition,[string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Check-StateAcl([string]$State) {
    $acl = Get-Acl -LiteralPath $State
    Assert $acl.AreAccessRulesProtected 'State DACL must be protected.'
    $rules = @($acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))
    Assert ($rules.Count -eq 2) 'State must allow exactly the process user and SYSTEM.'
    foreach ($rule in $rules) {
        Assert ($rule.IdentityReference.Value -in @($sid,'S-1-5-18')) 'Unexpected state trustee.'
        Assert (-not $rule.IsInherited) 'State must not inherit grants.'
        Assert ($rule.AccessControlType -eq 'Allow' -and $rule.FileSystemRights -eq 'FullControl') 'State grant changed.'
        Assert ($rule.InheritanceFlags -eq 'ContainerInherit, ObjectInherit') 'State child inheritance changed.'
    }
    foreach ($trustee in @($sid,'S-1-5-18')) {
        Assert (@($rules | Where-Object {$_.IdentityReference.Value -eq $trustee}).Count -eq 1) 'Missing state trustee.'
    }
}
function Check-Identity([string]$State) {
    Check-StateAcl $State
    Get-PocketIdentityAcl (Join-Path $State 'identity') $true | Out-Null
    foreach ($name in @('certificate.der','private-key.der','identity.lock')) {
        $path = Join-Path $State ('identity/' + $name)
        Get-PocketIdentityAcl $path $false | Out-Null
        if ($name -ne 'identity.lock') { Assert ((Get-Item -LiteralPath $path).Length -gt 0) 'Missing identity file.' }
    }
    Assert (Test-Path -LiteralPath (Join-Path $State 'config.json')) 'Missing configuration.'
}
function Invoke-Agent([string]$Executable,[string]$State,[string]$Mode,[string]$Command='init') {
    $psi = [Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $Executable
    $psi.Arguments = $Command + ' --state ' + (ConvertTo-PocketArgument $State)
    if ($Command -eq 'init') { $psi.Arguments += ' --gateway-bind 127.0.0.1:17892 --json' }
    $psi.WorkingDirectory = $FixtureRoot
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.EnvironmentVariables['POCKET_TEST_WHOAMI_MODE'] = $Mode
    $psi.EnvironmentVariables['POCKET_TEST_WHOAMI_MARKER'] = Join-Path $FixtureRoot ('whoami-' + $Mode + '.called')
    # These names deliberately disagree with the token; neither can select a trustee.
    $psi.EnvironmentVariables['USERNAME'] = 'not-the-token-user'
    $psi.EnvironmentVariables['USERDOMAIN'] = 'not-the-token-domain'
    $process = [Diagnostics.Process]::Start($psi)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit(15000)) {
            $process.Kill()
            throw 'Disposable identity command timed out.'
        }
        $output = $stdout.GetAwaiter().GetResult()
        [void]$stderr.GetAwaiter().GetResult()
        $exitCode = $process.ExitCode
        $initialized = $false
        if ($Command -eq 'init' -and $exitCode -eq 0) { $initialized = ($output | ConvertFrom-Json).initialized -eq $true }
        [pscustomobject]@{exitCode=$exitCode; initialized=$initialized}
    } finally { $process.Dispose() }
}

# The actual installer entry point, without running Setup or installing anything.
$realState = Join-Path $FixtureRoot 'real-installer-state'
Initialize-PocketPrivateState $AgentPath $realState
Check-Identity $realState
Write-Output 'PASS real Windows installer identity initialization and ACLs'

# Produce raw non-UTF-8 CSV even on a machine whose own account name is ASCII.
$bin = Join-Path $FixtureRoot 'fixture-bin'
[void][IO.Directory]::CreateDirectory($bin)
$fixtureAgent = Join-Path $bin 'pocket-agent.exe'
Copy-Item -LiteralPath $AgentPath -Destination $fixtureAgent
$fixtureSource = Join-Path $bin 'whoami.cs'
$fixtureCode = @'
using System;
using System.IO;
using System.Text;
class FixtureWhoami {
    static int Main() {
        File.WriteAllText(Environment.GetEnvironmentVariable("POCKET_TEST_WHOAMI_MARKER"), "called");
        var mode = Environment.GetEnvironmentVariable("POCKET_TEST_WHOAMI_MODE");
        if (mode == "unavailable") return 17;
        var text = "\"\u4e2d\u6587\u7535\u8111\\\u7528\u6237\",\"S-1-1-0\"\r\n";
        var bytes = (mode == "gbk" ? Encoding.GetEncoding(936) : Encoding.UTF8).GetBytes(text);
        using (var output = Console.OpenStandardOutput()) output.Write(bytes, 0, bytes.Length);
        return 0;
    }
}
'@
[IO.File]::WriteAllText($fixtureSource,$fixtureCode)
$compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
& $compiler /nologo /target:exe ('/out:' + (Join-Path $bin 'whoami.exe')) $fixtureSource
Assert ($LASTEXITCODE -eq 0) 'Cannot build isolated whoami fixture.'

foreach ($mode in @('gbk','forged-sid','unavailable')) {
    $state = Join-Path $FixtureRoot ($mode + '-' + $unicodeName + ' state')
    $result = Invoke-Agent $fixtureAgent $state $mode
    Assert ($result.exitCode -eq 0 -and $result.initialized) ('Identity initialization failed with ' + $mode + ' whoami output; exit=' + $result.exitCode)
    Assert (-not (Test-Path -LiteralPath (Join-Path $FixtureRoot ('whoami-' + $mode + '.called')))) 'Identity initialization must not execute whoami.'
    Check-Identity $state
    Write-Output ('PASS ' + $mode + ': token identity and ACLs ignore command output and environment names')
}

$prepared = Join-Path $FixtureRoot ('prepared-' + $unicodeName)
[void][IO.Directory]::CreateDirectory($prepared)
$acl = Get-Acl -LiteralPath $prepared
$rule = [Security.AccessControl.FileSystemAccessRule]::new([Security.Principal.SecurityIdentifier]::new('S-1-1-0'),'Read','ContainerInherit,ObjectInherit','None','Allow')
$acl.AddAccessRule($rule)
Set-Acl -LiteralPath $prepared -AclObject $acl
$result = Invoke-Agent $fixtureAgent $prepared 'gbk' 'prepare-state'
Assert ($result.exitCode -eq 0) 'Preparing private state failed.'
Check-StateAcl $prepared
Write-Output 'PASS prepare-state replaces explicit Everyone access with the original private ACL'

# Compare public certificate bytes and metadata only; never read private-key contents.
$certificate = [IO.File]::ReadAllBytes((Join-Path $realState 'identity/certificate.der'))
$before = @(Get-Item -LiteralPath (Join-Path $realState 'identity/private-key.der'),(Join-Path $realState 'config.json') | Select-Object Length,LastWriteTimeUtc)
$result = Invoke-Agent $AgentPath $realState 'real'
Assert ($result.exitCode -ne 0) 'Repeated init must refuse an existing identity.'
$after = @(Get-Item -LiteralPath (Join-Path $realState 'identity/private-key.der'),(Join-Path $realState 'config.json') | Select-Object Length,LastWriteTimeUtc)
Assert (($before | ConvertTo-Json -Compress) -eq ($after | ConvertTo-Json -Compress)) 'Repeated init rewrote existing state.'
Assert ([Convert]::ToBase64String($certificate) -ceq [Convert]::ToBase64String([IO.File]::ReadAllBytes((Join-Path $realState 'identity/certificate.der')))) 'Repeated init replaced the certificate.'
Check-Identity $realState
Write-Output 'PASS repeated init refuses existing state and preserves its certificate and file metadata'
Write-Output ('6 identity checks passed; fixtures retained at ' + $FixtureRoot)
