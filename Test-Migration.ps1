#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateSet(1,2,3,4)][int]$Legacy = 4,
    [ValidateRange(1,65535)]
    [int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe')
)

$ErrorActionPreference = 'Stop'
$newExe = (Resolve-Path -LiteralPath $ServerPath).Path
$legacyFolder = if ($Legacy -eq 1) { 'Survival-V3' } elseif ($Legacy -eq 2) { 'Living-V4' } elseif ($Legacy -eq 3) { 'Progression-V5' } else { 'Harvest-V6' }
$oldExe = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "build/$legacyFolder/pinguin.exe")).Path
if ($oldExe -eq $newExe) { throw 'Use a new build for -ServerPath' }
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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-migration-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$oldWorld = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$newWorld = Join-Path $work.FullName "pinguin-$Port-terrain1-survival-v5.world"
$pending = @{}
$server = $null
$client = $null
$exe = $oldExe

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Assert-WorldVersion([string]$Path, [byte]$Version) {
    $header = [IO.File]::ReadAllBytes($Path)
    if ($header.Length -lt 5 -or [Text.Encoding]::ASCII.GetString($header, 0, 4) -cne 'PNGW' -or
        $header[4] -ne $Version) {
        throw "Expected PNGW format $Version in $Path"
    }
}

function Assert-StormAtMidnight($Connection, [string]$Step) {
    $timeSeen = $false
    $rainSeen = $false
    $thunderSeen = $false
    $timer = [Diagnostics.Stopwatch]::StartNew()
    for ($i=0; $i -lt 128; $i++) {
        $remaining = [TimeSpan]::FromSeconds(8) - $timer.Elapsed
        if ($remaining -le [TimeSpan]::Zero) { break }
        try { $packet = $Connection.ReadAsync().WaitAsync($remaining).GetAwaiter().GetResult() }
        catch { throw "While verifying $Step. $($_.Exception.GetBaseException().Message)" }
        $data = $packet.Payload
        if ($packet.Id -eq 116) {
            if ($data.Length -lt 19) { throw "Truncated clock update for $Step" }
            [int]$offset = 8
            $clocks = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
            $clock = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
            $elapsed = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
            if ($clocks -ne 1 -or $clock -ne 0 -or $data.Length -ne ($offset + 8)) {
                throw "Unexpected clock update for $Step"
            }
            if ($elapsed -eq 18000 -and [Convert]::ToHexString($data[$offset..($offset + 7)]) -eq '0000000000000000') {
                $timeSeen = $true
            }
        }
        if ($packet.Id -eq 40 -and $data.Length -eq 5 -and [Convert]::ToHexString($data[1..4]) -eq '3F800000') {
            if ($data[0] -eq 7) { $rainSeen = $true }
            if ($data[0] -eq 8) { $thunderSeen = $true }
        }
        if ($timeSeen -and $rainSeen -and $thunderSeen) { return }
    }
    throw "Missing frozen midnight or storm for $Step. Time=$timeSeen, rain=$rainSeen, thunder=$thunderSeen"
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'gamemode=survival', 'daylight_cycle=false'
    ))
    $identity = [Guid]::NewGuid()
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingMigration' $identity
    Assert-Bag $client 0 0 'fresh legacy account'
    $server.Process.StandardInput.WriteLine('give PingMigration dirt 1')
    Assert-Bag $client 67 1 'saved legacy account'
    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
    Assert-WorldVersion $oldWorld $Legacy
    $legacyHash = (Get-FileHash -LiteralPath $oldWorld -Algorithm SHA256).Hash
    if (Test-Path -LiteralPath $newWorld) { throw 'Legacy build unexpectedly created a migrated world' }

    $exe = $newExe
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingMigration' $identity
    Assert-Bag $client 67 1 'legacy account in new build'
    $server.Process.StandardInput.WriteLine('time 18000')
    $server.Process.StandardInput.WriteLine('weather storm')
    Assert-StormAtMidnight $client 'first new-build session'
    $server.Process.StandardInput.WriteLine('give PingMigration dirt 1')
    Assert-Bag $client 67 2 'updated migrated account'
    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
    Assert-WorldVersion $newWorld 5
    if ((Get-FileHash -LiteralPath $oldWorld -Algorithm SHA256).Hash -ne $legacyHash) {
        throw 'The legacy world changed during migration'
    }
    'PASS: legacy account copied into a PNGW 5 save while the original remained byte-identical'

    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingMigration' $identity
    Assert-Bag $client 67 2 'migrated account after restart'
    Assert-StormAtMidnight $client 'restart from PNGW 5 world'
    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
    if ((Get-FileHash -LiteralPath $oldWorld -Algorithm SHA256).Hash -ne $legacyHash) {
        throw 'The legacy world changed after reopening the PNGW 5 save'
    }
    'PASS: restarted PNGW 5 world restores inventory, frozen midnight, and storm'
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
    foreach ($path in $settings,$oldWorld,$newWorld) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
    }
    $config.Delete()
    $work.Delete()
}
