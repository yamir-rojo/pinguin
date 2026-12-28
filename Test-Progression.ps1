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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-progression-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$server = $null
$first = $null
$second = $null
$progressionPackets = @{}

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Read-Progression($Client, [int]$Id, [string]$Step) {
    if (!$progressionPackets.ContainsKey($Client)) {
        $progressionPackets[$Client] = [Collections.Generic.List[object]]::new()
    }
    $inbox = $progressionPackets[$Client]
    for ($i=0; $i -lt $inbox.Count; $i++) {
        if ($inbox[$i].Id -ne $Id) { continue }
        $payload = $inbox[$i].Payload
        $inbox.RemoveAt($i)
        return ,$payload
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    for ($i=0; $i -lt 256; $i++) {
        $remaining = [TimeSpan]::FromSeconds(6) - $timer.Elapsed
        if ($remaining -le [TimeSpan]::Zero) { break }
        try { $packet = $Client.ReadAsync().WaitAsync($remaining).GetAwaiter().GetResult() }
        catch { throw "While waiting for $Step (packet ${Id}). $($_.Exception.GetBaseException().Message)" }
        if ($packet.Id -eq $Id) { return ,$packet.Payload }
        if ($packet.Id -in 74,106,107) { $inbox.Add($packet) }
    }
    throw "Missing $Step (packet $Id)"
}

function Assert-Experience($Client, [int]$Points, [string]$Step) {
    [byte[]]$data = Read-Progression $Client 106 $Step
    if ($data.Length -lt 6) { throw "Truncated experience update for $Step" }
    $progressHex = [Convert]::ToHexString($data[0..3])
    $bits = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($data,0))
    $progress = [BitConverter]::Int32BitsToSingle($bits)
    [int]$offset = 4
    $level = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $total = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    if ($offset -ne $data.Length -or !($progress -ge 0 -and $progress -le 1) -or $level -lt 0 -or
        $total -ne $Points) {
        throw "Invalid experience for $Step. Level=$level, progress=$progress, points=$total; expected $Points points."
    }
    return [pscustomobject]@{ Level = $level; Progress = $progressHex }
}

function Assert-Vitals($Client, [string]$Health, [string]$Step, [switch]$AllowMidairUpdate) {
    for ($i=0; $i -lt 2; $i++) {
        [byte[]]$data = Read-Progression $Client 107 $Step
        if ($data.Length -lt 9) { throw "Truncated health update for $Step" }
        $actual = [Convert]::ToHexString($data[0..3])
        if ($actual -eq $Health) { return }
        if (!$AllowMidairUpdate -or $actual -ne '41A00000') { break }
    }
    throw "Wrong health for $Step. Expected float bits $Health, received $actual."
}

function Assert-Teleport($Client, [string]$Position, [string]$Step) {
    [byte[]]$data = Read-Progression $Client 74 $Step
    [int]$offset = 0
    $id = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    if ($id -le 0 -or ($data.Length - $offset) -ne 60 -or
        [Convert]::ToHexString($data[$offset..($offset+23)]) -ne $Position) {
        throw "Wrong teleport for $Step"
    }
}

function Send-Descent($Client, [string]$Position, [byte]$Flags) {
    $payload = [byte[]]([Convert]::FromHexString($Position) + @($Flags))
    Write-SurvivalPacket $Client 30 $payload
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival', 'daylight_cycle=false'
    ))
    $firstIdentity = [Guid]::NewGuid()
    $secondIdentity = [Guid]::NewGuid()
    $spawn = '3FE00000000000004050C000000000003FE0000000000000'  # (0.5, 67, 0.5)
    $start = '401200000000000040524000000000003FE0000000000000'  # (4.5, 73, 0.5)
    $middle = '401200000000000040518000000000003FE0000000000000' # (4.5, 70, 0.5)
    $landed = '40120000000000004050C000000000003FE0000000000000' # (4.5, 67, 0.5)
    $fullHealth = '41A00000'
    $fallHealth = '41880000'

    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingProgressA' $firstIdentity
    $second = Connect-Survival 'PingProgressB' $secondIdentity
    foreach ($login in $first,$second) {
        if ([Convert]::ToHexString($login.SpawnPosition) -ne $spawn) { throw 'Wrong initial spawn position' }
        [void](Assert-Experience $login 0 'fresh account')
        Assert-Vitals $login $fullHealth 'fresh account'
    }

    $server.Process.StandardInput.WriteLine('experience PingProgressA 25')
    $firstXp = Assert-Experience $first 25 'first XP grant'
    $server.Process.StandardInput.WriteLine('experience PingProgressB 4')
    $secondXp = Assert-Experience $second 4 'second XP grant'
    'PASS: different XP totals delivered to two local players'

    $server.Process.StandardInput.WriteLine('teleport PingProgressA 4 73 0')
    Assert-Teleport $first $start 'operator teleport'
    Send-Descent $first $middle 0
    Send-Descent $first $landed 1
    Assert-Vitals $first $fallHealth 'six-block fall' -AllowMidairUpdate
    $server.Process.StandardInput.WriteLine('setspawn PingProgressA')
    [void](Read-Progression $second 100 'world spawn broadcast')
    'PASS: teleport and a six-block fall reduce the first player from 20 to 17 health'

    Stop-SurvivalServer $server
    $server = $null
    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing progression save' }
    $progressionPackets.Clear()

    $server = Start-SurvivalServer
    # Reconnect with new display names so a name-keyed save cannot pass.
    $first = Connect-Survival 'PingProgressA2' $firstIdentity
    if ([Convert]::ToHexString($first.SpawnPosition) -ne $landed) {
        Assert-Teleport $first $landed 'restored first position'
    }
    Assert-Vitals $first $fallHealth 'restored first health before regeneration'
    $restoredFirst = Assert-Experience $first 25 'restored first XP'
    if ($restoredFirst.Level -ne $firstXp.Level -or $restoredFirst.Progress -ne $firstXp.Progress) {
        throw 'First player XP level or bar did not survive restart'
    }

    $second = Connect-Survival 'PingProgressB2' $secondIdentity
    if ([Convert]::ToHexString($second.SpawnPosition) -ne $spawn) {
        Assert-Teleport $second $spawn 'restored second position'
    }
    Assert-Vitals $second $fullHealth 'restored independent second health'
    $restoredSecond = Assert-Experience $second 4 'restored independent second XP'
    if ($restoredSecond.Level -ne $secondXp.Level -or $restoredSecond.Progress -ne $secondXp.Progress) {
        throw 'Second player XP level or bar did not survive restart'
    }
    'PASS: position, health, and XP survive restart independently by UUID'
    $server.Process.StandardInput.WriteLine('spawn PingProgressB2')
    Assert-Teleport $second $landed 'custom spawn retained across restart'
    'PASS: setspawn and spawn operate across a restart'

    $first.Dispose()
    $first = $null
    $server.Process.StandardInput.WriteLine('teleport PingProgressB2 0 67 0')
    Assert-Teleport $second $spawn 'clear home before placing obstruction'
    $server.Process.StandardInput.WriteLine('give PingProgressB2 dirt 1')
    [void](Read-Progression $second 19 'block to obstruct saved location')
    $use = [byte[]](@(0) + [Convert]::FromHexString('0000010000000042') + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,52))
    Write-SurvivalPacket $second 66 $use
    $block = Read-Progression $second 9 'obstruct saved location'
    if ([Convert]::ToHexString($block) -ne '00000100000000430A') { throw 'Did not cover saved position' }
    $first = Connect-Survival 'PingProgressA3' $firstIdentity
    if ([Convert]::ToHexString($first.SpawnPosition) -ne $spawn) { throw 'Unsafe login into a blocked position' }
    [void](Assert-Experience $first 25 'XP after safe fallback')
    'PASS: obstructed player position and custom spawn both fall back to clear terrain'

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
