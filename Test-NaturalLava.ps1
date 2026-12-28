#Requires -Version 7.2
[CmdletBinding()]
param(
    [string]$ServerPath = (Join-Path $PSScriptRoot 'build/Release/pinguin.exe')
)

$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $ServerPath).Path
if (!('PinguinTests.WireClient' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'tests/WireClient.cs')
}
if (!('PinguinTests.NaturalLavaColumn' -as [type])) {
    Add-Type @'
using System;
using System.Buffers.Binary;
using System.Collections.Generic;
using System.IO;
using System.Numerics;
using System.Security.Cryptography;

namespace PinguinTests
{
    public sealed class NaturalLavaColumn
    {
        private readonly ushort[] blocks = new ushort[24 * 4096];
        private readonly byte[][] light = new byte[26][];
        public int X { get; }
        public int Z { get; }
        public List<int> Lava { get; } = new List<int>();
        public string AboveZero { get; }
        public string Digest { get; }

        public NaturalLavaColumn(byte[] payload)
        {
            var data = new Reader(payload);
            X = BinaryPrimitives.ReadInt32BigEndian(data.Take(4));
            Z = BinaryPrimitives.ReadInt32BigEndian(data.Take(4));
            int maps = data.VarInt();
            if (maps != 2) throw new InvalidDataException("Expected two terrain heightmaps");
            for (int i = 0; i < maps; i++)
            {
                data.VarInt();
                int words = data.VarInt();
                if (words != 37) throw new InvalidDataException("Invalid terrain heightmap length");
                data.Take(words * 8);
            }

            var sections = new Reader(data.Take(data.VarInt()));
            for (int y = 0; y < 24; y++)
            {
                int nonAir = BinaryPrimitives.ReadUInt16BigEndian(sections.Take(2));
                int fluids = BinaryPrimitives.ReadUInt16BigEndian(sections.Take(2));
                var section = blocks.AsSpan(y * 4096, 4096);
                ReadPalette(ref sections, section);
                ReadPalette(ref sections, Span<ushort>.Empty);
                for (int i = 0; i < section.Length; i++)
                {
                    int state = section[i];
                    if (state != 0) nonAir--;
                    if (state >= 89 && state <= 120) fluids--;
                    if (state == 105) Lava.Add(y * 4096 + i);
                }
                if (nonAir != 0 || fluids != 0) throw new InvalidDataException("Invalid non-air or fluid count");
            }
            if (!sections.AtEnd || data.VarInt() != 0) throw new InvalidDataException("Unexpected section or block entity data");
            uint sky = ReadMask(ref data);
            uint block = ReadMask(ref data);
            ReadMask(ref data);
            ReadMask(ref data);
            ReadLayers(ref data, sky, null);
            ReadLayers(ref data, block, light);
            if (!data.AtEnd) throw new InvalidDataException("Unexpected trailing chunk bytes");

            var aboveZero = new byte[(blocks.Length - 64 * 256) * 2];
            Buffer.BlockCopy(blocks, 64 * 256 * 2, aboveZero, 0, aboveZero.Length);
            AboveZero = Convert.ToHexString(SHA256.HashData(aboveZero));
            Digest = Convert.ToHexString(SHA256.HashData(payload));
        }

        public int StateAt(int x, int y, int z) => blocks[(y + 64) * 256 + z * 16 + x];

        public int LightAt(int position)
        {
            var layer = light[position / 4096 + 1];
            if (layer == null) return 0;
            int cell = position % 4096;
            return (layer[cell / 2] >> ((cell & 1) * 4)) & 15;
        }

        private static void ReadPalette(ref Reader data, Span<ushort> destination)
        {
            int bits = data.Take(1)[0];
            if (bits == 0)
            {
                destination.Fill(checked((ushort)data.VarInt()));
                return;
            }
            if (bits < 1 || bits > 6) throw new InvalidDataException("Unsupported terrain palette width");
            int count = data.VarInt();
            if (count < 2 || count > 1 << bits) throw new InvalidDataException("Invalid terrain palette count");
            Span<ushort> entries = stackalloc ushort[count];
            for (int i = 0; i < count; i++) entries[i] = checked((ushort)data.VarInt());
            int perWord = 64 / bits;
            var words = data.Take(((4096 + perWord - 1) / perWord) * 8);
            ulong mask = (1UL << bits) - 1;
            for (int i = 0; i < destination.Length; i += perWord)
            {
                ulong word = BinaryPrimitives.ReadUInt64BigEndian(words.Slice((i / perWord) * 8, 8));
                for (int j = 0; j < perWord && i + j < destination.Length; j++)
                    destination[i + j] = entries[(int)((word >> (j * bits)) & mask)];
            }
        }

        private static uint ReadMask(ref Reader data)
        {
            int bytes = data.VarInt();
            if (bytes < 0 || bytes > 4) throw new InvalidDataException("Invalid light mask length");
            uint mask = 0;
            for (int i = 0; i < bytes; i++) mask |= (uint)data.Take(1)[0] << (8 * i);
            if (mask >> 26 != 0) throw new InvalidDataException("Invalid light mask bits");
            return mask;
        }

        private static void ReadLayers(ref Reader data, uint mask, byte[][] destination)
        {
            if (data.VarInt() != BitOperations.PopCount(mask)) throw new InvalidDataException("Invalid light layer count");
            for (int i = 0; i < 26; i++)
            {
                if ((mask & (1U << i)) == 0) continue;
                if (data.VarInt() != 2048) throw new InvalidDataException("Invalid light layer length");
                var bytes = data.Take(2048);
                if (destination != null) destination[i] = bytes.ToArray();
            }
        }

        private ref struct Reader
        {
            private ReadOnlySpan<byte> bytes;

            public Reader(ReadOnlySpan<byte> value) { bytes = value; }
            public bool AtEnd => bytes.IsEmpty;
            public ReadOnlySpan<byte> Take(int count)
            {
                if (count < 0 || count > bytes.Length) throw new EndOfStreamException("Truncated natural lava column");
                var result = bytes.Slice(0, count);
                bytes = bytes.Slice(count);
                return result;
            }
            public int VarInt()
            {
                int result = 0;
                for (int shift = 0; shift < 35; shift += 7)
                {
                    int digit = Take(1)[0];
                    if (shift == 28 && digit > 7) throw new InvalidDataException("Invalid terrain VarInt");
                    result |= (digit & 127) << shift;
                    if (digit < 128) return result;
                }
                throw new InvalidDataException("Invalid terrain VarInt");
            }
        }
    }
}
'@
}

. (Join-Path $PSScriptRoot 'tests/SurvivalHelpers.ps1')

function Connect-LavaFixture([int]$Protocol, [Guid]$Identity) {
    $client = $null
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while (!$client -and $timer.Elapsed.TotalSeconds -lt 8) {
        if ($server.Process.HasExited) { throw 'Volcanic test server exited during startup' }
        try {
            $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $Port, $Protocol).GetAwaiter().GetResult()
        } catch [Net.Sockets.SocketException] {
            Start-Sleep -Milliseconds 25
        }
    }
    if (!$client) { throw 'Volcanic test server did not start listening' }
    try {
        $client.CaptureChunks = $true
        [void]$client.LoginAsync('PingNaturalLava', $Identity).GetAwaiter().GetResult()
        $client.CaptureChunks = $false
        return $client
    } catch {
        $client.Dispose()
        throw
    }
}

function Read-LavaSnapshot($Client) {
    $columns = @{}
    $sources = @(
        foreach ($payload in $Client.SpawnChunks) {
            $column = [PinguinTests.NaturalLavaColumn]::new($payload)
            $key = "$($column.X),$($column.Z)"
            if ($columns.ContainsKey($key)) { throw "Duplicate lava test column $key" }
            $columns[$key] = $column
            foreach ($position in $column.Lava) {
                $x = $position % 16
                $y = [int][Math]::Floor($position / 256) - 64
                $z = [int][Math]::Floor(($position % 256) / 16)
                if ($y -lt -58 -or $y -gt -40 -or $column.LightAt($position) -ne 15) {
                    throw "Expected a lit underground lava source in chunk $key at local $x,$y,$z"
                }
                [pscustomobject]@{
                    Chunk = $key
                    X = $column.X * 16 + $x
                    Y = $y
                    Z = $column.Z * 16 + $z
                    LocalX = $x
                    LocalZ = $z
                    Headroom = ($column.StateAt($x,$y+1,$z) -eq 0 -and
                        $column.StateAt($x,$y+2,$z) -eq 0)
                }
            }
        }
    )
    if ($columns.Count -ne 9) { throw 'Incomplete initial lava chunk batch' }
    return [pscustomobject]@{ Columns = $columns; Sources = $sources }
}

function Invoke-LavaWorld([string]$Generator, [long]$Seed, [int]$Protocol, [bool]$Collect) {
    $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    try {
        $probe.Start()
        $port = $probe.LocalEndpoint.Port
    } finally { $probe.Stop() }
    $work = [IO.Directory]::CreateTempSubdirectory('pinguin-natural-lava-')
    $config = $work.CreateSubdirectory('config')
    $settings = Join-Path $config.FullName 'server.conf'
    $world = Join-Path $work.FullName "pinguin-$Port-terrain2-survival.world"
    $identity = [Guid]::NewGuid()
    $server = $null
    $client = $null
    $pending = @{}
    try {
        [IO.File]::WriteAllLines($settings, [string[]]@(
            "port=$Port", "generator=$Generator", "seed=$Seed", 'sea_level=63', 'gamemode=survival',
            'daylight_cycle=false'
        ))
        $server = Start-SurvivalServer
        $client = Connect-LavaFixture $Protocol $identity
        Assert-Bag $client 0 0 'fresh volcanic test inventory'
        if ([Convert]::ToHexString($client.SpawnPosition[8..15]) -ne '4050C00000000000') {
            throw 'The test world did not place the player at Y=67'
        }
        $snapshot = Read-LavaSnapshot $client
        $spawn = $snapshot.Columns['0,0']
        if (!$spawn -or $spawn.Lava.Count -ne 0 -or $spawn.StateAt(0,66,0) -ne 9 -or $spawn.StateAt(0,67,0) -ne 0) {
            throw 'The volcanic spawn chunk should retain its safe grass pad'
        }

        if ($Collect) {
            $source = $snapshot.Sources | Where-Object Headroom | Sort-Object Y -Descending | Select-Object -First 1
            if (!$source) { throw 'No source with headroom for a bucket test' }
            $server.Process.StandardInput.WriteLine('give PingNaturalLava bucket 1')
            Assert-Bag $client 1151 1 'empty bucket granted'
            $stand = $source.Y + 1
            $server.Process.StandardInput.WriteLine("teleport PingNaturalLava $($source.X) $stand $($source.Z)")
            [byte[]]$position = Read-SurvivalPacket $client 74 'teleport above lava source'
            [int]$offset = 0
            [void][PinguinTests.WireClient]::ReadVarInt($position, [ref]$offset)
            $bits = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt64($position, $offset+8))
            if ([BitConverter]::Int64BitsToDouble($bits) -ne $stand) { throw 'Unexpected lava chamber teleport height' }
            # Main hand, sequence 81, yaw 0, straight-down pitch 90.
            Write-SurvivalPacket $client 67 ([Convert]::FromHexString('00510000000042B40000'))
            Assert-Bag $client 1153 1 'collected a natural lava source'

            $client.Dispose()
            $client = $null
            Stop-SurvivalServer $server
            $server = $null
            if (!(Test-Path -LiteralPath $world -PathType Leaf)) { throw 'Missing -terrain2 save after lava collection' }
            $server = Start-SurvivalServer
            $client = Connect-LavaFixture 778 $identity
            Assert-Bag $client 1153 1 'lava bucket persisted after restarting'
            $reloaded = Read-LavaSnapshot $client
            $column = $reloaded.Columns[$source.Chunk]
            if (!$column -or $column.StateAt($source.LocalX,$source.Y,$source.LocalZ) -eq 105) {
                throw 'Collected generated lava source returned after restart'
            }
            if ($column.StateAt($source.LocalX,$source.Y-1,$source.LocalZ) -ne 105) {
                throw 'Collecting one layer unexpectedly removed the source underneath'
            }
            Write-Host 'PASS: collected natural lava, persisted bucket and source removal in -terrain2, and preserved adjacent sources'
        }
        return $snapshot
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
        if ($server) {
            if ($server.Process.HasExited) { $server.Process.Dispose() }
            else { Stop-SurvivalServer $server }
        }
        $fixture = [IO.Path]::GetRelativePath([IO.Path]::GetTempPath(), $work.FullName)
        if ($fixture -match '^pinguin-natural-lava-[^\\/]+$') { $work.Delete($true) }
    }
}

$legacy = Invoke-LavaWorld 'procedural' 12345 779 $false
$first = Invoke-LavaWorld 'volcanic' 12345 779 $true
$repeat = Invoke-LavaWorld 'volcanic' 12345 778 $false
$other = Invoke-LavaWorld 'volcanic' 54321 779 $false
if ($legacy.Sources.Count -ne 0 -or $first.Sources.Count -eq 0 -or $other.Sources.Count -eq 0) {
    throw 'Expected natural lava only in volcanic terrain'
}
foreach ($key in $first.Columns.Keys) {
    if ($first.Columns[$key].AboveZero -ne $legacy.Columns[$key].AboveZero) {
        throw "Volcanic terrain changed the surface of column $key"
    }
    if ($first.Columns[$key].Digest -ne $repeat.Columns[$key].Digest) {
        throw "Volcanic column $key was not deterministic across protocols or fresh worlds"
    }
}
$sourceSet = @(($first.Sources | ForEach-Object { "$($_.X),$($_.Y),$($_.Z)" }) | Sort-Object) -join ';'
$otherSet = @(($other.Sources | ForEach-Object { "$($_.X),$($_.Y),$($_.Z)" }) | Sort-Object) -join ';'
if ($sourceSet -eq $otherSet) { throw 'Different volcanic seeds reproduced identical source positions' }
'PASS: opt-in lava, unchanged surface and spawn, source light, fixed-seed determinism and seed variation'
