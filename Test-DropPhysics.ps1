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
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    try {
        $probe.Start()
        $Port = $probe.LocalEndpoint.Port
    } finally { $probe.Stop() }
}

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-drop-physics-')
$settings = Join-Path $work.CreateSubdirectory('config').FullName 'server.conf'
$pending = @{}
$server = $null
$client = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Place-PhysicsBlock([string]$Support, [byte]$Sequence) {
    Write-SurvivalPacket $client 66 ([byte[]](@(0) + [Convert]::FromHexString($Support) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,$Sequence)))
}

function Read-PhysicsDrop([double]$Y, [string]$Step) {
    for ($n=0; $n -lt 24; $n++) {
        [byte[]]$data = Read-SurvivalPacket $client 1 $Step
        $offset = 0
        $entity = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
        $offset += 16
        $type = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
        if ($type -ne 74) { continue }
        $x = [BitConverter]::Int64BitsToDouble([Convert]::ToInt64([Convert]::ToHexString([byte[]]$data[$offset..($offset+7)]),16))
        $yActual = [BitConverter]::Int64BitsToDouble([Convert]::ToInt64([Convert]::ToHexString([byte[]]$data[($offset+8)..($offset+15)]),16))
        $z = [BitConverter]::Int64BitsToDouble([Convert]::ToInt64([Convert]::ToHexString([byte[]]$data[($offset+16)..($offset+23)]),16))
        if ($x -ne 2.5 -or $z -ne 0.5 -or [Math]::Abs($yActual - $Y) -gt 0.00001) {
            throw "Wrong drop position during $Step. Got ($x, $yActual, $z), expected (2.5, $Y, 0.5)"
        }
        return $entity
    }
    throw "Missing item spawn during $Step"
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival', 'daylight_cycle=false'
    ))
    $identity = [Guid]::NewGuid()
    $ground = '0000008000000042'
    $support = '0000008000000043'
    $torch = '0000008000000044'
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingDrop' $identity
    Assert-Bag $client 0 0 'initial inventory'

    $server.Process.StandardInput.WriteLine('give PingDrop dirt 1')
    Assert-Bag $client 67 1 'give dirt'
    Place-PhysicsBlock $ground 90
    Assert-Block $client $support 10 'place support'
    Assert-Bag $client 0 0 'consume dirt'

    $server.Process.StandardInput.WriteLine('give PingDrop torch 1')
    Assert-Bag $client 407 1 'give torch'
    Place-PhysicsBlock $support 91
    Assert-Block $client $torch 4926 'place torch'
    Assert-Bag $client 0 0 'consume torch'

    $server.Process.StandardInput.WriteLine('teleport PingDrop 2 69 0')
    [void](Read-SurvivalPacket $client 74 'teleport above torch')
    $server.Process.StandardInput.WriteLine('give PingDrop planks 4')
    Assert-Bag $client 75 4 'give planks'
    Write-SurvivalPacket $client 41 ([byte[]](@(3) + [byte[]]::new(8) + @(0,92)))
    Assert-Bag $client 0 0 'drop all planks'
    $entity = Read-PhysicsDrop 68.1 'passing through torch and resting on dirt'
    'PASS: thrown stack passes through a torch and rests on the first solid block below it'

    $server.Process.StandardInput.WriteLine('teleport PingDrop 0 67 0')
    [void](Read-SurvivalPacket $client 74 'teleport clear of the platform')
    Write-SurvivalPacket $client 41 ([byte[]](@(0) + [Convert]::FromHexString($support) + @(1,93)))
    Start-Sleep -Milliseconds 550
    Write-SurvivalPacket $client 41 ([byte[]](@(2) + [Convert]::FromHexString($support) + @(1,94)))
    Assert-Block $client $support 0 'break drop support'
    [void](Read-SurvivalPacket $client 19 'recover support')
    if ((Read-PhysicsDrop 67.1 'resettling after removing support') -ne $entity) {
        throw 'Resettling changed the dropped stack entity ID'
    }
    'PASS: removing support resettles the same dropped stack on the ground'

    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
    $pending.Clear()
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingDrop' $identity
    [void](Read-SurvivalPacket $client 19 'inventory after restart')
    [void](Read-PhysicsDrop 67.1 'restored stack position')
    $server.Process.StandardInput.WriteLine('teleport PingDrop 2 67 0')
    [void](Read-SurvivalPacket $client 74 'teleport to collect restored stack')

    [byte[]]$data = Read-SurvivalPacket $client 19 'pick up restored stack'
    $offset = 0
    $window = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    [void][PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $count = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    if ($window -ne 0 -or $count -ne 46) { throw 'Expected player inventory' }
    $planks = 0
    for ($slot=0; $slot -lt $count; $slot++) {
        $stack = Read-Stack $data ([ref]$offset)
        if ($stack.Item -eq 75) { $planks += $stack.Count }
    }
    if ($planks -ne 4) { throw "Expected to recover four planks after restart, got $planks" }
    'PASS: restart restores the settled position and all four planks are collectible'

    $client.Dispose()
    $client = $null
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
    if ($client) { $client.Dispose() }
    if ($server) { $server.Process.Dispose() }
    $temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path.TrimEnd('\','/')
    if ($work.Parent.FullName.TrimEnd('\','/') -eq $temp -and $work.Name.StartsWith('pinguin-drop-physics-')) {
        $work.Delete($true)
    }
}
