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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-survival-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$server = $null
$first = $null
$second = $null
$pending = @{}

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Open-Barrel($Client) {
    $useBarrel = [byte[]](@(0) + [Convert]::FromHexString('0000008000002043') + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,51))
    Write-SurvivalPacket $Client 66 $useBarrel
    $open = Read-SurvivalPacket $Client 61 'open barrel'
    if ($open[0] -ne 1 -or $open[1] -ne 2 -or $open[2] -ne 8) { throw 'Wrong barrel window' }
}

function Read-Barrel($Client,[int]$Expected) {
    $packet = Read-SurvivalPacket $Client 19 'barrel content'
    [int]$offset = 1
    $revision = [PinguinTests.WireClient]::ReadVarInt($packet,[ref]$offset)
    $size = [PinguinTests.WireClient]::ReadVarInt($packet,[ref]$offset)
    $stack = Read-Stack $packet ([ref]$offset)
    if ($packet[0] -ne 1 -or $size -ne 63 -or $stack.Count -ne $Expected -or
        ($Expected -and $stack.Item -ne 75)) { throw "Barrel diverged, expected $Expected planks, received $($stack.Count)" }
    return $revision
}

function Click-Barrel($Client,[int]$Revision,[byte]$Slot) {
    Write-SurvivalPacket $Client 18 ([byte[]](@(1) + [PinguinTests.WireClient]::VarInt($Revision) + @(0,$Slot,0,1,0,0)))
}

function Assert-Health($Client, [string]$HealthBytes, [string]$Step) {
    [byte[]]$health = Read-SurvivalPacket $Client 107 $Step
    if ($health.Length -lt 9 -or [Convert]::ToHexString($health[0..3]) -ne $HealthBytes) {
        throw "Unexpected health for $Step"
    }
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63', 'gamemode=survival'
    ))
    $server = Start-SurvivalServer
    $identity = [Guid]::NewGuid()
    $first = Connect-Survival 'PingTestA' $identity
    $second = Connect-Survival 'PingTestB' ([Guid]::NewGuid())
    foreach ($client in $first,$second) {
        if ([Convert]::ToHexString($client.SpawnPosition[8..15]) -ne '4050C00000000000') {
            throw 'The procedural test world did not spawn at Y=67'
        }
        Assert-Bag $client 0 0 'initial survival inventory'
        Assert-Health $client '41A00000' 'initial health'
    }
    'PASS: procedural survival spawn, initial inventory and health'

    $target = '0000008000000042'  # (2, 66, 0)
    $support = '0000008000000041' # (2, 65, 0)
    $position = [Convert]::FromHexString($target)
    Write-SurvivalPacket $first 41 ([byte[]](@(0) + $position + @(1,40)))
    Start-Sleep -Milliseconds 550
    Write-SurvivalPacket $first 41 ([byte[]](@(2) + $position + @(1,41)))
    Assert-Block $first $target 0 'local break'
    Assert-Block $second $target 0 'shared break'
    Assert-Bag $first 67 1 'collected dirt'
    'PASS: timed survival break propagates and yields one dirt item'
    $dropOne = [byte[]](@(4) + [byte[]]::new(8) + @(0,44))
    Write-SurvivalPacket $first 41 $dropOne
    Assert-Bag $first 0 0 'dropped one dirt'
    [void](Read-SurvivalPacket $second 102 'ground item metadata')
    [void](Read-SurvivalPacket $second 128 'pickup animation')
    Assert-Bag $second 67 1 'second player picked up dirt'
    Write-SurvivalPacket $second 41 $dropOne
    Assert-Bag $second 0 0 'second player returned dirt'
    [void](Read-SurvivalPacket $first 128 'first player collected dirt')
    Assert-Bag $first 67 1 'first player received dirt'
    'PASS: transferring a dropped stack between two players in both directions'

    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
    Stop-SurvivalServer $server
    $server = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing saved survival world' }
    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingTestA' $identity
    Assert-Bag $first 67 1 'inventory restored after restart'
    Assert-Health $first '41A00000' 'health after restart'

    $use = [byte[]](@(0) + [Convert]::FromHexString($support) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,42))
    Write-SurvivalPacket $first 66 $use
    Assert-Block $first $target 10 'survival placement after restart'
    Assert-Bag $first 0 0 'placement consumed dirt'
    'PASS: inventory and broken block persist, then placement consumes dirt'

    $server.Process.StandardInput.WriteLine('give PingTestA log 1')
    Assert-Bag $first 175 1 'admin give log'
    $server.Process.StandardInput.WriteLine('craft PingTestA')
    Assert-Bag $first 75 4 'craft four oak planks'
    $second = Connect-Survival 'PingTestB' ([Guid]::NewGuid())
    Assert-Bag $second 0 0 'independent inventory'
    Assert-Health $second '41A00000' 'second health'
    Open-Barrel $first
    Open-Barrel $second
    $a = Read-Barrel $first 0
    $b = Read-Barrel $second 0
    Click-Barrel $first $a 54
    $a = Read-Barrel $first 4
    $b2 = Read-Barrel $second 4
    Click-Barrel $second $b 0
    $b3 = Read-Barrel $second 4
    Click-Barrel $second $b3 0
    [void](Read-Barrel $second 0)
    [void](Read-Barrel $first 0)
    Write-SurvivalPacket $first 19 ([byte[]](1))
    Write-SurvivalPacket $second 19 ([byte[]](1))
    Assert-Bag $second 75 4 'shared withdrawal' 44
    Assert-Bag $first 0 0 'shared deposit'
    $second.Dispose()
    $second = $null
    'PASS: barrel shared by two clients rejects a stale withdrawal and transfers four planks once'
    $server.Process.StandardInput.WriteLine('clear PingTestA')
    Assert-Bag $first 0 0 'admin clear inventory'
    'PASS: give, craft and clear update the client inventory'

    $server.Process.StandardInput.WriteLine('weather storm')
    $rain = Read-SurvivalPacket $first 40 'rain event'
    $thunder = Read-SurvivalPacket $first 40 'thunder event'
    if ([Convert]::ToHexString($rain) -ne '073F800000' -or [Convert]::ToHexString($thunder) -ne '083F800000') {
        throw 'Unexpected weather event'
    }
    $server.Process.StandardInput.WriteLine('time 18000')
    $clock = Read-SurvivalPacket $first 116 'night'
    [int]$clockOffset = 10
    if ([PinguinTests.WireClient]::ReadVarInt($clock,[ref]$clockOffset) -ne 18000) { throw 'Wrong world time' }
    'PASS: weather and time commands reach the client'
    $server.Process.StandardInput.WriteLine('teleport PingTestA 0 73 0')
    $teleport = Read-SurvivalPacket $first 74 'server teleport'
    if ([Convert]::ToHexString($teleport[9..16]) -ne '4052400000000000') { throw 'Wrong teleport Y' }
    $landing = [Convert]::FromHexString('3FE00000000000004050C000000000003FE000000000000000')
    Write-SurvivalPacket $first 30 $landing
    Assert-Health $first '41880000' 'fall damage'
    $inside = [Convert]::FromHexString('3FE000000000000040508000000000003FE000000000000001')
    Write-SurvivalPacket $first 30 $inside
    $corrected = Read-SurvivalPacket $first 74 'collision correction'
    if ([Convert]::ToHexString($corrected[9..16]) -ne '4050C00000000000') { throw 'Player intersected a solid block' }
    'PASS: teleport, fall damage and solid block collision correction'
    $server.Process.StandardInput.WriteLine('kill PingTestA')
    Assert-Health $first '00000000' 'death'
    Write-SurvivalPacket $first 12 ([byte[]](0))
    [void](Read-SurvivalPacket $first 85 'survival respawn')
    Assert-Health $first '41A00000' 'restored health'
    'PASS: death and client-requested respawn restore health'

    $first.Dispose()
    $first = $null
    Stop-SurvivalServer $server
    $server = $null
    $hash = (Get-FileHash $world).Hash
    [IO.File]::WriteAllText($settings, ([IO.File]::ReadAllText($settings).Replace('seed=12345','seed=12346')))
    $server = Start-SurvivalServer
    if (!$server.Process.WaitForExit(3000) -or !$server.Process.ExitCode -or
        $server.Errors.Result -notmatch 'generator settings' -or (Get-FileHash $world).Hash -ne $hash) {
        throw 'Incompatible seed was not rejected safely'
    }
    'PASS: changing seed cannot overwrite an existing world'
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
