[CmdletBinding()]
param(
    [string]$ServerPath = (Join-Path $PSScriptRoot '../build/Release/pinguin.exe'),
    [ValidateRange(1, 100)][int]$Runs = 5,
    [ValidateRange(100, 60000)][int]$IdleMilliseconds = 2000,
    [ValidatePattern('\.json$')]
    [string]$OutputPath = (Join-Path $PSScriptRoot '../benchmarks/windows-local.json')
)

$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $ServerPath).Path
$exeHash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash

if (-not ('PinguinBenchmarkMemory' -as [type])) {
    Add-Type @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class PinguinBenchmarkMemory {
    [StructLayout(LayoutKind.Sequential)]
    public struct Counters {
        public uint Size, PageFaultCount;
        public UIntPtr PeakWorkingSet, WorkingSet, QuotaPeakPagedPool, QuotaPagedPool;
        public UIntPtr QuotaPeakNonpagedPool, QuotaNonpagedPool, Pagefile, PeakPagefile;
        public UIntPtr PrivateCommit, PrivateWorkingSet, SharedCommit;
    }

    [DllImport("psapi.dll", SetLastError = true)]
    private static extern bool GetProcessMemoryInfo(IntPtr process, out Counters counters, uint size);

    public static Counters Read(IntPtr process) {
        if (!GetProcessMemoryInfo(process, out Counters counters, (uint)Marshal.SizeOf<Counters>())) {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
        return counters;
    }
}
'@
}

function Get-LoopbackPort {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try { return $listener.LocalEndpoint.Port } finally { $listener.Stop() }
}

function Connect-BenchmarkServer([Diagnostics.Process]$Process, [int]$Port) {
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($wait.ElapsedMilliseconds -lt 5000) {
        if ($Process.HasExited) { throw "Pingüin exited before opening port $Port." }
        $client = [Net.Sockets.TcpClient]::new()
        $attempt = [Threading.CancellationTokenSource]::new(15)
        try {
            $null = $client.ConnectAsync([Net.IPAddress]::Loopback, $Port, $attempt.Token).AsTask().GetAwaiter().GetResult()
            return $client
        } catch [Net.Sockets.SocketException], [OperationCanceledException] {
            $client.Dispose()
            Start-Sleep -Milliseconds 5
        } finally { $attempt.Dispose() }
    }
    throw "Pingüin did not open port $Port."
}

function Read-VarInt([IO.Stream]$Stream) {
    $value = 0
    for ($shift = 0; $shift -lt 35; $shift += 7) {
        $byte = $Stream.ReadByte()
        if ($byte -lt 0) { throw 'Unexpected end of a protocol frame.' }
        if ($shift -eq 28 -and $byte -gt 15) { throw 'VarInt exceeds 32 bits.' }
        $value = $value -bor (($byte -band 127) -shl $shift)
        if ($byte -lt 128) { return $value }
    }
    throw 'Invalid VarInt.'
}

function Measure-ProtocolStartup([Diagnostics.Process]$Process, [int]$Port, [Diagnostics.Stopwatch]$Clock) {
    $client = Connect-BenchmarkServer $Process $Port
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = 3000
        $stream.WriteTimeout = 3000
        $hostBytes = [Text.Encoding]::ASCII.GetBytes('localhost')
        # 779 is VarInt 0x8B 0x06.
        $handshake = @(0, 139, 6, $hostBytes.Length) + $hostBytes + @(($Port -shr 8), ($Port -band 255), 1)
        $stream.Write([byte[]](@($handshake.Length) + $handshake + @(1, 0)))
        $length = Read-VarInt $stream
        if ($length -lt 3 -or $length -gt 65536) { throw "Invalid status frame length $length." }
        $frame = [byte[]]::new($length)
        $stream.ReadExactly($frame)
        $statusMs = $Clock.Elapsed.TotalMilliseconds
        if ($frame[0] -ne 0) { throw 'Expected a status response.' }

        $ping = [byte[]](9, 1, 17, 34, 51, 68, 85, 102, 119, 136)
        $stream.Write($ping)
        $pong = [byte[]]::new($ping.Length)
        $stream.ReadExactly($pong)
        $pongMs = $Clock.Elapsed.TotalMilliseconds
        if ([Convert]::ToHexString($ping) -cne [Convert]::ToHexString($pong)) { throw 'Invalid pong echo.' }

        $body = [IO.MemoryStream]::new($frame)
        try {
            $body.Position = 1
            $jsonLength = Read-VarInt $body
            if ($jsonLength -ne $body.Length - $body.Position) { throw 'Invalid status JSON length.' }
            $status = [Text.Encoding]::UTF8.GetString($frame, [int]$body.Position, $jsonLength) | ConvertFrom-Json
            if ($status.version.protocol -ne 779 -or $status.players.online -ne 0) {
                throw 'Expected a protocol 779 server with no players.'
            }
        } finally { $body.Dispose() }
        return [ordered]@{ statusMs = $statusMs; pongMs = $pongMs }
    } finally { $client.Dispose() }
}

function Get-Median([double[]]$Values) {
    $sorted = @($Values | Sort-Object)
    $middle = [int][Math]::Floor($sorted.Length / 2)
    if ($sorted.Length % 2) { return $sorted[$middle] }
    return ($sorted[$middle - 1] + $sorted[$middle]) / 2
}

$samples = @(
    for ($run = 1; $run -le $Runs; $run++) {
        $port = Get-LoopbackPort
        $work = [IO.Directory]::CreateTempSubdirectory('pinguin-bench-')
        $server = [Diagnostics.Process]::new()
        $started = $false
        try {
            $server.StartInfo.FileName = $exe
            $server.StartInfo.ArgumentList.Add([string]$port)
            $server.StartInfo.WorkingDirectory = $work.FullName
            $server.StartInfo.CreateNoWindow = $true
            $server.StartInfo.UseShellExecute = $false
            $server.StartInfo.RedirectStandardOutput = $true
            $server.StartInfo.RedirectStandardError = $true
            $clock = [Diagnostics.Stopwatch]::StartNew()
            $started = $server.Start()
            $startup = Measure-ProtocolStartup $server $port $clock

            Start-Sleep -Milliseconds 500
            $server.Refresh()
            $cpuStart = $server.TotalProcessorTime.TotalMilliseconds
            $idle = [Diagnostics.Stopwatch]::StartNew()
            Start-Sleep -Milliseconds $IdleMilliseconds
            $server.Refresh()
            $cpuMs = $server.TotalProcessorTime.TotalMilliseconds - $cpuStart
            $idleMs = $idle.Elapsed.TotalMilliseconds
            $memory = [PinguinBenchmarkMemory]::Read($server.Handle)
            [pscustomobject]@{
                run = $run
                startupStatusMs = $startup.statusMs
                startupPongMs = $startup.pongMs
                idleWindowMs = $idleMs
                idleCpuMs = $cpuMs
                idleCpuPercentOfOneLogicalCpu = $cpuMs / $idleMs * 100
                residentBytes = $memory.WorkingSet.ToUInt64()
                privateCommitBytes = $memory.PrivateCommit.ToUInt64()
                privateResidentBytes = $memory.PrivateWorkingSet.ToUInt64()
            }
        } finally {
            if ($started -and !$server.HasExited) {
                $server.Kill()
                $server.WaitForExit()
            }
            $server.Dispose()
            $world = Join-Path $work.FullName "pinguin-$port.world"
            if (Test-Path -LiteralPath $world -PathType Leaf) { Remove-Item -LiteralPath $world }
            $work.Delete()
        }
    }
)

$medians = [ordered]@{}
foreach ($metric in $samples[0].PSObject.Properties.Name) {
    if ($metric -ne 'run') { $medians[$metric] = Get-Median ($samples.$metric) }
}

$processors = @(Get-CimInstance -ClassName Win32_Processor)
$report = [ordered]@{
    measuredAtUtc = [DateTime]::UtcNow.ToString('o')
    executable = [IO.Path]::GetFileName($exe)
    executableSha256 = $exeHash
    windowsVersion = [Environment]::OSVersion.Version.ToString()
    cpuModel = @($processors.Name)
    logicalProcessors = ($processors | Measure-Object NumberOfLogicalProcessors -Sum).Sum
    protocol = 779
    configuredIdleWindowMs = $IdleMilliseconds
    medians = $medians
    runs = $samples
}

[IO.File]::WriteAllText([IO.Path]::GetFullPath($OutputPath), ($report | ConvertTo-Json -Depth 5) + "`n")
$samples | Export-Csv -LiteralPath ([IO.Path]::ChangeExtension($OutputPath, 'csv'))
$medians
