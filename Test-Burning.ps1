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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-burning-')
$settings = Join-Path $work.CreateSubdirectory('config').FullName 'server.conf'
$pending = @{}
$server = $null
$builder = $null
$subject = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Place-BurningFluid([byte]$Sequence, [single]$Pitch) {
    $pitchBits = [Net.IPAddress]::HostToNetworkOrder([BitConverter]::SingleToInt32Bits($Pitch))
    $request = [byte[]](@(0,$Sequence,0,0,0,0) + [BitConverter]::GetBytes($pitchBits))
    Write-SurvivalPacket $builder 67 $request
}

function Read-BurningHealth([byte[]]$Data) {
    if ($Data.Length -lt 9) { throw 'Truncated health update' }
    $bits = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($Data,0))
    [BitConverter]::Int32BitsToSingle($bits)
}

function Read-BurningEntity([Guid]$Identity) {
    $uuid = $Identity.ToString('N')
    for ($i=0; $i -lt 32; $i++) {
        [byte[]]$spawn = Read-SurvivalPacket $builder 1 'observer sees burning subject'
        $offset = 0
        $entity = [PinguinTests.WireClient]::ReadVarInt($spawn, [ref]$offset)
        if ($spawn.Length -lt $offset+16) { throw 'Truncated entity spawn' }
        $shown = [Convert]::ToHexString([byte[]]$spawn[$offset..($offset+15)])
        if ($shown -eq $uuid) { return $entity }
    }
    throw 'Observer did not receive the subject entity'
}

function Assert-BurningFlag([int]$Entity, [bool]$Expected) {
    for ($i=0; $i -lt 32; $i++) {
        [byte[]]$metadata = Read-SurvivalPacket $builder 102 'observer sees fire flag'
        $offset = 0
        $id = [PinguinTests.WireClient]::ReadVarInt($metadata, [ref]$offset)
        if ($id -ne $Entity -or $metadata.Length -le $offset -or $metadata[$offset] -ne 0) { continue }
        $offset++
        $type = [PinguinTests.WireClient]::ReadVarInt($metadata, [ref]$offset)
        if ($type -ne 0 -or $offset -ge $metadata.Length) { throw 'Invalid base entity flag metadata' }
        if ([bool]($metadata[$offset] -band 1) -ne $Expected) {
            throw "Observer saw the wrong fire flag for entity $Entity"
        }
        return
    }
    throw "Observer did not receive fire metadata for entity $Entity"
}

function Move-BurningSubject([int]$X, [int]$Y, [int]$Z, [string]$Step) {
    $server.Process.StandardInput.WriteLine("teleport PingBurning $X $Y $Z")
    [byte[]]$data = Read-SurvivalPacket $subject 74 $Step
    $offset = 0
    [void][PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    foreach ($expected in @(($X+0.5),$Y,($Z+0.5))) {
        $hex = [Convert]::ToHexString([byte[]]$data[$offset..($offset+7)])
        $value = [BitConverter]::Int64BitsToDouble([Convert]::ToInt64($hex,16))
        if ($value -ne $expected) { throw "Wrong teleport coordinate in $Step" }
        $offset += 8
    }
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival', 'daylight_cycle=false'
    ))
    $server = Start-SurvivalServer
    $builder = Connect-Survival 'PingFireBuilder' ([Guid]::NewGuid())
    Assert-Bag $builder 0 0 'builder inventory'
    $identity = [Guid]::NewGuid()
    $subject = Connect-Survival 'PingBurning' $identity
    $entity = Read-BurningEntity $identity
    Assert-Bag $subject 0 0 'subject inventory'
    Read-BurningHealth (Read-SurvivalPacket $subject 107 'initial health') | ForEach-Object {
        if ($_ -ne 20.0) { throw 'Expected initial health of twenty' }
    }

    $server.Process.StandardInput.WriteLine('gamerule naturalRegeneration false')
    $server.Process.StandardInput.WriteLine('give PingFireBuilder lava_bucket 1')
    Assert-Bag $builder 1153 1 'lava bucket'
    Place-BurningFluid 90 45
    Assert-Block $builder '0000000000002043' 105 'lava source'

    Move-BurningSubject 0 67 2 'enter lava'
    $contact = Read-BurningHealth (Read-SurvivalPacket $subject 107 'first lava contact damage')
    if ($contact -ne 16.0) { throw "Expected four damage from contact, health $contact" }
    Assert-BurningFlag $entity $true
    Move-BurningSubject 0 75 0 'leave lava for dry air'
    $outside = Read-BurningHealth (Read-SurvivalPacket $subject 107 'first burn damage in dry air')
    if ($outside -ne 15.0) { throw "Expected one fire damage after leaving lava, health $outside" }
    'PASS: lava deals four contact damage and one residual damage after leaving'

    Assert-Bag $builder 1151 1 'empty bucket after lava'
    $server.Process.StandardInput.WriteLine('clear PingFireBuilder')
    Assert-Bag $builder 0 0 'clear builder inventory'
    $server.Process.StandardInput.WriteLine('give PingFireBuilder water_bucket 1')
    Assert-Bag $builder 1152 1 'water bucket'
    Place-BurningFluid 91 60
    Assert-Block $builder '0000000000001043' 89 'water source'
    Move-BurningSubject 0 67 1 'quench with water at foot level'
    Assert-BurningFlag $entity $false
    Start-Sleep -Milliseconds 250
    Move-BurningSubject 0 75 0 'leave water early while residual fire would otherwise continue'
    $baseline = $outside
    if ($pending.ContainsKey($subject)) {
        foreach ($packet in $pending[$subject]) {
            if ($packet.Id -eq 107) { $baseline = Read-BurningHealth $packet.Payload }
        }
    }
    if ($baseline -le 0 -or $baseline -gt $outside) { throw "Invalid health after quenching, $baseline" }

    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.ElapsedMilliseconds -lt 2400) {
        $remaining = [TimeSpan]::FromSeconds(2.4) - $timer.Elapsed
        if ($remaining -le [TimeSpan]::Zero) { break }
        try { $packet = $subject.ReadAsync().WaitAsync($remaining).GetAwaiter().GetResult() }
        catch {
            if ($_.Exception.GetBaseException() -is [TimeoutException]) { break }
            throw
        }
        if ($packet.Id -eq 107 -and (Read-BurningHealth $packet.Payload) -ne $baseline) {
            throw 'Health changed from residual fire after touching and exiting water'
        }
    }
    'PASS: water at foot level extinguishes the fire and the damage stays gone after leaving water'
    'PASS: observer sees the player fire flag set on ignition and cleared by water'

    $subject.Dispose()
    $subject = $null
    $builder.Dispose()
    $builder = $null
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
    if ($builder) { $builder.Dispose() }
    if ($subject) { $subject.Dispose() }
    if ($server) { $server.Process.Dispose() }
    $temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path.TrimEnd('\','/')
    if ($work.Parent.FullName.TrimEnd('\','/') -eq $temp -and $work.Name.StartsWith('pinguin-burning-')) {
        $work.Delete($true)
    }
}
