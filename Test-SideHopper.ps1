#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1,65535)][int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe')
)

$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $ServerPath).Path
if (!('PinguinTests.WireClient' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'tests/WireClient.cs')
}
if (!$PSBoundParameters.ContainsKey('Port')) {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    try {
        $listener.Start()
        $Port = $listener.LocalEndpoint.Port
    } finally { $listener.Stop() }
}

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Get-BlockPosition([long]$X, [long]$Y, [long]$Z) {
    $packed = ($X -shl 38) -bor ($Z -shl 12) -bor $Y
    return '{0:X16}' -f $packed
}

function Use-SideBlock($Client, [string]$Position, [byte]$Face = 1) {
    $script:sequence++
    # Relative cursor at the middle of the selected face.
    $hit = switch ($Face) {
        1 { '3F0000003F8000003F000000' }
        2 { '3F0000003F00000000000000' }
        3 { '3F0000003F0000003F800000' }
        4 { '000000003F0000003F000000' }
        5 { '3F8000003F0000003F000000' }
    }
    $request = [byte[]](@(0) + [Convert]::FromHexString($Position) + @($Face) +
        [Convert]::FromHexString($hit) + @(0,0,$script:sequence))
    Write-SurvivalPacket $Client 66 $request
}

function Place-SideBlock(
    [string]$Key, [int]$Item, [int]$State, [string]$Against, [string]$Position, [byte]$Face = 1
) {
    $server.Process.StandardInput.WriteLine("give PingSideA $Key 1")
    Assert-Bag $first $Item 1 "given $Key"
    Use-SideBlock $first $Against $Face
    Assert-Block $first $Position $State "779 placed $Key with face $Face"
    Assert-Block $second $Position $State "778 saw $Key with face $Face"
    Assert-Bag $first 0 0 "$Key consumed"
}

function Read-SideMenu($Client, [int]$Capacity, [string]$Step) {
    [byte[]]$data = Read-SurvivalPacket $Client 19 $Step
    [int]$offset = 0
    $window = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $slots = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    if ($window -ne 1 -or $revision -lt 0 -or $slots -ne $Capacity + 36) {
        throw "Invalid contents for $Step"
    }
    $stored = 0
    $bag = 0
    for ($i=0; $i -lt $slots; $i++) {
        $stack = Read-Stack $data ([ref]$offset)
        if ($stack.Count -gt 0 -and $stack.Item -ne 75) { throw "Unexpected item in $Step" }
        if ($i -lt $Capacity) { $stored += $stack.Count } else { $bag += $stack.Count }
    }
    $carried = Read-Stack $data ([ref]$offset)
    if ($carried.Count -ne 0 -or $offset -ne $data.Length) { throw "Invalid cursor or payload in $Step" }
    return [pscustomobject]@{ Revision = $revision; Stored = $stored; Bag = $bag }
}

function Open-SideMenu($Client, [string]$Position, [int]$Type, [int]$Capacity) {
    Use-SideBlock $Client $Position
    [byte[]]$screen = Read-SurvivalPacket $Client 61 'open side-hopper fixture'
    if ($screen.Length -lt 3 -or $screen[0] -ne 1 -or $screen[1] -ne $Type) {
        throw "Expected window 1 with menu type $Type"
    }
    return (Read-SideMenu $Client $Capacity 'opened fixture contents')
}

function Send-SidePlanks([string]$Source, [int]$Expected) {
    $server.Process.StandardInput.WriteLine('give PingSideA planks 2')
    Assert-Bag $first 75 2 'stack to automate'
    $sender = Open-SideMenu $first $Source 2 27
    if ($sender.Stored -ne 0 -or $sender.Bag -ne 2) { throw 'Source or player inventory was unexpected' }
    $request = [byte[]](@(1) + [PinguinTests.WireClient]::VarInt($sender.Revision) + @(0,54,0,1,0,0))
    Write-SurvivalPacket $first 18 $request
    for ($i=0; $i -lt 2; $i++) {
        $receiver = Read-SideMenu $second 27 'sideways delivery'
        if ($receiver.Bag -ne 0 -or $receiver.Stored -ne $Expected - 1 + $i) {
            throw "Wrong delivery quantity. Stored $($receiver.Stored); total expected $Expected."
        }
    }

    # Read the updates for the insertion and both pulls before closing the menu.
    foreach ($count in 2,1,0) {
        $sender = Read-SideMenu $first 27 'source after transfer'
        if ($sender.Stored -ne $count -or $sender.Bag -ne 0) { throw 'Source failed to drain' }
    }
    Write-SurvivalPacket $first 19 ([byte[]](1))
    Assert-Bag $first 0 0 'source inventory after closing'
}

function Connect-SideObserver([guid]$Identity) {
    $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, 778).GetAwaiter().GetResult()
    try {
        [void]$client.LoginAsync('PingSideB', $Identity).GetAwaiter().GetResult()
        return $client
    } catch {
        $client.Dispose()
        throw
    }
}

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-side-hopper-')
$config = $work.CreateSubdirectory('config')
$pending = @{}
$server = $null
$first = $null
$second = $null
$sequence = 80

try {
    [IO.File]::WriteAllLines((Join-Path $config.FullName 'server.conf'), [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival'
    ))
    $firstIdentity = [Guid]::NewGuid()
    $secondIdentity = [Guid]::NewGuid()
    $center = Get-BlockPosition 1 67 1
    $lanes = @(
        @{ X = 1; Z = 0; Face = 2; State = 13495 }
        @{ X = 1; Z = 2; Face = 3; State = 13494 }
        @{ X = 0; Z = 1; Face = 4; State = 13497 }
        @{ X = 2; Z = 1; Face = 5; State = 13496 }
    )
    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingSideA' $firstIdentity
    $second = Connect-SideObserver $secondIdentity
    Assert-Bag $first 0 0 'initial 779 inventory'
    Assert-Bag $second 0 0 'initial 778 inventory'
    Place-SideBlock 'barrel' 1532 24929 (Get-BlockPosition 1 66 1) $center
    foreach ($lane in $lanes) {
        $lane.Hopper = Get-BlockPosition $lane.X 67 $lane.Z
        $lane.Source = Get-BlockPosition $lane.X 68 $lane.Z
        Place-SideBlock 'hopper' 857 $lane.State $center $lane.Hopper $lane.Face
        Place-SideBlock 'barrel' 1532 24929 $lane.Hopper $lane.Source
        $hopper = Open-SideMenu $second $lane.Hopper 17 5
        if ($hopper.Stored -ne 0 -or $hopper.Bag -ne 0) { throw 'New hopper was not empty' }
        Write-SurvivalPacket $second 19 ([byte[]](1))
        Assert-Bag $second 0 0 'closed five-slot hopper'
    }

    $barrel = Open-SideMenu $second $center 2 27
    if ($barrel.Stored -ne 0 -or $barrel.Bag -ne 0) { throw 'Destination was not empty' }
    $expected = 0
    foreach ($lane in $lanes) {
        $expected += 2
        Send-SidePlanks $lane.Source $expected
    }
    'PASS: 779 and 778 saw all four states and each lateral hopper delivered two planks'

    Stop-SurvivalServer $server
    $server = $null
    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
    $pending.Clear()

    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingSideA' $firstIdentity
    $second = Connect-SideObserver $secondIdentity
    Assert-Bag $first 0 0 'restored 779 inventory'
    Assert-Bag $second 0 0 'restored 778 inventory'
    $barrel = Open-SideMenu $second $center 2 27
    if ($barrel.Stored -ne 8 -or $barrel.Bag -ne 0) { throw 'Destination lost or duplicated a stack after restart' }
    foreach ($lane in $lanes) {
        $expected += 2
        Send-SidePlanks $lane.Source $expected
    }
    'PASS: restart retained exactly eight planks and all four hoppers kept their directions'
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
    $temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path.TrimEnd('\','/')
    if ($work.Parent.FullName.TrimEnd('\','/') -eq $temp -and $work.Name.StartsWith('pinguin-side-hopper-')) {
        $work.Delete($true)
    }
}
