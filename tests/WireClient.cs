using System;
using System.Buffers.Binary;
using System.Collections.Generic;
using System.IO;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PinguinTests
{
    public sealed class WirePacket
    {
        public int Id { get; }
        public byte[] Payload { get; }

        public WirePacket(int id, byte[] payload)
        {
            Id = id;
            Payload = payload;
        }
    }

    public sealed class WireClient : IDisposable
    {
        private static readonly TimeSpan OperationTimeout = TimeSpan.FromSeconds(15);
        private readonly TcpClient socket;
        private readonly NetworkStream stream;
        private readonly SemaphoreSlim writeLock = new SemaphoreSlim(1);
        private readonly Queue<WirePacket> initialPeers = new Queue<WirePacket>();
        private readonly string host;
        private readonly int port;
        private readonly int protocol;
        private int receivedPackets;

        public int EntityId { get; private set; }
        public int ReceivedPackets => Volatile.Read(ref receivedPackets);
        public bool CaptureChunks { get; set; }
        public List<byte[]> SpawnChunks { get; } = new List<byte[]>();
        public byte[] SpawnPosition { get; private set; } = Array.Empty<byte>();

        private WireClient(string host, int port, int protocol, TcpClient socket)
        {
            this.host = host;
            this.port = port;
            this.protocol = protocol;
            this.socket = socket;
            stream = socket.GetStream();
        }

        public static Task<WireClient> OpenAsync(string host, int port) => OpenAsync(host, port, 779);

        public static async Task<WireClient> OpenAsync(string host, int port, int protocol)
        {
            var socket = new TcpClient { NoDelay = true };
            try
            {
                await socket.ConnectAsync(host, port).WaitAsync(OperationTimeout).ConfigureAwait(false);
                return new WireClient(host, port, protocol, socket);
            }
            catch
            {
                socket.Dispose();
                throw;
            }
        }

        public static byte[] VarInt(int value)
        {
            using var stream = new MemoryStream(5);
            var bits = unchecked((uint)value);
            do
            {
                stream.WriteByte((byte)((bits & 127) | (bits > 127 ? 128U : 0U)));
                bits >>= 7;
            } while (bits != 0);
            return stream.ToArray();
        }

        public static int ReadVarInt(byte[] bytes, ref int offset)
        {
            var result = 0;
            for (var shift = 0; shift < 35; shift += 7)
            {
                if (offset >= bytes.Length) throw new EndOfStreamException("Truncated VarInt.");
                var next = bytes[offset++];
                if (shift == 28 && next > 15) throw new InvalidDataException("Invalid VarInt.");
                result |= (next & 127) << shift;
                if (next < 128) return result;
            }
            throw new InvalidDataException("Invalid VarInt.");
        }

        public static byte[] UuidBytes(Guid uuid) => Convert.FromHexString(uuid.ToString("N"));

        private static byte[] Text(string value)
        {
            var text = Encoding.UTF8.GetBytes(value);
            var length = VarInt(text.Length);
            var result = new byte[length.Length + text.Length];
            length.CopyTo(result, 0);
            text.CopyTo(result, length.Length);
            return result;
        }

        private static byte[] Join(params byte[][] parts)
        {
            using var result = new MemoryStream();
            foreach (var part in parts) result.Write(part);
            return result.ToArray();
        }

        public Task SendAsync(int id, byte[] payload)
        {
            return SendAsync(id, payload, CancellationToken.None);
        }

        private async Task SendAsync(int id, byte[] payload, CancellationToken cancellation)
        {
            var packetId = VarInt(id);
            var frame = Join(VarInt(packetId.Length + payload.Length), packetId, payload);
            await SendRawAsync(frame, cancellation).ConfigureAwait(false);
        }

        public Task SendRawAsync(byte[] frame) => SendRawAsync(frame, CancellationToken.None);

        private async Task SendRawAsync(byte[] frame, CancellationToken cancellation)
        {
            await writeLock.WaitAsync(cancellation).ConfigureAwait(false);
            try
            {
                await stream.WriteAsync(frame.AsMemory(), cancellation).ConfigureAwait(false);
            }
            finally
            {
                writeLock.Release();
            }
        }

        private async Task ReadExactlyAsync(byte[] target, CancellationToken cancellation)
        {
            int offset = 0;
            while (offset < target.Length)
            {
                var count = await stream.ReadAsync(target.AsMemory(offset), cancellation).ConfigureAwait(false);
                if (count == 0) throw new EndOfStreamException("Pingüin closed the connection.");
                offset += count;
            }
        }

        private async Task<WirePacket> ReadRawAsync(CancellationToken cancellation)
        {
            var length = 0;
            var digit = new byte[1];
            for (var shift = 0; shift < 35; shift += 7)
            {
                await ReadExactlyAsync(digit, cancellation).ConfigureAwait(false);
                if (shift == 28 && digit[0] > 15) throw new InvalidDataException("Invalid frame size.");
                length |= (digit[0] & 127) << shift;
                if (digit[0] >= 128) continue;

                if (length < 1 || length > 1_048_576) throw new InvalidDataException("Invalid frame size.");
                var body = new byte[length];
                await ReadExactlyAsync(body, cancellation).ConfigureAwait(false);
                var offset = 0;
                var id = ReadVarInt(body, ref offset);
                Interlocked.Increment(ref receivedPackets);
                return new WirePacket(id, body.AsSpan(offset).ToArray());
            }
            throw new InvalidDataException("Invalid frame size.");
        }

        private Task HandshakeAsync(int intention, CancellationToken cancellation)
        {
            var portBytes = new byte[2];
            BinaryPrimitives.WriteUInt16BigEndian(portBytes, (ushort)port);
            return SendAsync(0, Join(VarInt(protocol), Text(host), portBytes, VarInt(intention)), cancellation);
        }

        private async Task<WirePacket> ReadPlayAsync(CancellationToken cancellation)
        {
            while (true)
            {
                var packet = await ReadRawAsync(cancellation).ConfigureAwait(false);
                if (packet.Id == 46)
                {
                    if (packet.Payload.Length != 8) throw new InvalidDataException("Invalid keepalive.");
                    await SendAsync(28, packet.Payload, cancellation).ConfigureAwait(false);
                    continue;
                }
                if (packet.Id == 74)
                {
                    var offset = 0;
                    var teleport = ReadVarInt(packet.Payload, ref offset);
                    if (packet.Payload.Length - offset != 60)
                        throw new InvalidDataException("Invalid player position.");
                    var position = packet.Payload.AsSpan(offset, 24).ToArray();
                    var rotation = packet.Payload.AsSpan(offset + 48, 8).ToArray();
                    await SendAsync(0, Join(VarInt(teleport), position, rotation), cancellation).ConfigureAwait(false);
                }
                if (packet.Id == 12)
                {
                    // Advertise capacity for nine chunks per tick.
                    await SendAsync(11, new byte[] { 0x41, 0x10, 0, 0 }, cancellation).ConfigureAwait(false);
                }
                if (packet.Id == 33) throw new IOException("Pingüin disconnected the play session.");
                return packet;
            }
        }

        public async Task LoginAsync(string name, Guid uuid)
        {
            using var timeout = new CancellationTokenSource(OperationTimeout);
            var cancellation = timeout.Token;
            await HandshakeAsync(2, cancellation).ConfigureAwait(false);
            await SendAsync(0, Join(Text(name), UuidBytes(uuid)), cancellation).ConfigureAwait(false);
            var profile = await ReadRawAsync(cancellation).ConfigureAwait(false);
            var profileName = Text(name);
            if (profile.Id != 2 || profile.Payload.Length < 16 + profileName.Length ||
                !profile.Payload.AsSpan(0, 16).SequenceEqual(UuidBytes(uuid)) ||
                !profile.Payload.AsSpan(16, profileName.Length).SequenceEqual(profileName))
                throw new InvalidDataException($"Unexpected login profile packet {profile.Id} for {name}.");
            await SendAsync(3, Array.Empty<byte>(), cancellation).ConfigureAwait(false);
            while (true)
            {
                var configuration = await ReadRawAsync(cancellation).ConfigureAwait(false);
                if (configuration.Id == 2) throw new IOException("Pingüin disconnected during configuration.");
                if (configuration.Id == 15)
                {
                    var version = protocol == 778 ? "26.4" : "26.4.1";
                    if (!configuration.Payload.AsSpan().SequenceEqual(Join(VarInt(1), Text("minecraft"), Text("core"), Text(version))))
                        throw new InvalidDataException($"Unexpected core pack for protocol {protocol}.");
                    await SendAsync(7, configuration.Payload, cancellation).ConfigureAwait(false);
                }
                if (configuration.Id == 3)
                {
                    await SendAsync(3, Array.Empty<byte>(), cancellation).ConfigureAwait(false);
                    break;
                }
            }

            int chunks = 0;
            bool sawPosition = false;
            bool sawBatch = false;
            while (!sawPosition || !sawBatch || EntityId == 0)
            {
                var packet = await ReadPlayAsync(cancellation).ConfigureAwait(false);
                switch (packet.Id)
                {
                    case 51:
                        EntityId = BinaryPrimitives.ReadInt32BigEndian(packet.Payload);
                        break;
                    case 74:
                        var offset = 0;
                        ReadVarInt(packet.Payload, ref offset);
                        SpawnPosition = packet.Payload.AsSpan(offset, 24).ToArray();
                        sawPosition = true;
                        break;
                    case 47:
                        if (CaptureChunks) SpawnChunks.Add(packet.Payload);
                        chunks++;
                        break;
                    case 12:
                        var batchOffset = 0;
                        sawBatch = chunks > 0 && ReadVarInt(packet.Payload, ref batchOffset) == chunks;
                        if (!sawBatch) throw new InvalidDataException("Invalid initial chunk batch.");
                        break;
                    case 1:
                    case 9:
                    case 71:
                    case 72:
                    case 79:
                        initialPeers.Enqueue(packet);
                        break;
                }
            }
            await SendAsync(44, Array.Empty<byte>(), cancellation).ConfigureAwait(false);
        }

        public async Task<string[]> CaptureCoreRegistriesAsync(string name, Guid uuid)
        {
            if (host != "127.0.0.1" || protocol != 779)
                throw new InvalidOperationException("Use a local Java 26.4.1 server.");

            using var timeout = new CancellationTokenSource(OperationTimeout);
            var cancellation = timeout.Token;
            await HandshakeAsync(2, cancellation).ConfigureAwait(false);
            await SendAsync(0, Join(Text(name), UuidBytes(uuid)), cancellation).ConfigureAwait(false);
            var login = await ReadRawAsync(cancellation).ConfigureAwait(false);
            if (login.Id != 2)
                throw new InvalidDataException("Use a disposable local server with online mode and compression off.");

            await SendAsync(3, Array.Empty<byte>(), cancellation).ConfigureAwait(false);
            await SendAsync(0, Join(Text("en_us"), new byte[] { 2, 0, 1, 127, 1, 0, 1, 0 }), cancellation).ConfigureAwait(false);
            var registries = new List<string>();
            while (true)
            {
                var packet = await ReadRawAsync(cancellation).ConfigureAwait(false);
                if (packet.Id == 2) throw new IOException("Disconnected during configuration.");
                if (packet.Id == 15)
                {
                    var expected = Join(VarInt(1), Text("minecraft"), Text("core"), Text("26.4.1"));
                    if (!packet.Payload.AsSpan().SequenceEqual(expected))
                        throw new InvalidDataException("Expected only the official 26.4.1 core pack.");
                    await SendAsync(7, expected, cancellation).ConfigureAwait(false);
                }
                if (packet.Id == 7)
                {
                    var offset = 0;
                    var key = ReadResourceName(packet.Payload, ref offset);
                    int count = ReadVarInt(packet.Payload, ref offset);
                    if (count < 1 || count > 32768) throw new InvalidDataException("Invalid registry size.");
                    var row = new StringBuilder(key);
                    for (int i = 0; i < count; i++)
                    {
                        row.Append(' ').Append(ReadResourceName(packet.Payload, ref offset));
                        if (offset >= packet.Payload.Length || packet.Payload[offset++] != 0)
                            throw new InvalidDataException("Unexpected registry contents. Use the vanilla core pack only.");
                    }
                    if (offset != packet.Payload.Length) throw new InvalidDataException("Trailing registry data.");
                    registries.Add(row.ToString());
                }
                if (packet.Id == 3)
                {
                    if (!registries.Exists(row => row.StartsWith("minecraft:dimension_type ", StringComparison.Ordinal)) ||
                        !registries.Exists(row => row.StartsWith("minecraft:worldgen/biome ", StringComparison.Ordinal)))
                        throw new InvalidDataException("Missing dimension or biome registry.");
                    return registries.ToArray();
                }
            }
        }

        private static string ReadResourceName(byte[] payload, ref int offset)
        {
            var length = ReadVarInt(payload, ref offset);
            if (length < 1 || length > 256 || length > payload.Length - offset)
                throw new InvalidDataException("Invalid resource identifier length.");
            var value = Encoding.UTF8.GetString(payload, offset, length);
            offset += length;
            if (!System.Text.RegularExpressions.Regex.IsMatch(value, @"\A[a-z0-9_.-]+:[a-z0-9_./-]+\z"))
                throw new InvalidDataException("Invalid resource identifier.");
            return value;
        }

        public async Task<WirePacket> ReadAsync()
        {
            if (initialPeers.Count > 0) return initialPeers.Dequeue();
            using var timeout = new CancellationTokenSource(OperationTimeout);
            return await ReadPlayAsync(timeout.Token).ConfigureAwait(false);
        }

        public async Task PumpAsync(CancellationToken cancellation)
        {
            initialPeers.Clear();
            while (!cancellation.IsCancellationRequested)
            {
                try
                {
                    await ReadPlayAsync(cancellation).ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (cancellation.IsCancellationRequested)
                {
                    return;
                }
            }
        }

        public static async Task<string> QueryStatusAsync(string host, int port)
        {
            using var client = await OpenAsync(host, port).ConfigureAwait(false);
            using var timeout = new CancellationTokenSource(OperationTimeout);
            await client.HandshakeAsync(1, timeout.Token).ConfigureAwait(false);
            await client.SendAsync(0, Array.Empty<byte>(), timeout.Token).ConfigureAwait(false);
            var packet = await client.ReadRawAsync(timeout.Token).ConfigureAwait(false);
            var offset = 0;
            var length = ReadVarInt(packet.Payload, ref offset);
            if (packet.Id != 0 || length != packet.Payload.Length - offset)
                throw new InvalidDataException("Invalid status response.");
            return Encoding.UTF8.GetString(packet.Payload, offset, length);
        }

        public void Dispose()
        {
            // A pending pump or send owns the lock until the socket close unwinds it.
            socket.Dispose();
        }
    }
}
