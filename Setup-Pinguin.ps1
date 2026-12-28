#Requires -Version 7.2
[CmdletBinding()]
param(
    [string]$JavaPath,
    [switch]$AcceptMinecraftEula
)

$ErrorActionPreference = 'Stop'
$registry = Join-Path $PSScriptRoot 'registry-779.txt'
if (Test-Path -LiteralPath $registry -PathType Leaf) {
    Write-Output 'Pingüin is ready. Run pinguin.exe from this directory.'
    return
}

if (!$JavaPath) {
    $JavaPath = (Get-Command java.exe -ErrorAction SilentlyContinue).Source
    if (!$JavaPath -and $env:JAVA_HOME) { $JavaPath = Join-Path $env:JAVA_HOME 'bin/java.exe' }
}
if (!$JavaPath -or !(Test-Path -LiteralPath $JavaPath -PathType Leaf)) {
    throw 'Java 25 is required for setup. Install Temurin 25 or pass -JavaPath to your Java 25 executable.'
}
$JavaPath = (Resolve-Path -LiteralPath $JavaPath).Path
$version = & $JavaPath --version
if ($LASTEXITCODE -ne 0 -or ($version -join ' ') -notmatch '\b25(?:\.|\s|$)') {
    throw 'The official 26.4.1 server requires Java 25 for registry setup.'
}
if (!$AcceptMinecraftEula) {
    Write-Host 'Setup downloads the official server and runs it once on 127.0.0.1.'
    Write-Host 'Review the Minecraft EULA at https://www.minecraft.net/en-us/eula.'
    if ((Read-Host 'Type yes to accept the EULA for this temporary local server') -ne 'yes') { return }
}

$work = [IO.Directory]::CreateTempSubdirectory('pinguin-registry-')
$process = $null
try {
    $jar = Join-Path $work.FullName 'server.jar'
    Invoke-WebRequest -Uri 'https://piston-data.mojang.com/v1/objects/20079a472e74225dc17f924ae69eb7710b372f58/server.jar' -OutFile $jar
    if ((Get-FileHash -LiteralPath $jar -Algorithm SHA256).Hash -ne 'CA9FF6A1B27E603D4ABB3660EB00884019675471F8CFE99A4F4659D2C79FFA96') {
        throw 'The downloaded 26.4.1 server failed its SHA-256 check.'
    }
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
    try { $probe.Start(); $port = $probe.LocalEndpoint.Port }
    finally { $probe.Stop() }
    'eula=true' | Set-Content -LiteralPath (Join-Path $work.FullName 'eula.txt')
    @"
server-ip=127.0.0.1
server-port=$port
enable-rcon=false
enable-query=false
online-mode=false
enforce-secure-profile=false
white-list=false
network-compression-threshold=-1
view-distance=2
simulation-distance=2
"@ | Set-Content -LiteralPath (Join-Path $work.FullName 'server.properties')

    $info = [Diagnostics.ProcessStartInfo]::new($JavaPath)
    $info.WorkingDirectory = $work.FullName
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    foreach ($argument in '-Xms64M','-Xmx1024M','-jar',$jar,'nogui') { $info.ArgumentList.Add($argument) }
    $process = [Diagnostics.Process]::Start($info)
    $output = $process.StandardOutput.ReadToEndAsync()
    $errors = $process.StandardError.ReadToEndAsync()
    if (!('PinguinTests.WireClient' -as [type])) { Add-Type -Path (Join-Path $PSScriptRoot 'tests/WireClient.cs') }
    $deadline = [DateTime]::UtcNow.AddSeconds(45)
    $ready = $false
    while ([DateTime]::UtcNow -lt $deadline -and !$process.HasExited) {
        try {
            $status = [PinguinTests.WireClient]::QueryStatusAsync('127.0.0.1',$port).GetAwaiter().GetResult() | ConvertFrom-Json
            if ($status.version.protocol -ne 779) { throw 'Unexpected local server protocol.' }
            $ready = $true
            break
        } catch [Net.Sockets.SocketException],[IO.EndOfStreamException] { Start-Sleep -Milliseconds 250 }
    }
    if (!$ready) {
        if ($process.HasExited) {
            Write-Warning ($output.GetAwaiter().GetResult())
            Write-Warning ($errors.GetAwaiter().GetResult())
        }
        throw 'The temporary Minecraft server did not become ready.'
    }
    & (Join-Path $PSScriptRoot 'scripts/import-registries.ps1') -Port $port -OutputPath $registry
    Write-Output 'Setup complete. Run pinguin.exe from this directory.'
} finally {
    if ($process) {
        if (!$process.HasExited) {
            $process.StandardInput.WriteLine('stop')
            if (!$process.WaitForExit(10000)) { $process.Kill(); $process.WaitForExit() }
        }
        $process.Dispose()
    }
    $root = [IO.Path]::GetTempPath().TrimEnd('\','/')
    if ($work.Parent.FullName.TrimEnd('\','/') -eq $root -and $work.Name.StartsWith('pinguin-registry-')) {
        $work.Delete($true)
    }
}
