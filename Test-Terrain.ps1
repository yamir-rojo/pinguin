#Requires -Version 7.2
[CmdletBinding()]
param(
    [string]$ServerPath = (Join-Path $PSScriptRoot 'build/Debug/pinguin.exe')
)

$ErrorActionPreference = 'Stop'
$exe = (Resolve-Path -LiteralPath $ServerPath).Path
if (!('PinguinTests.WireClient' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'tests/WireClient.cs')
}

if (!('PinguinTests.TerrainColumn' -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Buffers.Binary;
using System.IO;
using System.Numerics;

namespace PinguinTests
{
    public sealed class TerrainColumn
    {
        private const int Area = 256, SectionSize = 4096, WorldHeight = 384;
        public int X { get; }
        public int Z { get; }
        public int[] Surface { get; }
        public int[] Motion { get; }
        public bool MixedBiome { get; private set; }
        private readonly int[] blocks = new int[WorldHeight * Area];

        public TerrainColumn(byte[] packet)
        {
            var reader = new Reader(packet);
            X = reader.I32();
            Z = reader.I32();
            if (reader.VarInt() != 2) throw Invalid("heightmap count");
            Surface = ReadHeightmap(reader, 1);
            Motion = ReadHeightmap(reader, 4);

            var sections = new Reader(reader.Take(reader.VarInt()));
            for (int y = 0; y < 24; y++)
            {
                int nonAir = sections.U16();
                int fluid = sections.U16();
                var section = blocks.AsSpan(y * SectionSize, SectionSize);
                ReadPalette(sections, 4, section);
                MixedBiome |= ReadPalette(sections, 1, Span<int>.Empty);

                int countedBlocks = 0, countedFluid = 0;
                foreach (int block in section)
                {
                    if (block != 0) countedBlocks++;
                    if (block == 89) countedFluid++;
                }
                if (countedBlocks != nonAir || countedFluid != fluid)
                    throw Invalid($"section {y} counts; got {nonAir}/{fluid}, decoded {countedBlocks}/{countedFluid}");
            }
            if (!sections.AtEnd) throw Invalid("trailing section bytes");
            if (reader.VarInt() != 0) throw Invalid("unexpected block entities");

            uint sky = ReadMask(reader), blockLight = ReadMask(reader);
            uint emptySky = ReadMask(reader), emptyBlock = ReadMask(reader);
            const uint all = (1u << 26) - 1;
            if ((sky & emptySky) != 0 || (sky | emptySky) != all ||
                (blockLight & emptyBlock) != 0 || (blockLight | emptyBlock) != all)
                throw Invalid("inconsistent lighting masks");
            ReadLight(reader, sky);
            ReadLight(reader, blockLight);
            if (!reader.AtEnd) throw Invalid("trailing bytes");

            for (int column = 0; column < Area; column++)
            {
                int height = WorldHeight;
                while (height > 0 && blocks[(height - 1) * Area + column] == 0) height--;
                if (Surface[column] != height) throw Invalid($"world-surface height for column {column}");
                while (height > 0)
                {
                    int state = blocks[(height - 1) * Area + column];
                    if (state != 0 && state != 2363 && state != 3816) break;
                    height--;
                }
                if (Motion[column] != height) throw Invalid($"motion-blocking height for column {column}");
            }
        }

        public int BlockAt(int x, int y, int z) => blocks[(y + 64) * Area + z * 16 + x];

        private InvalidDataException Invalid(string problem) =>
            new InvalidDataException($"Chunk ({X},{Z}): invalid {problem}.");

        private int[] ReadHeightmap(Reader reader, int expectedKind)
        {
            if (reader.VarInt() != expectedKind || reader.VarInt() != 37) throw Invalid("heightmap header");
            var heights = new int[Area];
            for (int i = 0; i < 37; i++)
            {
                ulong word = reader.U64();
                for (int j = 0; j < 7 && 7 * i + j < Area; j++)
                    heights[i * 7 + j] = (int)((word >> (9 * j)) & 511);
            }
            return heights;
        }

        private void ReadLight(Reader reader, uint mask)
        {
            int layers = reader.VarInt();
            if (layers != BitOperations.PopCount(mask)) throw Invalid("lighting layer count");
            for (int i = 0; i < layers; i++)
            {
                if (reader.VarInt() != 2048) throw Invalid("lighting layer size");
                reader.Take(2048);
            }
        }

        private uint ReadMask(Reader reader)
        {
            int length = reader.VarInt();
            if (length < 0 || length > 4) throw Invalid("lighting mask size");
            uint mask = 0;
            for (int i = 0; i < length; i++) mask |= (uint)reader.Byte() << (8 * i);
            return mask;
        }

        private bool ReadPalette(Reader reader, int minBits, Span<int> output)
        {
            int bits = reader.Byte();
            if (bits == 0)
            {
                int state = reader.VarInt();
                if (state < 0) throw Invalid("negative palette entry");
                output.Fill(state);
                return false;
            }
            if (bits < minBits || bits > 8) throw Invalid($"palette width {bits}");
            int count = reader.VarInt();
            if (count < 2 || count > (1 << bits)) throw Invalid($"palette count {count}");
            var entries = new int[count];
            for (int i = 0; i < count; i++)
            {
                entries[i] = reader.VarInt();
                if (entries[i] < 0) throw Invalid("negative palette entry");
            }
            int entriesPerWord = 64 / bits;
            int mask = (1 << bits) - 1;
            for (int voxel = 0; voxel < SectionSize;)
            {
                ulong word = reader.U64();
                for (int index = 0; index < entriesPerWord && voxel < SectionSize; index++, voxel++)
                {
                    int entry = (int)(word & (ulong)mask);
                    if (entry >= count) throw Invalid($"palette index {entry} exceeds {count} entries");
                    if (!output.IsEmpty) output[voxel] = entries[entry];
                    word >>= bits;
                }
            }
            return true;
        }

        public static byte[] MovePayload(double x, double y, double z)
        {
            var body = new byte[25];
            BinaryPrimitives.WriteDoubleBigEndian(body.AsSpan(0, 8), x);
            BinaryPrimitives.WriteDoubleBigEndian(body.AsSpan(8, 8), y);
            BinaryPrimitives.WriteDoubleBigEndian(body.AsSpan(16, 8), z);
            body[24] = 1;
            return body;
        }

        private sealed class Reader
        {
            private readonly byte[] bytes;
            private int offset;
            public bool AtEnd => offset == bytes.Length;
            public Reader(byte[] bytes) => this.bytes = bytes;
            public Reader(ReadOnlySpan<byte> bytes) => this.bytes = bytes.ToArray();

            public ReadOnlySpan<byte> Take(int size)
            {
                if (size < 0 || size > bytes.Length - offset)
                    throw new InvalidDataException($"Chunk field at {offset} overruns its {bytes.Length}-byte buffer.");
                var span = bytes.AsSpan(offset, size);
                offset += size;
                return span;
            }

            public byte Byte() => Take(1)[0];
            public int U16() => BinaryPrimitives.ReadUInt16BigEndian(Take(2));
            public int I32() => BinaryPrimitives.ReadInt32BigEndian(Take(4));
            public ulong U64() => BinaryPrimitives.ReadUInt64BigEndian(Take(8));

            public int VarInt()
            {
                int value = 0;
                for (int shift = 0; shift < 35; shift += 7)
                {
                    byte digit = Byte();
                    if (shift == 28 && digit > 15) break;
                    value |= (digit & 127) << shift;
                    if (digit < 128) return value;
                }
                throw new InvalidDataException("Invalid chunk VarInt.");
            }
        }
    }
}
"@
}

function Get-View([int]$CenterX, [int]$CenterZ) {
    $view = [Collections.Generic.HashSet[string]]::new()
    for ($z = $CenterZ - 1; $z -le $CenterZ + 1; $z++) {
        for ($x = $CenterX - 1; $x -le $CenterX + 1; $x++) {
            [void]$view.Add("$x,$z")
        }
    }
    return ,$view
}

function Get-Digest([byte[]]$Payload) {
    return [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Payload))
}

function Read-TerrainColumn([byte[]]$Payload) {
    try { return [PinguinTests.TerrainColumn]::new($Payload) } catch {
        $x = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($Payload, 0))
        $z = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($Payload, 4))
        throw "Could not decode chunk ${x},${z}: $($_.Exception.Message)"
    }
}

function Move-TerrainView($Client, [int]$OldX, [int]$NewX, [double]$Y, $Digests) {
    $oldView = Get-View $OldX 0
    $newView = Get-View $NewX 0
    $incoming = [Collections.Generic.HashSet[string]]::new($newView)
    $incoming.ExceptWith($oldView)
    $forgotten = [Collections.Generic.HashSet[string]]::new($oldView)
    $forgotten.ExceptWith($newView)
    $expectedCount = $incoming.Count
    $center = $false
    $batch = $false

    $Client.SendAsync(30, [PinguinTests.TerrainColumn]::MovePayload($NewX * 16.0 + 0.5, $Y, 0.5)).GetAwaiter().GetResult()
    for ($i = 0; $i -lt 80; $i++) {
        $packet = $Client.ReadAsync().GetAwaiter().GetResult()
        switch ($packet.Id) {
            97 {
                $offset = 0
                $x = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
                $z = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
                if ($center -or $x -ne $NewX -or $z -ne 0 -or $offset -ne $packet.Payload.Length) {
                    throw "Expected cache center $NewX,0, got $x,$z"
                }
                $center = $true
            }
            39 {
                if (!$center -or $packet.Payload.Length -ne 8) { throw 'Invalid forget-chunk frame' }
                $z = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($packet.Payload, 0))
                $x = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($packet.Payload, 4))
                if (!$forgotten.Remove("$x,$z")) { throw "Unexpected forgotten chunk $x,$z" }
            }
            13 {
                if (!$center -or $batch -or $forgotten.Count -ne 0 -or $packet.Payload.Length -ne 0) { throw 'Invalid terrain batch start' }
                $batch = $true
            }
            47 {
                if (!$batch) { throw 'Chunk arrived before batch start' }
                $chunk = Read-TerrainColumn $packet.Payload
                $key = "$($chunk.X),$($chunk.Z)"
                if (!$incoming.Remove($key)) { throw "Unexpected entering chunk $key" }
                $digest = Get-Digest $packet.Payload
                if ($Digests.ContainsKey($key) -and $Digests[$key] -ne $digest) { throw "Chunk $key changed after reloading" }
                $Digests[$key] = $digest
            }
            12 {
                $offset = 0
                $count = [PinguinTests.WireClient]::ReadVarInt($packet.Payload, [ref]$offset)
                if (!$center -or !$batch -or $count -ne $expectedCount -or $incoming.Count -ne 0 -or $offset -ne $packet.Payload.Length) {
                    throw "Incomplete chunk transition toward $NewX,0"
                }
                return
            }
        }
    }
    throw "No chunk batch termination at $NewX,0"
}

function Invoke-TerrainWorld([long]$Seed, [bool]$Explore, [int]$Protocol = 779) {
    $work = [IO.Directory]::CreateTempSubdirectory('pinguin-terrain-')
    $server = $null
    $client = $null
    $logs = $null
    $errors = $null
    try {
        $copy = Join-Path $work.FullName 'pinguin.exe'
        Copy-Item -LiteralPath $exe -Destination $copy
        $config = (New-Item -ItemType Directory -Path (Join-Path $work.FullName 'config')).FullName
        @(
            'generator=procedural'
            "seed=$Seed"
            'sea_level=63'
            'generate_caves=true'
            'generate_vegetation=true'
            'gamemode=creative'
        ) | Set-Content -Encoding utf8 (Join-Path $config 'server.conf')

        $probe = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
        try {
            $probe.Start()
            $port = $probe.LocalEndpoint.Port
        } finally { $probe.Stop() }

        $info = [Diagnostics.ProcessStartInfo]::new($copy)
        $info.WorkingDirectory = $work.FullName
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.ArgumentList.Add([string]$port)
        $server = [Diagnostics.Process]::Start($info)
        $logs = $server.StandardOutput.ReadToEndAsync()
        $errors = $server.StandardError.ReadToEndAsync()

        $timer = [Diagnostics.Stopwatch]::StartNew()
        do {
            if ($server.HasExited) { throw "Isolated server exited with code $($server.ExitCode)." }
            try {
                $client = [PinguinTests.WireClient]::OpenAsync('127.0.0.1', $port, $Protocol).GetAwaiter().GetResult()
            } catch [Net.Sockets.SocketException] {
                Start-Sleep -Milliseconds 25
            }
        } while (!$client -and $timer.ElapsedMilliseconds -lt 10000)

        if (!$client) { throw 'Isolated terrain server did not accept a connection.' }
        $client.CaptureChunks = $true
        $client.LoginAsync('TerraTest', [Guid]'5bf44552-f4d1-4f85-82fb-1eb13086812c').GetAwaiter().GetResult()
        $client.CaptureChunks = $false
        $yBits = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt64($client.SpawnPosition, 8))
        $spawnY = [BitConverter]::Int64BitsToDouble($yBits)
        if ($spawnY -ne 67.0) { throw "Expected spawn at y=67 over the platform at y=66, got $spawnY" }

        $spawn = [Collections.Generic.Dictionary[string,string]]::new()
        $expected = Get-View 0 0
        $hasMixedBiome = $false
        foreach ($payload in $client.SpawnChunks) {
            $chunk = Read-TerrainColumn $payload
            $key = "$($chunk.X),$($chunk.Z)"
            if (!$expected.Remove($key)) { throw "Unexpected spawn chunk $key" }
            $spawn.Add($key, (Get-Digest $payload))
            $hasMixedBiome = $hasMixedBiome -or $chunk.MixedBiome
            if ($key -eq '0,0' -and ($chunk.BlockAt(0, -64, 0) -ne 88 -or $chunk.BlockAt(0, 66, 0) -ne 9 -or $chunk.BlockAt(0, 67, 0) -ne 0)) {
                throw 'Spawn column does not contain bedrock, the grass platform, and room to stand.'
            }
        }
        if ($expected.Count -ne 0 -or !$spawn.ContainsKey('-1,-1')) { throw 'Incomplete spawn view or missing negative chunk.' }
        if ($Explore) {
            $visited = [Collections.Generic.Dictionary[string,string]]::new($spawn)
            $last = 0
            foreach ($center in @(1..13) + @(-2, 0)) {
                Move-TerrainView $client $last $center $spawnY $visited
                $last = $center
            }
            if ($visited.Count -le 12) { throw 'Exploration did not exceed the generator cache capacity.' }
        }
        return [pscustomobject]@{ Columns = $spawn; MixedBiome = $hasMixedBiome }
    } catch {
        if ($server -and $server.HasExited) {
            $details = $errors.GetAwaiter().GetResult() + "`n" + $logs.GetAwaiter().GetResult()
            if ($details.Trim()) { throw "Terrain test server failed: $details" }
        }
        throw
    } finally {
        if ($client) { $client.Dispose() }
        if ($server) {
            if (!$server.HasExited) {
                try { $server.StandardInput.WriteLine('stop') } catch [IO.IOException] {}
                if (!$server.WaitForExit(5000)) { $server.Kill(); $server.WaitForExit() }
            }
            $server.Dispose()
        }
        $temp = (Resolve-Path -LiteralPath ([IO.Path]::GetTempPath())).Path.TrimEnd('\', '/')
        if ($work.Parent.FullName.TrimEnd('\', '/') -eq $temp -and $work.Name.StartsWith('pinguin-terrain-')) {
            $work.Delete($true)
        }
    }
}

$first = Invoke-TerrainWorld 12345 $true
$repeat = Invoke-TerrainWorld 12345 $false 778
$other = Invoke-TerrainWorld 54321 $false
if (!$first.MixedBiome -or !$repeat.MixedBiome -or !$other.MixedBiome) {
    throw 'A fixture did not exercise a mixed 4096-entry biome palette.'
}
$different = $false
foreach ($key in $first.Columns.Keys) {
    if ($first.Columns[$key] -ne $repeat.Columns[$key]) { throw "Seed 12345 changed chunk $key across fresh worlds or protocols." }
    if ($first.Columns[$key] -ne $other.Columns[$key]) { $different = $true }
}
if (!$different) { throw 'The two seeds produced identical spawn chunks.' }
'PASS: procedural seeds, 778/779 encoded heights/palettes/light, negative coordinates, and exploration across the cache'
