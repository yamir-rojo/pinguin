# Shared protocol and process helpers for the isolated survival tests.

function Start-SurvivalServer {
    $info = [Diagnostics.ProcessStartInfo]::new($exe)
    $info.WorkingDirectory = $work.FullName
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = [Text.Encoding]::UTF8
    $process = [Diagnostics.Process]::Start($info)
    return [pscustomobject]@{
        Process = $process
        Output = $process.StandardOutput.ReadToEndAsync()
        Errors = $process.StandardError.ReadToEndAsync()
    }
}

function Stop-SurvivalServer($Instance) {
    $Instance.Process.StandardInput.WriteLine('stop')
    if (!$Instance.Process.WaitForExit(8000)) { throw 'Survival server did not stop after saving' }
    if ($Instance.Process.ExitCode -ne 0) { throw "Survival server exited with code $($Instance.Process.ExitCode)" }
    $Instance.Process.Dispose()
}

function Connect-Survival([string]$Name, [Guid]$Identity) {
    $client = $null
    for ($i=0; $i -lt 80 -and !$client; $i++) {
        if ($server.Process.HasExited) { throw 'Survival server failed during startup' }
        try {
            $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port).GetAwaiter().GetResult()
        } catch [Net.Sockets.SocketException] {
            Start-Sleep -Milliseconds 25
        }
    }
    if (!$client) { throw 'Survival server did not start listening' }
    try {
        [void]$client.LoginAsync($Name, $Identity).GetAwaiter().GetResult()
        return $client
    } catch {
        $client.Dispose()
        throw
    }
}

function Read-SurvivalPacket($Client, [int]$Id, [string]$Step) {
    if (!$pending.ContainsKey($Client)) { $pending[$Client] = [Collections.Generic.List[object]]::new() }
    $inbox = $pending[$Client]
    for ($i=0; $i -lt $inbox.Count; $i++) {
        if ($inbox[$i].Id -ne $Id) { continue }
        $payload = $inbox[$i].Payload
        $inbox.RemoveAt($i)
        return ,$payload
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    for ($i=0; $i -lt 256 -and $timer.ElapsedMilliseconds -lt 6000; $i++) {
        try { $packet = $Client.ReadAsync().GetAwaiter().GetResult() }
        catch { throw "While waiting for $Step (ID ${Id}): $($_.Exception.Message)" }
        if ($packet.Id -eq $Id) { return ,$packet.Payload }
        if ($packet.Id -in 9,19,85,107) { $inbox.Add($packet) }
    }
    throw "Missing $Step (ID $Id)"
}

function Write-SurvivalPacket($Client, [int]$Id, [byte[]]$Payload) {
    [void]$Client.SendAsync($Id, $Payload).GetAwaiter().GetResult()
}

function Read-Stack([byte[]]$Payload, [ref]$Offset) {
    $count = [PinguinTests.WireClient]::ReadVarInt($Payload, $Offset)
    if ($count -eq 0) { return [pscustomobject]@{ Item = 0; Count = 0 } }
    $item = [PinguinTests.WireClient]::ReadVarInt($Payload, $Offset)
    $added = [PinguinTests.WireClient]::ReadVarInt($Payload, $Offset)
    $removed = [PinguinTests.WireClient]::ReadVarInt($Payload, $Offset)
    $damage = 0
    if ($added -eq 1) {
        $component = [PinguinTests.WireClient]::ReadVarInt($Payload, $Offset)
        $damage = [PinguinTests.WireClient]::ReadVarInt($Payload, $Offset)
        if ($component -ne 3 -or $damage -le 0) { throw 'Invalid damage component' }
    }
    if ($count -lt 0 -or $item -le 0 -or $added -notin 0,1 -or $removed -ne 0) {
        throw 'Inventory contains an invalid or component-bearing stack'
    }
    return [pscustomobject]@{ Item = $item; Count = $count; Damage = $damage }
}

function Assert-Bag($Client, [int]$Item, [int]$Count, [string]$Step, [int]$Slot = 36) {
    [byte[]]$packet = Read-SurvivalPacket $Client 19 $Step
    [int]$offset = 0
    $menu = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $state = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    $slots = [PinguinTests.WireClient]::ReadVarInt($packet, [ref]$offset)
    if ($menu -ne 0 -or $state -lt 0 -or $slots -ne 46) { throw "Invalid inventory header for $Step" }
    for ($i=0; $i -lt $slots; $i++) {
        $stack = Read-Stack $packet ([ref]$offset)
        if ($i -eq $Slot) {
            if ($stack.Item -ne $Item -or $stack.Count -ne $Count) {
                throw "Unexpected hotbar stack for $Step. Got item $($stack.Item), count $($stack.Count)."
            }
        } elseif ($stack.Count -ne 0) {
            throw "Unexpected item outside the first hotbar slot for $Step"
        }
    }
    $carried = Read-Stack $packet ([ref]$offset)
    if ($carried.Count -ne 0 -or $offset -ne $packet.Length) { throw "Unexpected carried slot or extra inventory bytes for $Step" }
}

function Assert-Block($Client, [string]$Position, [int]$State, [string]$Step) {
    for ($i=0; $i -lt 32; $i++) {
        [byte[]]$update = Read-SurvivalPacket $Client 9 $Step
        if ($update.Length -lt 9) { throw "Truncated update for $Step" }
        if ([Convert]::ToHexString($update[0..7]) -ne $Position) { continue }
        [int]$offset = 8
        $actual = [PinguinTests.WireClient]::ReadVarInt($update, [ref]$offset)
        if ($offset -ne $update.Length) { throw "Invalid block update for $Step" }
        if ($actual -eq $State) { return }
    }
    throw "No update for the expected block for $Step"
}
