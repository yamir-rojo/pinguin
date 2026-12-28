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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-armor-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$first = $null
$second = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Connect-ArmorObserver([Guid]$Identity) {
    $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, 778).GetAwaiter().GetResult()
    try {
        [void]$client.LoginAsync('PingArmorView', $Identity).GetAwaiter().GetResult()
        return $client
    } catch {
        $client.Dispose()
        throw
    }
}

function Read-ArmorBag($Client, [string]$Step) {
    [byte[]]$payload = Read-SurvivalPacket $Client 19 $Step
    [int]$offset = 0
    $menu = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
    $state = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
    $size = [PinguinTests.WireClient]::ReadVarInt($payload, [ref]$offset)
    if ($menu -ne 0 -or $state -lt 0 -or $size -ne 46) { throw "Invalid player inventory for $Step" }
    $slots = @(for ($i=0; $i -lt $size; $i++) { Read-Stack $payload ([ref]$offset) })
    $cursor = Read-Stack $payload ([ref]$offset)
    if ($cursor.Count -ne 0 -or $offset -ne $payload.Length) {
        throw "Unexpected cursor or inventory bytes for $Step"
    }
    return [pscustomobject]@{ Revision = $state; Slots = $slots }
}

function Assert-Chestplate($Stack, [int]$Damage, [string]$Step) {
    if ($Stack.Item -ne 1104 -or $Stack.Count -ne 1 -or $Stack.Damage -ne $Damage) {
        throw "Incorrect chestplate for $Step. Expected item 1104 and wear $Damage."
    }
}

function Wait-Equipment($Client, [int]$Entity, [int]$Damage) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt 8) {
        $remaining = [TimeSpan]::FromSeconds([Math]::Max(0.001, 8 - $timer.Elapsed.TotalSeconds))
        $packet = $Client.ReadAsync().WaitAsync($remaining).GetAwaiter().GetResult()
        if ($packet.Id -ne 105) { continue }
        [int]$offset = 0
        $owner = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
        if ($owner -ne $Entity) { continue }
        $chest = $null
        do {
            if ($offset -ge $packet.Payload.Length) { throw 'Truncated equipment packet' }
            $slot = $packet.Payload[$offset++]
            $stack = Read-Stack $packet.Payload ([ref]$offset)
            if (($slot -band 127) -eq 4) { $chest = $stack }
        } while (($slot -band 128) -ne 0)
        if ($offset -ne $packet.Payload.Length) { throw 'Trailing bytes in equipment packet' }
        if ($chest -and $chest.Item -eq 1104 -and $chest.Count -eq 1 -and $chest.Damage -eq $Damage) {
            return
        }
    }
    throw "Observer did not receive chestplate with wear $Damage for entity $Entity"
}

function Read-Health([byte[]]$Payload) {
    if ($Payload.Length -lt 9) { throw 'Truncated health packet' }
    $bits = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($Payload, 0))
    return [BitConverter]::Int32BitsToSingle($bits)
}

function Wait-ArmoredHit($Client) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $sawHostile = $false
    while ($timer.Elapsed.TotalSeconds -lt 20) {
        $remaining = [TimeSpan]::FromSeconds([Math]::Max(0.001, 20 - $timer.Elapsed.TotalSeconds))
        $packet = $Client.ReadAsync().WaitAsync($remaining).GetAwaiter().GetResult()
        if ($packet.Id -eq 1) {
            [int]$offset = 0
            [void][PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
            $offset += 16
            $kind = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
            if ($kind -eq 156) { $sawHostile = $true }
        } elseif ($packet.Id -eq 19) {
            $pending[$Client].Add($packet)
        } elseif ($packet.Id -eq 107) {
            $health = Read-Health $packet.Payload
            if ($health -ge 20) { continue }
            if (!$sawHostile -or [Math]::Abs($health - 18.48) -gt 0.001) {
                throw "Unexpected first nighttime hit. Expected 18.48 health with visible hostile fauna. Got $health."
            }
            return
        }
    }
    throw 'No mitigated hostile hit arrived after nightfall'
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'gamemode=survival', 'daylight_cycle=false'
    ))
    $identity = [Guid]::NewGuid()
    $observerIdentity = [Guid]::NewGuid()
    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingArmor' $identity
    $second = Connect-ArmorObserver $observerIdentity
    Assert-Bag $first 0 0 'initial survival inventory'
    Assert-Bag $second 0 0 'initial observer inventory'

    $server.Process.StandardInput.WriteLine('give PingArmor iron_chestplate 1')
    $bag = Read-ArmorBag $first 'give chestplate'
    Assert-Chestplate $bag.Slots[36] 0 'first hotbar slot'
    if ($bag.Slots[6].Count -ne 0) { throw 'Chest slot was occupied before equipping' }
    $click = [byte[]](@(0) + [PinguinTests.WireClient]::VarInt($bag.Revision) + @(0,36,0,1,0,0))
    Write-SurvivalPacket $first 18 $click
    $equipped = Read-ArmorBag $first 'shift-click equip'
    Assert-Chestplate $equipped.Slots[6] 0 'equipped chest slot'
    if ($equipped.Slots[36].Count -ne 0 -or $equipped.Revision -eq $bag.Revision) {
        throw 'Equipping did not clear the hotbar and advance its revision'
    }
    Wait-Equipment $second $first.EntityId 0
    'PASS: 779 shift-click equips the chestplate and 778 receives the equipment packet'

    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
    Stop-SurvivalServer $server
    $server = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing armor world save' }

    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingArmor' $identity
    $second = Connect-ArmorObserver $observerIdentity
    $restored = Read-ArmorBag $first 'armor restored after restart'
    Assert-Chestplate $restored.Slots[6] 0 'restored equipped chest slot'
    if ($restored.Slots[36].Count -ne 0) { throw 'Restart duplicated armor into the hotbar' }
    $initialHealth = Read-SurvivalPacket $first 107 'health before nightfall'
    if ((Read-Health $initialHealth) -ne 20.0) { throw 'Expected full health before nighttime combat' }
    Wait-Equipment $second $first.EntityId 0
    'PASS: equipped item persisted and the observer received restored equipment on join'

    $server.Process.StandardInput.WriteLine('time 14000')
    Wait-ArmoredHit $first
    $server.Process.StandardInput.WriteLine('time 1000')
    $worn = Read-ArmorBag $first 'chestplate wear after hostile hit'
    Assert-Chestplate $worn.Slots[6] 1 'equipped chestplate after the first hostile hit'
    Wait-Equipment $second $first.EntityId 1
    'PASS: nighttime hostile hit left 18.48 health and synchronized one point of chestplate wear'

    $first.Dispose()
    $first = $null
    $disconnect = [Diagnostics.Stopwatch]::StartNew()
    do {
        $status = [PinguinTests.WireClient]::QueryStatusAsync('127.0.0.1', $Port).GetAwaiter().GetResult() |
            ConvertFrom-Json
        if ($status.players.online -eq 1) { break }
        Start-Sleep -Milliseconds 25
    } while ($disconnect.Elapsed.TotalSeconds -lt 3)
    if ($status.players.online -ne 1) { throw 'Armored player did not leave before reconnecting' }
    $first = Connect-Survival 'PingArmor' $identity
    $rejoined = Read-ArmorBag $first 'worn armor after reconnect'
    if ($rejoined.Slots[6].Item -ne 1104 -or $rejoined.Slots[6].Count -ne 1 -or
        $rejoined.Slots[6].Damage -lt 1 -or $rejoined.Slots[36].Count -ne 0) {
        throw 'Chestplate wear or the equipped slot was lost at reconnect'
    }
    'PASS: reconnect preserved the worn chestplate without duplicating it'

    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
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
