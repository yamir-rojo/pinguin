#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateRange(1,65535)]
    [int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe'),
    [hashtable[]]$Recipes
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

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-recipes-')
$config = $work.CreateSubdirectory('config')
$settings = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port-terrain1-survival.world"
$pending = @{}
$server = $null
$client = $null

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Read-RecipeContents([int]$Window, [string]$Step) {
    [byte[]]$data = Read-SurvivalPacket $client 19 $Step
    [int]$offset = 0
    $menu = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $revision = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    $size = [PinguinTests.WireClient]::ReadVarInt($data, [ref]$offset)
    if ($menu -ne $Window -or $revision -lt 0 -or $size -ne 46) { throw "Wrong inventory header for $Step" }
    $slots = @(for ($i=0; $i -lt $size; $i++) { Read-Stack $data ([ref]$offset) })
    $carried = Read-Stack $data ([ref]$offset)
    if ($offset -ne $data.Length) { throw "Trailing inventory bytes for $Step" }
    return [pscustomobject]@{ Revision = $revision; Slots = $slots; Carried = $carried }
}

function Assert-RecipeStack($Stack, [int]$Item, [int]$Count, [string]$Step) {
    if ($Stack.Item -ne $Item -or $Stack.Count -ne $Count) {
        throw "Wrong stack for $Step. Expected item $Item × $Count, got item $($Stack.Item) × $($Stack.Count)."
    }
}

function Click-RecipeSlot($Contents, [byte]$Slot, [byte]$Button = 0) {
    $request = [byte[]](@(2) + [PinguinTests.WireClient]::VarInt($Contents.Revision) + @(0,$Slot,$Button,0,0,0))
    Write-SurvivalPacket $client 18 $request
    $updated = Read-RecipeContents 2 "click on workbench slot $Slot"
    if ($updated.Revision -eq $Contents.Revision) { throw "No new revision for workbench slot $Slot" }
    return $updated
}

function Use-RecipeBlock([string]$Position, [byte]$Sequence) {
    $request = [byte[]](@(0) + [Convert]::FromHexString($Position) + @(1) +
        [Convert]::FromHexString('3F0000003F8000003F000000') + @(0,0,$Sequence))
    Write-SurvivalPacket $client 66 $request
}

function Assert-RecipeBalance($Contents, [int]$HotbarStart, $Recipe) {
    $outputSlot = $HotbarStart + $Recipe.Inputs.Count
    for ($i=0; $i -lt $Contents.Slots.Count; $i++) {
        if ($i -ge $HotbarStart -and $i -lt $outputSlot) {
            $ingredient = $Recipe.Inputs[$i-$HotbarStart]
            Assert-RecipeStack $Contents.Slots[$i] $ingredient.Item 1 "$($Recipe.Name) ingredient remainder"
        } elseif ($i -eq $outputSlot) {
            Assert-RecipeStack $Contents.Slots[$i] $Recipe.Output $Recipe.Count "$($Recipe.Name) crafted result"
        } else {
            Assert-RecipeStack $Contents.Slots[$i] 0 0 "$($Recipe.Name) empty slot $i"
        }
    }
    Assert-RecipeStack $Contents.Carried 0 0 "$($Recipe.Name) empty cursor"
}

try {
    [IO.File]::WriteAllLines($settings, [string[]]@(
        "port=$Port", 'generator=procedural', 'seed=12345', 'sea_level=63',
        'generate_vegetation=false', 'gamemode=survival'
    ))
    $name = 'PingRecipes'
    $table = '0000008000000043' # (2, 67, 0)
    $server = Start-SurvivalServer
    $client = Connect-Survival $name ([Guid]::NewGuid())
    Assert-Bag $client 0 0 'fresh inventory'

    $server.Process.StandardInput.WriteLine("give $name table 1")
    Assert-Bag $client 417 1 'workbench item'
    Use-RecipeBlock '0000008000000042' 60
    Assert-Block $client $table 6866 'placed workbench'
    Assert-Bag $client 0 0 'workbench item consumed'

    if (!$PSBoundParameters.ContainsKey('Recipes')) {
        $ring = @(1,2,3,4,6,7,8,9)
        $recipes = @(
            @{ Name = 'hopper'; Output = 857; Count = 1; Inputs = @(
                @{ Key = 'iron'; Item = 1041; Slots = @(1,3,4,6,8) }
                @{ Key = 'barrel'; Item = 1532; Slots = @(5) }
            ) }
            @{ Name = 'barrel'; Output = 1532; Count = 1; Inputs = @(@{ Key = 'planks'; Item = 75; Slots = $ring }) }
            @{ Name = 'furnace'; Output = 419; Count = 1; Inputs = @(@{ Key = 'cobblestone'; Item = 74; Slots = $ring }) }
            @{ Name = 'wooden hoe'; Output = 1052; Count = 1; Inputs = @(
                @{ Key = 'planks'; Item = 75; Slots = @(2,3) }
                @{ Key = 'stick'; Item = 1083; Slots = @(6,9) }
            ) }
            @{ Name = 'bread'; Output = 1090; Count = 1; Inputs = @(@{ Key = 'wheat'; Item = 1089; Slots = @(4,5,6) }) }
            @{ Name = 'bone meal'; Output = 1239; Count = 3; Inputs = @(@{ Key = 'bone'; Item = 1240; Slots = @(9) }) }
        )
    }

    $sequence = 61
    foreach ($recipe in $recipes) {
        for ($i=0; $i -lt $recipe.Inputs.Count; $i++) {
            $ingredient = $recipe.Inputs[$i]
            $amount = $ingredient.Slots.Count + 1
            $server.Process.StandardInput.WriteLine("give $name $($ingredient.Key) $amount")
            $bag = Read-RecipeContents 0 "$($recipe.Name) ingredient grant"
            Assert-RecipeStack $bag.Slots[36+$i] $ingredient.Item $amount "$($recipe.Name) granted stack"
        }

        Use-RecipeBlock $table $sequence
        $sequence++
        [byte[]]$open = Read-SurvivalPacket $client 61 'open 3×3 workbench'
        if ($open.Length -lt 3 -or $open[0] -ne 2 -or $open[1] -ne 13) {
            throw 'Expected the 3×3 crafting menu'
        }
        $contents = Read-RecipeContents 2 "$($recipe.Name) initial workbench"
        for ($i=0; $i -lt $recipe.Inputs.Count; $i++) {
            $ingredient = $recipe.Inputs[$i]
            $hotbar = 37 + $i
            $contents = Click-RecipeSlot $contents $hotbar
            foreach ($slot in $ingredient.Slots) {
                $contents = Click-RecipeSlot $contents $slot 1
                Assert-RecipeStack $contents.Slots[$slot] $ingredient.Item 1 "$($recipe.Name) grid slot $slot"
            }
            Assert-RecipeStack $contents.Carried $ingredient.Item 1 "$($recipe.Name) one extra ingredient"
            $contents = Click-RecipeSlot $contents $hotbar
        }
        Assert-RecipeStack $contents.Slots[0] $recipe.Output $recipe.Count "$($recipe.Name) preview"
        $contents = Click-RecipeSlot $contents 0
        Assert-RecipeStack $contents.Carried $recipe.Output $recipe.Count "$($recipe.Name) output pickup"
        $contents = Click-RecipeSlot $contents (37 + $recipe.Inputs.Count)
        Assert-RecipeBalance $contents 37 $recipe

        Write-SurvivalPacket $client 19 ([byte[]](2))
        $bag = Read-RecipeContents 0 "$($recipe.Name) inventory after closing"
        Assert-RecipeBalance $bag 36 $recipe
        "PASS: $($recipe.Name) consumed exactly its recipe, preserved surplus, and retained its output"
        $server.Process.StandardInput.WriteLine("clear $name")
        Assert-Bag $client 0 0 "$($recipe.Name) cleanup"
    }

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
