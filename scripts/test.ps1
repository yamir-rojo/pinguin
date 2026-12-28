#Requires -Version 7.2
[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release', 'Profile', 'ReleaseNative', 'ReleasePortable')]
    [string]$Profile = 'Debug',
    [ValidateRange(1, 65535)]
    [int]$Port,
    [switch]$Gameplay
)

$ErrorActionPreference = 'Stop'
$project = Split-Path -Parent $PSScriptRoot
& (Join-Path $PSScriptRoot 'build.ps1') -Profile $Profile
if (!$PSBoundParameters.ContainsKey('Port')) {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    try {
        $listener.Start()
        $Port = $listener.LocalEndpoint.Port
    } finally {
        $listener.Stop()
    }
}

$exe = Join-Path $project "build/$Profile/pinguin.exe"
if ($Gameplay) {
    foreach ($name in 'Terrain','Survival','Workbench','Gravity','Furnace','Fauna','Light','Water','Progression','Lava','Armor','Storage','Farming','Growth','QuickMove','Recipes','Rules','Automation','Collector','Vegetables','NaturalLava','SideHopper','Beetroot','DropPhysics','SkyLight','Burning','UtilityRecipes') {
        & (Join-Path $project "Test-$name.ps1") -ServerPath $exe
    }
    & (Join-Path $project 'Test-Farming.ps1') -Hoe iron_hoe -ServerPath $exe
    & (Join-Path $project 'Test-Automation.ps1') -Kiln -ServerPath $exe
    & (Join-Path $project 'Test-Furnace.ps1') -Placed -LavaFuel -ServerPath $exe
    return
}
& (Join-Path $project 'Test-Pinguin.ps1') -Port $Port -ServerPath $exe
& (Join-Path $project 'Test-Admin.ps1') -Port $Port -ServerPath $exe
& (Join-Path $project 'Test-Multiplayer.ps1') -ServerPath $exe
