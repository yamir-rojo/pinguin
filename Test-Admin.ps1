param(
    [ValidateRange(1,65535)][int]$Port,
    [string]$ServerPath = (Join-Path $PSScriptRoot 'Pinguin.exe')
)
$ErrorActionPreference = 'Stop'
if (!$PSBoundParameters.ContainsKey('Port')) {
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
    try { $probe.Start(); $Port = $probe.LocalEndpoint.Port }
    finally { $probe.Stop() }
}
$exe = (Resolve-Path -LiteralPath $ServerPath).Path
$work = [IO.Directory]::CreateTempSubdirectory('pinguin-admin-')
$config = $work.CreateSubdirectory('config')
$file = Join-Path $config.FullName 'server.conf'
$world = Join-Path $work.FullName "pinguin-$Port.world"

function Start-LocalTest {
    $info = [Diagnostics.ProcessStartInfo]::new($exe)
    $info.WorkingDirectory = $work.FullName
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    return [Diagnostics.Process]::Start($info)
}

function Read-Number($Stream) {
    $value = 0
    for ($shift = 0; $shift -lt 35; $shift += 7) {
        $byte = $Stream.ReadByte()
        if ($byte -lt 0) { throw 'Truncated packet' }
        $value = $value -bor (($byte -band 127) -shl $shift)
        if ($byte -lt 128) { return $value }
    }
    throw 'Invalid length'
}

try {
    foreach ($bad in @('port=0', 'max_edits=65537', 'unknown=true', "port=1234`nport=1235")) {
        [IO.File]::WriteAllText($file, $bad)
        $proc = Start-LocalTest
        try {
            if (!$proc.WaitForExit(2000) -or !$proc.ExitCode -or $proc.StandardError.ReadToEnd() -notmatch 'server.conf') {
                throw "Expected config rejection for $bad"
            }
        } finally {
            if (!$proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
            $proc.Dispose()
        }
    }
    $message = 'Pingüin "test" \ local'
    [IO.File]::WriteAllText($file, "port=$Port`nmax_edits=1024`nmotd=$message`n")
    $proc = Start-LocalTest
    try {
        $banner = $proc.StandardOutput.ReadLineAsync()
        if (!$banner.Wait(3000) -or $banner.Result -notmatch '0.1.0-dev') { throw 'Missing startup banner' }
        $client = [Net.Sockets.TcpClient]::new('127.0.0.1', $Port)
        try {
            $stream = $client.GetStream()
            $stream.ReadTimeout = 3000
            $handshake = [byte[]](8,0,139,6,1,97,($Port -shr 8),($Port -band 255),1,1,0)
            $stream.Write($handshake, 0, 3)
            Start-Sleep -Milliseconds 30
            $stream.Write($handshake, 3, $handshake.Length - 3)
            $size = Read-Number $stream
            if ($size -gt 4096 -or $stream.ReadByte() -ne 0) { throw 'Wrong response' }
            $length = Read-Number $stream
            if ($length -gt $size) { throw 'Invalid JSON length' }
            $data = [byte[]]::new($length)
            $stream.ReadExactly($data)
            $status = [Text.Encoding]::UTF8.GetString($data) | ConvertFrom-Json
            if ($status.description.text -cne $message) { throw 'Incorrect MOTD escaping' }
        } finally { $client.Dispose() }

        Start-Sleep -Milliseconds 180
        $proc.StandardInput.WriteLine('tps')
        Start-Sleep -Milliseconds 300
        foreach ($cmd in 'tps','mspt','players','help','config','status','version','list','memory','chunks','entities','save','stop invalid','stop') {
            $proc.StandardInput.WriteLine($cmd)
        }
        if (!$proc.WaitForExit(5000) -or $proc.ExitCode) { throw 'Console did not stop the server cleanly' }
        $output = $proc.StandardOutput.ReadToEnd()
        foreach ($pattern in 'max_edits=1024','Packets received 2','Resident RAM [1-9]','World saved','Invalid command','Stopping') {
            if ($output -notmatch $pattern) { throw "Missing $pattern in $output" }
        }
        $rates = [regex]::Matches($output, 'TPS t10=([0-9.]+) t60=([0-9.]+) t300=([0-9.]+) ticks=(\d+)')
        if ($rates.Count -ne 2 -or [long]$rates[1].Groups[4].Value -le [long]$rates[0].Groups[4].Value) {
            throw "Tick history did not advance. $output"
        }
        foreach ($window in 1..3) {
            $rate = [double]$rates[1].Groups[$window].Value
            if ($rate -le 0 -or $rate -gt 23) { throw "Invalid TPS $rate" }
        }
        if ($output -notmatch 'MSPT avg=([0-9.eE+-]+) p50=([0-9.eE+-]+) p95=([0-9.eE+-]+) p99=([0-9.eE+-]+) max=([0-9.eE+-]+) over=\d+ lag=[0-9.eE+-]+') {
            throw "Missing tick statistics. $output"
        }
        if ([double]$Matches[1] -le 0 -or [double]$Matches[2] -gt [double]$Matches[3] -or
            [double]$Matches[3] -gt [double]$Matches[4] -or [double]$Matches[4] -gt [double]$Matches[5]) {
            throw "Invalid tick distribution. $output"
        }
        'PASS TEST-10 real TPS windows and ordered tick percentiles'
        if (!(Test-Path -LiteralPath $world)) { throw 'Save command failed' }
        'PASS: config rejection, fragmented handshake, Unicode MOTD, console, save and shutdown'
    } finally {
        if (!$proc.HasExited) { $proc.Kill(); $proc.WaitForExit() }
        $proc.Dispose()
    }
} finally {
    foreach ($path in $file,$world) {
        if (Test-Path -LiteralPath $path -PathType Leaf) { Remove-Item -LiteralPath $path }
    }
    $config.Delete()
    $work.Delete()
}
