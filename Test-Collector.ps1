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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-collector-')
$settings = Join-Path $work.CreateSubdirectory('config').FullName 'server.conf'
$pending = @{}
$server = $null
$client = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Use-Collector($Client, [string]$Position, [byte]$Sequence) {
    $request = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,$Sequence))
    Write-SurvivalPacket $Client 66 $request
}

function Open-Collector($Client, [string]$Position, [byte]$Sequence) {
    Use-Collector $Client $Position $Sequence
    [byte[]]$screen = Read-SurvivalPacket $Client 61 'open hopper'
    if ($screen.Length -lt 3 -or $screen[0] -ne 1 -or $screen[1] -ne 17 -or $screen[2] -ne 8) {
        throw 'Expected hopper menu type 17 in window 1'
    }
}

function Read-Collector($Client, [string]$Step) {
    [byte[]]$data = Read-SurvivalPacket $Client 19 $Step
    [int]$offset = 0
    $window = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $size = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    if ($window -ne 1 -or $revision -lt 0 -or $size -ne 41) {
        throw "Expected five hopper slots and 36 player slots for $Step"
    }
    $stack = Read-Stack $data ([ref]$offset)
    if ($stack.Count -ne 0 -and ($stack.Item -ne 75 -or $stack.Count -ne 4)) {
        throw "Expected all four planks in one hopper slot for $Step"
    }
    for ($i=1; $i -le $size; $i++) {
        if ((Read-Stack $data ([ref]$offset)).Count -ne 0) {
            throw "Unexpected item in another hopper slot, player inventory, or cursor for $Step"
        }
    }
    if ($offset -ne $data.Length) { throw "Unexpected trailing hopper bytes for $Step" }
    return $stack.Count
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival', 'daylight_cycle=false'
    ))
    $identity = [Guid]::NewGuid()
    $ground = '0000004000000042' # (1,66,0)
    $hopper = '0000004000000043' # (1,67,0)
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingCollector' $identity
    Assert-Bag $client 0 0 'initial inventory'
    $server.Process.StandardInput.WriteLine('give PingCollector hopper 1')
    Assert-Bag $client 857 1 'granted hopper'
    Use-Collector $client $ground 90
    Assert-Block $client $hopper 13493 'placed hopper'
    Assert-Bag $client 0 0 'hopper consumed on placement'

    $server.Process.StandardInput.WriteLine('teleport PingCollector 1 68 0')
    [byte[]]$position = Read-SurvivalPacket $client 74 'teleport above hopper'
    $offset = 0
    [void][PinguinTests.WireClient]::ReadVarInt($position, [ref]$offset)
    if ([Convert]::ToHexString($position[$offset..($offset+23)]) -ne '3FF800000000000040510000000000003FE0000000000000') {
        throw 'Expected player directly over hopper at (1.5,68,0.5)'
    }
    $server.Process.StandardInput.WriteLine('give PingCollector planks 4')
    Assert-Bag $client 75 4 'granted four planks'
    Write-SurvivalPacket $client 41 ([byte[]](@(3) + [byte[]]::new(8) + @(0,91)))
    Assert-Bag $client 0 0 'drop removed all four planks from inventory'
    Open-Collector $client $hopper 92
    $stored = Read-Collector $client 'read hopper after drop'
    if ($stored -eq 0) { $stored = Read-Collector $client 'hopper collects dropped stack' }
    if ($stored -ne 4) { throw 'Hopper did not collect the dropped stack' }
    'PASS: a five-slot hopper collected the entire dropped stack of four planks'

    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
    $pending.Clear()
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingCollector' $identity
    Assert-Bag $client 0 0 'inventory stayed empty after restart'
    Open-Collector $client $hopper 93
    if ((Read-Collector $client 'stored stack after restart') -ne 4) {
        throw 'Hopper did not retain the collected stack after restart'
    }
    Write-SurvivalPacket $client 19 ([byte[]](1))
    Assert-Bag $client 0 0 'inventory after closing restored hopper'
    # Allow several hopper ticks so a duplicated ground item would be picked up.
    Start-Sleep -Milliseconds 1200
    Open-Collector $client $hopper 94
    if ((Read-Collector $client 'stack after further collection ticks') -ne 4) {
        throw 'Hopper stack changed after processing the reloaded world'
    }
    'PASS: restart retained exactly four planks and the empty player inventory'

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
    if ($work.Parent.FullName.TrimEnd('\','/') -eq $temp -and $work.Name.StartsWith('pinguin-collector-')) {
        $work.Delete($true)
    }
}
