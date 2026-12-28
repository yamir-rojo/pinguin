#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1,65535)]
    [int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe'),
    [switch]$Placed,
    [switch]$LavaFuel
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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-furnace-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$first = $null
$second = $null
# Placed furnace (1,67,0), or the built-in furnace (-2,67,2).
$furnacePosition = if ($Placed) { '0000004000000043' } else { 'FFFFFF8000002043' }
$fuel = if ($LavaFuel) {
    @{ Name = 'lava_bucket'; Item = 1153; Duration = 20000; Residue = 1151; ResidueCount = 1 }
} else {
    @{ Name = 'coal'; Item = 1033; Duration = 1600; Residue = 0; ResidueCount = 0 }
}

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Connect-26Dot4([string]$Name, [Guid]$Identity) {
    $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, 778).GetAwaiter().GetResult()
    try {
        [void]$client.LoginAsync($Name, $Identity).GetAwaiter().GetResult()
        return $client
    } catch {
        $client.Dispose()
        throw
    }
}

function Read-FurnaceContent([byte[]]$Payload) {
    [int]$offset = 0
    $window = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
    $size = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
    if ($window -ne 3 -or $revision -lt 0 -or $size -ne 39) {
        throw "Unexpected furnace content header. Window $window, revision $revision, size $size."
    }
    $slots = @(for ($i=0; $i -lt $size; $i++) { Read-Stack $Payload ([ref]$offset) })
    $carried = Read-Stack $Payload ([ref]$offset)
    if ($offset -ne $Payload.Length) { throw 'Trailing bytes in furnace inventory' }
    return [pscustomobject]@{ Revision = $revision; Slots = $slots; Carried = $carried }
}

function Read-FurnaceData([byte[]]$Payload, [int[]]$Data) {
    [int]$offset = 0
    $window = [PinguinTests.WireClient]::ReadVarInt($Payload, [ref]$offset)
    if ($window -ne 3 -or $Payload.Length -ne $offset + 4) { throw 'Invalid furnace property packet' }
    $property = ([int]$Payload[$offset] -shl 8) -bor $Payload[$offset+1]
    $value = ([int]$Payload[$offset+2] -shl 8) -bor $Payload[$offset+3]
    if ($property -ge $Data.Count -or $value -gt 32767) { throw 'Invalid furnace property or value' }
    $Data[$property] = $value
}

function Wait-Furnace($View, [scriptblock]$Until, [string]$Step, [int]$Seconds = 6) {
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.Elapsed.TotalSeconds -lt $Seconds) {
        if (& $Until $View) { return }
        try {
            $packet = $View.Client.ReadAsync().GetAwaiter().GetResult()
        } catch {
            throw "While waiting for $Step. $($_.Exception.GetBaseException().Message)"
        }
        if ($packet.Id -eq 19) { $View.Content = Read-FurnaceContent $packet.Payload }
        if ($packet.Id -eq 20) { Read-FurnaceData $packet.Payload $View.Data }
    }
    throw "Furnace timed out during $Step, properties [$($View.Data -join ',')]."
}

function Use-FurnaceBlock($Client, [string]$Position, [byte]$Sequence) {
    $use = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,$Sequence))
    Write-SurvivalPacket $Client 66 $use
}

function Open-Furnace($Client, [byte]$Sequence) {
    Use-FurnaceBlock $Client $furnacePosition $Sequence
    [byte[]]$screen = Read-SurvivalPacket $Client 61 'open furnace'
    [int]$offset = 0
    $window = [PinguinTests.WireClient]::ReadVarInt($screen, [ref]$offset)
    $type = [PinguinTests.WireClient]::ReadVarInt($screen, [ref]$offset)
    if ($window -ne 3 -or $type -ne 15 -or $offset -ge $screen.Length) {
        throw "Expected a titled furnace window. Got window $window and menu type $type."
    }
    $view = [pscustomobject]@{ Client = $Client; Content = $null; Data = [int[]](-1,-1,-1,-1) }
    Wait-Furnace $view { param($v) $null -ne $v.Content } 'initial furnace content'
    return $view
}

function Click-Furnace($View, [byte]$Slot) {
    $revision = $View.Content.Revision
    $request = [byte[]](@(3) + [PinguinTests.WireClient]::VarInt($revision) + @(0,$Slot,0,0,0,0))
    Write-SurvivalPacket $View.Client 18 $request
    Wait-Furnace $View { param($v) $v.Content.Revision -ne $revision } "furnace click on slot $Slot"
}

function Assert-FurnaceStack($Stack, [int]$Item, [int]$Count, [string]$Step) {
    if ($Stack.Item -ne $Item -or $Stack.Count -ne $Count) {
        throw "Unexpected stack for $Step. Expected $Item × $Count, got $($Stack.Item) × $($Stack.Count)."
    }
}

function Assert-Burning($View, [string]$Step) {
    if ($View.Data[0] -le 0 -or $View.Data[0] -gt $fuel.Duration -or $View.Data[1] -ne $fuel.Duration -or
        $View.Data[2] -le 0 -or $View.Data[2] -ge 200 -or $View.Data[3] -ne 200) {
        throw "Unexpected burn or cook properties for $Step. Got [$($View.Data -join ',')]."
    }
    Assert-FurnaceStack $View.Content.Slots[0] 1040 1 "$Step raw iron"
    Assert-FurnaceStack $View.Content.Slots[1] $fuel.Residue $fuel.ResidueCount "$Step consumed fuel"
    Assert-FurnaceStack $View.Content.Slots[2] 0 0 "$Step unfinished output"
}

try {
    $configuration = @(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63', 'gamemode=survival'
    )
    if ($Placed) { $configuration += 'generate_vegetation=false' }
    [IO.File]::WriteAllLines($settings, [string[]]$configuration)
    $firstIdentity = [Guid]::NewGuid()
    $secondIdentity = [Guid]::NewGuid()
    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingFurnaceA' $firstIdentity
    $second = Connect-26Dot4 'PingFurnaceB' $secondIdentity
    Assert-Bag $first 0 0 '779 initial survival inventory'
    Assert-Bag $second 0 0 '778 initial survival inventory'
    if ($Placed) {
        $server.Process.StandardInput.WriteLine('give PingFurnaceA furnace 1')
        Assert-Bag $first 419 1 'furnace item granted'
        Use-FurnaceBlock $first '0000004000000042' 69 # Ground (1,66,0).
        Assert-Block $first $furnacePosition 6884 '779 sees placed furnace'
        Assert-Block $second $furnacePosition 6884 '778 sees placed furnace'
        Assert-Bag $first 0 0 'placing the furnace consumed one item'
        'PASS: a survival player can place a furnace at (1,67,0)'
    }
    $server.Process.StandardInput.WriteLine('give PingFurnaceA raw_iron 1')
    Assert-Bag $first 1040 1 'raw iron given'
    $server.Process.StandardInput.WriteLine("give PingFurnaceA $($fuel.Name) 1")
    [void](Read-SurvivalPacket $first 19 'fuel given')

    $a = Open-Furnace $first 70
    $b = Open-Furnace $second 71
    for ($slot=0; $slot -lt 3; $slot++) {
        Assert-FurnaceStack $a.Content.Slots[$slot] 0 0 "fresh 779 furnace slot $slot"
        Assert-FurnaceStack $b.Content.Slots[$slot] 0 0 "fresh 778 furnace slot $slot"
    }
    Assert-FurnaceStack $a.Content.Slots[30] 1040 1 'raw iron in first furnace hotbar slot'
    Assert-FurnaceStack $a.Content.Slots[31] $fuel.Item 1 'fuel in second furnace hotbar slot'
    Assert-FurnaceStack $b.Content.Slots[30] 0 0 'second player has an independent hotbar'

    Click-Furnace $a 30
    Assert-FurnaceStack $a.Content.Carried 1040 1 'picked up raw iron'
    Click-Furnace $a 0
    Assert-FurnaceStack $a.Content.Slots[0] 1040 1 'raw iron placed in input'
    Click-Furnace $a 31
    Assert-FurnaceStack $a.Content.Carried $fuel.Item 1 'picked up fuel'
    Click-Furnace $a 1
    foreach ($view in $a,$b) {
        Wait-Furnace $view {
            param($v)
            $v.Data[0] -gt 0 -and $v.Data[1] -eq $fuel.Duration -and $v.Data[2] -ge 12 -and
                $v.Data[3] -eq 200 -and $v.Content.Slots[1].Item -eq $fuel.Residue -and
                $v.Content.Slots[1].Count -eq $fuel.ResidueCount
        } 'shared furnace progress'
        Assert-Burning $view 'shared furnace progress'
    }
    $checkpoint = [Math]::Max($a.Data[2], $b.Data[2])
    $burnCheckpoint = [Math]::Min($a.Data[0], $b.Data[0])
    'PASS: shared fuel consumption and 200-tick progress in 778 and 779'

    $first.Dispose()
    $first = $null
    $second.Dispose()
    $second = $null
    Stop-SurvivalServer $server
    $server = $null
    if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing saved survival world for furnace restart' }

    $server = Start-SurvivalServer
    $first = Connect-Survival 'PingFurnaceA' $firstIdentity
    $second = Connect-26Dot4 'PingFurnaceB' $secondIdentity
    Assert-Bag $first 0 0 'furnace ingredients stayed out of the 779 player inventory'
    Assert-Bag $second 0 0 '778 player inventory retained independently'
    $a = Open-Furnace $first 72
    $b = Open-Furnace $second 73
    foreach ($view in $a,$b) {
        Wait-Furnace $view { param($v) -1 -notin $v.Data } 'restored furnace properties'
        Assert-Burning $view 'restored furnace'
        if ($view.Data[2] -lt $checkpoint -or $view.Data[0] -gt $burnCheckpoint) {
            throw "Furnace progress or remaining burn time reset after restart. Checkpoint $checkpoint/$burnCheckpoint, restored $($view.Data[2])/$($view.Data[0])."
        }
    }
    'PASS: partial cook progress, input, and burn time survived a graceful restart'

    if ($LavaFuel) {
        Click-Furnace $a 1
        Assert-FurnaceStack $a.Content.Carried 1151 1 'retrieved the persisted empty bucket'
        Wait-Furnace $b { param($v) $v.Content.Slots[1].Count -eq 0 } 'shared empty bucket removal'
        Assert-FurnaceStack $b.Content.Carried 0 0 'second viewer received no duplicate bucket'
        Click-Furnace $a 30
        Assert-FurnaceStack $a.Content.Slots[30] 1151 1 'empty bucket moved into player hotbar'
        Assert-FurnaceStack $a.Content.Carried 0 0 'cursor empty after empty bucket transfer'
        'PASS: lava burn lasts 20,000 ticks, preserves one empty bucket across restart, and allows its removal'
    }

    foreach ($view in $a,$b) {
        Wait-Furnace $view { param($v) $v.Content.Slots[2].Item -eq 1041 } 'smelted iron ingot' 16
        Assert-FurnaceStack $view.Content.Slots[0] 0 0 'input consumed exactly once'
        Assert-FurnaceStack $view.Content.Slots[2] 1041 1 'one iron ingot in shared output'
    }
    Click-Furnace $b 2
    Assert-FurnaceStack $b.Content.Carried 1041 1 '778 player picked up iron ingot'
    Wait-Furnace $a { param($v) $v.Content.Slots[2].Count -eq 0 } 'shared output removal'
    Assert-FurnaceStack $a.Content.Carried 0 0 '779 player did not receive a duplicate ingot'
    Click-Furnace $b 30
    Assert-FurnaceStack $b.Content.Slots[30] 1041 1 'iron ingot transferred into player hotbar'
    Assert-FurnaceStack $b.Content.Carried 0 0 'cursor empty after iron ingot transfer'
    Write-SurvivalPacket $first 19 ([byte[]](3))
    Write-SurvivalPacket $second 19 ([byte[]](3))
    Assert-Bag $first $fuel.Residue $fuel.ResidueCount '779 player inventory after closing'
    Assert-Bag $second 1041 1 '778 player retained one iron ingot after closing'
    'PASS: shared output smelted once, withdrawn by 778, and retained after closing'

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
