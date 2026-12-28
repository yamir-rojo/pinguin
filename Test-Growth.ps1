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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-growth-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$pending = @{}
$server = $null
$actor = $null
$observer = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Use-GrowthBlock($Client, [string]$Position, [int]$Sequence) {
    $payload = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0) +
        [PinguinTests.WireClient]::VarInt($Sequence))
    Write-SurvivalPacket $Client 66 $payload
}

function Wait-NaturalGrowth($Client, [string]$Role) {
    $expected = @{
        '0000000000002043' = 89   # Source at (0,67,2).
        '0000004000002043' = 90   # Flow at (1,67,2).
        '0000004000000043' = 6868 # Wheat age 1 at (1,67,0).
    }
    $seen = @{}
    $timer = [Diagnostics.Stopwatch]::StartNew()
    for ($i=0; $i -lt 256 -and $timer.Elapsed.TotalSeconds -lt 14; $i++) {
        [byte[]]$update = Read-SurvivalPacket $Client 9 "hydration and growth for $Role"
        if ($update.Length -lt 9) { throw "Truncated block update for $Role" }
        $position = [Convert]::ToHexString($update[0..7])
        if (!$expected.ContainsKey($position)) { continue }
        [int]$offset = 8
        $state = [PinguinTests.WireClient]::ReadVarInt($update, [ref]$offset)
        if ($offset -ne $update.Length) { throw "Trailing block update data for $Role" }
        $seen[$position] = $state
        if ($state -eq $expected[$position]) { $expected.Remove($position) }
        if ($expected.Count -eq 0) { return }
    }
    $missing = $expected.Keys | Sort-Object | ForEach-Object {
        "$_ expected $($expected[$_]), observed $($seen[$_])"
    }
    throw "Missing natural growth or irrigation for $Role. $($missing -join '. ')"
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival', 'daylight_cycle=false'
    ))
    $server = Start-SurvivalServer
    $actor = Connect-Survival 'PingGrowthA' ([Guid]::NewGuid())
    $observer = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, 778).GetAwaiter().GetResult()
    [void]$observer.LoginAsync('PingGrowthB', [Guid]::NewGuid()).GetAwaiter().GetResult()
    Assert-Bag $actor 0 0 'initial 779 inventory'
    Assert-Bag $observer 0 0 'initial 778 inventory'
    $server.Process.StandardInput.WriteLine('time 1000')

    $soil = '0000004000000042'  # (1,66,0)
    $wheat = '0000004000000043' # (1,67,0)
    $server.Process.StandardInput.WriteLine('give PingGrowthA wooden_hoe 1')
    Assert-Bag $actor 1052 1 'wooden hoe granted'
    Use-GrowthBlock $actor $soil 80
    Assert-Block $actor $soil 6875 'tilled soil for 779 actor'
    Assert-Block $observer $soil 6875 'tilled soil for 778 observer'
    Assert-Bag $actor 1052 1 'hoe remains after tilling'

    $server.Process.StandardInput.WriteLine('clear PingGrowthA')
    Assert-Bag $actor 0 0 'hoe removed before planting'
    $server.Process.StandardInput.WriteLine('give PingGrowthA seeds 1')
    Assert-Bag $actor 1088 1 'one seed granted'
    Use-GrowthBlock $actor $soil 81
    Assert-Bag $actor 0 0 'one seed consumed'
    Assert-Block $actor $wheat 6867 'age-zero wheat for 779 actor'
    Assert-Block $observer $wheat 6867 'age-zero wheat for 778 observer'

    $server.Process.StandardInput.WriteLine('give PingGrowthA water_bucket 1')
    Assert-Bag $actor 1152 1 'filled bucket granted'
    # Main hand, sequence 82, yaw 0, pitch 45.
    Write-SurvivalPacket $actor 67 ([Convert]::FromHexString('00520000000042340000'))
    Assert-Bag $actor 1151 1 'placing the source returns an empty bucket'
    Wait-NaturalGrowth $actor '779 actor'
    Wait-NaturalGrowth $observer '778 observer'
    'PASS: both clients saw tilled soil, planting, irrigation, and natural wheat growth without fertilizer'

    $actor.Dispose()
    $actor = $null
    $observer.Dispose()
    $observer = $null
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
    if ($actor) { $actor.Dispose() }
    if ($observer) { $observer.Dispose() }
    if ($server) { $server.Process.Dispose() }
    $temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path.TrimEnd('\','/')
    if ($work.Parent.FullName.TrimEnd('\','/') -eq $temp -and $work.Name.StartsWith('pinguin-growth-')) {
        $work.Delete($true)
    }
}
