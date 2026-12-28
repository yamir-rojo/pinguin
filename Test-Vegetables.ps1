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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-vegetables-')
$settings = Join-Path $work.CreateSubdirectory('config').FullName 'server.conf'
$pending = @{}
$server = $null
$client = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Use-VegetableBlock($Client, [string]$Position, [int]$Sequence) {
    $request = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0) +
        [PinguinTests.WireClient]::VarInt($Sequence))
    Write-SurvivalPacket $Client 66 $request
}

function Harvest-Vegetable($Client, [string]$Position, [int]$Sequence, [string]$Step) {
    $request = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [PinguinTests.WireClient]::VarInt($Sequence))
    Write-SurvivalPacket $Client 41 $request
    Assert-Block $Client $Position 0 $Step
}

function Assert-Harvest($Client, [int]$Carrots, [int]$Potatoes, [string]$Step) {
    [byte[]]$packet = Read-SurvivalPacket $Client 19 $Step
    [int]$offset = 0
    $menu = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $size = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    if ($menu -ne 0 -or $revision -lt 0 -or $size -ne 46) {
        throw "Invalid vegetable inventory header for $Step"
    }
    $actualCarrots = 0
    $actualPotatoes = 0
    for ($i=0; $i -lt $size; $i++) {
        $stack = Read-Stack $packet ([ref]$offset)
        if ($stack.Item -eq 1403) { $actualCarrots += $stack.Count }
        elseif ($stack.Item -eq 1404) { $actualPotatoes += $stack.Count }
        elseif ($stack.Count -ne 0) { throw "Unexpected item $($stack.Item) during $Step" }
    }
    $cursor = Read-Stack $packet ([ref]$offset)
    if ($cursor.Count -ne 0 -or $offset -ne $packet.Length) {
        throw "Unexpected cursor or trailing inventory data for $Step"
    }
    if ($actualCarrots -ne $Carrots -or $actualPotatoes -ne $Potatoes) {
        throw "${Step}: expected $Carrots carrots/$Potatoes potatoes, got $actualCarrots/$actualPotatoes"
    }
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival', 'daylight_cycle=false'
    ))
    $identity = [Guid]::NewGuid()
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingVegetables' $identity
    Assert-Bag $client 0 0 'initial empty bag'

    $vegetables = @(
        @{ Name='carrot'; Item=1403; First=12815; Soil='0000004000000042'; Crop='0000004000000043' },
        @{ Name='potato'; Item=1404; First=12823; Soil='FFFFFFC000000042'; Crop='FFFFFFC000000043' }
    )
    $seq = 60
    $server.Process.StandardInput.WriteLine('give PingVegetables wooden_hoe 1')
    Assert-Bag $client 1052 1 'wooden hoe granted'
    foreach ($vegetable in $vegetables) {
        Use-VegetableBlock $client $vegetable.Soil ($seq++)
        Assert-Block $client $vegetable.Soil 6875 "tilled $($vegetable.Name) soil"
        Assert-Bag $client 1052 1 'hoe retained after tilling'
    }
    $server.Process.StandardInput.WriteLine('clear PingVegetables')
    Assert-Bag $client 0 0 'hoe removed before planting'

    foreach ($vegetable in $vegetables) {
        $server.Process.StandardInput.WriteLine("give PingVegetables $($vegetable.Name) 1")
        Assert-Bag $client $vegetable.Item 1 "one $($vegetable.Name) granted"
        Use-VegetableBlock $client $vegetable.Soil ($seq++)
        Assert-Block $client $vegetable.Crop $vegetable.First "$($vegetable.Name) planted at age zero"
        Assert-Bag $client 0 0 "$($vegetable.Name) consumed when planted"
    }
    Harvest-Vegetable $client $vegetables[0].Crop ($seq++) 'immature carrot removed'
    Assert-Bag $client 1403 1 'immature crop yields one carrot'
    Use-VegetableBlock $client $vegetables[0].Soil ($seq++)
    Assert-Block $client $vegetables[0].Crop 12815 'returned carrot replanted'
    Assert-Bag $client 0 0 'replant consumed the returned carrot'

    $server.Process.StandardInput.WriteLine('give PingVegetables bone_meal 14')
    Assert-Bag $client 1239 14 'fertilizer granted'
    $remaining = 14
    foreach ($vegetable in $vegetables) {
        for ($age=1; $age -le 7; $age++) {
            Use-VegetableBlock $client $vegetable.Crop ($seq++)
            Assert-Block $client $vegetable.Crop ($vegetable.First+$age) "$($vegetable.Name) grew to age $age"
            $remaining--
            $item = if ($remaining -gt 0) { 1239 } else { 0 }
            Assert-Bag $client $item $remaining 'one bone meal consumed'
        }
    }
    'PASS: both vegetables plant at age zero and each use of bone meal advances one age; immature carrot yields one'

    $client.Dispose()
    $client = $null
    Stop-SurvivalServer $server
    $server = $null
    $server = Start-SurvivalServer
    $client = Connect-Survival 'PingVegetables' $identity
    Assert-Bag $client 0 0 'seeds and fertilizer stayed consumed after restart'

    Harvest-Vegetable $client $vegetables[0].Crop ($seq++) 'mature carrot removed after restart'
    Assert-Harvest $client 3 0 'mature carrot yield'
    Harvest-Vegetable $client $vegetables[1].Crop ($seq++) 'mature potato removed after restart'
    Assert-Harvest $client 3 3 'mature carrot and potato yields'
    'PASS: both mature crops survived restart and yielded three vegetables each'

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
    if ($work.Parent.FullName.TrimEnd('\','/') -eq $temp -and $work.Name.StartsWith('pinguin-vegetables-')) {
        $work.Delete($true)
    }
}
