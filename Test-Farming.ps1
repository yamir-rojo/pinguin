#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1,65535)]
    [int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe'),
    [ValidateSet('wooden_hoe','stone_hoe','iron_hoe')][string]$Hoe = 'wooden_hoe'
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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-farming-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$client = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Use-FarmBlock($Client, [string]$Position, [int]$Sequence) {
    $request = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0) +
        [PinguinTests.WireClient]::VarInt($Sequence))
    Write-SurvivalPacket $Client 66 $request
}

function Read-FarmInventory($Client, [string]$Step) {
    [byte[]]$packet = Read-SurvivalPacket $Client 19 $Step
    [int]$offset = 0
    $menu = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $size = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    if ($menu -ne 0 -or $revision -lt 0 -or $size -ne 46) {
        throw "Invalid farming inventory header for $Step"
    }
    $slots = @(for ($i=0; $i -lt $size; $i++) { Read-Stack $packet ([ref]$offset) })
    $cursor = Read-Stack $packet ([ref]$offset)
    if ($cursor.Count -ne 0 -or $offset -ne $packet.Length) {
        throw "Unexpected farming cursor or trailing inventory data for $Step"
    }
    return ,$slots
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'gamemode=survival', 'daylight_cycle=false'
    ))
    $identity = [Guid]::NewGuid()
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingFarm' $identity
    Assert-Bag $client 0 0 'initial survival inventory'
    if ([Convert]::ToHexString($client.SpawnPosition[8..15]) -ne '4050C00000000000') {
        throw 'The test farm did not spawn at Y=67'
    }

    $soil = '0000004000000042' # (1, 66, 0)
    $crop = '0000004000000043' # (1, 67, 0)
    $hoeId = @{wooden_hoe=1052;stone_hoe=1062;iron_hoe=1072}[$Hoe]
    $server.Process.StandardInput.WriteLine("give PingFarm $Hoe 1")
    Assert-Bag $client $hoeId 1 'hoe granted'
    Use-FarmBlock $client $soil 50
    Assert-Block $client $soil 6875 'grass tilled into dry farmland'
    $bag = Read-FarmInventory $client 'hoe wear after tilling'
    if ($bag[36].Item -ne $hoeId -or $bag[36].Count -ne 1 -or $bag[36].Damage -ne 1) {
        throw 'Tilling did not apply one point of wear to the equipped hoe'
    }
    'PASS: a top-face hoe click tills grass and consumes one durability'

    $server.Process.StandardInput.WriteLine('clear PingFarm')
    Assert-Bag $client 0 0 'inventory cleared'
    $server.Process.StandardInput.WriteLine('give PingFarm seeds 1')
    Assert-Bag $client 1088 1 'one wheat seed granted'
    Use-FarmBlock $client $soil 51
    Assert-Block $client $crop 6867 'wheat planted at age zero'
    Assert-Bag $client 0 0 'planting consumes one seed'

    $server.Process.StandardInput.WriteLine('give PingFarm bone_meal 7')
    Assert-Bag $client 1239 7 'seven bone meal granted'
    for ($age=1; $age -le 7; $age++) {
        Use-FarmBlock $client $crop (51 + $age)
        Assert-Block $client $crop (6867 + $age) "wheat grew to age $age"
        $item = if ($age -lt 7) { 1239 } else { 0 }
        Assert-Bag $client $item (7 - $age) "one bone meal consumed at age $age"
    }
    'PASS: planting consumes one seed and each bone meal use advances exactly one age to maturity'

    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing saved world before farming restart' }

    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingFarm' $identity
    Assert-Bag $client 0 0 'consumed seeds and bone meal stayed consumed after restart'
    # Starting the break on mature wheat should harvest without a finishing packet.
    $harvest = [byte[]](@(0) + [Convert]::FromHexString($crop) + @(1,80))
    Write-SurvivalPacket $client 41 $harvest
    Assert-Block $client $crop 0 'mature wheat harvested immediately after restart'
    $bag = Read-FarmInventory $client 'harvest rewards'
    $wheat = 0
    $seeds = 0
    foreach ($stack in $bag) {
        if ($stack.Item -eq 1089) { $wheat += $stack.Count }
        elseif ($stack.Item -eq 1088) { $seeds += $stack.Count }
        elseif ($stack.Count -ne 0) { throw "Unexpected harvest item $($stack.Item)" }
    }
    if ($wheat -ne 1 -or $seeds -ne 2) {
        throw "Expected one wheat and two seeds after harvest. Got $wheat wheat and $seeds seeds."
    }
    'PASS: mature crop survives restart and yields one wheat and two seeds on immediate harvest'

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
    foreach ($path in $settings,$world) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
    }
    $config.Delete()
    $work.Delete()
}
