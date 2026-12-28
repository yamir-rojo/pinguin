#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1,65535)]
    [int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe')
)

$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $ServerPath).Path
if (!('PinguinTests.WireClient' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'tests/WireClient.cs')
}
if (!$PSBoundParameters.ContainsKey('Port')) {
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    try {
        $probe.Start()
        $Port = $probe.LocalEndpoint.Port
    } finally { $probe.Stop() }
}

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-storage-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$first = $null
$second = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Connect-StorageObserver([Guid]$Identity) {
    $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, 778).GetAwaiter().GetResult()
    try {
        [void]$client.LoginAsync('PingStorageB', $Identity).GetAwaiter().GetResult()
        return $client
    } catch {
        $client.Dispose()
        throw
    }
}

function Use-StorageBlock($Client, [string]$Position, [byte]$Sequence) {
    $request = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,$Sequence))
    Write-SurvivalPacket $Client 66 $request
}

function Assert-StorageContent($Client, [int]$Planks, [string]$Step) {
    [byte[]]$data = Read-SurvivalPacket $Client 19 $Step
    [int]$offset = 0
    $window = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $slots = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    if ($window -ne 1 -or $revision -lt 0 -or $slots -ne 63) { throw "Invalid storage menu for $Step" }
    for ($i=0; $i -lt $slots; $i++) {
        $stack = Read-Stack $data ([ref]$offset)
        if ($i -ge 27) { continue }
        $count = if ($i -eq 0) { $Planks } else { 0 }
        if ($stack.Count -ne $count -or ($count -ne 0 -and $stack.Item -ne 75)) {
            throw "Unexpected barrel slot $i for $Step. Expected $count planks, got item $($stack.Item), count $($stack.Count)."
        }
    }
    $carried = Read-Stack $data ([ref]$offset)
    if ($carried.Count -ne 0 -or $offset -ne $data.Length) { throw "Invalid carried slot for $Step" }
    return $revision
}

function Open-StorageBarrel($Client, [string]$Position, [byte]$Sequence, [int]$Planks) {
    Use-StorageBlock $Client $Position $Sequence
    [byte[]]$screen = Read-SurvivalPacket $Client 61 'open placed barrel'
    if ($screen.Length -lt 3 -or $screen[0] -ne 1 -or $screen[1] -ne 2 -or $screen[2] -ne 8) {
        throw 'Expected a titled 27-slot barrel window'
    }
    return (Assert-StorageContent $Client $Planks 'opened placed barrel')
}

function Shift-StorageStack($Client, [int]$Revision, [byte]$Slot) {
    $request = [byte[]](@(1) + [PinguinTests.WireClient]::VarInt($Revision) + @(0,$Slot,0,1,0,0))
    Write-SurvivalPacket $Client 18 $request
}

function Mine-StorageBarrel($Client, [string]$Position, [byte]$StartSequence, [byte]$FinishSequence) {
    $bytes = [Convert]::FromHexString($Position)
    Write-SurvivalPacket $Client 41 ([byte[]](@(0) + $bytes + @(1,$StartSequence)))
    Start-Sleep -Milliseconds 1150
    Write-SurvivalPacket $Client 41 ([byte[]](@(2) + $bytes + @(1,$FinishSequence)))
}

function Assert-StorageAck($Client, [int]$Sequence) {
    for ($i=0; $i -lt 32; $i++) {
        [byte[]]$data = Read-SurvivalPacket $Client 5 'barrel mining acknowledgement'
        [int]$offset = 0
        $actual = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
        if ($offset -ne $data.Length) { throw 'Trailing bytes in mining acknowledgement' }
        if ($actual -eq $Sequence) { return }
    }
    throw "Missing acknowledgement for sequence $Sequence"
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival'
    ))
    $firstIdentity = [Guid]::NewGuid()
    $secondIdentity = [Guid]::NewGuid()
    $firstGround = '0000004000000042'
    $secondGround = '0000008000000042'
    $firstBarrel = '0000004000000043'
    $secondBarrel = '0000008000000043'
    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingStorageA' $firstIdentity
    $second = Connect-StorageObserver $secondIdentity
    Assert-Bag $first 0 0 'initial 779 inventory'
    Assert-Bag $second 0 0 'initial 778 inventory'

    $server.Process.StandardInput.WriteLine('give PingStorageA barrel 2')
    Assert-Bag $first 1532 2 'granted two barrels'
    Use-StorageBlock $first $firstGround 91
    Assert-Block $first $firstBarrel 24929 'first placed barrel'
    Assert-Block $second $firstBarrel 24929 'observer sees first barrel'
    Assert-Bag $first 1532 1 'first placement consumed one barrel'
    Use-StorageBlock $first $secondGround 92
    Assert-Block $first $secondBarrel 24929 'second placed barrel'
    Assert-Block $second $secondBarrel 24929 'observer sees second barrel'
    Assert-Bag $first 0 0 'second placement consumed one barrel'
    'PASS: two distinct survival barrel placements are visible to both clients'

    $server.Process.StandardInput.WriteLine('give PingStorageA planks 4')
    Assert-Bag $first 75 4 'four planks to store'
    $firstRevision = Open-StorageBarrel $first $firstBarrel 93 0
    [void](Open-StorageBarrel $second $firstBarrel 94 0)
    Shift-StorageStack $first $firstRevision 54
    [void](Assert-StorageContent $first 4 'actor sees deposited planks')
    [void](Assert-StorageContent $second 4 'observer sees deposited planks')
    Write-SurvivalPacket $second 19 ([byte[]](1))
    Assert-Bag $second 0 0 'observer keeps independent inventory'
    [void](Open-StorageBarrel $second $secondBarrel 95 0)
    'PASS: one shared barrel synchronizes while the other stays empty'

    Stop-SurvivalServer $server
    $server = $null
    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing saved storage world' }
    $pending.Clear()

    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingStorageA' $firstIdentity
    $second = Connect-StorageObserver $secondIdentity
    Assert-Bag $first 0 0 'stored planks remained out of player inventory'
    Assert-Bag $second 0 0 'observer remains empty after restart'
    [void](Open-StorageBarrel $first $firstBarrel 96 4)
    [void](Open-StorageBarrel $second $secondBarrel 97 0)
    Write-SurvivalPacket $first 19 ([byte[]](1))
    Write-SurvivalPacket $second 19 ([byte[]](1))
    Assert-Bag $first 0 0 'actor closes persisted barrel'
    Assert-Bag $second 0 0 'observer closes separate barrel'
    'PASS: both barrels and their separate contents survive restart'

    Mine-StorageBarrel $first $firstBarrel 98 99
    Assert-Block $first $firstBarrel 24929 'full barrel mining correction'
    Assert-StorageAck $first 99
    [void](Open-StorageBarrel $first $firstBarrel 100 4)
    $secondRevision = Open-StorageBarrel $second $firstBarrel 101 4
    Shift-StorageStack $second $secondRevision 0
    [void](Assert-StorageContent $second 0 'observer retrieves the stack')
    [void](Assert-StorageContent $first 0 'actor sees empty barrel')
    Write-SurvivalPacket $first 19 ([byte[]](1))
    Write-SurvivalPacket $second 19 ([byte[]](1))
    Assert-Bag $first 0 0 'actor received no duplicate planks'
    Assert-Bag $second 75 4 'observer retained exactly four planks' -Slot 44
    'PASS: full barrel mining is rejected and withdrawal is synchronized without duplicating items'

    Mine-StorageBarrel $first $firstBarrel 102 103
    Assert-Block $first $firstBarrel 0 'empty barrel mined'
    Assert-Block $second $firstBarrel 0 'observer sees removed barrel'
    Assert-StorageAck $first 103
    Assert-Bag $first 1532 1 'one barrel recovered from the empty block'
    [void](Open-StorageBarrel $second $secondBarrel 104 0)
    'PASS: mining the empty barrel recovers one item and leaves the second barrel intact'

    Stop-SurvivalServer $server
    $server = $null
} catch {
    if ($server) {
        if (!$server.Process.HasExited) {
            $server.Process.Kill()
            $server.Process.WaitForExit()
        }
        $errorLog = $server.Errors.GetAwaiter().GetResult()
        if ($errorLog) { Write-Warning $errorLog.TrimEnd() }
        Write-Verbose $server.Output.GetAwaiter().GetResult().TrimEnd()
    }
    throw
} finally {
    if ($first) { $first.Dispose() }
    if ($second) { $second.Dispose() }
    if ($server) { $server.Process.Dispose() }
    foreach ($path in $settings,$world) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
    }
    $config.Delete()
    $work.Delete()
}
