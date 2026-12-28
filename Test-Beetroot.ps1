#Requires -Version 7.2
[CmdletBinding()]
param([string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe'))

$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $ServerPath).Path
if (!('PinguinTests.WireClient' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'tests/WireClient.cs')
}
$probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
try {
    $probe.Start()
    $Port = $probe.LocalEndpoint.Port
} finally { $probe.Stop() }

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-beetroot-')
$settings = Join-Path $work.CreateSubdirectory('config').FullName 'server.conf'
$pending = @{}
$server = $null
$client = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Use-BeetrootPlot([string]$Position, [int]$Sequence) {
    $request = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0) +
        [PinguinTests.WireClient]::VarInt($Sequence))
    Write-SurvivalPacket $client 66 $request
}

function Harvest-Beetroot([int]$Sequence, [string]$Step) {
    $request = [byte[]](@(0) + [Convert]::FromHexString($crop) + @(1) +
        [PinguinTests.WireClient]::VarInt($Sequence))
    Write-SurvivalPacket $client 41 $request
    Assert-Block $client $crop 0 $Step
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival', 'daylight_cycle=false'
    ))
    $identity = [Guid]::NewGuid()
    $soil = '0000004000000042'
    $crop = '0000004000000043'
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingBeetroot' $identity
    Assert-Bag $client 0 0 'initial empty bag'
    $server.Process.StandardInput.WriteLine('give PingBeetroot wooden_hoe 1')
    Assert-Bag $client 1052 1 'wooden hoe granted'
    Use-BeetrootPlot $soil 60
    Assert-Block $client $soil 6875 'tilled soil'
    Assert-Bag $client 1052 1 'hoe survives tilling'
    $server.Process.StandardInput.WriteLine('clear PingBeetroot')
    Assert-Bag $client 0 0 'clear removes the hoe'

    $server.Process.StandardInput.WriteLine('give PingBeetroot beetroot_seeds 1')
    Assert-Bag $client 1464 1 'seed granted'
    Use-BeetrootPlot $soil 61
    Assert-Block $client $crop 17617 'planted at age zero'
    Assert-Bag $client 0 0 'seed consumed'
    Harvest-Beetroot 62 'immature crop removed'
    Assert-Bag $client 1464 1 'immature crop returns one seed'
    Use-BeetrootPlot $soil 63
    Assert-Block $client $crop 17617 'seed replanted'
    Assert-Bag $client 0 0 'seed consumed again'

    $server.Process.StandardInput.WriteLine('give PingBeetroot bone_meal 3')
    Assert-Bag $client 1239 3 'three units of fertilizer granted'
    for ($age=1; $age -le 3; $age++) {
        Use-BeetrootPlot $crop (63+$age)
        Assert-Block $client $crop (17617+$age) "beetroot grows to age $age"
        $item = if ($age -lt 3) { 1239 } else { 0 }
        Assert-Bag $client $item (3-$age) 'exactly one unit of fertilizer consumed'
    }
    'PASS: beetroot seeds, immature yield and all four block states'

    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
    $pending.Clear()
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingBeetroot' $identity
    Assert-Bag $client 0 0 'inventory restored after restart'
    Harvest-Beetroot 70 'mature crop removed after restart'
    [byte[]]$packet = Read-SurvivalPacket $client 19 'mature harvest inventory'
    [int]$offset = 0
    $menu = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $slots = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    if ($menu -ne 0 -or $revision -lt 0 -or $slots -ne 46) { throw 'Invalid inventory header' }
    $counts = @{1463 = 0; 1464 = 0}
    for ($slot=0; $slot -lt $slots; $slot++) {
        $stack = Read-Stack $packet ([ref]$offset)
        if ($stack.Count -eq 0) { continue }
        $item = [int]$stack.Item
        if (!$counts.ContainsKey($item)) { throw "Unexpected reward item $item" }
        $counts[$item] += $stack.Count
    }
    $cursor = Read-Stack $packet ([ref]$offset)
    if ($counts[1463] -ne 1 -or $counts[1464] -ne 2 -or $cursor.Count -ne 0 -or $offset -ne $packet.Length) {
        throw 'Mature harvest should yield exactly one root and two seeds'
    }
    'PASS: mature beetroot persists across restart and yields a root and two seeds'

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
    if ($work.Parent.FullName.TrimEnd('\','/') -eq $temp -and $work.Name.StartsWith('pinguin-beetroot-')) {
        $work.Delete($true)
    }
}
