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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-workbench-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$client = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Read-Contents($Client, [int]$Window, [string]$Step) {
    [byte[]]$packet = Read-SurvivalPacket $Client 19 $Step
    [int]$offset = 0
    $menu = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $size = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    if ($menu -ne $Window -or $revision -lt 0 -or $size -ne 46) {
        throw "Unexpected window, revision or slot count for $Step. Window $menu, revision $revision, size $size."
    }
    $slots = @(for ($i=0; $i -lt $size; $i++) { Read-Stack $packet ([ref]$offset) })
    $carried = Read-Stack $packet ([ref]$offset)
    if ($offset -ne $packet.Length) { throw "Unexpected trailing inventory bytes for $Step" }
    return [pscustomobject]@{ Revision = $revision; Slots = $slots; Carried = $carried }
}

function Assert-Stack($Stack, [int]$Item, [int]$Count, [string]$Step) {
    if ($Stack.Item -ne $Item -or $Stack.Count -ne $Count) {
        throw "Unexpected stack for $Step. Expected item $Item count $Count. Got item $($Stack.Item) count $($Stack.Count)."
    }
}

function Click-Workbench($Client, $Contents, [byte]$Slot, [byte]$Button = 0) {
    $request = [byte[]](@(2) + [PinguinTests.WireClient]::VarInt($Contents.Revision) + @(0,$Slot,$Button,0,0,0))
    Write-SurvivalPacket $Client 18 $request
    $update = Read-Contents $Client 2 "workbench click on slot $Slot"
    if ($update.Revision -eq $Contents.Revision) { throw "Workbench click did not advance revision at slot $Slot" }
    return $update
}

function Use-Block($Client, [string]$Position, [byte]$Sequence) {
    $request = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,$Sequence))
    Write-SurvivalPacket $Client 66 $request
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63', 'gamemode=survival'
    ))
    $server = Start-SurvivalServer
    $name = 'PingWorkbench'
    $identity = [Guid]::NewGuid()
    $client = Connect-Survival $name $identity
    Assert-Bag $client 0 0 'initial survival inventory'
    if ([Convert]::ToHexString($client.SpawnPosition[8..15]) -ne '4050C00000000000') {
        throw 'The procedural workbench world did not spawn at Y=67'
    }

    $server.Process.StandardInput.WriteLine("give $name table 1")
    $contents = Read-Contents $client 0 'give workbench'
    Assert-Stack $contents.Slots[36] 417 1 'workbench in first hotbar slot'
    $server.Process.StandardInput.WriteLine("give $name planks 3")
    $contents = Read-Contents $client 0 'give planks'
    Assert-Stack $contents.Slots[37] 75 3 'planks in second hotbar slot'
    $server.Process.StandardInput.WriteLine("give $name stick 2")
    $contents = Read-Contents $client 0 'give sticks'
    Assert-Stack $contents.Slots[38] 1083 2 'sticks in third hotbar slot'

    $support = '0000008000000042' # (2, 66, 0)
    $table = '0000008000000043'   # (2, 67, 0)
    Use-Block $client $support 40
    Assert-Block $client $table 6866 'workbench placement'
    $contents = Read-Contents $client 0 'consume placed workbench'
    Assert-Stack $contents.Slots[36] 0 0 'empty first hotbar slot after placement'

    Use-Block $client $table 41
    [byte[]]$open = Read-SurvivalPacket $client 61 'open workbench'
    [int]$offset = 0
    $window = [PinguinTests.WireClient]::ReadVarInt($open, [ref]$offset)
    $type = [PinguinTests.WireClient]::ReadVarInt($open, [ref]$offset)
    if ($window -ne 2 -or $type -ne 13 -or $offset -ge $open.Length) {
        throw "Expected a titled 3×3 crafting menu in window 2, got window $window and type $type."
    }
    $contents = Read-Contents $client 2 'initial workbench contents'
    for ($slot=0; $slot -le 9; $slot++) { Assert-Stack $contents.Slots[$slot] 0 0 "empty workbench slot $slot" }
    Assert-Stack $contents.Slots[37] 0 0 'empty first workbench hotbar slot'
    Assert-Stack $contents.Slots[38] 75 3 'planks in workbench hotbar'
    Assert-Stack $contents.Slots[39] 1083 2 'sticks in workbench hotbar'
    Assert-Stack $contents.Carried 0 0 'empty cursor when opening'

    $contents = Click-Workbench $client $contents 38
    Assert-Stack $contents.Carried 75 3 'picked up planks'
    Assert-Stack $contents.Slots[38] 0 0 'plank stack moved out of hotbar'
    foreach ($slot in 1,2,3) {
        $contents = Click-Workbench $client $contents $slot 1
        Assert-Stack $contents.Slots[$slot] 75 1 "single plank in grid slot $slot"
    }
    Assert-Stack $contents.Carried 0 0 'all planks transferred'
    Assert-Stack $contents.Slots[0] 0 0 'incomplete recipe with only planks'

    $contents = Click-Workbench $client $contents 39
    Assert-Stack $contents.Carried 1083 2 'picked up sticks'
    Assert-Stack $contents.Slots[39] 0 0 'stick stack moved out of hotbar'
    foreach ($slot in 5,8) {
        $contents = Click-Workbench $client $contents $slot 1
        Assert-Stack $contents.Slots[$slot] 1083 1 "single stick in grid slot $slot"
    }
    Assert-Stack $contents.Carried 0 0 'all sticks transferred'
    Assert-Stack $contents.Slots[0] 1050 1 'wood pick preview'

    $contents = Click-Workbench $client $contents 0
    Assert-Stack $contents.Carried 1050 1 'crafted wood pick on cursor'
    for ($slot=0; $slot -le 9; $slot++) { Assert-Stack $contents.Slots[$slot] 0 0 "consumed workbench slot $slot" }

    $contents = Click-Workbench $client $contents 37
    Assert-Stack $contents.Slots[37] 1050 1 'crafted pick transferred to first hotbar slot'
    Assert-Stack $contents.Carried 0 0 'cursor empty after transferring pick'

    Write-SurvivalPacket $client 19 ([byte[]](2))
    Assert-Bag $client 1050 1 'closed workbench with pick retained'
    'PASS: procedural survival workbench placement, 3×3 menu, wood pick crafting, transfer and close'

    $block = [Convert]::FromHexString('0000004000000042')
    Write-SurvivalPacket $client 41 ([byte[]](@(0) + $block + @(1,62)))
    Start-Sleep -Milliseconds 425
    Write-SurvivalPacket $client 41 ([byte[]](@(2) + $block + @(1,63)))
    $worn = Read-Contents $client 0 'tool use'
    if ($worn.Slots[36].Damage -ne 1) { throw 'Tool wear was not synchronized' }
    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = Start-SurvivalServer
    $client = Connect-Survival $name $identity
    $worn = Read-Contents $client 0 'persistent wear'
    if ($worn.Slots[36].Item -ne 1050 -or $worn.Slots[36].Damage -ne 1) { throw 'Wear was lost at restart' }
    'PASS: worn pick retains damage component after restart'

    $server.Process.StandardInput.WriteLine("clear $name")
    Assert-Bag $client 0 0 'clear before forging'
    $server.Process.StandardInput.WriteLine("give $name iron 10")
    Assert-Bag $client 1041 10 'forging ingots'
    $server.Process.StandardInput.WriteLine("give $name stick 1")
    [void](Read-Contents $client 0 'sword handle')
    Use-Block $client $table 70
    [void](Read-SurvivalPacket $client 61 'reopen workbench')
    $contents = Read-Contents $client 2 'forge'
    $contents = Click-Workbench $client $contents 37
    foreach ($slot in 1,3,4,5,6,7,8,9) { $contents = Click-Workbench $client $contents $slot 1 }
    Assert-Stack $contents.Slots[0] 1104 1 'chestplate preview'
    $contents = Click-Workbench $client $contents 37
    $contents = Click-Workbench $client $contents 0
    $contents = Click-Workbench $client $contents 39
    Assert-Stack $contents.Slots[39] 1104 1 'forged chestplate'
    $contents = Click-Workbench $client $contents 37
    foreach ($slot in 3,6) { $contents = Click-Workbench $client $contents $slot 1 }
    $contents = Click-Workbench $client $contents 38
    $contents = Click-Workbench $client $contents 9
    Assert-Stack $contents.Slots[0] 1068 1 'right-aligned iron sword preview'
    $contents = Click-Workbench $client $contents 0
    Assert-Stack $contents.Carried 1068 1 'forged iron sword'
    foreach ($slot in 0..9) { Assert-Stack $contents.Slots[$slot] 0 0 'forging consumed all ingredients' }
    'PASS: forged an iron chestplate and sword from ten ingots and one stick'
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
    foreach ($path in $settings,$world) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
    }
    $config.Delete()
    $work.Delete()
}
