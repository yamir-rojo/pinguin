[CmdletBinding()]
param(
    [string]$ServerPath = (Join-Path $PSScriptRoot '../build/Release/pinguin.exe'),
    [string]$Players = '1,2,5,10,25,50,100',
    [ValidateRange(1, 12)][int]$JoinBatch = 8,
    [ValidateRange(0, 120)][int]$WarmupSeconds = 11,
    [ValidateRange(1, 60)][int]$Samples = 5,
    [ValidateRange(0, 20)][int]$MovesPerSecond = 5,
    [ValidateRange(0, 20)][int]$ChurnRounds = 3,
    [ValidateRange(1, 20)][double]$MinTps = 19.8,
    [ValidateRange(0.01, 1000)][double]$MaxP99 = 50,
    [ValidateRange(1, 4096)][int]$MaxPrivateMiB = 512,
    [string]$OutputDirectory = (Join-Path $PSScriptRoot '../benchmarks/results')
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$exe = (Resolve-Path -LiteralPath $ServerPath).Path
$exeHash = (Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash
$clientSource = Join-Path $PSScriptRoot '../tests/WireClient.cs'
$counts = @($Players.Split(',') | ForEach-Object {
    $count = 0
    if (![int]::TryParse($_.Trim(), [ref]$count) -or $count -lt 1 -or $count -gt 128) {
        throw 'Players must be a comma-separated list of counts from 1 to 128.'
    }
    $count
} | Sort-Object -Unique)
$limits = [ordered]@{
    minTps10 = $MinTps
    maxP99MsExclusive = $MaxP99
    maxPrivateCommitBytes = [long]$MaxPrivateMiB * 1MB
    minMovementRatio = 0.9
}

if (-not ('PinguinTests.WireClient' -as [type])) { Add-Type -Path $clientSource }
if (-not ('PinguinLoadObserver' -as [type])) {
    Add-Type @'
using System;
using System.Collections.Concurrent;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;

public sealed class PinguinLoadObserver {
    [StructLayout(LayoutKind.Sequential)]
    public struct Counters {
        public uint Size, PageFaultCount;
        public UIntPtr PeakWorkingSet, WorkingSet, QuotaPeakPagedPool, QuotaPagedPool;
        public UIntPtr QuotaPeakNonpagedPool, QuotaNonpagedPool, Pagefile, PeakPagefile;
        public UIntPtr PrivateCommit, PrivateWorkingSet, SharedCommit;
    }

    [DllImport("psapi.dll", SetLastError = true)]
    private static extern bool GetProcessMemoryInfo(IntPtr process, out Counters counters, uint size);

    private readonly Process process;
    private readonly ConcurrentQueue<string> metrics = new ConcurrentQueue<string>();
    private readonly ConcurrentQueue<string> log = new ConcurrentQueue<string>();

    public PinguinLoadObserver(Process process) {
        this.process = process;
        process.OutputDataReceived += (_, evt) => Receive(evt.Data);
        process.ErrorDataReceived += (_, evt) => Record(evt.Data);
        process.BeginOutputReadLine();
        process.BeginErrorReadLine();
    }

    private void Record(string value) {
        if (value == null) return;
        log.Enqueue(value);
        while (log.Count > 100) log.TryDequeue(out _);
    }

    private void Receive(string value) {
        Record(value);
        if (value == null) return;
        if (value.StartsWith("TPS ") || value.StartsWith("MSPT ") || value.StartsWith("NET ")) {
            metrics.Enqueue(value);
        }
    }

    public string Query(string command, string prefix) {
        process.StandardInput.WriteLine(command);
        process.StandardInput.Flush();
        var wait = Stopwatch.StartNew();
        while (wait.ElapsedMilliseconds < 5000 && !process.HasExited) {
            if (metrics.TryDequeue(out string line) && line.StartsWith(prefix, StringComparison.Ordinal)) {
                return line;
            }
            Thread.Sleep(5);
        }
        throw new InvalidOperationException("Server did not return " + prefix + ". Output: " + Tail());
    }

    public string Tail() { return string.Join(Environment.NewLine, log.ToArray()); }

    public Counters Memory() {
        if (!GetProcessMemoryInfo(process.Handle, out Counters value, (uint)Marshal.SizeOf<Counters>())) {
            throw new Win32Exception(Marshal.GetLastWin32Error());
        }
        return value;
    }
}
'@
}

function Get-LoopbackPort {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    try { return $listener.LocalEndpoint.Port } finally { $listener.Stop() }
}

function Wait-ForListener {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    while ($clock.ElapsedMilliseconds -lt 5000) {
        if ($server.HasExited) { throw "Pingüin exited at startup. $($observer.Tail())" }
        $socket = [Net.Sockets.TcpClient]::new()
        $attempt = [Threading.CancellationTokenSource]::new(20)
        try {
            $null = $socket.ConnectAsync([Net.IPAddress]::Loopback, $port, $attempt.Token).AsTask().GetAwaiter().GetResult()
            return
        } catch [Net.Sockets.SocketException], [OperationCanceledException] {
            Start-Sleep -Milliseconds 5
        } finally {
            $attempt.Dispose()
            $socket.Dispose()
        }
    }
    throw "Pingüin did not listen on port $port. $($observer.Tail())"
}

function Wait-Task([Threading.Tasks.Task]$Task) {
    return $Task.WaitAsync([TimeSpan]::FromSeconds(30)).GetAwaiter().GetResult()
}

function Assert-Clients {
    foreach ($entry in $clients) {
        if (!$entry.pump.IsCompleted) { continue }
        if ($entry.pump.IsFaulted) { throw "$($entry.name) disconnected. $($entry.pump.Exception)" }
        throw "$($entry.name) disconnected during load."
    }
}

function Add-Players([int]$Count) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    for ($remaining = $Count; $remaining -gt 0; $remaining -= $batch) {
        $batch = [Math]::Min($remaining, $JoinBatch)
        $pending = @()
        try {
            for ($i = 0; $i -lt $batch; $i++) {
                $script:serial++
                $connect = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $port)
                $pending += [pscustomobject]@{
                    name = ('Load{0:D6}' -f $script:serial)
                    uuid = [Guid]::Parse(('00000000-0000-4000-8000-{0:x12}' -f $script:serial))
                    connect = $connect
                    client = $null
                    login = $null
                    attached = $false
                }
            }
            $null = Wait-Task ([Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]]$pending.connect))
            foreach ($entry in $pending) {
                $entry.client = $entry.connect.GetAwaiter().GetResult()
                $entry.login = $entry.client.LoginAsync($entry.name, $entry.uuid)
            }
            $null = Wait-Task ([Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]]$pending.login))
            foreach ($entry in $pending) {
                $pump = $entry.client.PumpAsync($cancel.Token)
                $clients.Add([pscustomobject]@{ name = $entry.name; client = $entry.client; pump = $pump })
                $entry.attached = $true
            }
        } finally {
            foreach ($entry in $pending) {
                if ($entry.attached) { continue }
                if (!$entry.client -and $entry.connect.IsCompletedSuccessfully) {
                    $entry.client = $entry.connect.GetAwaiter().GetResult()
                }
                if ($entry.client) { $entry.client.Dispose() }
            }
        }
        Assert-Clients
    }
    return $clock.Elapsed.TotalMilliseconds
}

function Remove-Players([int]$Count) {
    $removed = @(
        for ($i = 0; $i -lt $Count; $i++) {
            $entry = $clients[0]
            $clients.RemoveAt(0)
            $entry.client.Dispose()
            $entry.pump
        }
    )
    # A transport error is expected when disposal interrupts a pending read.
    if ($removed.Count) {
        try { $null = Wait-Task ([Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]]$removed)) }
        catch {
            $cause = $_.Exception.GetBaseException()
            if ($cause -isnot [ObjectDisposedException] -and $cause -isnot [OperationCanceledException] -and
                $cause -isnot [IO.IOException] -and $cause -isnot [Net.Sockets.SocketException]) { throw }
        }
    }
}

function Run-Activity([int]$Milliseconds) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    if ($clients.Count -eq 0 -or $MovesPerSecond -eq 0) {
        Start-Sleep -Milliseconds $Milliseconds
        Assert-Clients
        return @{ moves = 0; durationMs = $clock.Elapsed.TotalMilliseconds }
    }
    $interval = 1000.0 / $MovesPerSecond
    $sent = 0
    while ($clock.Elapsed.TotalMilliseconds -lt $Milliseconds) {
        Assert-Clients
        $script:moveStep++
        # Four steps in each direction cross the X=16 chunk boundary twice per cycle.
        $wave = $script:moveStep % 8
        $x = if ($wave -le 4) { 0.5 + 4 * $wave } else { 0.5 + 4 * (8 - $wave) }
        $payload = [byte[]]::new(25)
        $offset = 0
        foreach ($coordinate in @($x, 64.0, 0.5)) {
            $bits = [BitConverter]::DoubleToInt64Bits($coordinate)
            [BitConverter]::GetBytes([Net.IPAddress]::HostToNetworkOrder($bits)).CopyTo($payload, $offset)
            $offset += 8
        }
        $payload[24] = 1
        $sends = @(foreach ($entry in $clients) { $entry.client.SendAsync(30, $payload) })
        $null = Wait-Task ([Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]]$sends))
        $sent++
        $remaining = [Math]::Min($Milliseconds, $sent * $interval) - $clock.Elapsed.TotalMilliseconds
        if ($remaining -gt 0) { Start-Sleep -Milliseconds ([int][Math]::Ceiling($remaining)) }
    }
    return @{ moves = $sent; durationMs = $clock.Elapsed.TotalMilliseconds }
}

function Read-Metric([string]$Command, [string]$Prefix, [string[]]$Keys) {
    $line = $observer.Query($Command, "$Prefix ")
    $values = @{}
    foreach ($pair in [regex]::Matches($line, '([A-Za-z][A-Za-z0-9_]*)=([0-9]+(?:\.[0-9]+)?)')) {
        $values[$pair.Groups[1].Value] = [double]::Parse($pair.Groups[2].Value, [Globalization.CultureInfo]::InvariantCulture)
    }
    foreach ($key in $Keys) {
        if (!$values.ContainsKey($key)) { throw "Missing $key in $line" }
    }
    return $values
}

function Read-Sample([int]$PlayerCount, [string]$Phase, [int]$Index, $Activity, [double]$JoinMs) {
    Assert-Clients
    $probe = [Diagnostics.Stopwatch]::StartNew()
    $status = Wait-Task ([PinguinTests.WireClient]::QueryStatusAsync('127.0.0.1', $port)) | ConvertFrom-Json
    $statusMs = $probe.Elapsed.TotalMilliseconds
    if ($status.players.online -ne $PlayerCount) {
        throw "Server reported $($status.players.online) players instead of $PlayerCount."
    }
    $tps = Read-Metric 'tps' 'TPS' @('t10','t60','t300','ticks')
    $mspt = Read-Metric 'mspt' 'MSPT' @('avg','p50','p95','p99','max','over','lag')
    $net = Read-Metric 'status' 'NET' @('rx','tx','in','out','chunks','queued')
    $memory = $observer.Memory()
    $server.Refresh()
    $generator.Refresh()
    $cpuMs = $server.TotalProcessorTime.TotalMilliseconds
    $generatorCpuMs = $generator.TotalProcessorTime.TotalMilliseconds
    $wallMs = $runtime.Elapsed.TotalMilliseconds
    $windowMs = $wallMs - $last.wallMs
    $cpuPercent = if ($last.wallMs -gt 0) { 100 * ($cpuMs - $last.cpuMs) / $windowMs } else { $null }
    $generatorPercent = if ($last.wallMs -gt 0) { 100 * ($generatorCpuMs - $last.generatorCpuMs) / $windowMs } else { $null }
    $rates = @{}
    foreach ($key in @('rx','tx','in','out','chunks')) {
        $rates[$key] = if ($last.ContainsKey($key)) { 1000 * ($net[$key] - $last[$key]) / $windowMs } else { $null }
        $last[$key] = $net[$key]
    }
    $last.cpuMs = $cpuMs
    $last.generatorCpuMs = $generatorCpuMs
    $last.wallMs = $wallMs
    $row = [pscustomobject]@{
        players = $PlayerCount
        phase = $Phase
        sample = $Index
        elapsedMs = $wallMs
        statusRoundTripMs = $statusMs
        movementsPerClient = $Activity.moves
        movementsPerClientPerSecond = 1000 * $Activity.moves / $Activity.durationMs
        joinBatchMs = $JoinMs
        tps10 = $tps.t10
        tps60 = $tps.t60
        tps300 = $tps.t300
        ticks = $tps.ticks
        msptAverage = $mspt.avg
        msptP50 = $mspt.p50
        msptP95 = $mspt.p95
        msptP99 = $mspt.p99
        msptMax = $mspt.max
        tickOverruns = $mspt.over
        tickLag = $mspt.lag
        cpuMs = $cpuMs
        cpuPercentOfOneLogicalCpu = $cpuPercent
        generatorCpuPercentOfOneLogicalCpu = $generatorPercent
        generatorResidentBytes = $generator.WorkingSet64
        residentBytes = $memory.WorkingSet.ToUInt64()
        peakResidentBytes = $memory.PeakWorkingSet.ToUInt64()
        privateResidentBytes = $memory.PrivateWorkingSet.ToUInt64()
        privateCommitBytes = $memory.PrivateCommit.ToUInt64()
        processHandles = $server.HandleCount
        processThreads = $server.Threads.Count
        serverRxBytes = [long]$net.rx
        serverTxBytes = [long]$net.tx
        serverRxPackets = [long]$net.in
        serverTxPackets = [long]$net.out
        serverChunks = [long]$net.chunks
        flatColumnBuildNs = $net.column_ns
        serverQueued = [long]$net.queued
        serverRxBytesPerSecond = $rates.rx
        serverTxBytesPerSecond = $rates.tx
        serverRxPacketsPerSecond = $rates.in
        serverTxPacketsPerSecond = $rates.out
        serverChunksPerSecond = $rates.chunks
    }
    $raw.Add($row)
    if ($row.privateCommitBytes -gt $limits.maxPrivateCommitBytes) {
        throw "Server private commit exceeded $MaxPrivateMiB MiB at $PlayerCount players."
    }
    if ($PlayerCount -gt 0 -and $row.movementsPerClientPerSecond -lt $MovesPerSecond * $limits.minMovementRatio) {
        throw "Generator fell below the target movement rate at $PlayerCount players."
    }
}

function Get-Median([double[]]$Values) {
    $sorted = @($Values | Sort-Object)
    if (!$sorted.Count) { return $null }
    $middle = [int][Math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2) { return $sorted[$middle] }
    return ($sorted[$middle - 1] + $sorted[$middle]) / 2
}

function Get-MemorySlope($Stages, [string]$Property) {
    $x = ($Stages | Measure-Object players -Average).Average
    $y = ($Stages | Measure-Object $Property -Average).Average
    $numerator = 0.0
    $denominator = 0.0
    foreach ($stage in $Stages) {
        $numerator += ($stage.players - $x) * ($stage.$Property - $y)
        $denominator += [Math]::Pow($stage.players - $x, 2)
    }
    if ($denominator -gt 0) { return $numerator / $denominator }
    return $null
}

function Save-Report {
    $stages = @(
        foreach ($group in ($raw | Group-Object -Property players,phase)) {
            $items = $group.Group
            [pscustomobject]@{
                players = $items[0].players
                phase = $items[0].phase
                samples = $items.Count
                medianTps10 = Get-Median $items.tps10
                medianMsptP99 = Get-Median $items.msptP99
                worstMsptP99 = ($items | Measure-Object msptP99 -Maximum).Maximum
                medianCpuPercent = Get-Median @($items.cpuPercentOfOneLogicalCpu | Where-Object { $null -ne $_ })
                medianGeneratorCpuPercent = Get-Median @($items.generatorCpuPercentOfOneLogicalCpu | Where-Object { $null -ne $_ })
                medianResidentBytes = Get-Median $items.residentBytes
                peakResidentBytes = ($items | Measure-Object peakResidentBytes -Maximum).Maximum
                medianPrivateResidentBytes = Get-Median $items.privateResidentBytes
                peakSampledPrivateResidentBytes = ($items | Measure-Object privateResidentBytes -Maximum).Maximum
                medianPrivateCommitBytes = Get-Median $items.privateCommitBytes
                peakSampledPrivateCommitBytes = ($items | Measure-Object privateCommitBytes -Maximum).Maximum
                criteriaMet = @($items | Where-Object {
                    $_.tps10 -lt $limits.minTps10 -or $_.msptP99 -ge $limits.maxP99MsExclusive
                }).Count -eq 0
            }
        }
    )
    $steady = @($stages | Where-Object phase -EQ 'steady')
    $passingLevels = @(
        foreach ($stage in $steady) {
            $churn = $stages | Where-Object { $_.players -eq $stage.players -and $_.phase -eq 'churn' }
            if ($stage.players -gt 0 -and $stage.criteriaMet -and $stage.samples -eq $Samples -and
                ($ChurnRounds -eq 0 -or ($churn -and $churn.criteriaMet -and $churn.samples -eq $ChurnRounds))) {
                $stage.players
            }
        }
    )
    $directory = [IO.Directory]::CreateDirectory([IO.Path]::GetFullPath($OutputDirectory))
    $base = Join-Path $directory.FullName ('windows-load-' + [DateTime]::UtcNow.ToString('yyyyMMdd-HHmmssfff'))
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $report = [ordered]@{
        cpu = $cpu.Name.Trim()
        physicalCores = $cpu.NumberOfCores
        ramBytes = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
        powerScheme = (powercfg.exe /getactivescheme | Out-String).Trim()
        world = 'Temporary flat world, no edits or config file, loopback, ephemeral port'
        compiler = 'Goose v2026.6, MSVC 19.44.35230, default Release -O2 unless ServerPath overridden'
        commit = $null
        measuredAtUtc = [DateTime]::UtcNow.ToString('o')
        executableSha256 = $exeHash
        windowsVersion = [Environment]::OSVersion.Version.ToString()
        logicalProcessors = [Environment]::ProcessorCount
        protocol = 779
        playerLevels = $counts
        joinBatchSize = $JoinBatch
        warmupSeconds = $WarmupSeconds
        samplesPerLevel = $Samples
        targetMovesPerClientPerSecond = $MovesPerSecond
        churnRounds = $ChurnRounds
        limits = $limits
        stoppedAtLevel = $stoppedAtLevel
        highestTestedLevelMeetingCriteria = if ($passingLevels.Count) { ($passingLevels | Measure-Object -Maximum).Maximum } else { $null }
        privateResidentBytesPerPlayerSlope = Get-MemorySlope $steady 'medianPrivateResidentBytes'
        residentBytesPerPlayerSlope = Get-MemorySlope $steady 'medianResidentBytes'
        privateCommitBytesPerPlayerSlope = Get-MemorySlope $steady 'medianPrivateCommitBytes'
        failure = $failure
        stages = $stages
        samples = $raw.ToArray()
    }
    [IO.File]::WriteAllText("$base.json", ($report | ConvertTo-Json -Depth 6) + "`n")
    if ($raw.Count) { $raw | Export-Csv -LiteralPath "$base.csv" }
    Write-Host "Saved $base.json"
    $stages | Format-Table players,phase,samples,medianTps10,worstMsptP99,medianCpuPercent,medianPrivateResidentBytes,medianPrivateCommitBytes,criteriaMet
}

$port = Get-LoopbackPort
$work = [IO.Directory]::CreateTempSubdirectory('pinguin-load-')
$server = [Diagnostics.Process]::new()
$generator = [Diagnostics.Process]::GetCurrentProcess()
$cancel = [Threading.CancellationTokenSource]::new()
$clients = [Collections.Generic.List[object]]::new()
$raw = [Collections.Generic.List[object]]::new()
$last = @{ wallMs = 0.0; cpuMs = 0.0; generatorCpuMs = 0.0 }
$failure = $null
$stoppedAtLevel = $null
$started = $false
$progress = 'startup'
$script:serial = 0
$script:moveStep = 0
try {
    $server.StartInfo.FileName = $exe
    $server.StartInfo.ArgumentList.Add([string]$port)
    $server.StartInfo.WorkingDirectory = $work.FullName
    $server.StartInfo.CreateNoWindow = $true
    $server.StartInfo.UseShellExecute = $false
    $server.StartInfo.RedirectStandardInput = $true
    $server.StartInfo.RedirectStandardOutput = $true
    $server.StartInfo.RedirectStandardError = $true
    $runtime = [Diagnostics.Stopwatch]::StartNew()
    $started = $server.Start()
    $observer = [PinguinLoadObserver]::new($server)
    Wait-ForListener

    foreach ($level in @(0) + $counts) {
        $progress = "$level players joining"
        $joinMs = Add-Players ($level - $clients.Count)
        $progress = "$level players warming up"
        $null = Run-Activity ($WarmupSeconds * 1000)
        $server.Refresh()
        $generator.Refresh()
        $last.cpuMs = $server.TotalProcessorTime.TotalMilliseconds
        $last.generatorCpuMs = $generator.TotalProcessorTime.TotalMilliseconds
        $last.wallMs = $runtime.Elapsed.TotalMilliseconds
        foreach ($key in @('rx','tx','in','out','chunks')) { $last.Remove($key) }
        for ($sample = 1; $sample -le $Samples; $sample++) {
            $progress = "$level players steady sample $sample"
            $moves = Run-Activity 1000
            Read-Sample $level 'steady' $sample $moves $joinMs
        }
        if ($level -gt 0) {
            for ($round = 1; $round -le $ChurnRounds; $round++) {
                $progress = "$level players churn round $round"
                $replace = [int][Math]::Max(1, [Math]::Ceiling($level / 5.0))
                Remove-Players $replace
                $joinMs = Add-Players $replace
                $moves = Run-Activity 1000
                Read-Sample $level 'churn' $round $moves $joinMs
            }
        }
        Write-Host "Completed $level players"
        if (@($raw | Where-Object {
            $_.players -eq $level -and ($_.tps10 -lt $limits.minTps10 -or $_.msptP99 -ge $limits.maxP99MsExclusive)
        }).Count) {
            $stoppedAtLevel = $level
            Write-Host "Stopped ladder at $level players after a TPS or MSPT threshold breach."
            break
        }
    }
} catch {
    $failure = "$progress - $($_.Exception.GetBaseException().Message)"
    if ($started) { Write-Warning ($observer.Tail()) }
} finally {
    $cancel.Cancel()
    foreach ($entry in $clients) { $entry.client.Dispose() }
    if ($started -and !$server.HasExited) {
        try {
            $server.StandardInput.WriteLine('stop')
            $server.StandardInput.Flush()
        } catch [IO.IOException] {}
        if (!$server.WaitForExit(5000)) { $server.Kill(); $server.WaitForExit() }
    }
    $server.Dispose()
    $generator.Dispose()
    $cancel.Dispose()
    $tempRelative = [IO.Path]::GetRelativePath([IO.Path]::GetTempPath(), [IO.Path]::GetFullPath($work.FullName))
    if ($tempRelative -match '^pinguin-load-[^\\/]+$') { $work.Delete($true) }
    Save-Report
}
if ($failure) { throw $failure }
