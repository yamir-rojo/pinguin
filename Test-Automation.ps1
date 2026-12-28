#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1,65535)]
    [int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe'),
    [switch]$Kiln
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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-automation-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$first = $null
$second = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Connect-AutomationObserver([Guid]$Identity) {
    $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, 778).GetAwaiter().GetResult()
    try {
        [void]$client.LoginAsync('PingAutoB', $Identity).GetAwaiter().GetResult()
        return $client
    } catch {
        $client.Dispose()
        throw
    }
}

function Use-AutomationBlock($Client, [string]$Position, [byte]$Sequence) {
    $request = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,$Sequence))
    Write-SurvivalPacket $Client 66 $request
}

function Read-AutomationMenu(
    $Client, [int]$StorageSlots, [string]$Step,
    [int]$Window = 1, [int[]]$Items = @(75), [byte[]]$Payload
) {
    [byte[]]$data = if ($PSBoundParameters.ContainsKey('Payload')) { $Payload } else {
        Read-SurvivalPacket $Client 19 $Step
    }
    [int]$offset = 0
    $window = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $size = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    if ($window -ne $Window -or $revision -lt 0 -or $size -ne $StorageSlots + 36) {
        throw "Wrong automation menu for $Step. Window $window, revision $revision, size $size."
    }
    $stored = 0
    $bag = 0
    $firstSlot = -1
    $slots = [object[]]::new($size)
    for ($i=0; $i -lt $size; $i++) {
        $stack = Read-Stack $data ([ref]$offset)
        $slots[$i] = $stack
        if (!$stack.Count) { continue }
        if ($stack.Item -notin $Items) { throw "Unexpected item $($stack.Item) for $Step" }
        if ($i -lt $StorageSlots) {
            $stored += $stack.Count
            if ($firstSlot -lt 0) { $firstSlot = $i }
        } else {
            $bag += $stack.Count
        }
    }
    $carried = Read-Stack $data ([ref]$offset)
    if ($carried.Count -ne 0 -or $offset -ne $data.Length -or ($stored + $bag) -gt 4) {
        throw "Wrong carried stack, payload, or item balance for $Step"
    }
    return [pscustomobject]@{ Revision = $revision; Stored = $stored; Bag = $bag; FirstSlot = $firstSlot; Slots = $slots }
}

function Open-AutomationMenu(
    $Client, [string]$Position, [byte]$Sequence, [int]$Type, [int]$StorageSlots,
    [int]$Window = 1, [int[]]$Items = @(75)
) {
    Use-AutomationBlock $Client $Position $Sequence
    [byte[]]$screen = Read-SurvivalPacket $Client 61 'open automation container'
    if ($screen.Length -lt 3 -or $screen[0] -ne $Window -or $screen[1] -ne $Type -or $screen[2] -ne 8) {
        throw "Expected a titled menu of type $Type in window $Window"
    }
    return (Read-AutomationMenu $Client $StorageSlots 'opened automation container' -Window $Window -Items $Items)
}

function Assert-AutomationBalance($Menu, [int]$Stored, [int]$Bag, [string]$Step) {
    if ($Menu.Stored -ne $Stored -or $Menu.Bag -ne $Bag) {
        throw "Wrong plank balance for $Step. Expected $Stored stored and $Bag in player inventory; got $($Menu.Stored) and $($Menu.Bag)."
    }
}

function Wait-AutomationBalance($Client, [int]$Stored, [int]$Bag, [string]$Step) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    for ($i=0; $i -lt 32 -and $timer.Elapsed.TotalSeconds -lt 12; $i++) {
        $state = Read-AutomationMenu $Client 27 $Step
        if ($state.Stored -eq $Stored -and $state.Bag -eq $Bag) { return $state }
    }
    throw "No matching plank balance for $Step"
}

function Shift-AutomationStack($Client, $Menu, [byte]$Slot) {
    $request = [byte[]](@(1) + [PinguinTests.WireClient]::VarInt($Menu.Revision) + @(0,$Slot,0,1,0,0))
    Write-SurvivalPacket $Client 18 $request
}

function Wait-KilnMenu(
    $Client, [int]$StorageSlots, [int]$Window, [int[]]$Items,
    [scriptblock]$MatchesState, [string]$Step
) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $inbox = $pending[$Client]
    while ($timer.Elapsed.TotalSeconds -lt 16) {
        $packet = $null
        for ($i=0; $i -lt $inbox.Count; $i++) {
            if ($inbox[$i].Id -ne 19) { continue }
            $packet = $inbox[$i]
            $inbox.RemoveAt($i)
            break
        }
        if (!$packet) {
            $remaining = [TimeSpan]::FromSeconds(16) - $timer.Elapsed
            if ($remaining -le [TimeSpan]::Zero) { break }
            try { $packet = $Client.ReadAsync().WaitAsync($remaining).GetAwaiter().GetResult() }
            catch { throw "While waiting for $Step. $($_.Exception.GetBaseException().Message)" }
        }
        if ($packet.Id -ne 19) { continue }
        if ($packet.Payload[0] -ne $Window) {
            if ($Window -eq 0) { continue } # A final update from the menu being closed.
            throw "Wrong window while waiting for $Step"
        }
        $menu = Read-AutomationMenu $Client $StorageSlots $Step -Window $Window -Items $Items -Payload $packet.Payload
        if (& $MatchesState $menu) { return $menu }
    }
    throw "Missing $Step"
}

function Close-KilnMenu($Client, [byte]$Window) {
    Write-SurvivalPacket $Client 19 ([byte[]]($Window))
    $bag = Wait-KilnMenu $Client 10 0 @(1404,1405,1033) { param($menu) $true } 'return to player inventory'
    Assert-AutomationBalance $bag 0 0 'empty inventory after closing'
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival'
    ))
    $firstIdentity = [Guid]::NewGuid()
    $secondIdentity = [Guid]::NewGuid()
    $base = '0000004000000042'   # (1,66,0)
    $lower = '0000004000000043'  # (1,67,0)
    $hopper = '0000004000000044' # (1,68,0)
    $upper = '0000004000000045'  # (1,69,0)
    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingAutoA' $firstIdentity
    $second = Connect-AutomationObserver $secondIdentity
    Assert-Bag $first 0 0 'initial 779 inventory'
    Assert-Bag $second 0 0 'initial 778 inventory'

    if ($Kiln) {
        $oven = $upper
        $inputHopper = '0000004000000046' # (1,70,0)
        $sequence = 90
        foreach ($place in @(
            @{ Key = 'barrel'; Item = 1532; State = 24929; Against = $base; Position = $lower }
            @{ Key = 'hopper'; Item = 857; State = 13493; Against = $lower; Position = $hopper }
            @{ Key = 'furnace'; Item = 419; State = 6884; Against = $hopper; Position = $oven }
            @{ Key = 'hopper'; Item = 857; State = 13493; Against = $oven; Position = $inputHopper }
        )) {
            $server.Process.StandardInput.WriteLine("give PingAutoA $($place.Key) 1")
            Assert-Bag $first $place.Item 1 "granted $($place.Key)"
            Use-AutomationBlock $first $place.Against $sequence
            $sequence++
            Assert-Block $first $place.Position $place.State "779 placed $($place.Key)"
            Assert-Block $second $place.Position $place.State "778 saw $($place.Key)"
            Assert-Bag $first 0 0 "$($place.Key) consumed on placement"
        }

        $server.Process.StandardInput.WriteLine('give PingAutoA potato 1')
        Assert-Bag $first 1404 1 'raw potato granted'
        $server.Process.StandardInput.WriteLine('give PingAutoA coal 1')
        [void](Read-SurvivalPacket $first 19 'coal granted')
        $inputMenu = Open-AutomationMenu $first $inputHopper 94 17 5 -Items @(1404,1033)
        Assert-AutomationBalance $inputMenu 0 2 'initial input hopper'
        if ($inputMenu.Slots[32].Item -ne 1404 -or $inputMenu.Slots[33].Item -ne 1033) {
            throw 'Expected raw potato and coal in the first two hotbar slots'
        }
        $ovenMenu = Open-AutomationMenu $second $oven 95 15 3 -Window 3 -Items @(1404,1033,1405)
        Assert-AutomationBalance $ovenMenu 0 0 'empty placed furnace'
        Shift-AutomationStack $first $inputMenu 32
        [void](Wait-KilnMenu $second 3 3 @(1404,1033,1405) {
            param($menu) $menu.Slots[0].Item -eq 1404 -and $menu.Slots[0].Count -eq 1
        } 'upper hopper transfers one potato to the furnace input')
        $inputMenu = Wait-KilnMenu $first 5 1 @(1404,1033) {
            param($menu) $menu.Stored -eq 0 -and $menu.Bag -eq 1
        } 'upper hopper drains the raw potato'
        Shift-AutomationStack $first $inputMenu 33
        [void](Wait-KilnMenu $first 5 1 @(1033) {
            param($menu) $menu.Stored -eq 0 -and $menu.Bag -eq 0
        } 'upper hopper transfers the coal')
        [void](Wait-KilnMenu $second 3 3 @(1404,1033,1405) {
            param($menu) $menu.Slots[0].Item -eq 1404 -and $menu.Slots[1].Count -eq 0
        } 'single fuel item consumed')
        Close-KilnMenu $first 1
        Close-KilnMenu $second 3
        $outputMenu = Open-AutomationMenu $first $hopper 96 17 5 -Items @(1405)
        $receiver = Open-AutomationMenu $second $lower 97 2 27 -Items @(1405)
        Assert-AutomationBalance $outputMenu 0 0 'empty output hopper'
        Assert-AutomationBalance $receiver 0 0 'empty receiver'
        [void](Wait-KilnMenu $first 5 1 @(1405) {
            param($menu) $menu.Stored -eq 1 -and $menu.Bag -eq 0
        } 'lower hopper receives one baked potato')
        [void](Wait-KilnMenu $second 27 1 @(1405) {
            param($menu) $menu.Stored -eq 1 -and $menu.Bag -eq 0
        } 'receiver gets the baked potato automatically')
        'PASS: input hopper fuels and supplies the furnace; output hopper delivers one baked potato to the barrel'

        Stop-SurvivalServer $server
        $server = $null
        $first.Dispose()
        $first = $null
        $second.Dispose()
        $second = $null
        if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing saved kiln world' }
        $pending.Clear()
        $server = Start-SurvivalServer
        $first = Connect-Survival 'PingAutoA' $firstIdentity
        $second = Connect-AutomationObserver $secondIdentity
        Assert-Bag $first 0 0 'sender empty after kiln restart'
        Assert-Bag $second 0 0 'receiver empty after kiln restart'
        $receiver = Open-AutomationMenu $second $lower 98 2 27 -Items @(1405)
        Assert-AutomationBalance $receiver 1 0 'one restored baked potato'
        foreach ($station in @(
            @{ Position = $inputHopper; Type = 17; Size = 5; Window = 1 }
            @{ Position = $oven; Type = 15; Size = 3; Window = 3 }
            @{ Position = $hopper; Type = 17; Size = 5; Window = 1 }
        )) {
            $menu = Open-AutomationMenu $first $station.Position $sequence $station.Type $station.Size -Window $station.Window -Items @(1404,1405,1033)
            $sequence++
            Assert-AutomationBalance $menu 0 0 'restored empty intermediate station'
            Close-KilnMenu $first $station.Window
        }
        'PASS: the baked potato survives restart without duplicates in the barrel, furnace or hoppers'
        Stop-SurvivalServer $server
        $server = $null
        return
    }

    $placements = @(
        @{ Key = 'barrel'; Item = 1532; State = 24929; Against = $base; Position = $lower }
        @{ Key = 'hopper'; Item = 857; State = 13493; Against = $lower; Position = $hopper }
        @{ Key = 'barrel'; Item = 1532; State = 24929; Against = $hopper; Position = $upper }
    )
    $sequence = 90
    foreach ($place in $placements) {
        $server.Process.StandardInput.WriteLine("give PingAutoA $($place.Key) 1")
        Assert-Bag $first $place.Item 1 "granted $($place.Key)"
        Use-AutomationBlock $first $place.Against $sequence
        $sequence++
        Assert-Block $first $place.Position $place.State "779 placed $($place.Key)"
        Assert-Block $second $place.Position $place.State "778 saw $($place.Key)"
        Assert-Bag $first 0 0 "$($place.Key) consumed on placement"
    }
    $buffer = Open-AutomationMenu $second $hopper 93 17 5
    Assert-AutomationBalance $buffer 0 0 'initial five-slot hopper'
    Write-SurvivalPacket $second 19 ([byte[]](1))
    Assert-Bag $second 0 0 'closing empty hopper'
    'PASS: two barrels and a five-slot downward hopper can be stacked in survival'

    $server.Process.StandardInput.WriteLine('give PingAutoA planks 4')
    Assert-Bag $first 75 4 'four planks to transport'
    $sender = Open-AutomationMenu $first $upper 94 2 27
    $receiver = Open-AutomationMenu $second $lower 95 2 27
    Assert-AutomationBalance $sender 0 4 'initial upper barrel'
    Assert-AutomationBalance $receiver 0 0 'initial lower barrel'
    Shift-AutomationStack $first $sender 54
    [void](Wait-AutomationBalance $second 4 0 'lower barrel receives four planks automatically')
    [void](Wait-AutomationBalance $first 0 0 'upper barrel drained')
    'PASS: four planks travel from the upper barrel to the lower barrel without a player moving them'

    Stop-SurvivalServer $server
    $server = $null
    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing saved automation world' }
    $pending.Clear()

    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingAutoA' $firstIdentity
    $second = Connect-AutomationObserver $secondIdentity
    Assert-Bag $first 0 0 'sender inventory after restart'
    Assert-Bag $second 0 0 'receiver inventory after restart'
    $sender = Open-AutomationMenu $first $upper 96 2 27
    $receiver = Open-AutomationMenu $second $lower 97 2 27
    Assert-AutomationBalance $sender 0 0 'restored empty upper barrel'
    Assert-AutomationBalance $receiver 4 0 'restored lower barrel'
    Write-SurvivalPacket $first 19 ([byte[]](1))
    Assert-Bag $first 0 0 'closing restored upper barrel'
    $buffer = Open-AutomationMenu $first $hopper 98 17 5
    Assert-AutomationBalance $buffer 0 0 'restored empty hopper'
    Write-SurvivalPacket $first 19 ([byte[]](1))
    Assert-Bag $first 0 0 'closing restored hopper'

    $witness = Open-AutomationMenu $first $lower 99 2 27
    Assert-AutomationBalance $witness 4 0 'both clients agree on restored total'
    Shift-AutomationStack $second $receiver $receiver.FirstSlot
    $afterTake = Read-AutomationMenu $second 27 'retrieve stored planks'
    Assert-AutomationBalance $afterTake 0 4 'collector receives exactly four planks'
    [void](Wait-AutomationBalance $first 0 0 'witness sees lower barrel emptied')
    Write-SurvivalPacket $second 19 ([byte[]](1))
    Assert-Bag $second 75 4 'collected planks retained' -Slot 44
    'PASS: restart preserves exactly four planks with empty source and hopper; retrieval stays synchronized'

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
