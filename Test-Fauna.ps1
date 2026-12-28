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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-fauna-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$first = $null
$second = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Read-FaunaPosition([byte[]]$Payload, [int]$Offset) {
    if ($Offset + 24 -gt $Payload.Length) { throw 'Incomplete entity position' }
    return [pscustomobject]@{
        X = [BitConverter]::Int64BitsToDouble([Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt64($Payload, $Offset)))
        Y = [BitConverter]::Int64BitsToDouble([Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt64($Payload, $Offset+8)))
        Z = [BitConverter]::Int64BitsToDouble([Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt64($Payload, $Offset+16)))
    }
}

function New-FaunaView($Client) {
    return [pscustomobject]@{
        Client = $Client
        Spawns = @{}
        Positions = @{}
        Removed = [Collections.Generic.HashSet[int]]::new()
        Loot = @{}
        Teleport = $null
        DayTime = -1
        XP = -1
    }
}

function Read-FaunaPacket($View) {
    $packet = $View.Client.ReadAsync().GetAwaiter().GetResult()
    [byte[]]$payload = $packet.Payload
    [int]$offset = 0
    switch ($packet.Id) {
        1 {
            $entity = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            $offset += 16
            $kind = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            $position = Read-FaunaPosition $payload $offset
            $View.Spawns[$entity] = [pscustomobject]@{ Id = $entity; Kind = $kind; Position = $position }
        }
        36 {
            $entity = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            if (!$View.Spawns.ContainsKey($entity) -or $View.Spawns[$entity].Kind -notin 103,116,156) { return }
            $path = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            if ($path -ne 0 -or $payload.Length -ne $offset + 37) {
                throw 'Unexpected fauna movement path or payload length'
            }
            $View.Positions[$entity] = Read-FaunaPosition $payload $offset
        }
        74 {
            [void][PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            $View.Teleport = Read-FaunaPosition $payload $offset
        }
        79 {
            $count = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            if ($count -lt 1 -or $count -gt $payload.Length) { throw 'Invalid entity removal count' }
            for ($i=0; $i -lt $count; $i++) {
                [void]$View.Removed.Add([PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset))
            }
            if ($offset -ne $payload.Length) { throw 'Unexpected trailing removal data' }
        }
        102 {
            $entity = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            if (!$View.Spawns.ContainsKey($entity) -or $View.Spawns[$entity].Kind -ne 74) { return }
            if ($offset -ge $payload.Length -or $payload[$offset] -ne 8) { return }
            $offset++
            $serializer = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            if ($serializer -ne 7) { throw 'Unexpected item entity serializer' }
            $View.Loot[$entity] = Read-Stack $payload ([ref]$offset)
            if ($offset + 1 -ne $payload.Length -or $payload[$offset] -ne 255) {
                throw 'Unexpected trailing item entity metadata'
            }
        }
        106 {
            $offset = 4
            [void][PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            $View.XP = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
        }
        116 {
            $offset = 8
            $clocks = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            $clock = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
            if ($clocks -ne 1 -or $clock -ne 0) { throw 'Unexpected overworld clock layout' }
            $View.DayTime = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
        }
    }
}

function Wait-Fauna($View, [scriptblock]$Until, [string]$Step) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 8) {
        if (& $Until $View) { return }
        try { Read-FaunaPacket $View }
        catch { throw "While waiting for $Step. $($_.Exception.GetBaseException().Message)" }
    }
    throw "Fauna test timed out during $Step."
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'gamemode=survival', 'daylight_cycle=false'
    ))
    $server = Start-SurvivalServer
    $owner = [Guid]::NewGuid()
    $first = Connect-Survival 'PingFaunaA' $owner
    $second = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, 778).GetAwaiter().GetResult()
    [void]$second.LoginAsync('PingFaunaB', [Guid]::NewGuid()).GetAwaiter().GetResult()
    Assert-Bag $first 0 0 '779 initial survival inventory'
    Assert-Bag $second 0 0 '778 initial survival inventory'
    $a = New-FaunaView $first
    $b = New-FaunaView $second

    $spawn = Read-FaunaPosition $first.SpawnPosition 0
    $distantPassive = {
        param($view)
        $view.Spawns.Values | Where-Object {
            $_.Kind -in 103,116 -and
                ([Math]::Pow($_.Position.X - $spawn.X, 2) + [Math]::Pow($_.Position.Z - $spawn.Z, 2)) -gt 22
        } | Sort-Object Id | Select-Object -First 1
    }
    Wait-Fauna $a $distantPassive 'passive fauna spawn at a measurable distance'
    $target = & $distantPassive $a
    $id = $target.Id
    Wait-Fauna $b { param($v) $v.Spawns.ContainsKey($id) } 'second client sees same passive mob'
    if ($b.Spawns[$id].Kind -ne $target.Kind) { throw 'Clients disagreed on the mob type' }
    foreach ($view in $a,$b) {
        Wait-Fauna $view {
            param($v)
            $v.Positions.ContainsKey($id) -and
                ($v.Positions[$id].X -ne $target.Position.X -or $v.Positions[$id].Z -ne $target.Position.Z)
        } 'passive fauna movement'
        if ($view.Spawns.Values.Kind -contains 156) { throw 'Night creature appeared in daytime' }
    }
    'PASS: matching passive spawn and movement on 779 and 778'

    $before = $a.Positions[$id]
    if (([Math]::Pow($before.X - $spawn.X, 2) + [Math]::Pow($before.Z - $spawn.Z, 2)) -lt 17.64) {
        throw 'The passive mob moved too close for a reliable out-of-range attack test'
    }
    $server.Process.StandardInput.WriteLine('give PingFaunaA iron_sword 1')
    Assert-Bag $first 1068 1 'iron sword'
    $attack = [PinguinTests.WireClient]::VarInt($id)
    Write-SurvivalPacket $first 1 $attack
    Start-Sleep -Milliseconds 650
    Write-SurvivalPacket $first 1 $attack
    Start-Sleep -Milliseconds 650
    $server.Process.StandardInput.WriteLine('time 2000')
    Wait-Fauna $a { param($v) $v.DayTime -eq 2000 } 'out-of-range attack barrier'
    if ($a.Removed.Contains($id)) { throw 'Two out-of-range attacks killed the passive mob' }

    $near = $a.Positions[$id]
    $x = [int][Math]::Floor($near.X)
    $y = [int][Math]::Floor($near.Y)
    $z = [int][Math]::Floor($near.Z)
    $server.Process.StandardInput.WriteLine("teleport PingFaunaA $x $y $z")
    Wait-Fauna $a {
        param($v)
        $v.Teleport -and $v.Teleport.X -eq ($x + 0.5) -and
            $v.Teleport.Y -eq $y -and $v.Teleport.Z -eq ($z + 0.5)
    } 'teleport into melee range'

    Write-SurvivalPacket $first 1 $attack
    Start-Sleep -Milliseconds 650
    $server.Process.StandardInput.WriteLine('time 2100')
    Wait-Fauna $a { param($v) $v.DayTime -eq 2100 } 'first melee hit barrier'
    if ($a.Removed.Contains($id)) { throw 'Passive mob died before taking two in-range hits' }

    Write-SurvivalPacket $first 1 $attack
    $expectedLoot = if ($target.Kind -eq 103) { 1120 } else { 1440 }
    foreach ($view in $a,$b) {
        Wait-Fauna $view {
            param($v)
            $v.Removed.Contains($id) -and @($v.Loot.Values | Where-Object {
                $_.Item -eq $expectedLoot -and $_.Count -eq 1
            }).Count -eq 1
        } 'shared fauna death and loot'
    }
    'PASS: out-of-range attacks rejected, two melee hits killed the mob, and both clients saw its loot'

    $server.Process.StandardInput.WriteLine('time 14000')
    Wait-Fauna $b {
        param($v)
        $v.DayTime -eq 14000 -and @($v.Spawns.Values | Where-Object {
            $_.Kind -eq 156 -and !$v.Removed.Contains($_.Id)
        }).Count -gt 0
    } 'night creature spawn'
    $hostile = $b.Spawns.Values | Where-Object { $_.Kind -eq 156 -and !$b.Removed.Contains($_.Id) } |
        Sort-Object Id | Select-Object -First 1
    $server.Process.StandardInput.WriteLine('time 1000')
    Wait-Fauna $b {
        param($v)
        $v.DayTime -eq 1000 -and $v.Removed.Contains($hostile.Id)
    } 'night creature despawns in daylight'
    'PASS: hostile fauna appeared at night and despawned in daylight'

    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
    Stop-SurvivalServer $server
    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingFaunaA' $owner
    [byte[]]$bag = Read-SurvivalPacket $first 19 'sword durability after restart'
    $offset = 1
    [void][PinguinTests.WireClient]::ReadVarInt($bag, [ref]$offset)
    if ([PinguinTests.WireClient]::ReadVarInt($bag, [ref]$offset) -ne 46) { throw 'Unexpected inventory layout' }
    for ($slot=0; $slot -le 36; $slot++) { $sword = Read-Stack $bag ([ref]$offset) }
    if ($sword.Item -ne 1068 -or $sword.Damage -ne 2) { throw 'Only the two successful hits should wear the iron sword' }
    'PASS: iron sword was worn by two valid strikes only'
    $restored = New-FaunaView $first
    Wait-Fauna $restored { param($v) $v.XP -eq 2 -and $v.Positions.Count -ge 1 } 'restored kill reward and fauna'
    if (@($restored.Spawns.Values | Where-Object { $_.Kind -in 103,116 }).Count -ne 3) {
        throw 'Expected the killed animal to remain absent during its respawn delay'
    }
    'PASS: kill XP and passive respawn delay survived restart'
    $first.Dispose()
    $first = $null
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
