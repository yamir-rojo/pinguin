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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-gravity-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$first = $null
$second = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Use-Block($Client, [string]$Position, [byte]$Face, [byte]$Sequence) {
    $hit = if ($Face -eq 5) { '3F8000003F0000003F000000' } else { '3F0000003F8000003F000000' }
    $payload = [byte[]](@(0) + [Convert]::FromHexString($Position) + @($Face) +
        [Convert]::FromHexString($hit) + @(0,0,$Sequence))
    Write-SurvivalPacket $Client 66 $payload
}

function Assert-SandLanding($Client, [string]$Source, [string]$Landing) {
    $sourceCleared = $false
    $sandLanded = $false
    for ($i=0; $i -lt 24; $i++) {
        [byte[]]$update = Read-SurvivalPacket $Client 9 'falling sand updates'
        if ($update.Length -lt 9) { throw 'Truncated falling block update' }
        $position = [Convert]::ToHexString($update[0..7])
        [int]$offset = 8
        $state = [PinguinTests.WireClient]::ReadVarInt($update, [ref]$offset)
        if ($offset -ne $update.Length) { throw 'Trailing bytes in falling block update' }
        if ($position -eq $Source -and $state -eq 0) { $sourceCleared = $true }
        if ($position -eq $Landing -and $state -eq 121) { $sandLanded = $true }
        if ($sourceCleared -and $sandLanded) { return }
    }
    throw 'Client did not see the sand disappear at the source and settle at the destination'
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival'
    ))
    $identity = [Guid]::NewGuid()
    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingGravityA' $identity
    $second = Connect-Survival 'PingGravityB' ([Guid]::NewGuid())
    Assert-Bag $first 0 0 'actor starts with empty inventory'
    Assert-Bag $second 0 0 'observer starts with empty inventory'

    $terrain = '0000004000000042'  # (1, 66, 0)
    $lower = '0000004000000043'    # (1, 67, 0)
    $support = '0000004000000044'  # (1, 68, 0)
    $source = '0000008000000044'   # (2, 68, 0)
    $landing = '0000008000000043'  # (2, 67, 0)
    $server.Process.StandardInput.WriteLine('give PingGravityA dirt 2')
    Assert-Bag $first 67 2 'dirt for lateral support'
    Use-Block $first $terrain 1 80
    Assert-Block $first $lower 10 'first support block'
    Assert-Bag $first 67 1 'first support consumed dirt'
    Use-Block $first $lower 1 81
    Assert-Block $first $support 10 'second support block'
    Assert-Bag $first 0 0 'second support consumed dirt'

    $server.Process.StandardInput.WriteLine('give PingGravityA sand 1')
    Assert-Bag $first 100 1 'sand to place'
    Use-Block $first $support 5 82
    Assert-SandLanding $first $source $landing
    Assert-SandLanding $second $source $landing
    Assert-Bag $first 0 0 'one sand consumed on placement'
    'PASS: side-placed sand falls, clears the source, and reaches the same destination for both clients'

    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
    Stop-SurvivalServer $server
    $server = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing saved gravity test world' }

    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingGravityA' $identity
    Assert-Bag $first 0 0 'inventory after restarting'
    $block = [Convert]::FromHexString($landing)
    Write-SurvivalPacket $first 41 ([byte[]](@(0) + $block + @(1,83)))
    Start-Sleep -Milliseconds 750
    Write-SurvivalPacket $first 41 ([byte[]](@(2) + $block + @(1,84)))
    Assert-Block $first $landing 0 'break the settled sand after restart'
    Assert-Bag $first 100 1 'collect the persisted sand'
    'PASS: the settled block survived a graceful restart and yields exactly one sand item'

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
