#requires -Version 5.1
<# Dry-run by default. Apply stops the verified Pocket process group, installs,
   restarts and authenticates the new helper. Native user work is never replayed. #>
[CmdletBinding()]
param(
    [switch]$CheckWebViewOnly,
    [string]$SourceDirectory,
    [string]$StateDirectory,
    [string]$ExistingStateDirectory,
    [switch]$Apply,
    [switch]$Uninstall,
    [switch]$Rollback,
    [switch]$Initialize,
    [ValidateSet('Preserve','Enable','Disable')][string]$UiStartup='Preserve',
    [string]$RepairStep,
    [string]$OperationId,
    [string]$ExpectedGeneration,
    [switch]$CheckRepair,
    [ValidateSet('Inventory','Launch')][string]$NativeUpdateMode,
    [string]$InstallRoot,
    [string]$UpdateOfferPath,
    [string]$TrustedUpdatePublicKey
)
# Setup starts this script without a window and cannot read what it prints. When Setup asks (POCKET_SETUP_FAILURE),
# the script leaves two things in that file: here, that it ran at all, and where an installation is given up (the
# catch at the end of this file), what stopped it. Nothing is written when the variable is not set, and nothing
# about how the script runs or ends depends on it.
if ($env:POCKET_SETUP_FAILURE) { try { [IO.File]::WriteAllText($env:POCKET_SETUP_FAILURE,'started',[Text.UTF8Encoding]::new($false)) } catch {} }
$installerArguments=@{}
foreach($entry in $PSBoundParameters.GetEnumerator()){$installerArguments[$entry.Key]=$entry.Value}
. (Join-Path $PSScriptRoot 'windows-common.ps1')
# Read-only Setup probe, before identity creation or OS integration.
if ($CheckWebViewOnly -and -not ($PSBoundParameters.ContainsKey('RepairStep') -or $PSBoundParameters.ContainsKey('OperationId') -or $PSBoundParameters.ContainsKey('ExpectedGeneration') -or $PSBoundParameters.ContainsKey('CheckRepair'))) { if (Test-PocketWebView2) { exit 0 }; exit 42 }

function Get-PocketIdentityAcl([string]$Path,[bool]$IsDirectory) {
    Assert-PocketPlainPath $Path
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.PSIsContainer -ne $IsDirectory) { throw 'Identity storage has the wrong file/directory type.' }
    if (-not $IsDirectory) {
        if (-not ('PocketIdentityFileInfo' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class PocketIdentityFileInfo {
    [StructLayout(LayoutKind.Sequential)]
    private struct Information {
        public uint Attributes;
        public System.Runtime.InteropServices.ComTypes.FILETIME Created, Accessed, Written;
        public uint Volume, SizeHigh, SizeLow, Links, IndexHigh, IndexLow;
    }
    [DllImport("kernel32.dll", SetLastError=true)]
    private static extern bool GetFileInformationByHandle(SafeFileHandle handle, out Information information);
    public static bool IsRegularUnlinkedFile(string path) {
        using (var file = File.Open(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite)) {
            Information info;
            if (!GetFileInformationByHandle(file.SafeFileHandle, out info)) throw new Win32Exception(Marshal.GetLastWin32Error());
            return (info.Attributes & (0x400u | 0x10u)) == 0 && info.Links == 1;
        }
    }
}
'@
        }
        if (-not [PocketIdentityFileInfo]::IsRegularUnlinkedFile($Path)) { throw 'Identity storage must be a regular unlinked file.' }
    }
    $acl = Get-Acl -LiteralPath $Path
    $descriptor = [Security.AccessControl.RawSecurityDescriptor]::new($acl.GetSecurityDescriptorBinaryForm(),0)
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $valid = $null -ne $descriptor.Owner -and $descriptor.Owner.Equals($user) -and
        ($descriptor.ControlFlags -band [Security.AccessControl.ControlFlags]::DiscretionaryAclProtected) -ne 0 -and
        $null -ne $descriptor.DiscretionaryAcl -and $descriptor.DiscretionaryAcl.Count -eq 1
    if ($valid) {
        $ace = $descriptor.DiscretionaryAcl[0]
        $valid = $ace -is [Security.AccessControl.CommonAce] -and
            $ace.AceType -eq [Security.AccessControl.AceType]::AccessAllowed -and
            $ace.AceFlags -eq [Security.AccessControl.AceFlags]::None -and
            $ace.AccessMask -eq [int][Security.AccessControl.FileSystemRights]::FullControl -and
            $ace.SecurityIdentifier.Equals($user)
    }
    if (-not $valid) { throw 'Identity ACL requires current-user owner, protected DACL and exactly one FullControl user allow ACE with no inheritance flags.' }
    return $acl
}
function Set-PocketCopiedIdentityAcl([string]$Path,$SourceAcl,[bool]$IsDirectory) {
    # Only used on newly copied staging objects. Never repairs an existing identity.
    $copy = if ($IsDirectory) { [Security.AccessControl.DirectorySecurity]::new() } else { [Security.AccessControl.FileSecurity]::new() }
    $copy.SetSecurityDescriptorBinaryForm($SourceAcl.GetSecurityDescriptorBinaryForm(),[Security.AccessControl.AccessControlSections]'Owner,Access')
    Set-Acl -LiteralPath $Path -AclObject $copy
    Get-PocketIdentityAcl $Path $IsDirectory | Out-Null
}
function Assert-PocketInitializedState([string]$Directory) {
    foreach ($name in @('config.json','identity\certificate.der','identity\private-key.der')) {
        $path = Join-Path $Directory $name
        Assert-PocketPlainPath $path
        if (-not [IO.File]::Exists($path) -or (Get-Item -LiteralPath $path).Length -eq 0) {
            throw 'An initialized state directory with its existing identity is required; no identity is generated by this installer.'
        }
    }
    try { $config = Get-Content -LiteralPath (Join-Path $Directory 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { throw 'Invalid initialized state configuration (contents omitted).' }
    if ($config.protocol -ne 1) { throw 'Unsupported initialized state protocol.' }
    Get-PocketIdentityAcl (Join-Path $Directory 'identity') $true | Out-Null
    foreach ($name in @('certificate.der','private-key.der','identity.lock')) {
        Get-PocketIdentityAcl (Join-Path $Directory ('identity\' + $name)) $false | Out-Null
    }
}
function Initialize-PocketPrivateState([string]$Agent,[string]$Directory) {
    & $Agent init --state $Directory --gateway-bind '127.0.0.1:17892' --json | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Fresh private state initialization failed; staged state retained.' }
}
function Copy-PocketState([string]$Source, [string]$Destination) {
    # Never merge identities. Lock the source helper's durable state while copying.
    $Source = Get-PocketDirectoryPath $Source
    $Destination = Get-PocketDirectoryPath $Destination
    Assert-PocketLocalPath $Source
    Assert-PocketLocalPath $Destination
    Assert-PocketPlainPath $Destination
    if (Test-Path -LiteralPath $Destination) { throw 'Migration destination must be absent; never merge identities.' }
    if (($Destination + '\').StartsWith($Source + '\',[StringComparison]::OrdinalIgnoreCase)) { throw 'State migration paths cannot overlap.' }
    Assert-PocketInitializedState $Source
    $identityNames = @('certificate.der','private-key.der','identity.lock')
    $identityAcls = @{}
    $identityHashes = @{}
    $identityAcls['directory'] = Get-PocketIdentityAcl (Join-Path $Source 'identity') $true
    foreach ($name in $identityNames) {
        $path = Join-Path $Source ('identity\' + $name)
        $identityAcls[$name] = Get-PocketIdentityAcl $path $false
        $identityHashes[$name] = Get-PocketFileHash $path
    }
    $lockPath = Join-Path $Source 'agent.lock'
    Assert-PocketPlainPath $lockPath
    $lock = [IO.File]::Open($lockPath,[IO.FileMode]::OpenOrCreate,[IO.FileAccess]::ReadWrite,[IO.FileShare]::ReadWrite)
    $locked = $false
    $stage = $Destination + '.migration-' + [guid]::NewGuid().ToString('N')
    try {
        try { $lock.Lock(0,[long]::MaxValue); $locked = $true }
        catch { throw 'State migration requires the source helper to be stopped by its owner.' }
        Assert-PocketPlainPath $stage
        [void][IO.Directory]::CreateDirectory($stage)
        $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl = [Security.AccessControl.DirectorySecurity]::new()
        $acl.SetOwner($sid)
        $acl.SetAccessRuleProtection($true,$false)
        foreach ($identity in @($sid,[Security.Principal.SecurityIdentifier]::new('S-1-5-18'))) {
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($identity,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
        }
        Set-Acl -LiteralPath $stage -AclObject $acl
        $queue = [Collections.Generic.Queue[string]]::new()
        $queue.Enqueue($Source)
        while ($queue.Count) {
            foreach ($item in Get-ChildItem -LiteralPath $queue.Dequeue() -Force) {
                Assert-PocketPlainPath $item.FullName
                if ($item.FullName -eq $lockPath) { continue }
                $relative = $item.FullName.Substring($Source.TrimEnd('\','/').Length + 1)
                $target = Join-Path $stage $relative
                if ($item.PSIsContainer) { [void][IO.Directory]::CreateDirectory($target); $queue.Enqueue($item.FullName) }
                else { [IO.File]::Copy($item.FullName,$target,$false) }
            }
        }
        # Files must be protected FIRST: protecting the parent with no inheritable
        # ACE would otherwise strip the children's inherited access before Set-Acl.
        foreach ($name in $identityNames) {
            Set-PocketCopiedIdentityAcl (Join-Path $stage ('identity\' + $name)) $identityAcls[$name] $false
        }
        Set-PocketCopiedIdentityAcl (Join-Path $stage 'identity') $identityAcls['directory'] $true
        foreach ($name in $identityNames) {
            if ((Get-PocketFileHash (Join-Path $stage ('identity\' + $name))) -ne $identityHashes[$name] -or
                (Get-PocketFileHash (Join-Path $Source ('identity\' + $name))) -ne $identityHashes[$name]) {
                throw 'Identity bytes changed during state migration (contents omitted).'
            }
        }
        Assert-PocketInitializedState $Source
        Assert-PocketInitializedState $stage
        Assert-PocketPlainPath $Destination
        if (Test-Path -LiteralPath $Destination) { throw 'State destination appeared during migration.' }
        if ([IO.Path]::GetDirectoryName($stage) -ne [IO.Path]::GetDirectoryName($Destination)) { throw 'Invalid migration target.' }
        Move-PocketStagedDirectory $stage $Destination
    } finally {
        if ($locked) { $lock.Unlock(0,[long]::MaxValue) }
        $lock.Dispose()
        # Failed copies retain their private staging directory for owner recovery.
    }
}
# Dot-sourced script parameters share this scope. Preserve the explicit root
# and use the original installer argument map for all entry validation.
. (Join-Path $PSScriptRoot 'windows-startup.ps1') -InstallRoot $InstallRoot

function New-PocketShortcutBytes([string]$Temporary,[string]$Launcher,[string]$Mode,[string]$IconPath) {
    Invoke-PocketInstallStep 'shortcut' 'Initialize-PocketShellLink' { Initialize-PocketShellLink } | Out-Null
    try {
        Invoke-PocketInstallStep 'shortcut' 'IShellLinkW/IPersistFile.Save' { [PocketShellLink]::Write($Temporary,$Launcher,$Mode,$IconPath) } | Out-Null
        $read=Invoke-PocketInstallStep 'shortcut_verify' 'IPersistFile.Load/GetPath/GetArguments/GetIconLocation' { [PocketShellLink]::Read($Temporary) }
        if ($read[0] -ne $Launcher -or $read[1] -ne $Mode -or $read[2] -ne $IconPath -or $read[3] -ne '0') { throw 'Shortcut verification failed.' }
        return ,([IO.File]::ReadAllBytes($Temporary))
    } finally {
        if ([IO.File]::Exists($Temporary)) { [IO.File]::Delete($Temporary) }
    }
}
function Test-PocketShortcutTarget([string]$Path,[string]$Launcher,[string]$Mode) {
    if (-not [IO.File]::Exists($Path)) { return $false }
    Initialize-PocketShellLink
    try { $value=[PocketShellLink]::Read($Path); return $value[0] -eq $Launcher -and $value[1] -eq $Mode }
    catch { return $false } # An unreadable or user-modified link is never deleted as ours.
}
function Test-PocketManagerShortcut([string]$Path,[string]$Root) {
    $local=Get-PocketLocalAppData
    if($Root -ne (Join-Path $local 'CodexPocket')){return $false}
    return Test-PocketShortcutTarget $Path (Join-Path $local 'CodexPocketManager\Codex Pocket.exe') ''
}
function Get-PocketBackup([string]$Path) {
    $hash = Get-PocketFileHash $Path
    return @{path=$Path;hash=$hash;bytes=$(if($hash){[Convert]::ToBase64String([IO.File]::ReadAllBytes($Path))}else{$null})}
}
function Assert-PocketBackup($Backup) {
    if ($null -eq $Backup.bytes) { if ($null -ne $Backup.hash) { throw 'Invalid backup integrity.' }; return }
    if ((Get-PocketBytesHash ([Convert]::FromBase64String($Backup.bytes))) -ne $Backup.hash) { throw 'Backup integrity check failed.' }
}
function Write-PocketBackup($Backup,[AllowNull()]$ExpectedHash,[switch]$Compare) {
    Assert-PocketBackup $Backup
    Assert-PocketPlainPath $Backup.path
    if ($Compare -and (Get-PocketFileHash $Backup.path) -ne $ExpectedHash) { throw 'Shortcut or integration changed during publication; refusing drift.' }
    if ($null -eq $Backup.bytes) { if ([IO.File]::Exists($Backup.path)) {
        if($Compare){Initialize-PocketShellLink;[PocketShellLink]::DeleteIfHash($Backup.path,$ExpectedHash)}else{[IO.File]::Delete($Backup.path)}
    } }
    else { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Backup.path)); Write-PocketAtomic $Backup.path ([Convert]::FromBase64String($Backup.bytes)) }
}
function Get-PocketIntegrationSnapshot([string]$Manifest,[string[]]$Links,[switch]$AllowUnknownTask,[switch]$SkipTask) {
    $snapshot=@{manifest=(Get-PocketBackup $Manifest);links=@($Links|ForEach-Object{Get-PocketBackup $_});cli=(Get-PocketUserCliPath);cliKind=(Get-PocketUserCliKind);task=$null;taskKnown=$false}
    if (-not $SkipTask) {
        try { $snapshot.task=Get-PocketTaskXml; $snapshot.taskKnown=$true }
        catch {
            if (-not $AllowUnknownTask) { throw }
            $snapshot.taskFailure=Get-PocketOptionalFailure $_ 'startup_read' 'startup_snapshot_unknown' 'Get-PocketTaskXml'
        }
    }
    return $snapshot
}
function Get-PocketProperty($Value,[string]$Name,$Fallback) {
    if($Value -is [Collections.IDictionary]) { if($Value.Contains($Name)){return $Value[$Name]} }
    elseif($null -ne $Value -and $Value.PSObject.Properties[$Name]) { return $Value.$Name }
    return $Fallback
}
function Save-PocketRollbackSnapshot($Snapshot,[string]$InstallRoot) {
    Assert-PocketBackup $Snapshot.manifest
    $hash=$Snapshot.manifest.hash
    if ($hash -notmatch '^[a-f0-9]{64}$') { throw 'Invalid rollback record hash.' }
    $directory=Join-Path $InstallRoot 'rollback'
    Assert-PocketUnredirectedPath $directory
    [void][IO.Directory]::CreateDirectory($directory)
    $path=Join-Path $directory ($hash+'.json')
    Assert-PocketUnredirectedPath $path
    if ([IO.File]::Exists($path)) {
        if ((Get-PocketFileHash $path) -ne $hash) { throw 'Rollback archive integrity failed.' }
    } else { Write-PocketAtomic $path ([Convert]::FromBase64String($Snapshot.manifest.bytes)) }
    # Never embed the preceding installation recursively: the stable bootstrap
    # intentionally bounds its current record to 1 MiB.
    return @{manifest=@{path=$Snapshot.manifest.path;hash=$hash;bytes=$null;archiveFile=$hash+'.json'};links=$Snapshot.links;cli=$Snapshot.cli;cliKind=$Snapshot.cliKind;task=$Snapshot.task;taskKnown=(Get-PocketProperty $Snapshot 'taskKnown' $true)}
}
function Read-PocketRollbackSnapshot($Snapshot,[string]$InstallRoot) {
    $archive=Get-PocketProperty $Snapshot.manifest 'archiveFile' $null
    if ($null -eq $archive) { return $Snapshot } # Existing inline records remain readable.
    if ($archive -cne ($Snapshot.manifest.hash+'.json') -or $archive -cnotmatch '^[a-f0-9]{64}\.json$' -or $null -ne $Snapshot.manifest.bytes) { throw 'Invalid rollback archive reference.' }
    $path=Join-Path (Join-Path $InstallRoot 'rollback') $archive
    Assert-PocketUnredirectedPath $path
    if ((Get-Item -LiteralPath $path).Length -gt 64MB) { throw 'Rollback archive exceeds limit.' }
    $backup=Get-PocketBackup $path
    if ($backup.hash -ne $Snapshot.manifest.hash) { throw 'Rollback archive integrity failed.' }
    return @{manifest=@{path=$Snapshot.manifest.path;hash=$backup.hash;bytes=$backup.bytes};links=$Snapshot.links;cli=$Snapshot.cli;cliKind=(Get-PocketProperty $Snapshot 'cliKind' 'String');task=$Snapshot.task;taskKnown=(Get-PocketProperty $Snapshot 'taskKnown' $true)}
}
function Assert-PocketSnapshot($Snapshot,[string]$Manifest,[string[]]$Links) {
    if ($Snapshot.manifest.path -ne $Manifest -or $Snapshot.links.Count -ne $Links.Count) { throw 'Invalid recovery record path.' }
    Assert-PocketBackup $Snapshot.manifest
    if ((Get-PocketProperty $Snapshot 'taskKnown' $true) -isnot [bool]) { throw 'Invalid scheduled task snapshot flag.' }
    if (-not (Get-PocketProperty $Snapshot 'taskKnown' $true) -and $null -ne $Snapshot.task) { throw 'Unknown scheduled task snapshot cannot contain an authoritative task.' }
    if((Get-PocketProperty $Snapshot 'cliKind' 'String') -notin @('String','ExpandString')) { throw 'Invalid recovery environment kind.' }
    for($i=0;$i -lt $Links.Count;$i++) {
        if ($Snapshot.links[$i].path -ne $Links[$i]) { throw 'Invalid recovery shortcut record path.' }
        Assert-PocketBackup $Snapshot.links[$i]
    }
}
function Restore-PocketTransaction($Journal,[string]$Manifest,[string[]]$Links,[string]$Launcher) {
    $repair=Get-PocketProperty $Journal 'repair' $null
    if ($null -ne $repair) { Assert-PocketRepairScope $Journal $Manifest $Links $Launcher $repair.step $repair.operationId $repair.expectedGeneration }
    Assert-PocketSnapshot $Journal.before $Manifest $Links
    Assert-PocketSnapshot $Journal.after $Manifest $Links
    if ((Get-PocketProperty $Journal 'taskManaged' $true) -isnot [bool] -or (Get-PocketProperty $Journal 'optionalIntegration' $false) -isnot [bool]) { throw 'Invalid recovery integration flags.' }
    $cli=Get-PocketUserCliPath
    if ($cli -ne $Journal.before.cli -and $cli -ne $Journal.after.cli) { throw 'Environment drift during recovery.' }
    $kind=Get-PocketUserCliKind
    $beforeKind=Get-PocketProperty $Journal.before 'cliKind' 'String'
    $afterKind=Get-PocketProperty $Journal.after 'cliKind' 'String'
    if ($kind -ne $beforeKind -and $kind -ne $afterKind) { throw 'Environment kind drift during recovery.' }
    $linkHashes=@()
    foreach($i in 0..($Links.Count-1)) {
        $hash=Get-PocketFileHash $Links[$i]
        if ($hash -ne $Journal.before.links[$i].hash -and $hash -ne $Journal.after.links[$i].hash) { throw 'Shortcut drift during recovery.' }
        $linkHashes+=,$hash
    }
    $hash=Get-PocketFileHash $Manifest
    if ($hash -ne $Journal.before.manifest.hash -and $hash -ne $Journal.after.manifest.hash) { throw 'Installation record drift during recovery.' }
    if (Get-PocketProperty $Journal 'taskManaged' $true) {
        if (-not (Get-PocketProperty $Journal.before 'taskKnown' $true) -or -not (Get-PocketProperty $Journal.after 'taskKnown' $true)) { throw 'Cannot restore an unknown scheduled task snapshot.' }
        $task=Get-PocketTaskXml
        if (-not (Test-PocketTaskEquivalent $task $Journal.before.task) -and -not (Test-PocketTaskEquivalent $task $Journal.after.task)) { throw 'Scheduled task drift during recovery.' }
        if (-not (Test-PocketTaskEquivalent $task $Journal.before.task)) { Set-PocketTaskXml $Journal.before.task }
    } elseif ($Journal.before.task -cne $Journal.after.task -or (Get-PocketProperty $Journal.before 'taskKnown' $true) -ne (Get-PocketProperty $Journal.after 'taskKnown' $true)) { throw 'Invalid unmanaged task recovery record.' }
    for($i=0;$i -lt $Journal.before.links.Count;$i++) {
        $backup=$Journal.before.links[$i]
        if ($linkHashes[$i] -ne $backup.hash) { Write-PocketBackup $backup -ExpectedHash $linkHashes[$i] -Compare }
    }
    if ($cli -ne $Journal.before.cli -or $kind -ne $beforeKind) { Set-PocketUserCliPath $Journal.before.cli $beforeKind; Send-PocketEnvironmentChanged }
    if ((Get-PocketFileHash $Manifest) -ne $Journal.before.manifest.hash) { Write-PocketBackup $Journal.before.manifest }
    if($null -ne $repair){Sync-PocketRepairFile $Manifest}
}
function Set-PocketProperty($Value,[string]$Name,$Content) {
    if ($Value -is [Collections.IDictionary]) { $Value[$Name]=$Content }
    else { $Value | Add-Member -NotePropertyName $Name -NotePropertyValue $Content -Force }
}
function Get-PocketOptionalFailure($Failure,[string]$Stage,[string]$Code,[string]$Call) {
    $exception=$Failure.Exception
    $data=$exception.Data
    while ($null -ne $exception.InnerException) { $exception=$exception.InnerException }
    return @{state='pending';stage=$(if($data.Contains('PocketStage')){$data['PocketStage']}else{$Stage});code=$Code;call=$(if($data.Contains('PocketCall')){$data['PocketCall']}else{$Call});hresult=$(if($data.Contains('PocketHResult')){$data['PocketHResult']}else{'0x'+$exception.HResult.ToString('X8')})}
}
function New-PocketPendingIntegration([string]$Stage) { return @{state='pending';stage=$Stage;code='integration_pending';call=$null;hresult=$null} }
function Update-PocketInstallState($Record) {
    $pending=@($Record.integration.shortcuts | Where-Object {$_.state -ne 'completed'}).Count -gt 0 -or $Record.integration.startup.state -ne 'completed'
    Set-PocketProperty $Record 'installationState' $(if($pending){'installed_incomplete'}else{'installed'})
    Set-PocketProperty $Record 'coreInstalled' $true
    Set-PocketProperty $Record 'runtimeVerification' 'pending'
}
function Get-PocketInstallResult($Plan,$Record) {
    Update-PocketInstallState $Record
    $Plan.state=$Record.installationState
    $Plan.coreInstalled=$true
    $Plan.runtimeVerification=Get-PocketProperty $Plan 'runtimeVerification' 'pending'
    $Plan.exitCode=if($Plan.runtimeVerification -ne 'verified'){1}elseif($Plan.state -eq 'installed_incomplete'){2}else{0}
    $Plan.pendingIntegration=@()
    for($i=0;$i -lt 3;$i++) { if($Record.integration.shortcuts[$i].state -ne 'completed') { $Plan.pendingIntegration+=@{step=('shortcut_'+$i);details=$Record.integration.shortcuts[$i]} } }
    if ($Record.integration.startup.state -ne 'completed') { $Plan.pendingIntegration+=@{step='startup';details=$Record.integration.startup} }
    return $Plan
}
function Complete-PocketWindowsInstall($Plan,$Record,$Lifecycle) {
    $result=Get-PocketInstallResult $Plan $Record
    if ($null -ne $Lifecycle) {
        $verified=Invoke-PocketInstallStep 'runtime_verify' 'Complete-PocketInstallLifecycle' {
            Complete-PocketInstallLifecycle $Lifecycle $Plan.installRoot $Plan.stateDirectory $Record.generation
        }
        $result.processesStarted+=$verified.processesStarted
        $result.runtimeVerification=$verified.runtimeVerification
        $result.discoveryWarnings=@(Get-PocketProperty $verified 'discoveryWarnings' @())
        $result.exitCode=if($verified.runtimeVerification -ne 'verified'){1}elseif($result.state -eq 'installed_incomplete'){2}else{0}
    }
    return $result
}
function Get-PocketRecordBackup($Record,[string]$Path) {
    $bytes=[Text.UTF8Encoding]::new($false).GetBytes(($Record | ConvertTo-Json -Depth 30))
    return @{path=$Path;bytes=[Convert]::ToBase64String($bytes);hash=(Get-PocketBytesHash $bytes)}
}

# Process identities use the same Windows creation FILETIME, executable path and
# current-user ownership as runtime maintenance. Termination revalidates through
# ONE handle, so a PID reused between discovery and exit is never terminated.
function Initialize-PocketInstallProcessApi {
    if ('PocketInstallProcess' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Principal;
using System.Text;
public sealed class PocketInstallIdentity {
    public int pid; public ulong createdAt; public string executable; public int parentPid;
}
public sealed class PocketInstallRow {
    public int ProcessId; public int ParentProcessId; public string Name,ExecutablePath,CommandLine;
}
public static class PocketInstallProcess {
    [DllImport("kernel32.dll",EntryPoint="GetSystemDirectoryW",CharSet=CharSet.Unicode,SetLastError=true)] static extern uint GetSystemDirectory(StringBuilder path,uint count);
    public static string ConsoleHostPath() {
        var path=new StringBuilder(32768);uint count=GetSystemDirectory(path,(uint)path.Capacity);
        if(count==0 || count>=path.Capacity) throw new Win32Exception();
        return System.IO.Path.Combine(path.ToString(),"conhost.exe");
    }
    [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)] struct ProcessEntry {
        public uint size,usage,pid; public UIntPtr heap; public uint module,threads,parent;
        public int priority; public uint flags;
        [MarshalAs(UnmanagedType.ByValTStr,SizeConst=260)] public string image;
    }
    [StructLayout(LayoutKind.Sequential)] struct UnicodeString {public ushort length,maximum;public IntPtr buffer;}
    [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr CreateToolhelp32Snapshot(uint flags,uint pid);
    [DllImport("kernel32.dll",EntryPoint="Process32FirstW",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool ProcessFirst(IntPtr snapshot,ref ProcessEntry entry);
    [DllImport("kernel32.dll",EntryPoint="Process32NextW",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool ProcessNext(IntPtr snapshot,ref ProcessEntry entry);
    [DllImport("ntdll.dll",EntryPoint="NtQueryInformationProcess")] static extern int QueryProcessBuffer(IntPtr h,int kind,IntPtr data,int size,out int returned);
    [StructLayout(LayoutKind.Sequential)] struct BasicInformation {
        public IntPtr reserved1,peb,reserved2,reserved3,uniquePid,parentPid;
    }
    [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr h,int kind,out BasicInformation info,int size,out int returned);
    [DllImport("kernel32.dll",SetLastError=true)] static extern IntPtr OpenProcess(uint rights,bool inherit,int pid);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool CloseHandle(IntPtr h);
    [DllImport("kernel32.dll",SetLastError=true)] static extern uint WaitForSingleObject(IntPtr h,uint ms);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetProcessTimes(IntPtr h,out long created,out long exit,out long kernel,out long user);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool QueryFullProcessImageName(IntPtr h,int flags,StringBuilder path,ref int count);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool TerminateProcess(IntPtr h,uint code);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool OpenProcessToken(IntPtr h,uint access,out IntPtr token);
    [DllImport("shell32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern IntPtr CommandLineToArgvW(string line,out int count);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr h);
    [DllImport("iphlpapi.dll")] static extern uint GetExtendedTcpTable(IntPtr table,ref uint size,bool ordered,int family,int tableClass,uint reserved);
    static string CommandLine(IntPtr h) {
        int needed;QueryProcessBuffer(h,60,IntPtr.Zero,0,out needed);
        if(needed<Marshal.SizeOf(typeof(UnicodeString)) || needed>131072) return null;
        IntPtr data=Marshal.AllocHGlobal(needed);
        try {
            int returned;if(QueryProcessBuffer(h,60,data,needed,out returned)!=0 || returned>needed) return null;
            var text=(UnicodeString)Marshal.PtrToStructure(data,typeof(UnicodeString));
            long offset=text.buffer.ToInt64()-data.ToInt64();
            if(text.length%2!=0 || text.length>text.maximum || offset<Marshal.SizeOf(typeof(UnicodeString)) || offset>needed-text.length) return null;
            return Marshal.PtrToStringUni(text.buffer,text.length/2);
        } finally {Marshal.FreeHGlobal(data);}
    }
    // Win32 enumeration avoids dependence on WMI availability. This is discovery
    // only: every selected member is still independently captured and hashed.
    public static PocketInstallRow[] Snapshot() {
        var result=new System.Collections.Generic.List<PocketInstallRow>();
        IntPtr snapshot=CreateToolhelp32Snapshot(2,0);
        if(snapshot==new IntPtr(-1)) throw new Win32Exception();
        try {
            var entry=new ProcessEntry();entry.size=(uint)Marshal.SizeOf(typeof(ProcessEntry));
            bool found=ProcessFirst(snapshot,ref entry);
            if(!found && Marshal.GetLastWin32Error()!=18) throw new Win32Exception();
            while(found) {
                if(result.Count>=32768) throw new InvalidOperationException("Process snapshot exceeds limit");
                var row=new PocketInstallRow{ProcessId=checked((int)entry.pid),ParentProcessId=checked((int)entry.parent),Name=entry.image};
                IntPtr h=OpenProcess(0x1000|0x100000,false,row.ProcessId);
                if(h!=IntPtr.Zero) {
                    try {
                        var path=new StringBuilder(32768);int size=path.Capacity;
                        if(QueryFullProcessImageName(h,0,path,ref size)) {row.ExecutablePath=path.ToString();row.CommandLine=CommandLine(h);}
                    } finally {CloseHandle(h);}
                }
                result.Add(row);found=ProcessNext(snapshot,ref entry);
                if(!found && Marshal.GetLastWin32Error()!=18) throw new Win32Exception();
            }
            return result.ToArray();
        } finally {CloseHandle(snapshot);}
    }
    static PocketInstallIdentity Read(IntPtr h,int pid) {
        uint presence=WaitForSingleObject(h,0);
        if(presence==0) return null;
        if(presence!=258) throw new Win32Exception();
        IntPtr token;
        if(!OpenProcessToken(h,8,out token)) throw new Win32Exception();
        try {
            using(var owner=new WindowsIdentity(token))
            using(var current=WindowsIdentity.GetCurrent()) {
                if(!owner.User.Equals(current.User)) throw new InvalidOperationException("Pocket process owner changed");
            }
        } finally {CloseHandle(token);}
        long created,exit,kernel,user;
        if(!GetProcessTimes(h,out created,out exit,out kernel,out user)) throw new Win32Exception();
        var path=new StringBuilder(32768);int size=path.Capacity;
        if(!QueryFullProcessImageName(h,0,path,ref size)) throw new Win32Exception();
        BasicInformation basic;int returned;
        if(NtQueryInformationProcess(h,0,out basic,Marshal.SizeOf(typeof(BasicInformation)),out returned)!=0 || returned!=Marshal.SizeOf(typeof(BasicInformation)))
            throw new InvalidOperationException("Pocket process parent identity unavailable");
        if(WaitForSingleObject(h,0)!=258) throw new InvalidOperationException("Pocket process changed during capture");
        return new PocketInstallIdentity {pid=pid,createdAt=(ulong)created,executable=path.ToString(),parentPid=checked((int)basic.parentPid.ToInt64())};
    }
    public static PocketInstallIdentity Capture(int pid) {
        if(pid<=0) throw new InvalidOperationException("Invalid Pocket PID");
        IntPtr h=OpenProcess(0x1000|0x100000,false,pid);
        if(h==IntPtr.Zero) {if(Marshal.GetLastWin32Error()==87) return null;throw new Win32Exception();}
        try {return Read(h,pid);} finally {CloseHandle(h);}
    }
    public static void Stop(int pid,ulong created,string executable) {
        IntPtr h=OpenProcess(1|0x1000|0x100000,false,pid);
        if(h==IntPtr.Zero) {if(Marshal.GetLastWin32Error()==87) return;throw new Win32Exception();}
        try {
            var actual=Read(h,pid);
            if(actual==null) return;
            if(actual.createdAt!=created || !String.Equals(actual.executable,executable,StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Pocket process identity changed; refusing termination");
            if(!TerminateProcess(h,0) || WaitForSingleObject(h,15000)!=0) throw new Win32Exception();
        } finally {CloseHandle(h);}
    }
    public static string[] Arguments(string line) {
        int count;IntPtr raw=CommandLineToArgvW(line,out count);
        if(raw==IntPtr.Zero) throw new Win32Exception();
        try {var result=new string[count];for(int i=0;i<count;i++) result[i]=Marshal.PtrToStringUni(Marshal.ReadIntPtr(raw,i*IntPtr.Size));return result;}
        finally {LocalFree(raw);}
    }
    public static int LoopbackListenerOwner(int port) {
        if(port<1 || port>65535) throw new InvalidOperationException("Invalid control port");
        uint size=0;uint error=GetExtendedTcpTable(IntPtr.Zero,ref size,false,2,3,0);
        if(error!=122 && error!=0) throw new Win32Exception((int)error);
        IntPtr table=Marshal.AllocHGlobal((int)size);
        try {
            error=GetExtendedTcpTable(table,ref size,false,2,3,0);
            if(error!=0) throw new Win32Exception((int)error);
            int count=Marshal.ReadInt32(table);int found=0;
            if(count<0 || 4L+24L*count>size) throw new InvalidOperationException("Invalid control owner table");
            for(int i=0;i<count;i++) {
                IntPtr row=IntPtr.Add(table,4+24*i);
                uint address=(uint)Marshal.ReadInt32(row,4);
                uint raw=(uint)Marshal.ReadInt32(row,8);
                int localPort=(int)(((raw & 255)<<8)|((raw>>8)&255));
                if(Marshal.ReadInt32(row)==2 && address==0x0100007f && localPort==port) {
                    int owner=Marshal.ReadInt32(row,20);
                    if(found!=0 && found!=owner) throw new InvalidOperationException("Ambiguous control listener owner");
                    found=owner;
                }
            }
            if(found==0) throw new InvalidOperationException("Control listener owner unavailable");
            return found;
        } finally {Marshal.FreeHGlobal(table);}
    }
}
'@
}
function Get-PocketInstallProcessIdentity([int]$ProcessId) {
    Initialize-PocketInstallProcessApi
    return [PocketInstallProcess]::Capture($ProcessId)
}
function Stop-PocketInstallProcess($Identity) {
    Initialize-PocketInstallProcessApi
    if ((Get-PocketFileHash $Identity.executable) -ne $Identity.sha256) { throw 'Pocket process image changed; refusing termination.' }
    [PocketInstallProcess]::Stop($Identity.pid,$Identity.createdAt,$Identity.executable)
}
function Get-PocketInstallProcesses { Initialize-PocketInstallProcessApi; return @([PocketInstallProcess]::Snapshot()) }
function Get-PocketConsoleHostPath { Initialize-PocketInstallProcessApi; return [PocketInstallProcess]::ConsoleHostPath() }
function Get-PocketInstallControlOwner([string]$StateDirectory) {
    $endpoint=Read-PocketRepairJson (Join-Path $StateDirectory 'control.json') 4096
    if($endpoint.protocol -ne 1){throw 'Invalid legacy control endpoint.'}
    Initialize-PocketInstallProcessApi
    return [PocketInstallProcess]::LoopbackListenerOwner([int]$endpoint.port)
}
function Get-PocketAuthenticatedInstallerAgent($Health,$Agents,[string]$StateDirectory) {
    $runtime=Get-PocketProperty $Health 'helperRuntime' $null
    if($null -ne $runtime) {
        $matches=@($Agents | Where-Object {$_.pid -eq $runtime.pid -and $_.generation -eq $runtime.generation})
    } else {
        # Stock 0.6.3 predates runtime stamps. Associate its authenticated socket
        # with the kernel's exact listener owner, then recheck creation identity.
        $owner=Get-PocketInstallControlOwner $StateDirectory
        $matches=@($Agents|Where-Object {$_.pid -eq $owner})
    }
    if($matches.Count -ne 1){throw 'Authenticated helper identity does not match the process group.'}
    $identity=$matches[0];$actual=Get-PocketInstallProcessIdentity $identity.pid
    if($null -eq $actual -or $actual.createdAt -ne $identity.createdAt -or $actual.executable -ne $identity.executable){throw 'Authenticated helper creation identity changed.'}
    if($null -ne $runtime) {
        $claimed=Get-PocketProperty $runtime 'processIdentity' $null
        if($null -ne $claimed -and ($claimed.pid -ne $identity.pid -or $claimed.createdAt -ne $identity.createdAt)){throw 'Authenticated helper creation identity changed.'}
    }
    return $identity
}
function Get-PocketInstallArguments([string]$CommandLine) {
    if (-not $CommandLine) { throw 'Pocket command line unavailable.' }
    Initialize-PocketInstallProcessApi
    return ,([PocketInstallProcess]::Arguments($CommandLine))
}
function Get-PocketInstallShadowLauncherPath([string]$InstallRoot) {
    # Only the current user's registered official Codex package is eligible.
    # A physical cached executable is different from accepting a redirected
    # state directory: its owner and exact installed bytes are checked below.
    $local=Get-PocketLocalAppData
    if ($InstallRoot -ne (Join-Path $local 'CodexPocket')) { return $null }
    $package=Get-PocketDesktopPackage
    if ($package.PackageFamilyName -cne 'OpenAI.Codex_2p2nqsd0c76g0') { return $null }
    return Join-Path $local 'Packages\OpenAI.Codex_2p2nqsd0c76g0\LocalCache\Local\CodexPocket\pocket-launcher.exe'
}
function Get-PocketInstallShadowLauncher([string]$InstallRoot,$Record) {
    $path=Get-PocketInstallShadowLauncherPath $InstallRoot
    if (-not $path -or -not [IO.File]::Exists($path)) { return $null }
    Assert-PocketUnredirectedPath $path
    if ($null -eq $Record -or $Record.installRoot -ne $InstallRoot -or $Record.bridge -ne (Join-Path $InstallRoot 'pocket-launcher.exe')) { throw 'MSIX launcher shadow identity is unverified.' }
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if ((Get-Acl -LiteralPath $path).GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $sid) { throw 'MSIX launcher shadow owner is unverified.' }
    $hash=Get-PocketFileHash $path
    if ($hash -cne $Record.launcherHash) { throw 'MSIX launcher shadow integrity differs from the installed launcher.' }
    return @{path=$path;sha256=$hash;state='captured'}
}
function Archive-PocketInstallShadowLauncher($Lifecycle,[string]$LifecyclePath) {
    $alias=Get-PocketProperty $Lifecycle 'shadowLauncher' $null
    if ($null -eq $alias) { return }
    $expected=Get-PocketInstallShadowLauncherPath $Lifecycle.installRoot
    if (-not $expected -or $alias.path -ne $expected -or $alias.sha256 -cnotmatch '^[a-f0-9]{64}$') { throw 'MSIX launcher shadow archive identity changed.' }
    Assert-PocketUnredirectedPath $alias.path
    foreach($row in @(Get-PocketInstallProcesses)) {
        if ($row.ExecutablePath -notin @($alias.path,(Join-Path $Lifecycle.installRoot 'pocket-launcher.exe'))) { continue }
        $owner=Get-PocketInstallProcessIdentity ([int]$row.ProcessId)
        if ($null -ne $owner -and $owner.executable -eq $alias.path) { throw 'MSIX launcher shadow is still running.' }
    }
    $directory=Join-Path $Lifecycle.installRoot 'recovery'
    $archive=Join-Path $directory ('msix-launcher-'+$alias.sha256+'.exe')
    Assert-PocketUnredirectedPath $archive
    if ((Get-PocketProperty $alias 'archive' $archive) -ne $archive) { throw 'MSIX launcher shadow archive path changed.' }
    $sourceHash=Get-PocketFileHash $alias.path
    $archiveHash=Get-PocketFileHash $archive
    if (($null -ne $sourceHash -and $sourceHash -cne $alias.sha256) -or ($null -ne $archiveHash -and $archiveHash -cne $alias.sha256)) { throw 'MSIX launcher shadow or archive changed.' }
    if ($null -eq $sourceHash -and $null -eq $archiveHash) { throw 'MSIX launcher shadow recovery evidence is missing.' }
    Set-PocketProperty $alias 'archive' $archive
    Set-PocketProperty $alias 'state' 'archive_pending'
    Write-PocketRepairDurableJson $LifecyclePath $Lifecycle
    [void][IO.Directory]::CreateDirectory($directory)
    if ($null -eq $archiveHash) {[IO.File]::Copy($alias.path,$archive,$false)}
    # A previous attempt may have copied successfully and failed to flush.
    # Revalidate durability on every attempt before removing the source.
    Sync-PocketRepairFile $archive
    if ((Get-PocketFileHash $archive) -cne $alias.sha256) { throw 'MSIX launcher shadow archive integrity failed.' }
    # Keep the old bytes, then remove only the verified executable overlay.
    # All cached state/history stays intact. Windows can now resolve the
    # canonical launcher after the new generation is published.
    if ($null -ne $sourceHash) {
        if ((Get-PocketFileHash $alias.path) -cne $alias.sha256) { throw 'MSIX launcher shadow changed during archival.' }
        [IO.File]::Delete($alias.path)
    }
    $alias.state='archived';Write-PocketRepairDurableJson $LifecyclePath $Lifecycle
}
function Get-PocketInstallGroup([string]$InstallRoot,[string]$StateDirectory,[switch]$InspectOnly) {
    $prefix=(Join-Path $InstallRoot 'bin')+'\'
    $rows=@(Get-PocketInstallProcesses)
    $group=@();$verified=@{}
    $shadowPath=Get-PocketInstallShadowLauncherPath $InstallRoot
    foreach($row in $rows) {
        $path=[string]$row.ExecutablePath
        if ($path -eq (Join-Path $InstallRoot 'pocket-launcher.exe') -or ($shadowPath -and $path -eq $shadowPath)) {
            $record=Read-PocketRepairJson (Join-Path $InstallRoot 'desktop-install.json')
            if ($record.installRoot -ne $InstallRoot -or $record.stateDirectory -ne $StateDirectory -or $record.bridge -ne (Join-Path $InstallRoot 'pocket-launcher.exe') -or (Get-PocketFileHash $record.bridge) -ne $record.launcherHash) { throw 'Stable launcher ownership unverified.' }
            $identity=Get-PocketInstallProcessIdentity ([int]$row.ProcessId)
            if ($null -ne $identity) {
                if ($identity.executable -ne $record.bridge) {
                    if (-not $shadowPath -or $identity.executable -ne $shadowPath) { throw 'Stable launcher identity changed.' }
                    $alias=Get-PocketInstallShadowLauncher $InstallRoot $record
                    if ($null -eq $alias) { throw 'MSIX launcher shadow identity changed.' }
                }
                $group+=@{pid=$identity.pid;createdAt=$identity.createdAt;executable=$identity.executable;sha256=$record.launcherHash;generation=$record.generation;name='pocket-launcher.exe';parentPid=[int]$row.ParentProcessId}
            }
            continue
        }
        if (-not $path -or -not $path.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)) { continue }
        $relative=$path.Substring($prefix.Length)
        if ($relative -notmatch '^([a-f0-9]{64})\\(pocket-(supervisor|agent|desktop|bridge|runtime-host|upgrade)\.exe|cloudflared\.exe)$') { continue }
        $generation=$Matches[1];$name=[IO.Path]::GetFileName($path)
        $bin=Join-Path $InstallRoot ('bin\'+$generation)
        if (-not $verified.ContainsKey($generation)) {
            $inventory=Test-PocketWindowsDirectory $bin
            if ((Get-PocketFileHash (Join-Path $bin 'windows-manifest.json')) -ne $generation) { throw 'Running Pocket generation inventory changed.' }
            $verified[$generation]=$inventory
        }
        $entry=@($verified[$generation].files | Where-Object {$_.path -eq $name})
        if ($entry.Count -ne 1 -or (Get-PocketFileHash $path) -ne $entry[0].sha256) { throw 'Running Pocket executable failed inventory verification.' }
        $identity=Get-PocketInstallProcessIdentity ([int]$row.ProcessId)
        if ($null -eq $identity) { continue }
        if ($identity.executable -ne $path) { throw 'Pocket process image changed during inventory.' }
        if(-not $row.CommandLine){throw 'Pocket process command line unavailable; refusing incomplete inventory.'}
        $args=Get-PocketInstallArguments $row.CommandLine
        if ($name -in @('pocket-supervisor.exe','pocket-agent.exe','pocket-runtime-host.exe','pocket-upgrade.exe')) {
            $indices=@(for($i=0;$i -lt $args.Count;$i++){if($args[$i] -eq '--state'){$i}})
            if ($indices.Count -ne 1 -or $indices[0]+1 -ge $args.Count) { throw 'Pocket process state directory differs from this installation.' }
            $processState=Get-PocketDirectoryPath $args[$indices[0]+1]
            $stateMatches=$processState -eq $StateDirectory
            if ($name -eq 'pocket-runtime-host.exe') { $stateMatches=$stateMatches -or $processState.StartsWith($StateDirectory+'\',[StringComparison]::OrdinalIgnoreCase) }
            if (-not $stateMatches) { throw 'Pocket process state directory differs from this installation.' }
        }
        $nativeBinary=$null
        if($name -in @('pocket-bridge.exe','pocket-runtime-host.exe')) {
            $option=if($name -eq 'pocket-bridge.exe'){'--original'}else{'--binary'}
            $index=@(for($i=0;$i -lt $args.Count-1;$i++){if($args[$i] -eq $option){$i}})
            if($index.Count -eq 1){$nativeBinary=Get-PocketFullPath $args[$index[0]+1];Assert-PocketUnredirectedPath $nativeBinary}
        }
        $group+=@{pid=$identity.pid;createdAt=$identity.createdAt;executable=$identity.executable;sha256=$entry[0].sha256;generation=$generation;name=$name;parentPid=[int]$row.ParentProcessId;nativeBinary=$nativeBinary;hostState=$(if($name -eq 'pocket-runtime-host.exe'){$processState}else{$null})}
    }
    # cloudflared is owned only through a verified Pocket parent. Never select a
    # system/global tunnel by name. External native Codex work is not in this set.
    foreach($item in @($group | Where-Object {$_.name -eq 'cloudflared.exe'})) {
        $parents=@($group | Where-Object {$_.pid -eq $item.parentPid -and $_.name -in @('pocket-supervisor.exe','pocket-agent.exe','pocket-runtime-host.exe') -and $_.createdAt -lt $item.createdAt})
        if ($parents.Count -ne 1) { $group=@($group | Where-Object {$_.pid -ne $item.pid}) }
    }
    $package=Get-PocketDesktopPackage
    $desktopPaths=@((Join-Path $package.InstallLocation 'app\Codex.exe'),(Join-Path $package.InstallLocation 'app\ChatGPT.exe'))
    # A verified bridge can connect a desktop to its native runtime. A launcher
    # can also be servicing the UI or supervisor below an unrelated Codex shell.
    foreach($seed in @($group | Where-Object {$_.name -eq 'pocket-bridge.exe'})) {
        $parent=$seed.parentPid;$childCreated=$seed.createdAt;$seen=@{}
        for($depth=0;$depth -lt 12 -and $parent -gt 0 -and -not $seen.ContainsKey($parent);$depth++) {
            $seen[$parent]=$true;$ancestors=@($rows | Where-Object {$_.ProcessId -eq $parent})
            if($ancestors.Count -ne 1){break};$row=$ancestors[0]
            try {$ancestor=Get-PocketInstallProcessIdentity $parent}
            catch {
                # A task-launched supervisor has a SYSTEM service ancestor.
                # It is outside this installation's current-user process tree.
                # Failure to identify a potential Codex desktop is still fatal.
                if ($row.ExecutablePath -in $desktopPaths -or $row.Name -in @('Codex.exe','ChatGPT.exe')) { throw }
                break
            }
            if($null -eq $ancestor -or $ancestor.createdAt -ge $childCreated){break}
            if($ancestor.executable -in $desktopPaths) {
                if(@($group | Where-Object {$_.pid -eq $parent}).Count -eq 0) {
                    Assert-PocketUnredirectedPath $ancestor.executable
                    $group+=@{pid=$parent;createdAt=$ancestor.createdAt;executable=$ancestor.executable;sha256=(Get-PocketFileHash $ancestor.executable);generation=$null;name='associated-desktop';parentPid=[int]$row.ParentProcessId}
                }
                break
            }
            # Only walk through a launcher already verified for this installation.
            if (-not @($group | Where-Object {$_.name -eq 'pocket-launcher.exe' -and $_.pid -eq $parent -and $_.createdAt -eq $ancestor.createdAt}).Count) { break }
            $childCreated=$ancestor.createdAt;$parent=[int]$row.ParentProcessId
        }
    }
    foreach($parent in @($group | Where-Object {$_.name -in @('pocket-bridge.exe','pocket-runtime-host.exe')})) {
        foreach($row in @($rows | Where-Object {$_.ParentProcessId -eq $parent.pid})) {
            if(@($group | Where-Object {$_.pid -eq $row.ProcessId}).Count -gt 0){continue}
            $expected=Get-PocketProperty $parent 'nativeBinary' $null
            if(-not $expected){$expected=Join-Path $package.InstallLocation 'app\resources\codex.exe'}
            if($row.ExecutablePath -ne $expected){continue}
            $native=Get-PocketInstallProcessIdentity ([int]$row.ProcessId)
            if($null -eq $native){continue}
            if($native.executable -ne $expected -or $native.createdAt -le $parent.createdAt){throw 'Associated native process identity unverified.'}
            Assert-PocketUnredirectedPath $expected
            $group+=@{pid=$native.pid;createdAt=$native.createdAt;executable=$native.executable;sha256=(Get-PocketFileHash $expected);generation=$null;name='associated-native';parentPid=$parent.pid}
        }
    }
    # Killing an ancestor of this installer can cut off installation mid-write.
    # Setup is a separate process; a CLI invoked from Codex must be detached first.
    $selfRows=@($rows|Where-Object {$_.ProcessId -eq $PID})
    if($selfRows.Count -eq 1 -and -not $InspectOnly) {
        $parent=[int]$selfRows[0].ParentProcessId;$seen=@{}
        while($parent -gt 0 -and -not $seen.ContainsKey($parent)) {
            if(@($group|Where-Object {$_.pid -eq $parent}).Count -gt 0){throw 'detached_installer_required: updater is running under a process it must restart.'}
            $seen[$parent]=$true;$parents=@($rows|Where-Object {$_.ProcessId -eq $parent})
            if($parents.Count -ne 1){break};$parent=[int]$parents[0].ParentProcessId
        }
    }
    return ,$group
}
function Get-PocketNativeInventory([string]$InstallRoot,[string]$StateDirectory) {
    $group=Get-PocketInstallGroup $InstallRoot $StateDirectory -InspectOnly
    $desktops=@($group|Where-Object {$_.name -eq 'associated-desktop'})
    $bridges=@($group|Where-Object {$_.name -eq 'pocket-bridge.exe'})
    if($desktops.Count -eq 0 -and $bridges.Count -eq 0){
        $package=Get-PocketDesktopPackage
        $paths=@((Join-Path $package.InstallLocation 'app\Codex.exe'),(Join-Path $package.InstallLocation 'app\ChatGPT.exe'))
        if(@(Get-PocketInstallProcesses|Where-Object {$_.ExecutablePath -in $paths}).Count){throw 'desktop_startup_or_unmanaged'}
        return @{group=@();descriptors=@()}
    }
    # One exact desktop may own multiple native connections. Every Bridge must
    # be included; an unrelated desktop, detached Bridge or Host is not ours.
    if($desktops.Count -ne 1 -or $bridges.Count -lt 1 -or $bridges.Count -gt 16){throw 'native_tree_ambiguous'}
    $rows=@(Get-PocketInstallProcesses);$ids=@{};$parents=@{}
    $rootIdentity=Get-PocketInstallProcessIdentity ([int]$desktops[0].pid)
    if($null -eq $rootIdentity -or $rootIdentity.createdAt -ne $desktops[0].createdAt -or $rootIdentity.executable -ne $desktops[0].executable){throw 'native_tree_changed'}
    $ids[[int]$rootIdentity.pid]=$rootIdentity
    do {
        $added=$false
        foreach($row in $rows){
            $childPid=[int]$row.ProcessId;$parentPid=[int]$row.ParentProcessId
            if(-not $ids.ContainsKey($parentPid) -or $ids.ContainsKey($childPid)){continue}
            $parent=$ids[$parentPid];$child=Get-PocketInstallProcessIdentity $childPid
            # ParentProcessId alone may name a reused PID. Bind this edge to
            # current handle identities and require strict per-edge birth order.
            if($null -eq $child -or $child.parentPid -ne $parentPid -or $child.executable -ne $row.ExecutablePath -or $child.createdAt -le $parent.createdAt){throw 'native_parent_identity_unverified'}
            $ids[$childPid]=$child;$parents[$childPid]=$parent;$added=$true
            if($ids.Count -gt 128){throw 'native_tree_limit'}
        }
    }while($added)
    if($ids.Count -gt 128){throw 'native_tree_limit'}
    foreach($bridge in $bridges){if(-not $ids.ContainsKey([int]$bridge.pid)){throw 'native_parent_unverified'}}
    $tree=@($group|Where-Object {$ids.ContainsKey([int]$_.pid)})
    foreach($member in $tree){
        $identity=$ids[[int]$member.pid]
        if($identity.createdAt -ne $member.createdAt -or $identity.executable -ne $member.executable){throw 'native_tree_changed'}
    }
    foreach($row in $rows|Where-Object {$ids.ContainsKey([int]$_.ProcessId)}){
        if(@($tree|Where-Object {$_.pid -eq $row.ProcessId}).Count){continue}
        $identity=$ids[[int]$row.ProcessId]
        if($identity.executable -eq (Get-PocketConsoleHostPath)) {
            $parent=@($tree|Where-Object {$_.pid -eq $identity.parentPid -and $_.name -in @('associated-desktop','associated-native','desktop-child','pocket-bridge.exe','pocket-launcher.exe')})
            if($parent.Count -ne 1){throw 'native_unfenced_console_parent'}
            Assert-PocketUnredirectedPath $identity.executable
            $tree+=@{pid=$identity.pid;createdAt=$identity.createdAt;executable=$identity.executable;sha256=(Get-PocketFileHash $identity.executable);name='console-host';parentPid=$identity.parentPid}
            continue
        }
        if($identity.executable -ne $desktops[0].executable){throw 'native_unfenced_descendant'}
        $tree+=@{pid=$identity.pid;createdAt=$identity.createdAt;executable=$identity.executable;sha256=(Get-PocketFileHash $identity.executable);name='desktop-child';parentPid=[int]$row.ParentProcessId}
    }
    if(@($tree|Where-Object {$_.name -notin @('associated-desktop','associated-native','desktop-child','pocket-bridge.exe','pocket-launcher.exe','console-host')}).Count){throw 'native_unfenced_descendant'}
    foreach($member in $tree){
        $identity=$ids[[int]$member.pid];$actual=Get-PocketInstallProcessIdentity ([int]$member.pid)
        if($null -eq $actual -or $actual.createdAt -ne $identity.createdAt -or $actual.executable -ne $identity.executable -or $actual.parentPid -ne $identity.parentPid){throw 'native_tree_changed'}
        if($parents.ContainsKey([int]$member.pid)){
            $parent=$parents[[int]$member.pid]
            Set-PocketProperty $member 'parentPid' $parent.pid
            Set-PocketProperty $member 'parentIdentity' @{pid=$parent.pid;createdAt=$parent.createdAt;executable=$parent.executable}
        }
    }
    $natives=@($tree|Where-Object {$_.name -eq 'associated-native'})
    if($natives.Count -ne $bridges.Count){throw 'native_connection_incomplete'}
    foreach($bridge in $bridges){
        if(@($natives|Where-Object {$_.parentPid -eq $bridge.pid}).Count -ne 1){throw 'native_connection_ambiguous'}
    }
    $directory=Join-Path $InstallRoot 'runtimes';Assert-PocketUnredirectedPath $directory
    $descriptors=@(if([IO.Directory]::Exists($directory)){foreach($file in Get-ChildItem -LiteralPath $directory -File -Filter '*.json'){
        $d=Read-PocketRepairJson $file.FullName 16384
        if(@($bridges|Where-Object {$_.pid -eq $d.pid}).Count){$file.FullName}
    }})
    foreach($bridge in $bridges){
        if(@($descriptors|Where-Object {(Read-PocketRepairJson $_ 16384).pid -eq $bridge.pid}).Count -ne 1){throw 'native_descriptor_missing_or_ambiguous'}
    }
    return @{group=$tree;descriptors=$descriptors}
}
function Assert-PocketInstallLocksFree([string]$InstallRoot,[string]$StateDirectory,$Group=@()) {
    $locks=@();$locked=@()
    try {
        $paths=@((Join-Path $InstallRoot 'control\supervisor.lock'),(Join-Path $StateDirectory 'desktop\supervisor.lock'),(Join-Path $StateDirectory 'agent.lock'),(Join-Path $InstallRoot 'control\upgrade.lock'),(Join-Path $StateDirectory 'desktop\upgrade.lock'),(Join-Path $StateDirectory 'desktop\maintenance.lock'))
        foreach($item in @($Group|Where-Object {$_.name -eq 'pocket-runtime-host.exe'})) {
            $directory=Get-PocketProperty $item 'hostState' $null
            if($directory){$paths+=@((Join-Path $directory 'host.lock'),(Join-Path $directory 'ensure.lock'))}
        }
        foreach($path in $paths) {
            Assert-PocketUnredirectedPath $path
            if (-not [IO.File]::Exists($path)) { continue }
            $file=[IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::ReadWrite)
            $locks+=@($file)
            try {$file.Lock(0,[long]::MaxValue);$locked+=@($file)} catch {throw 'Pocket owner lock is still held; refusing installation.'}
        }
    } finally {foreach($file in $locked){$file.Unlock(0,[long]::MaxValue)};foreach($file in $locks){$file.Dispose()}}
}
function Invoke-PocketInstallControl([string]$StateDirectory,[string]$Method,$Params=@{}) {
    # Authenticated reads, exact cancellation and the bounded assistant recovery
    # path below. Preparation is serialized by the broker and does not generate.
    # No CLI fallback, native task replay, thread/turn calls or handoff release.
    if ($Method -notin @('status','routes/read','upgrade/cancel','assistant/status','assistant/prepare')) { throw 'Unsupported installer control method.' }
    $path=Join-Path $StateDirectory 'control.json'
    Assert-PocketUnredirectedPath $path
    $endpoint=Read-PocketRepairJson $path 4096
    $acl=Get-Acl -LiteralPath $path
    $descriptor=[Security.AccessControl.RawSecurityDescriptor]::new($acl.GetSecurityDescriptorBinaryForm(),0)
    if($null -eq $descriptor.DiscretionaryAcl){throw 'Local control endpoint has an unprotected null DACL.'}
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    if ($acl.Owner -ne $sid -and $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -ne $sid) { throw 'Local control endpoint owner unverified.' }
    foreach($rule in $acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier])) {
        if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin @($sid,'S-1-5-18')) { throw 'Local control endpoint grants another principal access.' }
    }
    if ($endpoint.protocol -ne 1 -or $endpoint.port -lt 1 -or $endpoint.port -gt 65535 -or $endpoint.token -cnotmatch '^[a-f0-9]{64}$') { throw 'Invalid local control endpoint.' }
    $client=[Net.Sockets.TcpClient]::new()
    try {
        $pending=$client.BeginConnect('127.0.0.1',[int]$endpoint.port,$null,$null)
        try {if(-not $pending.AsyncWaitHandle.WaitOne(1000)){throw 'Local control connection timed out.'};$client.EndConnect($pending)} finally {$pending.AsyncWaitHandle.Close()}
        $stream=$client.GetStream();$stream.ReadTimeout=5000;$stream.WriteTimeout=5000
        $bytes=[Text.Encoding]::UTF8.GetBytes((@{token=$endpoint.token;method=$Method;params=$Params} | ConvertTo-Json -Depth 12 -Compress))
        $header=[BitConverter]::GetBytes([uint32]$bytes.Length);[Array]::Reverse($header)
        $stream.Write($header,0,4);$stream.Write($bytes,0,$bytes.Length);$stream.Flush()
        $size=[byte[]]::new(4);$offset=0
        while($offset -lt 4){$n=$stream.Read($size,$offset,4-$offset);if($n -eq 0){throw 'Local control disconnected.'};$offset+=$n}
        [Array]::Reverse($size);$length=[BitConverter]::ToUInt32($size,0)
        if($length -eq 0 -or $length -gt 1MB){throw 'Invalid local control frame.'}
        $body=[byte[]]::new($length);$offset=0
        while($offset -lt $length){$n=$stream.Read($body,$offset,$length-$offset);if($n -eq 0){throw 'Local control disconnected.'};$offset+=$n}
        $reply=[Text.Encoding]::UTF8.GetString($body) | ConvertFrom-Json
        if (@($reply.PSObject.Properties).Count -ne 1 -or -not $reply.PSObject.Properties['result']) { throw 'Authenticated local control request failed (details omitted).' }
        return $reply.result
    } finally {$client.Dispose()}
}
function Cancel-PocketInstallerHandoff([string]$StateDirectory,$Health,$Group,$Lifecycle,[string]$LifecyclePath) {
    $Lifecycle.cancellations=@()
    $path=Join-Path $StateDirectory 'handoff\state.json'
    if ([IO.File]::Exists($path)) {
        $handoff=Read-PocketRepairJson $path
        foreach($op in $handoff.operations.PSObject.Properties) {
            $receipt=$op.Value.receipt
            if ($receipt.generation -ne $handoff.generation -or $receipt.phase -eq 'cancelled') { continue }
            if ($receipt.phase -in @('released','release_pending')) {
                # A release cannot be cancelled. Require exact recorded owner
                # exit proof; never infer it from a missing/overwritten heartbeat.
                throw 'handoff_release_exit_unresolved: released operation requires verified owner exit recovery.'
            }
            if ($receipt.phase -notin @('draining','ready','failed')) { throw 'Invalid retained handoff phase.' }
            $caps=Get-PocketProperty $Health 'handoffCapabilities' $null
            if ($null -eq $caps -or $caps.generation -ne $handoff.generation -or $caps.supported -ne $true -or $op.Name -ne $receipt.id) { throw 'Handoff cancellation run or operation unverified.' }
            $Lifecycle.phase='cancelling';$Lifecycle.cancelIntent=@{id=$receipt.id;fromGeneration=$receipt.generation}
            Write-PocketRepairDurableJson $LifecyclePath $Lifecycle
            $reply=Invoke-PocketInstallControl $StateDirectory 'upgrade/cancel' @{id=$receipt.id;fromGeneration=$receipt.generation;checkpoint=$receipt.checkpoint}
            if ($reply.protocol -ne 1 -or $reply.id -ne $receipt.id -or $reply.generation -ne $receipt.generation -or $reply.phase -ne 'cancelled' -or $reply.acceptingWrites -ne $true) { throw 'Authenticated handoff cancellation not confirmed.' }
            $persisted=Read-PocketRepairJson $path
            if ($persisted.generation -ne $receipt.generation -or $persisted.operations.($receipt.id).receipt.phase -ne 'cancelled') { throw 'Durable handoff cancellation not confirmed.' }
            $Lifecycle.cancellations+=@(@{id=$reply.id;generation=$reply.generation;phase='cancelled';unconfirmedWrites=$reply.unconfirmedWrites})
            Write-PocketRepairDurableJson $LifecyclePath $Lifecycle
        }
    }
    if ($null -ne $Health) {
        $after=Invoke-PocketInstallControl $StateDirectory 'status'
        $beforeAgent=Get-PocketAuthenticatedInstallerAgent $Health @($Group|Where-Object {$_.name -eq 'pocket-agent.exe'}) $StateDirectory
        $afterAgent=Get-PocketAuthenticatedInstallerAgent $after @($Group|Where-Object {$_.name -eq 'pocket-agent.exe'}) $StateDirectory
        if ($beforeAgent.pid -ne $afterAgent.pid -or (Get-PocketProperty $after 'acceptingWrites' $true) -ne $true) { throw 'Helper identity or write gate changed after cancellation.' }
    }
}
function Archive-PocketInstallerRecovery($Lifecycle,[string]$LifecyclePath) {
    # This explicitly supersedes the old operation with a user-authorized FULL
    # process restart. It never marks that upgrade succeeded or invents a final
    # checkpoint/native-task-preservation result. Cancelled receipts stay in place.
    $Lifecycle.supersession=@{reason='user_authorized_full_restart';nativeTasksPreserved=$false;ownersExited=$true;locksReleased=$true;archives=@()}
    $recovery=Join-Path $Lifecycle.stateDirectory ('desktop\recovery\installer-'+$Lifecycle.operationId)
    Assert-PocketUnredirectedPath $recovery
    $created=$false
    foreach($name in @('upgrade.json','upgrade-local.json','maintenance.json','maintenance-request.json')) {
        $source=Join-Path $Lifecycle.stateDirectory ('desktop\'+$name)
        Assert-PocketUnredirectedPath $source
        if (-not [IO.File]::Exists($source)) { continue }
        $value=Read-PocketRepairJson $source
        if ($name -eq 'upgrade.json' -and ($value.installRoot -ne $Lifecycle.installRoot -or $value.stateDirectory -ne $Lifecycle.stateDirectory)) { throw 'Upgrade supersession belongs to another installation.' }
        Assert-PocketJournalOwnersExited $value
        if (-not $created) {
            [void][IO.Directory]::CreateDirectory($recovery)
            $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User
            $acl=[Security.AccessControl.DirectorySecurity]::new();$acl.SetOwner($sid);$acl.SetAccessRuleProtection($true,$false)
            $acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid,'FullControl','ContainerInherit,ObjectInherit','None','Allow'))
            Set-Acl -LiteralPath $recovery -AclObject $acl
            $created=$true
        }
        $hash=Get-PocketFileHash $source;$archive=Join-Path $recovery ($name+'.'+$hash+'.json')
        $evidence=@{source=$source;archive=$archive;sha256=$hash;originalPhase=(Get-PocketProperty $value 'phase' $null);state='archive_pending'}
        $Lifecycle.supersession.archives+=@($evidence)
        Write-PocketRepairDurableJson $LifecyclePath $Lifecycle
        [IO.File]::Copy($source,$archive,$false);Sync-PocketRepairFile $archive
        if ((Get-PocketFileHash $archive) -ne $hash -or (Get-PocketFileHash $source) -ne $hash) { throw 'Recovery journal changed during supersession.' }
        $evidence.state='archived';Write-PocketRepairDurableJson $LifecyclePath $Lifecycle
        # Evidence is durable before removal from the ACTIVE journal location.
        # A crash here retains both copies; retry must recover the recorded intent.
        [IO.File]::Delete($source)
        $evidence.state='superseded';Write-PocketRepairDurableJson $LifecyclePath $Lifecycle
    }
    Write-PocketRepairDurableJson $LifecyclePath $Lifecycle
}
function Assert-PocketJournalOwnersExited($Value) {
    if ($null -eq $Value -or $Value -is [string] -or $Value -is [ValueType]) { return }
    $processId=Get-PocketProperty $Value 'pid' $null
    $created=Get-PocketProperty $Value 'createdAt' $null
    $exe=Get-PocketProperty $Value 'executable' $null
    if ($null -ne $processId -and $null -ne $created -and $null -ne $exe) {
        $actual=Get-PocketInstallProcessIdentity $processId
        if ($null -ne $actual -and $actual.createdAt -eq $created -and $actual.executable -eq $exe) { throw 'Journal owner exit unverified; supersession refused.' }
        return
    }
    if ($Value -is [Collections.IDictionary]) {foreach($key in $Value.Keys){Assert-PocketJournalOwnersExited $Value[$key]}}
    elseif ($Value -is [Collections.IEnumerable]) {foreach($item in $Value){Assert-PocketJournalOwnersExited $item}}
    else {foreach($property in $Value.PSObject.Properties){Assert-PocketJournalOwnersExited $property.Value}}
}
function Assert-PocketLifecycleArchives($Prior) {
    $supersession=Get-PocketProperty $Prior 'supersession' $null
    foreach($entry in @(Get-PocketProperty $supersession 'archives' @())) {
        $prefix=Join-Path $Prior.stateDirectory ('desktop\recovery\installer-'+$Prior.operationId+'\')
        if ($entry.sha256 -cnotmatch '^[a-f0-9]{64}$' -or -not $entry.archive.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase) -or
            $entry.source -notin @('upgrade.json','upgrade-local.json','maintenance.json','maintenance-request.json'|ForEach-Object{Join-Path $Prior.stateDirectory ('desktop\'+$_)})) { throw 'Interrupted lifecycle archive is outside the recorded scope.' }
        Assert-PocketUnredirectedPath $entry.archive;Assert-PocketUnredirectedPath $entry.source
        $archiveHash=Get-PocketFileHash $entry.archive;$sourceHash=Get-PocketFileHash $entry.source
        if ($null -ne $archiveHash -and $archiveHash -ne $entry.sha256) { throw 'Interrupted lifecycle archive integrity failed.' }
        if ($null -ne $sourceHash -and $sourceHash -ne $entry.sha256) { throw 'Active recovery journal changed since interrupted supersession.' }
        if ($null -eq $archiveHash -and $null -eq $sourceHash) { throw 'Interrupted lifecycle lost its recovery evidence.' }
    }
}
function Test-PocketInstallerIdle($Health,[long]$Now=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()) {
    if((Get-PocketProperty $Health 'protocol' 0) -ne 1 -or (Get-PocketProperty $Health 'acceptingWrites' $false) -ne $true -or
       (Get-PocketProperty $Health 'remoteControlProtocol' 0) -ne 1 -or (Get-PocketProperty $Health 'remoteEnabled' $null) -ne $false){return $false}
    $activity=Get-PocketProperty $Health 'lifecycle' $null
    if((Get-PocketProperty $activity 'idle' $false) -ne $true -or (Get-PocketProperty $activity 'nativeTasksPreserved' $false) -ne $true){return $false}
    $updated=Get-PocketProperty $Health 'updatedAt' 0;$observed=Get-PocketProperty $activity 'observedAt' 0
    foreach($stamp in @($updated,$observed)) {if(($stamp -isnot [int] -and $stamp -isnot [long] -and $stamp -isnot [uint64]) -or $stamp -le 0 -or $stamp -gt ($Now+2) -or ($Now-$stamp) -gt 10){return $false}}
    if($observed -lt $updated){return $false}
    foreach($field in @('activeTurns','pendingQuestions','pendingWrites','unknownOperations')) {
        $count=Get-PocketProperty $activity $field $null
        if(($count -isnot [int] -and $count -isnot [long] -and $count -isnot [uint64]) -or $count -ne 0){return $false}
    }
    return $true
}
function Set-PocketInstallerDeferred($Lifecycle,[string]$Path,[string]$Reason) {
    $Lifecycle.phase='waiting_idle';$Lifecycle.nativeTasksPreserved=$true;$Lifecycle.nativeRestartRequired=$true;$Lifecycle.deferredReason=$Reason
    Write-PocketRepairDurableJson $Path $Lifecycle
    return $Lifecycle
}
function Enter-PocketInstallLifecycle([string]$InstallRoot,[string]$StateDirectory,$Saved) {
    $group=Get-PocketInstallGroup $InstallRoot $StateDirectory
    $agents=@($group | Where-Object {$_.name -eq 'pocket-agent.exe'})
    $health=$null
    if ($agents.Count -gt 0) {
        $health=Invoke-PocketInstallControl $StateDirectory 'status'
        $config=Read-PocketRepairJson (Join-Path $StateDirectory 'config.json')
        if ($health.protocol -ne 1 -or $health.computerId -ne $config.computerId) { throw 'Authenticated helper identity does not match the process group.' }
        Get-PocketAuthenticatedInstallerAgent $health $agents $StateDirectory | Out-Null
    }
    $lifecycle=@{schema=1;operationId=[guid]::NewGuid().ToString();installRoot=$InstallRoot;stateDirectory=$StateDirectory;phase='captured';mode='full_process_restart';nativeTasksPreserved=$false;processes=$group;processesStopped=0;processesStarted=0;restartDesktop=(@($group|Where-Object {$_.name -in @('associated-desktop','pocket-bridge.exe')}).Count -gt 0);restartUi=(@($group|Where-Object {$_.name -eq 'pocket-desktop.exe'}).Count -gt 0)}
    $lifecycle.shadowLauncher=Get-PocketInstallShadowLauncher $InstallRoot $Saved
    $path=Join-Path $InstallRoot 'installer-lifecycle.json'
    Assert-PocketUnredirectedPath $path
    if ([IO.File]::Exists($path)) {
        $prior=Read-PocketRepairJson $path
        if ($prior.schema -ne 1 -or $prior.installRoot -ne $InstallRoot -or $prior.stateDirectory -ne $StateDirectory -or $prior.operationId -cnotmatch '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$') { throw 'Invalid retained installer lifecycle.' }
        if ($prior.phase -notin @('captured','waiting_idle','cancelling','stopping','stopped','starting','verifying','verification_failed','install_failed','verified')) { throw 'Invalid retained lifecycle phase.' }
        Assert-PocketLifecycleArchives $prior
        $priorAlias=Get-PocketProperty $prior 'shadowLauncher' $null
        if ($null -ne $priorAlias) {
            $expectedAlias=Get-PocketInstallShadowLauncherPath $InstallRoot
            if (-not $expectedAlias -or $priorAlias.path -ne $expectedAlias -or $priorAlias.sha256 -cnotmatch '^[a-f0-9]{64}$') { throw 'Retained MSIX launcher shadow identity changed.' }
            $aliasArchive=Get-PocketProperty $priorAlias 'archive' $null
            if ($null -ne $aliasArchive) {
                if ($aliasArchive -ne (Join-Path $InstallRoot ('recovery\msix-launcher-'+$priorAlias.sha256+'.exe'))) { throw 'Retained MSIX launcher shadow archive path changed.' }
                Assert-PocketUnredirectedPath $aliasArchive
                $archiveHash=Get-PocketFileHash $aliasArchive
                if ($null -ne $archiveHash -and $archiveHash -cne $priorAlias.sha256) { throw 'Retained MSIX launcher shadow archive integrity failed.' }
                if ($null -eq $archiveHash -and -not [IO.File]::Exists($priorAlias.path)) { throw 'Retained MSIX launcher shadow evidence is missing.' }
                if ($null -eq $lifecycle.shadowLauncher -and $priorAlias.state -eq 'archive_pending') { $lifecycle.shadowLauncher=$priorAlias }
            }
        }
        foreach($identity in @(Get-PocketProperty $prior 'processes' @())) {
            if ($identity.name -notin @('associated-desktop','associated-native','pocket-launcher.exe','pocket-upgrade.exe','pocket-supervisor.exe','pocket-agent.exe','pocket-desktop.exe','pocket-runtime-host.exe','pocket-bridge.exe','cloudflared.exe') -or $identity.sha256 -cnotmatch '^[a-f0-9]{64}$') { throw 'Invalid captured lifecycle process identity.' }
            $actual=Get-PocketInstallProcessIdentity $identity.pid
            if ($null -eq $actual -or $actual.createdAt -ne $identity.createdAt -or $actual.executable -ne $identity.executable) { continue } # exact predecessor exited/PID reused
            Assert-PocketUnredirectedPath $identity.executable
            if ((Get-PocketFileHash $identity.executable) -ne $identity.sha256) { throw 'Captured predecessor executable changed.' }
            if (@($group|Where-Object {$_.pid -eq $identity.pid}).Count -eq 0) { $group+=@($identity) } # proven orphan from interrupted stop
        }
        $lifecycle.processes=$group
        $lifecycle.restartDesktop=$lifecycle.restartDesktop -or (Get-PocketProperty $prior 'restartDesktop' $false)
        $lifecycle.restartUi=@($group|Where-Object {$_.name -eq 'pocket-desktop.exe'}).Count -gt 0
        if ($prior.phase -ne 'verified') {
            # Retry must restore an already-stopped UI, including journals from
            # older installers that recorded identities without a restartUi flag.
            $lifecycle.restartUi=$lifecycle.restartUi -or (Get-PocketProperty $prior 'restartUi' $false) -or
                (@((Get-PocketProperty $prior 'processes' @())|Where-Object {$_.name -eq 'pocket-desktop.exe'}).Count -gt 0)
        }
        $archive=$path+'.'+$prior.operationId+'.'+(Get-PocketFileHash $path)+'.json'
        Assert-PocketUnredirectedPath $archive
        $hash=Get-PocketFileHash $path
        if ([IO.File]::Exists($archive)) {if((Get-PocketFileHash $archive) -ne $hash){throw 'Lifecycle archive integrity failed.'}}
        else {[IO.File]::Copy($path,$archive,$false);Sync-PocketRepairFile $archive}
        $lifecycle.recoveredFrom=@{operationId=$prior.operationId;phase=$prior.phase;sha256=$hash;archive=$archive}
    }
    Write-PocketRepairDurableJson $path $lifecycle
    if($group.Count -gt 0) {
        # Full Setup never closes native/bridge/Host sessions, even after an idle
        # sample. Use the signed checkpoint updater or an explicit later close.
        if(@($group | Where-Object {$_.name -in @('associated-desktop','associated-native','pocket-bridge.exe','pocket-runtime-host.exe')}).Count -gt 0){return Set-PocketInstallerDeferred $lifecycle $path 'native_restart_required'}
        if(-not (Test-PocketInstallerIdle $health)){return Set-PocketInstallerDeferred $lifecycle $path 'runtime_idle_unverified'}
    }
    Cancel-PocketInstallerHandoff $StateDirectory $health $group $lifecycle $path
    if($group.Count -gt 0) {
        $latest=Invoke-PocketInstallControl $StateDirectory 'status'
        Get-PocketAuthenticatedInstallerAgent $latest @($group | Where-Object {$_.name -eq 'pocket-agent.exe'}) $StateDirectory | Out-Null
        if(-not (Test-PocketInstallerIdle $latest)){return Set-PocketInstallerDeferred $lifecycle $path 'runtime_became_busy'}
        $currentGroup=Get-PocketInstallGroup $InstallRoot $StateDirectory
        if($currentGroup.Count -ne $group.Count -or @($currentGroup | Where-Object {$item=$_;@($group | Where-Object {$_.pid -eq $item.pid -and $_.createdAt -eq $item.createdAt -and $_.executable -eq $item.executable}).Count -ne 1}).Count -gt 0){return Set-PocketInstallerDeferred $lifecycle $path 'runtime_group_changed'}
    }
    $lifecycle.phase='stopping';Write-PocketRepairDurableJson $path $lifecycle
    $lifecycle.mode='idle_background_restart';$lifecycle.nativeTasksPreserved=$true;$lifecycle.restartDesktop=$false
    # Admission is paused and both live samples proved idle. Native, bridge and
    # Host groups were deferred above; only exact background identities remain.
    foreach($name in @('pocket-launcher.exe','pocket-upgrade.exe','pocket-supervisor.exe','pocket-desktop.exe','pocket-agent.exe','cloudflared.exe')) {
        foreach($identity in @($group | Where-Object {$_.name -eq $name})) {
            Stop-PocketInstallProcess $identity
            $lifecycle.processesStopped++
            Write-PocketRepairDurableJson $path $lifecycle
        }
    }
    if ((Get-PocketInstallGroup $InstallRoot $StateDirectory).Count -ne 0) { throw 'Pocket process group respawned; refusing installation.' }
    foreach($identity in $group) {
        $actual=Get-PocketInstallProcessIdentity $identity.pid
        if ($null -ne $actual -and $actual.createdAt -eq $identity.createdAt -and $actual.executable -eq $identity.executable) { throw 'Captured old process is still alive.' }
    }
    Assert-PocketInstallLocksFree $InstallRoot $StateDirectory $group
    Archive-PocketInstallShadowLauncher $lifecycle $path
    Archive-PocketInstallerRecovery $lifecycle $path
    $lifecycle.phase='stopped';Write-PocketRepairDurableJson $path $lifecycle
    return $lifecycle
}
function Start-PocketInstalledSupervisor([string]$InstallRoot) {
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=Join-Path $InstallRoot 'pocket-launcher.exe';$info.Arguments='--pocket-supervise'
    $info.UseShellExecute=$false;$info.CreateNoWindow=$true;$info.WorkingDirectory=$InstallRoot
    $child=[Diagnostics.Process]::Start($info)
    $child.Dispose()
}
function Start-PocketInstalledDesktop([string]$InstallRoot,[string]$Launcher) {
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=if($Launcher){$Launcher}else{Join-Path $InstallRoot 'pocket-launcher.exe'};$info.Arguments='--pocket-desktop'
    $info.UseShellExecute=$false;$info.CreateNoWindow=$true;$info.WorkingDirectory=$InstallRoot
    $info.EnvironmentVariables['POCKET_INSTALL_ROOT']=$InstallRoot
    $child=[Diagnostics.Process]::Start($info);$child.Dispose()
}
function Get-PocketNativeUpdateLauncher([string]$InstallRoot,[string]$ToolsDirectory) {
    $tools=Get-PocketDirectoryPath $ToolsDirectory
    $generation=Get-PocketFileHash (Join-Path $tools 'windows-manifest.json')
    if($tools -cne (Join-Path $InstallRoot ('bin\'+$generation))){throw 'Native launcher tools generation changed'}
    Test-PocketWindowsDirectory $tools | Out-Null
    return Join-Path $tools 'pocket-launcher.exe'
}
function Start-PocketInstalledUi([string]$InstallRoot) {
    # Setup's finish page uses the same mode; the UI single-instance handler
    # focuses this restored instance if the user opens it again there.
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=Join-Path $InstallRoot 'pocket-launcher.exe';$info.Arguments='--pocket-ui'
    $info.UseShellExecute=$false;$info.CreateNoWindow=$true;$info.WorkingDirectory=$InstallRoot
    $child=[Diagnostics.Process]::Start($info);$child.Dispose()
}
function Invoke-PocketInstallerAssistantRecovery([string]$StateDirectory,$Diagnostics,[scriptblock]$BeforeDispatch=$null) {
    # Called only after authenticating the helper's process/generation/admission.
    # Native registry ownership checks remain in assistant/prepare. No helper
    # restart and no replay of tasks or unknown operations occurs here.
    $assistant=Invoke-PocketInstallControl $StateDirectory 'assistant/status'
    if ((Get-PocketProperty $assistant 'ready' $false) -eq $true -and (Get-PocketProperty $assistant 'runtimeReady' $false) -eq $true -and (Get-PocketProperty $assistant 'reconciliationRequired' $false) -ne $true) { return $true }
    $code=[string](Get-PocketProperty $assistant 'error' '')
    # An authenticated, attached assistant may be waiting for its first user login.
    if ($code -eq 'assistant_needs_login' -and (Get-PocketProperty $assistant 'runtimeReady' $false) -eq $true -and (Get-PocketProperty $assistant 'reconciliationRequired' $true) -eq $false) {
        if ($null -ne $Diagnostics) { Set-PocketProperty $Diagnostics 'assistantAccess' 'needs_login' }
        return $true
    }
    if ($code -ne 'assistant_runtime_start_failed' -or $null -eq $Diagnostics) { return $false }
    $attempts=[int](Get-PocketProperty $Diagnostics 'assistantRecoveryAttempts' 0)
    if ($attempts -ge 3) { return $false }
    Set-PocketProperty $Diagnostics 'assistantRecoveryAttempts' ($attempts+1)
    $id=[Guid]::NewGuid().ToString('D')
    Set-PocketProperty $Diagnostics 'assistantRecoveryOperationId' $id
    if($null -ne $BeforeDispatch){& $BeforeDispatch}
    # Successful dispatch is still pending: a later authenticated status must
    # prove both readiness stages before installation verification completes.
    Invoke-PocketInstallControl $StateDirectory 'assistant/prepare' @{commandId=$id} | Out-Null
    return $false
}
function Test-PocketInstalledRuntime([string]$InstallRoot,[string]$StateDirectory,[string]$Generation,[bool]$RequireDesktop=$false,[bool]$RequireUi=$false,$Diagnostics=$null) {
    $group=Get-PocketInstallGroup $InstallRoot $StateDirectory -InspectOnly
    $supervisors=@($group | Where-Object {$_.name -eq 'pocket-supervisor.exe'})
    $agents=@($group | Where-Object {$_.name -eq 'pocket-agent.exe'})
    if ($supervisors.Count -ne 1 -or $agents.Count -ne 1 -or @($group | Where-Object {$null -ne $_.generation -and $_.generation -ne $Generation}).Count -ne 0) { throw 'Installed process generation not verified.' }
    if ($RequireUi -and @($group|Where-Object {$_.name -eq 'pocket-desktop.exe' -and $_.generation -eq $Generation}).Count -ne 1) { throw 'Pocket UI restart not verified.' }
    $supervisor=$supervisors[0];$agent=$agents[0]
    if ($agent.parentPid -ne $supervisor.pid -or $agent.createdAt -le $supervisor.createdAt) { throw 'Installed helper parent identity unverified.' }
    $status=Read-PocketRepairJson (Join-Path $StateDirectory 'desktop\supervisor.json')
    if ($status.pid -ne $supervisor.pid -or $status.childPid -ne $agent.pid -or $status.runtime.processCreatedAt -ne $supervisor.createdAt -or $status.runtime.generation -ne $Generation -or $status.runtime.executableSha256 -ne $supervisor.sha256) { throw 'Supervisor heartbeat identity unverified.' }
    $health=Invoke-PocketInstallControl $StateDirectory 'status'
    $config=Read-PocketRepairJson (Join-Path $StateDirectory 'config.json')
    if ($health.protocol -ne 1 -or $health.computerId -ne $config.computerId -or $health.remoteControlProtocol -ne 1 -or $health.acceptingWrites -ne $true -or $health.helperRuntime.pid -ne $agent.pid -or $health.helperRuntime.generation -ne $Generation -or $health.helperRuntime.processIdentity.createdAt -ne $agent.createdAt -or $health.helperRuntime.executableSha256 -ne $agent.sha256) { throw 'Authenticated new helper identity or admission unverified.' }
    # Discovery errors aggregate optional roots and stale descriptors. Keep their
    # diagnostic codes while proving the required bridge independently below.
    $warnings=@(foreach($warning in @(Get-PocketProperty $health 'discoveryErrors' @())) {
        $source=[string](Get-PocketProperty $warning 'source' 'unknown');$code=[string](Get-PocketProperty $warning 'code' 'unknown')
        @{source=$(if($source -cmatch '^[a-z0-9_-]{1,64}$'){$source}else{'unknown'});code=$(if($code -cmatch '^[a-z0-9_-]{1,64}$'){$code}else{'unknown'})}
    })
    if ($null -ne $Diagnostics) { Set-PocketProperty $Diagnostics 'discoveryWarnings' $warnings }
    $routes=Invoke-PocketInstallControl $StateDirectory 'routes/read'
    if ($null -eq $routes.routePreferences) { throw 'Authenticated routes read failed.' }
    # A healthy broker can still have failed to restore its saved assistant.
    # Preserve unknown work, but do not report complete restart without attachment.
    $assistantError=Get-PocketProperty $health 'assistantRestoreError' $null
    $assistantProfile=Join-Path $StateDirectory 'assistant\profile.json'
    Assert-PocketUnredirectedPath $assistantProfile
    if ([IO.File]::Exists($assistantProfile)) {
        if ($null -ne $Diagnostics -and -not (Invoke-PocketInstallerAssistantRecovery $StateDirectory $Diagnostics {Write-PocketRepairDurableJson (Join-Path $InstallRoot 'installer-lifecycle.json') $Diagnostics})) { throw 'Assistant restoration not verified.' }
        if ($null -eq $Diagnostics -and $null -ne $assistantError) { throw 'Assistant restoration not verified.' }
        $assistantRuntimes=@((Get-PocketProperty $health 'runtimes' @()) | Where-Object {
            (Get-PocketProperty $_ 'online' $false) -eq $true -and (Get-PocketProperty (Get-PocketProperty $_ 'role' $null) 'kind' '') -eq 'managedHost'
        })
        if ($assistantRuntimes.Count -eq 0) { throw 'Assistant restoration not verified.' }
    }
    if ($RequireDesktop) {
        $bridges=@($group|Where-Object {$_.name -eq 'pocket-bridge.exe'})
        if ($bridges.Count -eq 0 -or @($group|Where-Object {$_.name -eq 'associated-desktop'}).Count -eq 0 -or @($group|Where-Object {$_.name -eq 'associated-native'}).Count -eq 0) { throw 'Associated desktop/bridge/native restart not verified.' }
        $inventory=Read-PocketRepairJson (Join-Path $InstallRoot ('bin\'+$Generation+'\windows-manifest.json'))
        $discovered=$false;$directory=Join-Path $InstallRoot 'runtimes';Assert-PocketUnredirectedPath $directory
        if([IO.Directory]::Exists($directory)) {
            foreach($file in Get-ChildItem -LiteralPath $directory -Filter '*.json' -File) {
                $descriptor=Read-PocketRepairJson $file.FullName 16384
                if (@($bridges|Where-Object {$_.pid -eq $descriptor.pid}).Count -eq 0) { continue }
                $runtime=@($health.runtimes|Where-Object {$_.id -eq $descriptor.runtimeId -and $_.source -eq 'desktop' -and $_.online -eq $true -and $_.bridgeVersion -eq $inventory.version})
                if($runtime.Count -gt 0){$discovered=$true}
            }
        }
        if(-not $discovered){throw 'Authenticated new bridge discovery not verified.'}
    }
    return $true
}
function Complete-PocketInstallLifecycle($Lifecycle,[string]$InstallRoot,[string]$StateDirectory,[string]$Generation) {
    $path=Join-Path $InstallRoot 'installer-lifecycle.json'
    $Lifecycle.phase='starting';$Lifecycle.targetGeneration=$Generation;Write-PocketRepairDurableJson $path $Lifecycle
    Start-PocketInstalledSupervisor $InstallRoot
    if ($Lifecycle.restartDesktop) {Start-PocketInstalledDesktop $InstallRoot;$Lifecycle.processesStarted++}
    $restartUi=[bool](Get-PocketProperty $Lifecycle 'restartUi' $false)
    if ($restartUi) {Start-PocketInstalledUi $InstallRoot;$Lifecycle.processesStarted++}
    $Lifecycle.processesStarted++;$Lifecycle.phase='verifying';Write-PocketRepairDurableJson $path $Lifecycle
    $deadline=[DateTime]::UtcNow.AddSeconds(45)
    do {
        try {
            if (Test-PocketInstalledRuntime $InstallRoot $StateDirectory $Generation $Lifecycle.restartDesktop $restartUi $Lifecycle) {
                $Lifecycle.phase='verified';Write-PocketRepairDurableJson $path $Lifecycle
                return @{processesStarted=$Lifecycle.processesStarted;runtimeVerification='verified';discoveryWarnings=@(Get-PocketProperty $Lifecycle 'discoveryWarnings' @())}
            }
        } catch {
            $last=$_.Exception;while($null -ne $last.InnerException){$last=$last.InnerException}
            $Lifecycle.lastVerificationFailure=@{hresult=('0x'+$last.HResult.ToString('X8'));osCode=$(if($last -is [ComponentModel.Win32Exception]){$last.NativeErrorCode}else{$null});exceptionType=$last.GetType().FullName}
            if ([DateTime]::UtcNow -ge $deadline) {
            $Lifecycle.phase='verification_failed';Write-PocketRepairDurableJson $path $Lifecycle
            $error=[InvalidOperationException]::new('runtime_verification_failed: new Pocket identities/control/routes not verified; retained lifecycle contains the OS failure code.')
            $error.Data['PocketStage']='runtime_verify';$error.Data['PocketCall']='Test-PocketInstalledRuntime'
            $error.Data['PocketHResult']=$Lifecycle.lastVerificationFailure.hresult;$error.Data['PocketOSCode']=$Lifecycle.lastVerificationFailure.osCode
            throw $error
        } }
        Start-Sleep -Milliseconds 250
    } while ([DateTime]::UtcNow -lt $deadline)
    $Lifecycle.phase='verification_failed';Write-PocketRepairDurableJson $path $Lifecycle
    throw 'runtime_verification_failed: readiness timed out; lifecycle retained.'
}
function Invoke-PocketInstallTransaction($Before,$After,[string]$JournalPath,[string]$Manifest,[string[]]$Links,[string]$Launcher,[switch]$TaskManaged,[switch]$Optional,
    [string]$RepairStep,[string]$OperationId,[string]$ExpectedGeneration) {
    $journal=@{before=$Before;after=$After;taskManaged=[bool]$TaskManaged;optionalIntegration=[bool]$Optional}
    if ($RepairStep) {
        $journal.repair=@{step=$RepairStep;operationId=$OperationId;expectedGeneration=$ExpectedGeneration}
        Assert-PocketRepairScope $journal $Manifest $Links $Launcher $RepairStep $OperationId $ExpectedGeneration
        for($i=0;$i -lt $Links.Count;$i++){
            if((Get-PocketFileHash $Links[$i]) -cne $Before.links[$i].hash){throw 'Integration changed before scoped publication.'}
        }
    }
    if($RepairStep){Write-PocketRepairDurableJson $JournalPath $journal}else{Write-PocketJson $JournalPath $journal}
    try {
        for($i=0;$i -lt $After.links.Count;$i++) {
            $backup=$After.links[$i]
            if($RepairStep -and $RepairStep -cne ('shortcut_'+$i)){
                if((Get-PocketFileHash $backup.path) -cne $backup.hash){throw 'Unselected shortcut changed during scoped publication.'}
                continue
            }
            if ((Get-PocketFileHash $backup.path) -ne $backup.hash) {
                Invoke-PocketInstallStep 'shortcut_publish' 'Write-PocketBackup' { Write-PocketBackup $backup -ExpectedHash $Before.links[$i].hash -Compare } | Out-Null
            }
            if ((Get-PocketFileHash $backup.path) -ne $backup.hash) { throw 'Shortcut publication integrity check failed.' }
        }
        if ((Get-PocketUserCliPath) -ne $Before.cli -or (Get-PocketUserCliKind) -ne $Before.cliKind) { throw 'Environment changed during integration.' }
        $afterKind=Get-PocketProperty $After 'cliKind' 'String'
        if ($Before.cli -ne $After.cli -or $Before.cliKind -ne $afterKind) { Set-PocketUserCliPath $After.cli $afterKind; Send-PocketEnvironmentChanged }
        if ($TaskManaged) {
            if (-not (Get-PocketProperty $Before 'taskKnown' $true) -or -not (Get-PocketProperty $After 'taskKnown' $true)) { throw 'Cannot mutate an unknown scheduled task snapshot.' }
            if (-not (Test-PocketTaskEquivalent (Get-PocketTaskXml) $Before.task)) { throw 'Scheduled task changed during integration.' }
            if (-not (Test-PocketTaskEquivalent $Before.task $After.task)) { Set-PocketTaskXml $After.task }
            if (-not (Test-PocketTaskEquivalent (Get-PocketTaskXml) $After.task)) { throw 'Scheduled task publication verification failed.' }
        }
        if ((Get-PocketFileHash $Manifest) -ne $Before.manifest.hash) { throw 'Installation record changed during publication.' }
        if ($Before.manifest.hash -ne $After.manifest.hash) {
            Invoke-PocketInstallStep 'installation_publish' 'Write-PocketBackup' { Write-PocketBackup $After.manifest } | Out-Null
        }
        if ((Get-PocketFileHash $Manifest) -ne $After.manifest.hash) { throw 'Installation publication integrity check failed.' }
        if($RepairStep){Sync-PocketRepairFile $Manifest}
        [IO.File]::Delete($JournalPath)
        return @{succeeded=$true;recoveryPending=$false}
    } catch {
        $failure=$_; $pending=$false
        try { Invoke-PocketInstallStep 'rollback' 'Restore-PocketTransaction' { Restore-PocketTransaction $journal $Manifest $Links $Launcher } | Out-Null; [IO.File]::Delete($JournalPath) }
        catch { $pending=$true; Write-Warning 'Recovery is incomplete. Private journal retained; retry -Apply after resolving the locked or changed integration.' }
        if (-not $Optional) { throw $failure }
        $journal.failure=Get-PocketOptionalFailure $failure 'integration' 'integration_apply_failed' 'Invoke-PocketInstallTransaction'
        if ($failure.Exception.Data['PocketStage'] -eq 'installation_publish') { $failure.Exception.Data['PocketCoreFailure']=$true; throw $failure }
        if ($pending) { if($RepairStep){Write-PocketRepairDurableJson $JournalPath $journal}else{Write-PocketJson $JournalPath $journal} }
        return @{succeeded=$false;failure=$failure;recoveryPending=$pending}
    }
}
function Test-PocketRepairValueEqual($Left,$Right) {
    if ($null -eq $Left -or $null -eq $Right) { return $null -eq $Left -and $null -eq $Right }
    # Provider-returned strings may have a PSObject wrapper and satisfy
    # "-is [pscustomobject]". Compare scalar values before JSON object shapes.
    if($Left -is [string] -or $Left -is [ValueType]){
        return $Left.GetType() -eq $Right.GetType() -and $Left -ceq $Right
    }
    if ($Left -is [Collections.IDictionary] -or $Left -is [pscustomobject]) {
        if ($Right -isnot [Collections.IDictionary] -and $Right -isnot [pscustomobject]) { return $false }
        $names=@(if($Left -is [Collections.IDictionary]){$Left.Keys}else{$Left.PSObject.Properties.Name})
        $other=@(if($Right -is [Collections.IDictionary]){$Right.Keys}else{$Right.PSObject.Properties.Name})
        if (($names|Sort-Object|ConvertTo-Json -Compress) -cne ($other|Sort-Object|ConvertTo-Json -Compress)) { return $false }
        foreach($name in $names) { if (-not (Test-PocketRepairValueEqual (Get-PocketProperty $Left $name $null) (Get-PocketProperty $Right $name $null))) { return $false } }
        return $true
    }
    if ($Left -is [array]) {
        if ($Right -isnot [array] -or $Left.Count -ne $Right.Count) { return $false }
        for($i=0;$i -lt $Left.Count;$i++){if(-not (Test-PocketRepairValueEqual $Left[$i] $Right[$i])){return $false}}
        return $true
    }
    return $Left -ceq $Right
}
function Read-PocketRepairJson([string]$Path,[long]$Limit=1MB) {
    Assert-PocketUnredirectedPath $Path
    $file=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try {
        if($file.Length -gt $Limit){throw 'Bounded repair record exceeds limit.'}
        $reader=[IO.StreamReader]::new($file,[Text.Encoding]::UTF8,$true)
        try { return $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
    } finally { $file.Dispose() }
}
function Sync-PocketRepairFile([string]$Path) {
    Assert-PocketUnredirectedPath $Path
    $stream=[IO.File]::Open($Path,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::Read)
    try{$stream.Flush($true)}finally{$stream.Dispose()}
}
function Write-PocketRepairDurableJson([string]$Path,$Value) {
    Write-PocketJson $Path $Value
    Sync-PocketRepairFile $Path
}
function Assert-PocketRepairScope($Journal,[string]$Manifest,[string[]]$Links,[string]$Launcher,[string]$Step,[string]$Id,[string]$Generation) {
    if ($Step -cnotin @('shortcut_0','shortcut_1','shortcut_2','startup') -or $Generation -cnotmatch '^[a-f0-9]{64}$' -or
        $Id -cnotmatch '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$' -or
        (Get-PocketProperty $Journal 'optionalIntegration' $false) -ne $true -or
        (Get-PocketProperty $Journal 'taskManaged' $false) -ne ($Step -eq 'startup')) { throw 'Repair journal is outside selected scope.' }
    $binding=Get-PocketProperty $Journal 'repair' $null
    if($null -ne $binding -and ($binding.step -cne $Step -or $binding.operationId -cne $Id -or $binding.expectedGeneration -cne $Generation)){throw 'Repair journal binding mismatch.'}
    Assert-PocketSnapshot $Journal.before $Manifest $Links
    Assert-PocketSnapshot $Journal.after $Manifest $Links
    foreach($snapshot in @($Journal.before,$Journal.after)){
        if($null -eq $snapshot.manifest.bytes -or ([Convert]::FromBase64String($snapshot.manifest.bytes)).Length -gt 1MB){throw 'Repair record exceeds the stable launcher limit.'}
    }
    if($Journal.before.cli -cne $Journal.after.cli -or $Journal.before.cliKind -cne $Journal.after.cliKind){throw 'Repair cannot change CLI environment.'}
    for($i=0;$i -lt 3;$i++){
        if($Step -cne ('shortcut_'+$i) -and -not (Test-PocketRepairValueEqual $Journal.before.links[$i] $Journal.after.links[$i])){throw 'Repair journal contains another shortcut mutation.'}
    }
    if($Step -ne 'startup' -and (-not (Test-PocketRepairValueEqual $Journal.before.task $Journal.after.task) -or $Journal.before.taskKnown -ne $Journal.after.taskKnown)){throw 'Repair journal contains a task mutation.'}
    $before=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Journal.before.manifest.bytes))|ConvertFrom-Json
    $after=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($Journal.after.manifest.bytes))|ConvertFrom-Json
    foreach($record in @($before,$after)){
        if($record.version -ne 3 -or $record.generation -cne $Generation -or $record.releaseHash -cne $Generation -or
            $record.bridge -cne $Launcher -or $record.installRoot -cne [IO.Path]::GetDirectoryName($Manifest) -or $record.coreInstalled -ne $true -or
            $record.shortcuts.Count -ne 3 -or $record.integration.shortcuts.Count -ne 3){throw 'Repair journal has an invalid committed core.'}
    }
    if(-not (Test-PocketRepairCliSnapshot $Journal.before $before)){throw 'Repair CLI environment differs from the committed runtime setting.'}
    # Derive the only permitted after-record from the before-record. No generic
    # restoration is authorized until every other field and integration is equal.
    if($Step -eq 'startup'){
        $before.integration.startup=$after.integration.startup
        if(-not $before.previousTaskKnown){
            if(-not $after.previousTaskKnown -or $after.previousTask -cne $Journal.before.task){throw 'Invalid original task capture.'}
            $before.previousTask=$after.previousTask;$before.previousTaskKnown=$true
        }
        if($null -ne $before.rollback -and -not (Get-PocketProperty $before.rollback 'taskKnown' $true)){
            if(-not $after.rollback.taskKnown -or $after.rollback.task -cne $Journal.before.task){throw 'Invalid rollback task capture.'}
            Set-PocketProperty $before.rollback 'task' $after.rollback.task;Set-PocketProperty $before.rollback 'taskKnown' $true
        }
        if(-not $Journal.before.taskKnown -or -not $Journal.after.taskKnown){throw 'Repair cannot restore unknown task state.'}
        Assert-PocketTaskOwned $Journal.before.task $Launcher
        Assert-PocketTaskOwned $Journal.after.task $Launcher
    }else{
        $slot=[int]$Step.Substring(9)
        $before.integration.shortcuts[$slot]=$after.integration.shortcuts[$slot]
        $before.shortcuts[$slot].installed=$after.shortcuts[$slot].installed
        $before.shortcuts[$slot].installedHash=$after.shortcuts[$slot].installedHash
        if($after.shortcuts[$slot].installedHash -cne $Journal.after.links[$slot].hash -or $after.shortcuts[$slot].installed -cne $Journal.after.links[$slot].bytes){throw 'Invalid selected shortcut publication.'}
    }
    Update-PocketInstallState $before
    if(-not (Test-PocketRepairValueEqual $before $after)){throw 'Repair journal changes unrelated installation metadata.'}
}
function New-PocketRepairResult([string]$Id,[string]$Step,[string]$Generation,[string]$State,[string]$Code,[string]$Stage='repair_preflight',[string]$Call='Invoke-PocketIntegrationRepair',$HResult=$null,[string]$Recovery='clear',[bool]$Core=$false) {
    return [ordered]@{schemaVersion=1;action='repair_integration';operationId=$Id;step=$Step;expectedGeneration=$Generation;state=$State;code=$Code;stage=$Stage;call=$Call;hresult=$HResult;recoveryState=$Recovery;retryable=($State -in @('busy','recovery-needed','unknown'));coreInstalled=$Core;runtimeVerification='pending';processesStarted=0;processesStopped=0;exitCode=$(switch($State){'completed'{0}'recovery-needed'{2}'unknown'{3}'busy'{4}default{1}})}
}
function ConvertTo-PocketPublicRepairResult($Result) {
    # Never return a caller-controlled record or exception object verbatim.
    $id=Get-PocketProperty $Result 'operationId' ''
    if($id -cnotmatch '^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$'){$id=''}
    $step=Get-PocketProperty $Result 'step' '';if($step -notin @('shortcut_0','shortcut_1','shortcut_2','startup')){$step=''}
    $generation=Get-PocketProperty $Result 'expectedGeneration' '';if($generation -cnotmatch '^[a-f0-9]{64}$'){$generation=''}
    $state=Get-PocketProperty $Result 'state' 'unknown';if($state -notin @('completed','failed','recovery-needed','unknown','busy')){$state='unknown'}
    $code=Get-PocketProperty $Result 'code' 'operation_unknown'
    if($code -notin @('integration_completed','integration_already_completed','invalid_params','generation_changed','installation_unverified','path_unverified','integration_drift','operation_conflict','operation_busy','operation_unknown','integration_repair_failed','integration_recovery_needed','operation_record_failed')){$code='operation_unknown'}
    $stage=Get-PocketProperty $Result 'stage' 'repair_preflight'
    if($stage -notin @('repair_preflight','repair_paths','repair_verify','repair_lock','repair_operation','repair_recovery','integration_read','shortcut','shortcut_verify','shortcut_publish','startup_read','startup_ownership','startup_register','startup_compare','installation_publish','rollback')){$stage='repair_preflight'}
    $call=Get-PocketProperty $Result 'call' 'Invoke-PocketIntegrationRepair'
    if($call -notin @('Invoke-PocketIntegrationRepair','Assert-PocketUnredirectedPath','Assert-PocketRepairInstalled','Mutex.WaitOne','Read-PocketRepairJson','Write-PocketJson','Restore-PocketTransaction','Invoke-PocketInstallTransaction','Get-PocketIntegrationSnapshot','New-PocketShortcutBytes','Initialize-PocketShellLink','IShellLinkW/IPersistFile.Save','IPersistFile.Save','IPersistFile.Load/GetPath/GetArguments/GetIconLocation','Write-PocketBackup','Assert-PocketTaskOwned','Get-PocketTaskXml','Set-PocketTaskXml','CoCreateInstance(Schedule.Service)','ITaskService.Connect','ITaskService.GetFolder','ITaskFolder.GetTask','IRegisteredTask.Xml','ITaskFolder.RegisterTask','ITaskFolder.DeleteTask','ITaskService.NewTask','ITaskDefinition.XmlText(left)','ITaskDefinition.XmlText(right)')){$call='Invoke-PocketIntegrationRepair'}
    $hr=Get-PocketProperty $Result 'hresult' $null;if($hr -cnotmatch '^0x[0-9A-F]{8}$'){$hr=$null}
    $recovery=Get-PocketProperty $Result 'recoveryState' 'unknown';if($recovery -notin @('clear','pending','unknown')){$recovery='unknown'}
    return New-PocketRepairResult $id $step $generation $state $code $stage $call $hr $recovery ((Get-PocketProperty $Result 'coreInstalled' $false) -eq $true)
}
function Assert-PocketRepairInstalled($Record,$Context,[string]$Generation,[Collections.Generic.List[IDisposable]]$Handles) {
    $root=$Context.InstallRoot;$launcher=Join-Path $root 'pocket-launcher.exe'
    if($Record.version -ne 3 -or $Record.singleEntry -ne $true -or $Record.coreInstalled -ne $true -or
        $Record.installRoot -cne $root -or $Record.bridge -cne $launcher -or $Record.releaseHash -cne $Record.generation -or
        $Record.generation -cnotmatch '^[a-f0-9]{64}$' -or $Record.launcherHash -cnotmatch '^[a-f0-9]{64}$' -or
        $Record.shortcuts.Count -ne 3 -or $Record.integration.shortcuts.Count -ne 3 -or
        $Record.integration.startup.state -notin @('pending','completed') -or
        @($Record.integration.shortcuts|Where-Object{$_.state -notin @('pending','completed')}).Count -gt 0 -or
        $Record.startupPreference -notin @('Preserve','Enable','Disable') -or $Record.previousTaskKnown -isnot [bool]){throw 'Invalid installed repair record.'}
    if($Record.generation -cne $Generation){throw 'Requested generation changed.'}
    $bin=Join-Path $root ('bin\'+$Generation)
    $payload=Read-PocketRepairJson (Join-Path $bin 'windows-manifest.json')
    # Inventory names are closed before opening any record-supplied file path.
    Test-PocketInventory $bin $payload (Get-PocketWindowsFiles) 'windows-manifest.json' | Out-Null
    foreach($path in @($launcher,(Join-Path $bin 'windows-manifest.json'))+@((Get-PocketWindowsFiles)|ForEach-Object{Join-Path $bin $_})){
        Assert-PocketUnredirectedPath $path
        $Handles.Add([IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read))
    }
    Test-PocketWindowsDirectory $bin | Out-Null
    if((Get-PocketFileHash (Join-Path $bin 'windows-manifest.json')) -cne $Generation -or (Get-PocketFileHash $launcher) -cne $Record.launcherHash){throw 'Current core hash verification failed.'}
    $state=Get-PocketDirectoryPath $Record.stateDirectory
    if($state -cne $Record.stateDirectory -or ($state+'\').StartsWith((Join-Path $root 'bin')+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'Invalid installed state path.'}
    Assert-PocketUnredirectedPath $state
    Assert-PocketInitializedState $state
    if(-not (Test-PocketRepairCliSnapshot @{cli=(Get-PocketUserCliPath);cliKind=(Get-PocketUserCliKind)} $Record)){throw 'Current CLI environment differs from the committed runtime setting.'}
    $links=@((Join-Path $Context.Programs 'Codex Pocket.lnk'),(Join-Path $Context.Programs 'Codex Pocket Desktop.lnk'),(Join-Path $Context.Startup 'Codex Pocket.lnk'))
    for($i=0;$i -lt 3;$i++){
        if($Record.shortcuts[$i].path -cne $links[$i]){throw 'Invalid fixed shortcut path.'}
        foreach($kind in @('original','installed')){Assert-PocketBackup @{bytes=$Record.shortcuts[$i].$kind;hash=$Record.shortcuts[$i].($kind+'Hash')}}
    }
    $check=$Record|ConvertTo-Json -Depth 30|ConvertFrom-Json;Update-PocketInstallState $check
    if($Record.installationState -cne $check.installationState -or $Record.runtimeVerification -cne 'pending'){throw 'Invalid installed integration state.'}
    $icon=Join-Path $root ('resources\'+(Get-PocketFileHash (Join-Path $bin 'codex-pocket.ico'))+'\codex-pocket.ico')
    Assert-PocketUnredirectedPath $icon
    $Handles.Add([IO.File]::Open($icon,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read))
    if((Get-PocketFileHash $icon) -cne (Get-PocketFileHash (Join-Path $bin 'codex-pocket.ico'))){throw 'Existing stable icon failed verification.'}
    return @{Bin=$bin;Launcher=$launcher;Links=$links;Icon=$icon}
}
function Invoke-PocketIntegrationRepair {
    [CmdletBinding()]
    param([string]$RepairStep,[string]$OperationId,[string]$ExpectedGeneration,[switch]$CheckRepair,[hashtable]$Context)
    $ErrorActionPreference='Stop'
    $operation=$null;$operationPath=$null;$owns=$false;$mutex=$null;$core=$false;$code='path_unverified';$stage='repair_paths';$call='Assert-PocketUnredirectedPath'
    $handles=[Collections.Generic.List[IDisposable]]::new()
    if($RepairStep -cnotin @('shortcut_0','shortcut_1','shortcut_2','startup') -or
        $OperationId -notmatch '^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$' -or
        $ExpectedGeneration -cnotmatch '^[a-f0-9]{64}$'){
        return ConvertTo-PocketPublicRepairResult (New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'failed' 'invalid_params')
    }
    $OperationId=$OperationId.ToLowerInvariant()
    $fixture=$null -ne $Context
    $journalPath=$null
    try {
        if(-not $Context){$Context=@{InstallRoot=(Join-Path (Get-PocketLocalAppData) 'CodexPocket');Programs=[Environment]::GetFolderPath('Programs');Startup=[Environment]::GetFolderPath('Startup')}}
        foreach($name in @('InstallRoot','Programs','Startup')){
            $path=Get-PocketDirectoryPath $Context[$name];if($path -cne $Context[$name]){throw 'Repair requires canonical fixed paths.'}
            Assert-PocketUnredirectedPath $path
        }
        $root=$Context.InstallRoot;$manifest=Join-Path $root 'desktop-install.json';$journalPath=Join-Path $root 'installation-pending.json'
        $operationDirectory=Join-Path $root 'integration-repair-operations';$operationPath=Join-Path $operationDirectory ($OperationId+'.json')
        foreach($path in @($manifest,$journalPath,$operationPath)){Assert-PocketUnredirectedPath $path}
        $stage='repair_lock';$call='Mutex.WaitOne';$code='operation_busy'
        $mutex=[Threading.Mutex]::new($false,('Local\CodexPocketInstall_'+(Get-PocketBytesHash ([Text.Encoding]::UTF8.GetBytes($root.ToLowerInvariant())))))
        try{$owns=$mutex.WaitOne(0)}catch [Threading.AbandonedMutexException]{$owns=$true}
        if(-not $owns){return New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'busy' 'operation_busy' $stage $call}
        $stage='repair_verify';$call='Assert-PocketRepairInstalled';$code='installation_unverified'
        $record=Read-PocketRepairJson $manifest
        if($record.generation -cne $ExpectedGeneration){return New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'failed' 'generation_changed' $stage $call}
        $installed=Assert-PocketRepairInstalled $record $Context $ExpectedGeneration $handles;$core=$true
        if(-not $fixture -and (Get-PocketDirectoryPath $PSScriptRoot) -cne $installed.Bin){throw 'Repair must execute the current installed script.'}
        $launcher=$installed.Launcher;$links=$installed.Links
        $stage='repair_operation';$call='Read-PocketRepairJson';$code='operation_record_failed'
        if([IO.File]::Exists($operationPath)){
            $operation=Read-PocketRepairJson $operationPath
            if($operation.schemaVersion -ne 1 -or $operation.operationId -cne $OperationId -or $operation.step -cne $RepairStep -or $operation.expectedGeneration -cne $ExpectedGeneration){
                $operation=$null;return New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'failed' 'operation_conflict' $stage $call $null 'clear' $core
            }
            if($operation.phase -notin @('running','prepared','terminal')){throw 'Invalid operation phase.'}
            if($operation.beforeHash -cnotmatch '^[a-f0-9]{64}$' -or ($operation.phase -eq 'prepared' -and $operation.afterHash -cnotmatch '^[a-f0-9]{64}$')){throw 'Invalid operation integrity binding.'}
            if($operation.phase -eq 'terminal' -and ($operation.result.operationId -cne $OperationId -or $operation.result.step -cne $RepairStep -or $operation.result.expectedGeneration -cne $ExpectedGeneration)){throw 'Invalid terminal result binding.'}
        }
        if($CheckRepair -and $null -eq $operation){
            if([IO.File]::Exists($journalPath)){return New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'recovery-needed' 'integration_recovery_needed' 'repair_recovery' 'Read-PocketRepairJson' $null 'pending' $core}
            return New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'unknown' 'operation_unknown' 'repair_operation' 'Read-PocketRepairJson' $null 'clear' $core
        }
        $stage='repair_recovery';$call='Restore-PocketTransaction';$code='integration_recovery_needed'
        if([IO.File]::Exists($journalPath)){
            try{
                if($null -ne $operation -and $operation.phase -eq 'terminal'){throw 'Terminal operation cannot authorize a new rollback.'}
                $journal=Read-PocketRepairJson $journalPath 8MB
                Assert-PocketRepairScope $journal $manifest $links $launcher $RepairStep $OperationId $ExpectedGeneration
                if($null -eq $operation){
                    # A safely targeted legacy journal is still a mutation. Bind
                    # it durably before rollback and finish this ID as rolled back.
                    Assert-PocketUnredirectedPath $operationDirectory -ProbeWrite
                    [void][IO.Directory]::CreateDirectory($operationDirectory)
                    $operation=@{schemaVersion=1;operationId=$OperationId;step=$RepairStep;expectedGeneration=$ExpectedGeneration;phase='prepared';beforeHash=$journal.before.manifest.hash;afterHash=$journal.after.manifest.hash;result=$null}
                    Write-PocketRepairDurableJson $operationPath $operation
                    Set-PocketProperty $journal 'repair' @{step=$RepairStep;operationId=$OperationId;expectedGeneration=$ExpectedGeneration}
                    Write-PocketRepairDurableJson $journalPath $journal
                }
                # Prove all actual files are still one of the journal endpoints
                # before allowing the existing rollback to touch anything.
                Restore-PocketTransaction $journal $manifest $links $launcher | Out-Null
                [IO.File]::Delete($journalPath)
            }catch{
                $failure=Get-PocketOptionalFailure $_ $stage $code $call
                return ConvertTo-PocketPublicRepairResult (New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'recovery-needed' $code $failure.stage $failure.call $failure.hresult 'pending' $core)
            }
            if($null -ne $operation -and $operation.phase -ne 'terminal'){
                $original=Get-PocketProperty $journal 'failure' $null
                $result=ConvertTo-PocketPublicRepairResult (New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'failed' 'integration_repair_failed' (Get-PocketProperty $original 'stage' 'rollback') (Get-PocketProperty $original 'call' 'Restore-PocketTransaction') (Get-PocketProperty $original 'hresult' $null) 'clear' $core)
                $operation.phase='terminal';$operation.result=$result;Write-PocketRepairDurableJson $operationPath $operation
                return $result
            }
            $record=Read-PocketRepairJson $manifest
        }
        if($null -ne $operation){
            if($operation.phase -eq 'terminal'){return ConvertTo-PocketPublicRepairResult $operation.result}
            $hash=Get-PocketFileHash $manifest
            if($operation.phase -eq 'prepared' -and $hash -ceq $operation.afterHash){
                $result=New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'completed' 'integration_completed' 'repair_operation' 'Read-PocketRepairJson' $null 'clear' $core
            }elseif($hash -ceq $operation.beforeHash){
                $result=New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'failed' 'integration_repair_failed' 'repair_operation' 'Read-PocketRepairJson' $null 'clear' $core
            }else{return New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'recovery-needed' 'integration_recovery_needed' 'repair_operation' 'Read-PocketRepairJson' $null 'unknown' $core}
            $operation.phase='terminal';Set-PocketProperty $operation 'result' $result;Write-PocketRepairDurableJson $operationPath $operation;return $result
        }
        $stage='repair_paths';$call='Assert-PocketUnredirectedPath';$code='path_unverified'
        Assert-PocketUnredirectedPath $root -ProbeWrite
        Assert-PocketUnredirectedPath $operationDirectory -ProbeWrite
        if($RepairStep -ne 'startup'){Assert-PocketUnredirectedPath $links[[int]$RepairStep.Substring(9)] -ProbeWrite}
        [void][IO.Directory]::CreateDirectory($operationDirectory)
        $stage='repair_operation';$call='Write-PocketJson';$code='operation_record_failed'
        $operation=@{schemaVersion=1;operationId=$OperationId;step=$RepairStep;expectedGeneration=$ExpectedGeneration;phase='running';beforeHash=(Get-PocketFileHash $manifest);afterHash=$null;result=$null}
        Write-PocketRepairDurableJson $operationPath $operation
        $stage='integration_read';$call='Get-PocketIntegrationSnapshot';$code='integration_drift'
        $snapshot=Get-PocketIntegrationSnapshot $manifest $links -SkipTask
        if($snapshot.manifest.hash -cne $operation.beforeHash){throw 'Installation changed after admission.'}
        for($i=0;$i -lt 3;$i++){if($snapshot.links[$i].hash -cne $record.shortcuts[$i].installedHash){throw 'Integration changed outside this installer.'}}
        $candidate=$record|ConvertTo-Json -Depth 30|ConvertFrom-Json
        $targetLinks=@($snapshot.links);$task=$null;$managed=$RepairStep -eq 'startup'
        $status=if($managed){$record.integration.startup}else{$record.integration.shortcuts[[int]$RepairStep.Substring(9)]}
        if($status.state -eq 'completed'){
            $result=New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'completed' 'integration_already_completed' 'repair_operation' 'Read-PocketRepairJson' $null 'clear' $core
        }else{
            if($managed){
                $stage='startup_read';$call='Get-PocketTaskXml';$code='integration_repair_failed';$task=Get-PocketTaskXml
                Invoke-PocketInstallStep 'startup_ownership' 'Assert-PocketTaskOwned' {Assert-PocketTaskOwned $task $launcher}|Out-Null
                $snapshot.task=$task;$snapshot.taskKnown=$true
                if(-not $candidate.previousTaskKnown){$candidate.previousTask=$task;$candidate.previousTaskKnown=$true}
                if($null -ne $candidate.rollback -and -not (Get-PocketProperty $candidate.rollback 'taskKnown' $true)){Set-PocketProperty $candidate.rollback 'task' $task;Set-PocketProperty $candidate.rollback 'taskKnown' $true}
                $logon=if($candidate.startupPreference -eq 'Enable'){$true}elseif($candidate.startupPreference -eq 'Disable'){$false}elseif($null -ne $task){Test-PocketTaskLogon $task}else{$true}
                $task=if($null -ne $task -and (Test-PocketTaskLogon $task) -eq $logon){$task}else{New-PocketTaskXml $launcher $logon}
                $candidate.integration.startup=@{state='completed';stage='startup_register';code='integration_completed';call=$null;hresult=$null}
            }else{
                $slot=[int]$RepairStep.Substring(9);$entry=$candidate.shortcuts[$slot];$backup=$snapshot.links[$slot]
                $stage='shortcut';$call='New-PocketShortcutBytes';$code='integration_repair_failed'
                if($slot -eq 0 -and !(Test-PocketManagerShortcut $links[$slot] $root)){
                    $temporary=Join-Path $root ($OperationId+'.lnk');Assert-PocketUnredirectedPath $temporary
                    if(Test-Path -LiteralPath $temporary){throw 'Repair temporary shortcut is already present.'}
                    $bytes=New-PocketShortcutBytes $temporary $launcher '--pocket-ui' $installed.Icon
                    $backup=@{path=$links[$slot];bytes=[Convert]::ToBase64String($bytes);hash=(Get-PocketBytesHash $bytes)}
                }elseif($slot -gt 0 -and $backup.hash -cne $entry.originalHash -and (Test-PocketShortcutTarget $links[$slot] $launcher $(if($slot -eq 1){'--pocket-desktop'}else{'--pocket-ui'}))){
                    $backup=@{path=$links[$slot];bytes=$entry.original;hash=$entry.originalHash}
                }
                $entry.installed=$backup.bytes;$entry.installedHash=$backup.hash;$targetLinks[$slot]=$backup
                $candidate.integration.shortcuts[$slot]=@{state='completed';stage='shortcut';code='integration_completed';call=$null;hresult=$null}
            }
            Update-PocketInstallState $candidate
            $target=@{manifest=(Get-PocketRecordBackup $candidate $manifest);links=$targetLinks;cli=$snapshot.cli;cliKind=$snapshot.cliKind;task=$task;taskKnown=$snapshot.taskKnown}
            $operation.phase='prepared';$operation.afterHash=$target.manifest.hash;Write-PocketRepairDurableJson $operationPath $operation
            $stage='installation_publish';$call='Invoke-PocketInstallTransaction'
            $outcome=Invoke-PocketInstallTransaction $snapshot $target $journalPath $manifest $links $launcher -TaskManaged:$managed -Optional -RepairStep $RepairStep -OperationId $OperationId -ExpectedGeneration $ExpectedGeneration 3>$null
            if(-not $outcome.succeeded){throw $outcome.failure}
            $result=New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'completed' 'integration_completed' $stage $call $null 'clear' $core
        }
        $stage='repair_operation';$call='Write-PocketJson';$code='operation_record_failed'
        $operation.phase='terminal';$operation.result=$result;Write-PocketRepairDurableJson $operationPath $operation
        return $result
    }catch{
        $failure=Get-PocketOptionalFailure $_ $stage $code $call
        $pending=$null -ne $journalPath -and [IO.File]::Exists($journalPath)
        if($code -eq 'operation_record_failed' -and $call -eq 'Write-PocketJson'){
            return ConvertTo-PocketPublicRepairResult (New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'recovery-needed' 'operation_record_failed' 'repair_operation' 'Write-PocketJson' $failure.hresult $(if($pending){'pending'}else{'unknown'}) $core)
        }
        $result=ConvertTo-PocketPublicRepairResult (New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration $(if($pending){'recovery-needed'}else{'failed'}) $(if($pending){'integration_recovery_needed'}else{$code}) $failure.stage $failure.call $failure.hresult $(if($pending){'pending'}else{'clear'}) $core)
        if($null -ne $operation -and $operation.phase -ne 'terminal' -and -not $pending){
            try{$operation.phase='terminal';$operation.result=$result;Write-PocketRepairDurableJson $operationPath $operation}catch{
                $saveFailure=Get-PocketOptionalFailure $_ 'repair_operation' 'operation_record_failed' 'Write-PocketJson'
                return ConvertTo-PocketPublicRepairResult (New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'recovery-needed' 'operation_record_failed' $saveFailure.stage $saveFailure.call $saveFailure.hresult 'unknown' $core)
            }
        }
        return $result
    }finally{
        foreach($handle in $handles){$handle.Dispose()}
        if($owns){$mutex.ReleaseMutex()};if($null -ne $mutex){$mutex.Dispose()}
    }
}
function Save-PocketIntegrationRecord($Record,[string]$Manifest,[string[]]$Links,[string]$Launcher,[string]$Journal) {
    Update-PocketInstallState $Record
    $before=Get-PocketIntegrationSnapshot $Manifest $Links -SkipTask
    $after=@{manifest=(Get-PocketRecordBackup $Record $Manifest);links=$before.links;cli=$before.cli;cliKind=$before.cliKind;task=$before.task;taskKnown=$before.taskKnown}
    Invoke-PocketInstallTransaction $before $after $Journal $Manifest $Links $Launcher | Out-Null
}
function Test-PocketOwnedCliPath([AllowNull()]$Value,[string]$InstallRoot) {
    if ($null -eq $Value) { return $false }
    $prefix=[regex]::Escape($InstallRoot.TrimEnd('\','/'))
    return [string]$Value -match ('(?i)^'+$prefix+'\\(?:pocket-launcher\.exe|bin\\[a-f0-9]{64}\\pocket-(?:launcher|bridge|native-proxy)\.exe)$')
}
function Get-PocketTransparentCliSnapshot($Before,$Saved,[string]$InstallRoot,[string]$Bin) {
    # A custom pre-existing native override retains its meaning. The installer
    # owns only an empty setting or its own previously committed integration.
    if ($Before.cli -and -not (Test-PocketOwnedCliPath $Before.cli $InstallRoot)) { return @{cli=$Before.cli;cliKind=$Before.cliKind} }
    $original=Get-PocketOriginalCliSnapshot $Saved $InstallRoot
    if($original.cli){return $original}
    $proxy=Join-Path $Bin 'pocket-native-proxy.exe'
    if([IO.File]::Exists($proxy)){return @{cli=$proxy;cliKind='String'}}
    return Get-PocketScopedCliSnapshot $Before $Saved $InstallRoot
}
function Get-PocketScopedCliSnapshot($Before,$Saved,[string]$InstallRoot) {
    if (-not (Test-PocketOwnedCliPath $Before.cli $InstallRoot)) { return @{cli=$Before.cli;cliKind=$Before.cliKind} }
    return Get-PocketOriginalCliSnapshot $Saved $InstallRoot
}
function Get-PocketOriginalCliSnapshot($Saved,[string]$InstallRoot) {
    $previous=Get-PocketProperty $Saved 'previousCliPath' $null
    if (Test-PocketOwnedCliPath $previous $InstallRoot) { $previous=$null }
    return @{cli=$previous;cliKind=$(if($null -eq $previous){'String'}else{Get-PocketProperty $Saved 'previousCliKind' 'String'})}
}
function Test-PocketRepairCliSnapshot($Snapshot,$Record) {
    $original=Get-PocketOriginalCliSnapshot $Record $Record.installRoot
    if($original.cliKind -notin @('String','ExpandString')){return $false}
    return ($Snapshot.cli -ceq $original.cli -and $Snapshot.cliKind -ceq $original.cliKind) -or
        ($Snapshot.cli -ceq $Record.bridge -and $Snapshot.cliKind -ceq 'String') -or
        ((Get-PocketProperty $Record 'nativeProxyProtocol' 0) -eq 1 -and
            $Snapshot.cli -ceq (Get-PocketProperty $Record 'nativeProxy' $null) -and $Snapshot.cliKind -ceq 'String' -and
            $Snapshot.cli -ceq (Join-Path $Record.installRoot ('bin\'+$Record.generation+'\pocket-native-proxy.exe')))
}
function Invoke-PocketWindowsInstall {
    [CmdletBinding()]
    param([string]$SourceDirectory,[string]$StateDirectory,[string]$ExistingStateDirectory,[switch]$Apply,[switch]$Uninstall,[switch]$Rollback,[switch]$Initialize,[hashtable]$Context,
        [ValidateSet('Preserve','Enable','Disable')][string]$UiStartup='Preserve')
    $ErrorActionPreference='Stop'
    if ($Uninstall -and $Rollback) { throw 'Choose uninstall or rollback.' }
    if (-not $Context) { $Context=@{InstallRoot=(Join-Path (Get-PocketLocalAppData) 'CodexPocket');Programs=[Environment]::GetFolderPath('Programs');Startup=[Environment]::GetFolderPath('Startup')} }
    $installRoot=Get-PocketDirectoryPath $Context.InstallRoot
    Assert-PocketLocalPath $installRoot
    Assert-PocketUnredirectedPath $installRoot -ProbeWrite:$Apply
    Assert-PocketUnredirectedPath $Context.Programs -ProbeWrite:$Apply
    Assert-PocketUnredirectedPath $Context.Startup -ProbeWrite:$Apply
    $launcher=Join-Path $installRoot 'pocket-launcher.exe'
    $manifestPath=Join-Path $installRoot 'desktop-install.json'
    $journalPath=Join-Path $installRoot 'installation-pending.json'
    $links=@((Join-Path $Context.Programs 'Codex Pocket.lnk'),(Join-Path $Context.Programs 'Codex Pocket Desktop.lnk'),(Join-Path $Context.Startup 'Codex Pocket.lnk'))
    foreach($path in @($manifestPath,$journalPath,$launcher)+$links) { Assert-PocketPlainPath $path }
    $mutex=$null; $owns=$false; $lifecycle=$null
    try {
        if ($Apply) {
            $mutex=[Threading.Mutex]::new($false,('Local\CodexPocketInstall_'+(Get-PocketBytesHash ([Text.Encoding]::UTF8.GetBytes($installRoot.ToLowerInvariant())))))
            try { $owns=$mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owns=$true }
            if (-not $owns) { throw 'Another installer owns this integration directory.' }
        }
        if ([IO.File]::Exists($journalPath)) {
            if (-not $Apply) { throw 'Interrupted installation requires -Apply to recover before a new plan.' }
            $journal=Get-Content -LiteralPath $journalPath -Raw -Encoding UTF8 | ConvertFrom-Json
            try { Restore-PocketTransaction $journal $manifestPath $links $launcher }
            catch {
                if (-not (Get-PocketProperty $journal 'optionalIntegration' $false) -or $Uninstall -or $Rollback) { throw }
                # An optional mutation with an unknown outcome must be recovered
                # before replay. Keep its journal and the already committed core.
                $record=Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
                if ($record.version -ne 3 -or $record.installRoot -ne $installRoot -or $record.bridge -ne $launcher -or $record.generation -notmatch '^[a-f0-9]{64}$' -or $record.releaseHash -ne $record.generation -or (Get-PocketFileHash $launcher) -ne $record.launcherHash) { throw 'Invalid committed core during optional recovery.' }
                $bin=Join-Path $installRoot ('bin\'+$record.generation)
                Test-PocketWindowsDirectory $bin | Out-Null
                if ((Get-PocketFileHash (Join-Path $bin 'windows-manifest.json')) -ne $record.generation) { throw 'Committed generation failed verification.' }
                $plan=@{action='install';applied=$true;installRoot=$installRoot;stateDirectory=$record.stateDirectory;processesStarted=0;processesStopped=0;shortcuts=$links;scheduledTask=(Get-PocketTaskName);recoveryPending=$true}
                $result=Get-PocketInstallResult $plan $record
                $result.state='installed_incomplete';$result.exitCode=2
                $result.recoveryFailure=Get-PocketOptionalFailure $_ 'rollback' 'integration_recovery_pending' 'Restore-PocketTransaction'
                $originalFailure=Get-PocketProperty $journal 'failure' $null
                if ($null -ne $originalFailure) { $result.pendingIntegration+=@{step='recovery';details=$originalFailure} }
                Write-PocketInstallEvent ($result.recoveryFailure+@{recovery='pending'})
                return $result
            }
            [IO.File]::Delete($journalPath)
        }
        $before=Invoke-PocketInstallStep 'integration_read' 'Get-PocketIntegrationSnapshot' { Get-PocketIntegrationSnapshot $manifestPath $links -AllowUnknownTask }
        $saved=$null
        if ($before.manifest.bytes) {
            $saved=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($before.manifest.bytes)) | ConvertFrom-Json
            if ($saved.version -notin @(2,3) -or $saved.installRoot -ne $installRoot -or $saved.shortcuts.Count -ne 3 -or $saved.generation -notmatch '^[a-f0-9]{64}$') { throw 'Unsupported installation record.' }
            $expected=if($saved.version -eq 2){Join-Path $installRoot ('bin\'+$saved.generation+'\pocket-bridge.exe')}else{$launcher}
            if ($saved.bridge -ne $expected) { throw 'Invalid installation record path.' }
            $originalCli=if(Test-PocketOwnedCliPath $saved.previousCliPath $installRoot){$null}else{$saved.previousCliPath}
            if ($before.cli -ne $saved.bridge -and $before.cli -ne $saved.previousCliPath -and $before.cli -ne $originalCli -and -not (Test-PocketOwnedCliPath $before.cli $installRoot)) { throw 'CODEX_CLI_PATH changed outside this installer; refusing drift.' }
            for($i=0;$i -lt 3;$i++) {
                $entry=$saved.shortcuts[$i]
                if ($entry.path -ne $links[$i]) { throw 'Invalid shortcut record path.' }
                foreach($kind in @('original','installed')) { Assert-PocketBackup @{bytes=$entry.$kind;hash=$entry.($kind+'Hash')} }
                if ($before.links[$i].hash -ne $entry.originalHash -and $before.links[$i].hash -ne $entry.installedHash) { throw 'Shortcut changed outside this installer; refusing drift.' }
            }
            if ($saved.version -eq 3 -and (Get-PocketFileHash $launcher) -ne $saved.launcherHash) { throw 'Stable launcher integrity check failed.' }
            if ((Get-PocketProperty $saved 'previousCliKind' 'String') -notin @('String','ExpandString')) { throw 'Invalid original environment kind.' }
            if ((Get-PocketProperty $saved 'previousTaskKnown' $true) -isnot [bool]) { throw 'Invalid original task snapshot flag.' }
            $integration=Get-PocketProperty $saved 'integration' $null
            if ($null -ne $integration) {
                if ($integration.shortcuts.Count -ne 3 -or $integration.startup.state -notin @('pending','completed') -or @($integration.shortcuts | Where-Object {$_.state -notin @('pending','completed')}).Count -gt 0) { throw 'Invalid optional integration record.' }
                if ((Get-PocketProperty $saved 'startupPreference' 'Preserve') -notin @('Preserve','Enable','Disable')) { throw 'Invalid requested startup preference.' }
            }
        }
        if (($Uninstall -or $Rollback) -and -not $saved) { return @{action='restore';applied=$false;installed=$false} }
        if ($Rollback -and ($saved.version -ne 3 -or -not $saved.rollback)) { throw 'No previous installation available for rollback.' }
        if (($Uninstall -or $Rollback) -and -not $before.taskKnown -and (Get-PocketProperty $saved 'previousTaskKnown' $true)) { throw 'Scheduled task snapshot is unknown; restoration remains pending without mutation.' }
        if (-not ($Uninstall -or $Rollback)) {
            Invoke-PocketInstallStep 'prerequisites' 'Assert-PocketWindowsPrerequisites' { Assert-PocketWindowsPrerequisites } | Out-Null
            $SourceDirectory=Get-PocketDirectoryPath $SourceDirectory
            $release=Invoke-PocketInstallStep 'payload_verify' 'Test-PocketWindowsDirectory' { Test-PocketWindowsDirectory $SourceDirectory }
            $releaseHash=Get-PocketFileHash (Join-Path $SourceDirectory 'windows-manifest.json')
            $generation=$releaseHash
            if (-not $StateDirectory) { $StateDirectory=if($saved){$saved.stateDirectory}else{Join-Path $installRoot 'agent'} }
            $StateDirectory=Get-PocketDirectoryPath $StateDirectory; Assert-PocketPlainPath $StateDirectory
            Assert-PocketLocalPath $StateDirectory
            if ($saved -and $StateDirectory -ne $saved.stateDirectory) { throw 'Restore the existing installation before changing its state directory.' }
            $migrate=-not [IO.File]::Exists((Join-Path $StateDirectory 'config.json'))
            $fresh=$migrate -and $Initialize -and -not $ExistingStateDirectory
            if ($fresh) {
                if ($saved -or (Test-Path -LiteralPath $StateDirectory)) { throw 'Fresh initialization requires an absent state directory and no existing installation.' }
            } elseif ($migrate) {
                if (-not $ExistingStateDirectory) { throw 'An initialized state directory with its existing identity is required.' }
                $ExistingStateDirectory=Get-PocketDirectoryPath $ExistingStateDirectory
                Assert-PocketLocalPath $ExistingStateDirectory
                Assert-PocketInitializedState $ExistingStateDirectory
                if (Test-Path -LiteralPath $StateDirectory) { throw 'Migration destination must be absent; never merge identities.' }
                if (($StateDirectory+'\').StartsWith($ExistingStateDirectory+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'State migration paths cannot overlap.' }
            } else { Assert-PocketInitializedState $StateDirectory }
            if (($StateDirectory+'\').StartsWith((Join-Path $installRoot 'bin')+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'State must be outside the installed binary directory.' }
            $package=Get-PocketDesktopPackage
            if (-not [IO.File]::Exists((Join-Path $package.InstallLocation 'app\resources\codex.exe'))) { throw 'Original desktop runtime is missing.' }
            $bin=Join-Path $installRoot ('bin\'+$generation)
        }
        $plan=@{action=$(if($Uninstall){'uninstall'}elseif($Rollback){'rollback'}else{'install'});applied=[bool]$Apply;installRoot=$installRoot;stateDirectory=$(if($saved){$saved.stateDirectory}else{$StateDirectory});processesStarted=0;processesStopped=0;shortcuts=$links;scheduledTask=(Get-PocketTaskName)}
        if (-not $Apply) { return $plan }
        [void][IO.Directory]::CreateDirectory($installRoot)
        if (-not ($Uninstall -or $Rollback)) {
            $lifecycle=Invoke-PocketInstallStep 'runtime_stop' 'Enter-PocketInstallLifecycle' {
                Enter-PocketInstallLifecycle $installRoot $StateDirectory $saved
            }
            $plan.processesStopped=$lifecycle.processesStopped
            if((Get-PocketProperty $lifecycle 'phase' '') -eq 'waiting_idle') {
                $plan.applied=$false;$plan.state='update_deferred';$plan.exitCode=4;$plan.runtimeVerification='deferred'
                $plan.nativeTasksPreserved=$true;$plan.nativeRestartRequired=$true;$plan.deferredReason=$lifecycle.deferredReason
                $plan.message='更新已延后：现有任务、待处理问题或原生运行状态尚未安全退出。没有关闭现有进程，也没有切换安装版本。请使用签名后台更新，或在完成任务后关闭原生会话并暂停远程连接，再重试安装。'
                return $plan
            }
        }
        if ($Rollback) {
            $after=Read-PocketRollbackSnapshot $saved.rollback $installRoot
            Assert-PocketSnapshot $after $manifestPath $links
            # Preserve the archived record bytes, but migrate its legacy global
            # Pocket override to the true original runtime rather than absence.
            $restored=[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($after.manifest.bytes)) | ConvertFrom-Json
            $restoredCli=Get-PocketOriginalCliSnapshot $restored $installRoot
            if((Get-PocketProperty $restored 'nativeProxyProtocol' 0) -eq 1 -and
                (Test-PocketOwnedCliPath (Get-PocketProperty $restored 'nativeProxy' $null) $installRoot)) {
                $restoredBin=Join-Path $installRoot ('bin\'+$restored.generation)
                Test-PocketWindowsDirectory $restoredBin | Out-Null
                if($restored.nativeProxy -ne (Join-Path $restoredBin 'pocket-native-proxy.exe') -or
                    -not [IO.File]::Exists($restored.nativeProxy)){throw 'Rollback native proxy is unavailable.'}
                $restoredCli=@{cli=$restored.nativeProxy;cliKind='String'}
            }
            $after.cli=$restoredCli.cli;$after.cliKind=$restoredCli.cliKind
            # Unknown snapshots never authorize a task mutation on rollback.
            if (-not (Get-PocketProperty $after 'taskKnown' $true)) { $after.task=$before.task; $after.taskKnown=$before.taskKnown }
        } elseif ($Uninstall) {
            $restoredCli=Get-PocketOriginalCliSnapshot $saved $installRoot
            $after=@{manifest=$before.manifest;cli=$restoredCli.cli;cliKind=$restoredCli.cliKind;task=$(if($saved.version -eq 3 -and (Get-PocketProperty $saved 'previousTaskKnown' $true)){$saved.previousTask}else{$before.task});taskKnown=$before.taskKnown;links=@()}
            foreach($entry in $saved.shortcuts) { $after.links+=@{path=$entry.path;bytes=$entry.original;hash=$entry.originalHash} }
        } else {
            if ($fresh) {
                $freshStage=$StateDirectory+'.staging-'+[guid]::NewGuid().ToString('N')
                Invoke-PocketInstallStep 'identity_initialize' 'pocket-agent init' { Initialize-PocketPrivateState (Join-Path $SourceDirectory 'pocket-agent.exe') $freshStage } | Out-Null
                $plan.processesStarted++
                Assert-PocketInitializedState $freshStage
                Move-PocketStagedDirectory $freshStage $StateDirectory
            } elseif ($migrate) { Copy-PocketState $ExistingStateDirectory $StateDirectory }
            Assert-PocketPlainPath $bin
            if (-not [IO.Directory]::Exists($bin)) {
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($bin))
                # Keep the same-volume atomic rename without adding the full
                # 64-character generation to a temporary name. Windows
                # PowerShell 5.1's File.Copy still has the legacy path limit.
                $stage=Join-Path ([IO.Path]::GetDirectoryName($bin)) ('.staging-'+[guid]::NewGuid().ToString('N'))
                Assert-PocketUnredirectedPath $stage
                [void][IO.Directory]::CreateDirectory($stage)
                $stagedInventory=Test-PocketWindowsDirectory $SourceDirectory
                foreach($name in @($stagedInventory.files | ForEach-Object {$_.path})+@('windows-manifest.json')) {
                    $target=Join-Path $stage $name
                    Assert-PocketUnredirectedPath $target
                    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
                    [IO.File]::Copy((Join-Path $SourceDirectory $name),$target,$false)
                }
                Test-PocketWindowsDirectory $stage | Out-Null
                if ((Get-PocketFileHash (Join-Path $stage 'windows-manifest.json')) -ne $releaseHash) { throw 'Staged manifest hash does not match the planned generation.' }
                Move-PocketStagedDirectory $stage $bin
            }
            Invoke-PocketInstallStep 'staged_verify' 'Test-PocketWindowsDirectory' { Test-PocketWindowsDirectory $bin } | Out-Null
            if ((Get-PocketFileHash (Join-Path $bin 'windows-manifest.json')) -ne $releaseHash) { throw 'Installed manifest hash does not match the planned generation.' }
            # The bootstrap ABI stays stable across deliveries. Never replace an in-use bootstrap.
            if (-not [IO.File]::Exists($launcher)) { Write-PocketAtomic $launcher ([IO.File]::ReadAllBytes((Join-Path $bin 'pocket-launcher.exe'))) }
            elseif (-not $saved -and (Get-PocketFileHash $launcher) -ne (Get-PocketFileHash (Join-Path $bin 'pocket-launcher.exe'))) { throw 'Unmanaged stable launcher exists.' }
            $icon=Join-Path $installRoot ('resources\'+(Get-PocketFileHash (Join-Path $bin 'codex-pocket.ico'))+'\codex-pocket.ico')
            Assert-PocketUnredirectedPath $icon
            if (-not [IO.File]::Exists($icon)) { [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($icon)); Write-PocketAtomic $icon ([IO.File]::ReadAllBytes((Join-Path $bin 'codex-pocket.ico'))) }
            if ((Get-PocketFileHash $icon) -ne (Get-PocketFileHash (Join-Path $bin 'codex-pocket.ico'))) { throw 'Stable icon integrity check failed.' }
            $sameGeneration=$saved -and (Get-PocketProperty $saved 'singleEntry' $false) -and $saved.version -eq 3 -and $saved.generation -eq $generation -and ([Convert]::FromBase64String($before.manifest.bytes)).Length -lt 1MB
            if ($sameGeneration -and (Get-PocketProperty $saved 'integration' $null)) {
                $candidate=$saved
                for($i=0;$i -lt 3;$i++) {
                    if ($before.links[$i].hash -ne $candidate.shortcuts[$i].installedHash) {
                        $candidate.integration.shortcuts[$i]=New-PocketPendingIntegration 'shortcut'
                        $candidate.shortcuts[$i].installed=$before.links[$i].bytes
                        $candidate.shortcuts[$i].installedHash=$before.links[$i].hash
                    }
                }
                if ($before.taskKnown -and $null -eq $before.task) { $candidate.integration.startup=New-PocketPendingIntegration 'startup_register' }
                if ($UiStartup -ne 'Preserve' -and ($UiStartup -ne (Get-PocketProperty $candidate 'startupPreference' 'Preserve') -or ($before.taskKnown -and (Test-PocketTaskLogon $before.task) -ne ($UiStartup -eq 'Enable')))) {
                    if ($candidate.integration.startup.state -eq 'completed') { Set-PocketProperty $candidate 'rollback' (Save-PocketRollbackSnapshot $before $installRoot) }
                    $candidate.integration.startup=New-PocketPendingIntegration 'startup_register'
                    Set-PocketProperty $candidate 'startupPreference' $UiStartup
                }
            } else {
                $entries=@()
                for($i=0;$i -lt 3;$i++) {
                    $original=if($saved){$saved.shortcuts[$i].original}else{$before.links[$i].bytes}
                    $originalHash=if($saved){$saved.shortcuts[$i].originalHash}else{$before.links[$i].hash}
                    $entries+=@{path=$links[$i];original=$original;originalHash=$originalHash;installed=$before.links[$i].bytes;installedHash=$before.links[$i].hash}
                }
                $candidate=[ordered]@{version=3;installRoot=$installRoot;generation=$generation;releaseHash=$releaseHash;bridge=$launcher;launcherHash=(Get-PocketFileHash $launcher);stateDirectory=$StateDirectory;previousCliPath=$(if($saved){$saved.previousCliPath}else{$before.cli});previousCliKind=$(if($saved){Get-PocketProperty $saved 'previousCliKind' 'String'}else{$before.cliKind});previousTask=$(if($saved -and $saved.version -eq 3){$saved.previousTask}else{$before.task});previousTaskKnown=$(if($saved){Get-PocketProperty $saved 'previousTaskKnown' $true}else{$before.taskKnown});shortcuts=$entries;rollback=$(if($saved){Save-PocketRollbackSnapshot $before $installRoot}else{$null})}
                $candidate.singleEntry=$true
                $candidate.integration=@{shortcuts=@((New-PocketPendingIntegration 'shortcut'),(New-PocketPendingIntegration 'shortcut'),(New-PocketPendingIntegration 'shortcut'));startup=(New-PocketPendingIntegration 'startup_register')}
                $candidate.startupPreference=$UiStartup
                if ($saved) {
                    $archive=Join-Path $installRoot ('desktop-install.'+$saved.generation+'.json')
                    if (-not [IO.File]::Exists($archive)) { Write-PocketAtomic $archive ([Convert]::FromBase64String($before.manifest.bytes)) }
                }
            }
            # Native-only proxy never writes MSIX-redirected state or depends on
            # the updater. Each generation stays immutable while native tasks
            # use it; registry publication and rollback select future launches.
            $scopedCli=Get-PocketTransparentCliSnapshot $before $saved $installRoot $bin
            Set-PocketProperty $candidate 'nativeProxy' $scopedCli.cli
            Set-PocketProperty $candidate 'nativeProxyProtocol' 1
            $normalizedPrevious=if(Test-PocketOwnedCliPath $candidate.previousCliPath $installRoot){$null}else{$candidate.previousCliPath}
            $previousChanged=$candidate.previousCliPath -ne $normalizedPrevious
            if($previousChanged){Set-PocketProperty $candidate 'previousCliPath' $normalizedPrevious;Set-PocketProperty $candidate 'previousCliKind' 'String'}
            Update-PocketInstallState $candidate
            if (-not $before.taskKnown -and (Get-PocketProperty $before 'taskFailure' $null)) {
                $candidate.integration.startup=$before.taskFailure
                Update-PocketInstallState $candidate
            }
            $recordBackup=Get-PocketRecordBackup $candidate $manifestPath
            # A completed repeat apply preserves the exact record bytes, including
            # any legacy JSON formatting, and never changes its rollback archive.
            if ($sameGeneration -and -not $previousChanged -and $candidate.installationState -eq 'installed' -and $UiStartup -eq 'Preserve') { $recordBackup=$before.manifest }
            $after=@{manifest=$recordBackup;cli=$scopedCli.cli;cliKind=$scopedCli.cliKind;task=$before.task;taskKnown=$before.taskKnown;links=$before.links}
        }
        $taskManaged=($Uninstall -or $Rollback) -and $before.task -cne $after.task
        if ($taskManaged) {
            if (-not $before.taskKnown) { throw 'Scheduled task snapshot is unknown; restore remains pending without mutation.' }
            Assert-PocketTaskOwned $before.task $launcher
        }
        Invoke-PocketInstallTransaction $before $after $journalPath $manifestPath $links $launcher -TaskManaged:$taskManaged | Out-Null
        if ($Uninstall -or $Rollback) { return $plan }
        # Optional integrations commit independently after core publication. Their
        # rollback target is this verified core, never the preceding generation.
        for($i=0;$i -lt 3;$i++) {
            if ($candidate.integration.shortcuts[$i].state -eq 'completed') { continue }
            $snapshot=Get-PocketIntegrationSnapshot $manifestPath $links -SkipTask
            try {
                $entry=$candidate.shortcuts[$i]
                Invoke-PocketInstallStep 'shortcut_publish' 'compare_committed_shortcut_snapshot' {
                    if ($snapshot.links[$i].hash -ne $entry.installedHash) { throw 'Shortcut changed after core publication; refusing drift.' }
                } | Out-Null
                $backup=$snapshot.links[$i]
                if ($i -eq 0 -and !(Test-PocketManagerShortcut $links[$i] $installRoot)) {
                    $bytes=New-PocketShortcutBytes (Join-Path $installRoot ([guid]::NewGuid().ToString('N')+'.lnk')) $launcher '--pocket-ui' $icon
                    $backup=@{path=$links[$i];bytes=[Convert]::ToBase64String($bytes);hash=(Get-PocketBytesHash $bytes)}
                } elseif ($i -gt 0 -and $saved -and $snapshot.links[$i].hash -eq $saved.shortcuts[$i].installedHash -and $snapshot.links[$i].hash -ne $saved.shortcuts[$i].originalHash -and
                    (Test-PocketShortcutTarget $links[$i] $launcher $(if($i -eq 1){'--pocket-desktop'}else{'--pocket-ui'}))) {
                    $backup=@{path=$links[$i];bytes=$entry.original;hash=$entry.originalHash}
                }
                $entry.installed=$backup.bytes; $entry.installedHash=$backup.hash
                $candidate.integration.shortcuts[$i]=@{state='completed';stage='shortcut';code='integration_completed';call=$null;hresult=$null}
                Update-PocketInstallState $candidate
                $targetLinks=@($snapshot.links); $targetLinks[$i]=$backup
                $target=@{manifest=(Get-PocketRecordBackup $candidate $manifestPath);links=$targetLinks;cli=$snapshot.cli;cliKind=$snapshot.cliKind;task=$snapshot.task;taskKnown=$snapshot.taskKnown}
                $outcome=Invoke-PocketInstallTransaction $snapshot $target $journalPath $manifestPath $links $launcher -Optional
                if (-not $outcome.succeeded) { throw $outcome.failure }
            } catch {
                if ($_.Exception.Data['PocketCoreFailure'] -or $_.Exception.Data['PocketStage'] -in @('installation_publish','runtime_stop','runtime_verify')) { throw }
                # Reload the committed record; installedHash must describe actual
                # published bytes, never a failed COM or publication intention.
                $candidate=Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $candidate.integration.shortcuts[$i]=Get-PocketOptionalFailure $_ 'shortcut' 'shortcut_integration_failed' 'New-PocketShortcutBytes'
                Write-PocketInstallEvent ($candidate.integration.shortcuts[$i]+@{recovery='retry_shortcut';slot=$i})
                if ([IO.File]::Exists($journalPath)) { $plan.recoveryPending=$true; return Complete-PocketWindowsInstall $plan $candidate $lifecycle }
                Save-PocketIntegrationRecord $candidate $manifestPath $links $launcher $journalPath
            }
        }
        if ($candidate.integration.startup.state -ne 'completed') {
            try {
                if (-not $before.taskKnown) {
                    $failure=Get-PocketProperty $before 'taskFailure' (New-PocketPendingIntegration 'startup_read')
                    $candidate.integration.startup=$failure
                    Save-PocketIntegrationRecord $candidate $manifestPath $links $launcher $journalPath
                    return Complete-PocketWindowsInstall $plan $candidate $lifecycle
                }
                Invoke-PocketInstallStep 'startup_ownership' 'Assert-PocketTaskOwned' { Assert-PocketTaskOwned $before.task $launcher } | Out-Null
                $rollbackSnapshot=Get-PocketProperty $candidate 'rollback' $null
                if ($null -ne $rollbackSnapshot -and -not (Get-PocketProperty $rollbackSnapshot 'taskKnown' $true)) {
                    # No task was mutated while its snapshot was unknown. The
                    # first owned, readable snapshot is retained before retry.
                    Set-PocketProperty $rollbackSnapshot 'task' $before.task
                    Set-PocketProperty $rollbackSnapshot 'taskKnown' $true
                    Save-PocketIntegrationRecord $candidate $manifestPath $links $launcher $journalPath
                }
                if (-not (Get-PocketProperty $candidate 'previousTaskKnown' $true)) {
                    Set-PocketProperty $candidate 'previousTask' $before.task
                    Set-PocketProperty $candidate 'previousTaskKnown' $true
                    # Commit the first authoritative original BEFORE any register.
                    Save-PocketIntegrationRecord $candidate $manifestPath $links $launcher $journalPath
                }
                $preference=Get-PocketProperty $candidate 'startupPreference' 'Preserve'
                $logon=if($preference -eq 'Enable'){$true}elseif($preference -eq 'Disable'){$false}elseif($null -ne $before.task){Test-PocketTaskLogon $before.task}else{$true}
                $task=if($null -ne $before.task -and (Test-PocketTaskLogon $before.task) -eq $logon){$before.task}else{New-PocketTaskXml $launcher $logon}
                $snapshot=Get-PocketIntegrationSnapshot $manifestPath $links -SkipTask
                $snapshot.task=$before.task; $snapshot.taskKnown=$true
                $candidate.integration.startup=@{state='completed';stage='startup_register';code='integration_completed';call=$null;hresult=$null}
                Update-PocketInstallState $candidate
                $target=@{manifest=(Get-PocketRecordBackup $candidate $manifestPath);links=$snapshot.links;cli=$snapshot.cli;cliKind=$snapshot.cliKind;task=$task;taskKnown=$true}
                $outcome=Invoke-PocketInstallTransaction $snapshot $target $journalPath $manifestPath $links $launcher -TaskManaged -Optional
                if (-not $outcome.succeeded) { throw $outcome.failure }
            } catch {
                if ($_.Exception.Data['PocketCoreFailure'] -or $_.Exception.Data['PocketStage'] -in @('installation_publish','runtime_stop','runtime_verify')) { throw }
                $candidate=Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $candidate.integration.startup=Get-PocketOptionalFailure $_ 'startup_register' 'startup_integration_failed' 'Set-PocketTaskXml'
                Write-PocketInstallEvent ($candidate.integration.startup+@{recovery='retry_startup'})
                if ([IO.File]::Exists($journalPath)) { $plan.recoveryPending=$true; return Complete-PocketWindowsInstall $plan $candidate $lifecycle }
                Save-PocketIntegrationRecord $candidate $manifestPath $links $launcher $journalPath
            }
        }
        return Complete-PocketWindowsInstall $plan $candidate $lifecycle
    } finally { if($owns){$mutex.ReleaseMutex()}; if($mutex){$mutex.Dispose()} }
}
if ($MyInvocation.InvocationName -ne '.') {
    # A signed local installation may introduce the first updater key, but only
    # through an explicit installer/operator anchor. Feed data never selects it.
    # Live installations use the same queued Rust checkpoint/native consumer as
    # the supervisor. Setup does not force the full-process shutdown path.
    if($UpdateOfferPath){
        $ErrorActionPreference='Stop'
        if(-not $Apply -or $Uninstall -or $Rollback -or $Initialize -or $NativeUpdateMode -or $RepairStep){throw 'Signed local update requires an existing installation and -Apply'}
        if(-not $InstallRoot){$InstallRoot=Join-Path (Get-PocketLocalAppData) 'CodexPocket'}
        $InstallRoot=Get-PocketDirectoryPath $InstallRoot
        $record=Read-PocketRepairJson (Join-Path $InstallRoot 'desktop-install.json')
        if($StateDirectory -and $StateDirectory -ne $record.stateDirectory){throw 'Existing update state differs'}
        $StateDirectory=$record.stateDirectory
        if(-not $SourceDirectory){$SourceDirectory=$PSScriptRoot}
        Test-PocketWindowsDirectory $SourceDirectory | Out-Null
        # This entry point must be delivered by a locally authorized installer.
        # Keep its trusted verifier separate from an arbitrary downloaded source:
        # a payload must never execute its own verifier before signature checks.
        Test-PocketWindowsDirectory $PSScriptRoot | Out-Null
        $coordinator=Join-Path $PSScriptRoot 'pocket-upgrade.exe'
        $localArgs=@('--local-install','--install-root',('"'+$InstallRoot+'"'),'--state',('"'+$StateDirectory+'"'),'--source',('"'+$SourceDirectory+'"'),'--offer',('"'+$UpdateOfferPath+'"'))
        if($TrustedUpdatePublicKey){$localArgs+=@('--trusted-key',$TrustedUpdatePublicKey)}
        $updateStart=[Diagnostics.ProcessStartInfo]::new()
        $updateStart.FileName=$coordinator
        $updateStart.Arguments=$localArgs -join ' '
        $updateStart.UseShellExecute=$false
        $updateStart.CreateNoWindow=$true
        $updateProcess=[Diagnostics.Process]::Start($updateStart)
        $updateProcess.WaitForExit()
        if($updateProcess.ExitCode -ne 0){throw 'signed_local_update_rejected: inspect authenticated state; no forced native restart was performed'}
        $updateStatus=Read-PocketRepairJson (Join-Path $StateDirectory 'desktop\updates\status.json')
        if($updateStatus.phase -in @('failed','rolled_back')){throw ('signed_local_update_'+$updateStatus.phase+': '+$updateStatus.failure)}
        Write-Output '已验证本地签名并排队更新；后台在任务空闲且身份与屏障均可验证时切换。旧版缺少屏障时会保留原生进程。'
        exit 0
    }
    if($NativeUpdateMode){
        $ErrorActionPreference='Stop'
        if(@($installerArguments.Keys|Where-Object {$_ -notin @('NativeUpdateMode','InstallRoot','StateDirectory')}).Count){throw 'Invalid native consumer arguments'}
        $InstallRoot=Get-PocketDirectoryPath $InstallRoot;$StateDirectory=Get-PocketDirectoryPath $StateDirectory
        $record=Read-PocketRepairJson (Join-Path $InstallRoot 'desktop-install.json')
        if($record.installRoot -ne $InstallRoot -or $record.stateDirectory -ne $StateDirectory){throw 'Native consumer installation changed'}
        if($NativeUpdateMode -eq 'Inventory'){Get-PocketNativeInventory $InstallRoot $StateDirectory | ConvertTo-Json -Depth 16 -Compress}
        else {
            if((Get-PocketFileHash (Join-Path $InstallRoot 'pocket-launcher.exe')) -ne $record.launcherHash){throw 'Launcher integrity failed'}
            $nativeLauncher=Get-PocketNativeUpdateLauncher $InstallRoot $PSScriptRoot
            Start-PocketInstalledDesktop $InstallRoot $nativeLauncher
            '{"launched":true}'
        }
        exit 0
    }
    if($installerArguments.ContainsKey('RepairStep') -or $installerArguments.ContainsKey('OperationId') -or $installerArguments.ContainsKey('ExpectedGeneration') -or $installerArguments.ContainsKey('CheckRepair')){
        $allowed=@('RepairStep','OperationId','ExpectedGeneration','CheckRepair')
        if(@($installerArguments.Keys|Where-Object{$_ -notin $allowed}).Count -gt 0){
            $result=ConvertTo-PocketPublicRepairResult (New-PocketRepairResult $OperationId $RepairStep $ExpectedGeneration 'failed' 'invalid_params')
        }else{$result=Invoke-PocketIntegrationRepair -RepairStep $RepairStep -OperationId $OperationId -ExpectedGeneration $ExpectedGeneration -CheckRepair:$CheckRepair}
        ConvertTo-PocketPublicRepairResult $result | ConvertTo-Json -Depth 10 -Compress
        exit $result.exitCode
    }
    if (-not $SourceDirectory) { $SourceDirectory=if(Test-Path -LiteralPath (Join-Path $PSScriptRoot 'windows-manifest.json')){$PSScriptRoot}else{Join-Path $PSScriptRoot '..\dist\windows'} }
    $logPath=$null
    try {
        if ($Apply) { $logPath=Start-PocketInstallDiagnostics }
        $result=Invoke-PocketWindowsInstall -SourceDirectory $SourceDirectory -StateDirectory $StateDirectory -ExistingStateDirectory $ExistingStateDirectory -Apply:$Apply -Uninstall:$Uninstall -Rollback:$Rollback -Initialize:$Initialize -UiStartup $UiStartup
        if((Get-PocketProperty $result 'state' '') -eq 'update_deferred') {
            Write-PocketInstallEvent @{stage='runtime_idle';call='install';state='deferred';reason=$result.deferredReason;nativeTasksPreserved=$true;processesStopped=0}
            Write-Output $result.message
            Write-Output ('更新已延后；安装版本保持原状。诊断：'+$logPath)
            exit 4
        }
        if ($Apply -and -not ($Uninstall -or $Rollback) -and (Get-PocketProperty $result 'runtimeVerification' 'pending') -ne 'verified') {
            throw 'runtime_recovery_required: installation retained but background was not verified.'
        }
        $state=Get-PocketProperty $result 'state' $(if($Apply){'completed'}else{'planned'})
        Write-PocketInstallEvent @{stage='complete';call='install';state=$state;runtimeVerification=(Get-PocketProperty $result 'runtimeVerification' 'pending')}
        $result
        foreach($warning in @(Get-PocketProperty $result 'discoveryWarnings' @())) {
            Write-Output ('后台发现警告：'+$warning.source+' / '+$warning.code+'；必需组件已独立核验。')
        }
        if ($state -eq 'installed_incomplete') {
            Write-Output ('核心文件与后台已验证，可选集成待补全。重新运行本安装包重试未完成步骤。诊断：'+$logPath)
            foreach($pending in $result.pendingIntegration) { Write-Output ('待补全：'+$pending.step+'；阶段：'+$pending.details.stage+'；代码：'+$pending.details.code+'；调用：'+$pending.details.call+'；错误：'+$pending.details.hresult) }
            exit 2
        }
        if ($logPath) { Write-Output ('安装操作已完成。后台核验：'+(Get-PocketProperty $result 'runtimeVerification' 'pending')+'。诊断：'+$logPath) }
    } catch {
        $failure=$_; $stage=$_.Exception.Data['PocketStage'];$call=$_.Exception.Data['PocketCall'];$hr=$_.Exception.Data['PocketHResult']
        if (-not $stage) { $stage='preflight_or_state';$call='Invoke-PocketWindowsInstall';$hr='0x'+$_.Exception.HResult.ToString('X8') }
        if ($env:POCKET_SETUP_FAILURE) { try { [IO.File]::WriteAllText($env:POCKET_SETUP_FAILURE,("failed`n"+$stage+' / '+$call+' / '+$hr+': '+$failure.Exception.Message+"`n"+$logPath),[Text.UTF8Encoding]::new($false)) } catch {} }
        $osCode=$_.Exception.Data['PocketOSCode']
        Write-PocketInstallEvent @{stage=$stage;call=$call;state='failed';hresult=$hr;osCode=$osCode;recovery='inspect_journal_then_retry'}
        Write-Output ('安装未完成。阶段：'+$stage+'；调用：'+$call+'；错误：'+$hr+'；系统代码：'+$osCode+'；诊断：'+$logPath)
        exit 1
    }
}
