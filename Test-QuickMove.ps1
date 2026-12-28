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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-quickmove-')
$settings = Join-Path $work.CreateSubdirectory('config').FullName 'server.conf'
$pending = @{}
$server = $null
$client = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Read-QuickBag($Client, [string]$Step) {
    [byte[]]$packet = Read-SurvivalPacket $Client 19 $Step
    [int]$offset = 0
    $menu = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $count = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    if ($menu -ne 0 -or $revision -lt 0 -or $count -ne 46) { throw "Invalid inventory header for $Step" }
    $slots = @(for ($i=0; $i -lt $count; $i++) { Read-Stack $packet ([ref]$offset) })
    $carried = Read-Stack $packet ([ref]$offset)
    if ($offset -ne $packet.Length) { throw "Trailing inventory bytes for $Step" }
    [pscustomobject]@{ Revision = $revision; Slots = $slots; Carried = $carried }
}

function Assert-QuickStack($Stack, [int]$Item, [int]$Count, [string]$Step) {
    if ($Stack.Item -ne $Item -or $Stack.Count -ne $Count) {
        throw "${Step}: expected $Item × $Count, got $($Stack.Item) × $($Stack.Count)"
    }
}

function Assert-QuickBag($Bag, [hashtable]$Expected, [string]$Step,
                       [int]$CarriedItem = 0, [int]$CarriedCount = 0) {
    for ($slot=0; $slot -lt 46; $slot++) {
        $stack = if ($Expected.ContainsKey($slot)) { $Expected[$slot] } else { @(0,0) }
        Assert-QuickStack $Bag.Slots[$slot] $stack[0] $stack[1] "$Step slot $slot"
    }
    Assert-QuickStack $Bag.Carried $CarriedItem $CarriedCount "$Step cursor"
}

function Click-QuickBag($Client, [int]$Revision, [byte]$Slot, [byte]$Mode, [string]$Step) {
    $payload = [byte[]](@(0) + [PinguinTests.WireClient]::VarInt($Revision) + @(0,$Slot,0,$Mode,0,0))
    Write-SurvivalPacket $Client 18 $payload
    Read-QuickBag $Client $Step
}

function Assert-RevisionAdvanced($Before, $After, [string]$Step) {
    if ($After.Revision -eq $Before.Revision) { throw "Revision did not advance for $Step" }
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'gamemode=survival', 'daylight_cycle=false'
    ))
    $name = 'PingQuickMove'
    $identity = [Guid]::NewGuid()
    $server = Start-SurvivalServer
    $client = Connect-Survival $name $identity
    Assert-Bag $client 0 0 'initial empty bag'

    $server.Process.StandardInput.WriteLine("give $name log 4")
    $initial = Read-QuickBag $client 'four logs on hotbar'
    Assert-QuickBag $initial @{36 = @(175,4)} 'given logs'

    $toStorage = Click-QuickBag $client $initial.Revision 36 1 'shift hotbar to storage'
    Assert-RevisionAdvanced $initial $toStorage 'shift hotbar to storage'
    Assert-QuickBag $toStorage @{9 = @(175,4)} 'logs moved from 36 to 9'

    $stale = Click-QuickBag $client $initial.Revision 9 1 'stale shift click'
    if ($stale.Revision -ne $toStorage.Revision) { throw 'Stale click changed inventory revision' }
    Assert-QuickBag $stale @{9 = @(175,4)} 'stale click leaves logs in storage'

    $fromStorage = Click-QuickBag $client $stale.Revision 9 1 'shift storage to hotbar'
    Assert-RevisionAdvanced $stale $fromStorage 'shift storage to hotbar'
    Assert-QuickBag $fromStorage @{36 = @(175,4)} 'logs moved from 9 to 36'

    $picked = Click-QuickBag $client $fromStorage.Revision 36 0 'pick up logs'
    Assert-RevisionAdvanced $fromStorage $picked 'pick up logs'
    Assert-QuickBag $picked @{} 'logs on cursor' 175 4

    $grid = Click-QuickBag $client $picked.Revision 1 0 'place logs in crafting grid'
    Assert-RevisionAdvanced $picked $grid 'place logs in crafting grid'
    Assert-QuickBag $grid @{0 = @(75,4); 1 = @(175,4)} 'four-log recipe preview'

    $crafted = Click-QuickBag $client $grid.Revision 0 1 'shift craft all logs'
    Assert-RevisionAdvanced $grid $crafted 'shift craft all logs'
    $plankSlots = @(9..44 | Where-Object { $crafted.Slots[$_].Item -eq 75 })
    if ($plankSlots.Count -ne 1) { throw 'Expected exactly one stack of crafted planks' }
    $result = @{}
    $result[$plankSlots[0]] = @(75,16)
    Assert-QuickBag $crafted $result 'four crafts yield 16 planks with no leftover logs'
    'PASS: Shift-click moved a whole stack both ways, rejected a stale revision, and crafted 16 planks from four logs'

    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
    $server = Start-SurvivalServer
    $client = Connect-Survival $name $identity
    $restored = Read-QuickBag $client 'inventory after restart'
    Assert-QuickBag $restored $result 'one persisted plank stack, empty grid, cursor and remaining slots'
    'PASS: restart retained exactly 16 planks in the same slot and did not duplicate ingredients or output'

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
    if ($work.Parent.FullName.TrimEnd('\','/') -eq $temp -and $work.Name.StartsWith('pinguin-quickmove-')) {
        $work.Delete($true)
    }
}
