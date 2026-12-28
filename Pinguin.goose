import std;
import slice_pool;
import os;
import .admin;
import .terrain;
import .chunks;
import .survival;
import .profiles;
import .progression;
import .inventory;
import .barrel;
import .stations;
import .automation;
import .drop_physics;
import .farming;
import .rules;
import .furnace;
import .fauna;
import .water;
import .workstation;
import binary;
import math;

extern fn tcp_listen(port: i32) -> i64;
extern fn tcp_accept(listener: i64) -> i64;
extern fn tcp_send(client: i64, bytes: const u8[:]) -> i32;
extern fn tcp_close(client: i64);
extern fn tcp_cleanup();
extern fn tcp_poll(listener: i64, slots: const i64[:], flags: u8[:], wait_ms: i32) -> i32;
extern fn tcp_receive(client: i64, bytes: u8[:]) -> i32;

let MAX_PACKET = 4096;
let PROTOCOL = 779;
var registries_text: u8[>..] = [];

fn read_registries() -> bool {
    let name = "registry-779.txt";
    var path: u8[>..] = [];
    if file_exists(name) { path.append(name); }
    else {
        if !resource_dir(path) { return false; }
        path.append(name);
    }
    let limit = 65536;
    let size = read_file(path,0,limit+1,registries_text);
    if size <= 0 || size > limit { return false; }
    return spawn_registry_id("minecraft:dimension_type","minecraft:overworld") >= 0 &&
           spawn_registry_id("minecraft:worldgen/biome","minecraft:plains") >= 0;
}

fn decode_varint(bytes: const u8[:], cursor: i64&) -> i64 {
    var value: i64 = 0;
    for i in 5 {
        if cursor >= bytes.len { return -1; }
        let digit = bytes[cursor];
        cursor++;
        if i == 4 && digit > 15 { return -1; }
        value |= ((digit as i64) & 127) << (i * 7);
        if digit < 128 { return value; }
    }
    -1
}

fn write_varint(value: i64, out: u8[>..]&) {
    var rest = value;
    while rest >= 128 {
        out.push(((rest & 127) | 128) as u8);
        rest = rest >> 7;
    }
    out.push(rest as u8);
}

fn handshake_state(packet: const u8[:]) -> i64, i64 {
    var cursor: i64 = 0;
    if decode_varint(packet, cursor) != 0 { return -1, -1; }
    let protocol = decode_varint(packet, cursor);
    let host_size = decode_varint(packet, cursor);
    if protocol < 0 || host_size < 0 || host_size > 765 || host_size + 2 >= packet.len - cursor {
        return -1, -1;
    }
    cursor += host_size + 2;
    let state = decode_varint(packet, cursor);
    if cursor != packet.len { return -1, -1; }
    return protocol, state;
}

fn string_bytes(text: const u8[:], out: u8[>..]&) {
    write_varint(text.len, out);
    out.append(text);
}

fn big_endian(value: i64, count: i64, out: u8[>..]&) {
    for i in count { out.push(((value >> ((count - i - 1) * 8)) & 255) as u8); }
}


let HELLO = 3;
let ACK = 4;
let PACKS = 5;
let FINISH = 6;
let PLAY = 7;
let DRAIN = 8;
struct Session {
    data: u8[4101],
    used: i64,
    expires: i64,
    state: i64,
    protocol: i64,
    id: i64,
    uuid: u8[16],
    name: u8[..16],
    confirmed: bool,
    teleport: i64 = 1,
    life: Vitals,
    profile: i64 = -1,
    xp: i64,
    sent_fire: bool,
    sent_health: f32 = -1.0,
    sent_food: i32,
    sent_sat: f32,
    bag: Inventory,
    at_furnace: bool,
    at_barrel: bool,
    station: i64 = -1,
    at_table: bool,
    table: Workbench,
    table_x: i64,
    table_y: i64,
    table_z: i64,
    mining: u8[..8],
    mining_tick: i64,
    stone: bool = true,
    x: f64 = 0.5,
    y: f64 = 64.0,
    z: f64 = 0.5,
    yaw: f32,
    pitch: f32,
    ground: bool,
    pending: i64,
    next_ping: i64,
    dirty: bool,
    last_x: f64 = 0.5,
    last_y: f64 = 64.0,
    last_z: f64 = 0.5,
    last_yaw: f32,
    last_pitch: f32,
    tracked: bool[SLOTS],
    seen_mobs: i64[FAUNA_LIMIT],
    next_attack: i64,
    visible_drops: bool[DROP_LIMIT],
}
struct Output {
    offset: i64,
    blocked: i64,
    failed: bool,
    base: i64,
    capacity: i64,
    used: i64,
}

var peers: Session[>..] = [];
var pool = slice_pool<u8> { .. };
var outputs: Output[>..] = [];
var sockets: i64[SLOTS] = [-1; SLOTS];
var column: u8[>..] = [];
var next_id: i64 = 1;

fn release_buffer(q: Output&) {
    if q.capacity > 0 {
        free_slice(pool, pool.items[q.base..q.base+q.capacity]);
        q.capacity = 0;
    }
}

fn send_packet(client: i64, id: u8, data: const u8[:]) -> bool {
    let q .= outputs[client];
    if q.failed || q.used + data.len + 6 > 2097152 {
        q.failed = true;
        return false;
    }
    var header: u8[>..] = [];
    write_varint(data.len + (if id < 128 { 1 } else { 2 }), header);
    write_varint(id,header);
    let end = q.used + header.len + data.len;
    if end > q.capacity {
        var cap: i64 = 512;
        while cap < end { cap *= 2; }
        let buf = if q.capacity == 0 { alloc_slice(pool, cap) }
                   else { realloc_slice(pool, pool.items[q.base..q.base+q.capacity], cap) };
        q.base = pool.items.range_index(buf, "invalid queue");
        q.capacity = cap;
    }
    pool.items[q.base+q.used..q.base+q.used+header.len].move_from(header[..]);
    pool.items[q.base+q.used+header.len..q.base+end].move_from(data);
    queued += end - q.used;
    q.used = end;
    sent_packets++;
    true
}

fn same_pack(client: i64, packet: const u8[:]) -> bool {
    var expected: u8[>..] = [7, 1];
    string_bytes("minecraft", expected);
    string_bytes("core", expected);
    string_bytes(if peers[client].protocol == 778 { "26.4" } else { "26.4.1" }, expected);
    packet == expected
}

fn request_packs(client: i64) -> bool {
    var request: u8[>..] = [1];
    string_bytes("minecraft", request);
    string_bytes("core", request);
    string_bytes(if peers[client].protocol == 778 { "26.4" } else { "26.4.1" }, request);
    send_packet(client, 15, request)
}

fn registries(client: i64) -> bool {
    for row in split(registries_text, '\n') {
        if row.len == 0 { continue; }
        let line = if row[row.len-1] == '\r' { row[..row.len-1] } else { row };
        let separator = find(line, " ");
        if separator < 0 { continue; }
        let ids = line[separator+1..];
        var entries = 0;
        for id in split(ids, ' ') { if id.len > 0 { entries++; } }
        var data: u8[>..] = [];
        string_bytes(line[..separator], data);
        write_varint(entries, data);
        for id in split(ids, ' ') {
            if id.len == 0 { continue; }
            string_bytes(id, data);
            data.push(0);
        }
        if !send_packet(client, 7, data) { return false; }
    }
    var features: u8[>..] = [1];
    string_bytes("minecraft:vanilla", features);
    if !send_packet(client, 13, features) ||
       !send_packet(client, 14, [0]) ||
       !send_packet(client, 3, []) { return false; }
    true
}

fn spawn_registry_id(registry: const u8[:], entry: const u8[:]) -> i64 {
    for row in split(registries_text, '\n') {
        if row.len == 0 { continue; }
        let line = if row[row.len-1] == '\r' { row[..row.len-1] } else { row };
        let separator = find(line, " ");
        if separator < 0 || line[..separator] != registry { continue; }
        var index = 0;
        for id in split(line[separator+1..], ' ') {
            if id == entry { return index; }
            index++;
        }
    }
    -1
}

fn send_world(client: i64, home_x: i64, home_y: i64, home_z: i64) -> bool {
    let dimension = "minecraft:overworld";
    let dimension_id = spawn_registry_id("minecraft:dimension_type", dimension);
    if dimension_id < 0 { return false; }
    var join: u8[>..] = [];
    big_endian(peers[client].id, 4, join);
    join.append([0, 1]);
    string_bytes(dimension, join);
    write_varint(MAX_PLAYERS, join);
    join.append([2, 2, 0, 1, 0]);
    write_varint(dimension_id, join);
    string_bytes(dimension, join);
    join.append([if survival_mode { 0 } else { 1 }, 0, if procedural { 0 } else { 1 }, 0, 0, if procedural { sea_level as u8 } else { 63 }, 0, 0]);
    if !send_packet(client, 51, join) { return false; }

    if !send_home(client,home_x,home_y,home_z) ||
       !send_packet(client, 40, [13, 0, 0, 0, 0]) { return false; }

    if !survival_mode && !send_packet(client, 111, [0, 64, 1, 0, 0]) { return false; }
    if !send_packet(client, 108, [0]) || !send_position(client) { return false; }
    send_packet(client, 66, [if survival_mode { 0 } else { 13 }, 61, 76, 204, 205, 61, 204, 204, 205])
}

fn send_position(i: i64) -> bool {
    let p .= peers[i];
    var position: u8[>..] = [];
    write_varint(p.teleport, position);
    binary::write_f64be(position, p.x);
    binary::write_f64be(position, p.y);
    binary::write_f64be(position, p.z);
    for j in 24 { position.push(0); }
    binary::write_f32be(position, p.yaw);
    binary::write_f32be(position, p.pitch);
    big_endian(0,4,position);
    p.confirmed = false;
    p.expires = clock_ns()/1000000 + 15000;
    send_packet(i,74,position)
}

fn flat_column(biome: i64, out: u8[>..]&) {
    var sections: u8[>..] = [];
    for i in 24 {
        let solid = i < 8;
        big_endian(if solid { 4096 } else { 0 }, 2, sections);
        sections.append([0, 0, 0, if solid { 1 } else { 0 }, 0]);
        write_varint(biome, sections);
    }
    // Light masks are length-prefixed little-endian byte arrays in protocol 779.
    var lighting: u8[>..] = [4, 0, 254, 255, 3, 0, 2, 255, 1, 4, 255, 255, 255, 3, 17];
    for i in 17 {
        write_varint(2048, lighting);
        for j in 2048 { lighting.push(255); }
    }
    lighting.push(0);

    out.push(0); // Heightmaps are derived from the blocks.
    write_varint(sections.len, out);
    out.append(sections);
    out.push(0);
    out.append(lighting);
}

fn in_view(x: i64, z: i64, center_x: i64, center_z: i64) -> bool {
    x >= center_x - 1 && x <= center_x + 1 && z >= center_z - 1 && z <= center_z + 1
}

// Flat-world edits store only deviations from the base column. Each record is
// one network BlockPos followed by its authoritative one-byte block state.

var edits: u8[>..] = [];
var save_path: u8[>..] = [];


// Legacy flat creative worlds keep their original nine-byte records.
fn extended_world() -> bool { procedural || survival_mode }

var legacy_world = false;

fn world_path(port: i32, out: u8[>..]&) {
    format(out, "pinguin-", port);
    if natural_lava { out.append("-terrain2"); } else if procedural { out.append("-terrain1"); }
    if survival_mode { out.append("-survival"); }
    if legacy_world { out.append("-v5"); }
    out.append(".world");
}

fn world_header(out: u8[>..]&) {
    out.append("PNGW");
    out.push(if procedural && survival_mode { 5 } else { 1 });
    big_endian(world_seed, 8, out);
    out.push(sea_level as u8);
    out.push(if caves_enabled { 1 } else { 0 });
    out.push(if trees_enabled { 1 } else { 0 });
    out.push(if natural_lava { 2 } else if procedural { 1 } else { 0 });
    out.push(if survival_mode { 1 } else { 0 });
}

var saved_players: u8[>..] = [];
var change_bytes: i64 = 0;

fn load_world() -> bool {
    world_path(server_port, save_path);
    if procedural && survival_mode {
        legacy_world = true;
        var migrated: u8[>..] = [];
        world_path(server_port,migrated);
        if file_exists(migrated) { save_path.resize(0); save_path.append(migrated); }
        else {
            legacy_world = false;
            for version in 3 {
                migrated.resize(0);
                migrated.append(save_path[..save_path.len-6]);
                format(migrated,"-v",4-version,".world");
                if file_exists(migrated) { save_path.resize(0); save_path.append(migrated); break; }
            }
        }
    }
    if !file_exists(save_path) { return true; }
    var raw: u8[>..] = [];
    let limit = edit_limit*9 + 26 + 4194304 + DROP_LIMIT*13 + 135 + FURNACE_BYTES + 7 + PROFILE_LIMIT*PROFILE_SIZE + FAUNA_BYTES + 16 + STATION_LIMIT*144;
    let length = read_file(save_path, 0, limit+1, raw);
    if length < 0 || length > limit { return false; }
    var header_version: u8 = 0;
    if extended_world() {
        var header: u8[>..] = [];
        world_header(header);
        if length >= 22 && header[4] == 5 && raw[4] >= 1 && raw[4] <= 4 && !natural_lava && !legacy_world {
            legacy_world = true;
            header[4] = raw[4];
        }
        if length < 22 || raw[..18] != header { return false; }
        header_version = header[4];
        let n, ok = binary::read_u32be(raw, 18);
        if !ok || n > length-22 || n > edit_limit*9 { return false; }
        edits.append(raw[22..22+n]);
        let account_size, valid = binary::read_u32be(raw,22+n);
        if !valid || account_size > length-26-n { return false; }
        saved_players.append(raw[26+n..26+n+account_size]);
        let start = 26+n+account_size;
        if length-start < 135 { return false; }
        for k in 27 {
            let stack, good = inv_load_stack(raw[start+k*5..start+k*5+5]);
            if !good { return false; }
            stations[0].contents.slots[k] = stack;
        }
        var end = start+135;
        if header[4] >= 2 {
            if end+FURNACE_BYTES > length || !furnace_decode(raw[end..end+FURNACE_BYTES],stations[1].heat) { return false; }
            end += FURNACE_BYTES;
            if end+3 > length { return false; }
            world_time = (raw[end] as i64)*256+raw[end+1];
            rain_level = raw[end+2];
            if world_time >= 24000 || rain_level > 2 { return false; }
            end += 3;
        }
        if header[4] >= 3 {
            let size = decode_profiles(raw[end..]);
            if size < 0 { return false; }
            end += size as u32;
            if !decode_fauna(raw[end..]) { return false; }
            end += FAUNA_BYTES;
            if end+9 > length || raw[end] > 1 { return false; }
            custom_home = raw[end] == 1;
            let hx,hy,hz = unpack_position(raw[end+1..end+9]);
            if abs(hx)>29999999 || abs(hz)>29999999 || hy < -63 || hy > 318 { return false; }
            home = FlowCell { x:hx, y:hy, z:hz };
            end += 9;
        }
        if header[4] >= 4 {
            if !decode_rules(raw[end..]) { return false; }
            end += 5;
            let bytes = decode_stations(raw[end..]);
            if bytes < 0 { return false; }
            end += bytes as u32;
        }
        if !read_drops(raw[end..]) { return false; }
        if saved_players.len > 4194304 || saved_players.len % ACCOUNT_SIZE != 0 { return false; }
        for i in saved_players.len / ACCOUNT_SIZE {
            var bag = Inventory { .. };
            var table = Workbench { .. };
            if !decode_player(saved_players[i*ACCOUNT_SIZE+16..(i+1)*ACCOUNT_SIZE],bag,table) { return false; }
        }
    } else { edits.append(raw); }
    if edits.len > edit_limit*9 || edits.len % 9 != 0 { return false; }
    for i in edits.len/9 {
        let id = edits[i*9+8];
        if (hopper_kind(id) || (id >= FARM_BEETROOT_TAG && id <= FARM_BEETROOT_TAG+3) || (id >= 220 && id <= 235)) && (header_version < 5 || !procedural || !survival_mode) { return false; }
        if storage_kind(id) {
            if !procedural || !survival_mode || header_version < 4 { return false; }
            let x,y,z = unpack_position(edits[i*9..i*9+8]);
            if is_oven(x,y,z) || is_barrel(x,y,z) || y <= -64 || y >= 320 ||
               abs(x)>30000000 || abs(z)>30000000 || station_slot(x,y,z,id) < 0 { return false; }
        }
        if id > 1 && (!extended_world() || !allowed_block(id)) { return false; }
    }
    true
}

// Compact edit tags reserve the last two values for high protocol IDs.
fn edit_state(tag: u8) -> u16 {
    if tag == HOPPER { return HOPPER_DOWN_STATE; }
    if hopper_kind(tag) { return HOPPER_DOWN_STATE+1+(tag-HOPPER_NORTH) as u16; }
    if farm_tag_valid(tag) { return farm_state(tag); }
    if tag == KEG { return 24929; }
    if tag == KILN { return 6884; }
    if tag == 250 { return 4925; }
    if tag == 251 { return 4926; }
    if tag == 252 { return 661; }
    if tag == 254 { return 6866; }
    if tag == 253 { return 9901; }
    tag
}

fn allowed_block(id: u16) -> bool {
    id == 1 || id == 9 || id == 10 || id == 14 || id == 15 || id == 121 ||
    id == 127 || id == 134 || id == 136 || (id >= 139 && id <= 141) || id == 254 || id == 253 || id == 252 || id == 251 || id == 250 || (id <= 255 && (farm_tag_valid(id as u8) || storage_kind(id as u8))) || fluid_state(id)
}

fn natural_state(x: i64, y: i64, z: i64) -> u16 {
    if is_oven(x,y,z) { return oven_state(); }
    if is_barrel(x,y,z) { return 24929; }
    if procedural { return generated_block(x, y, z); }
    if y < 64 { return 1; }
    0
}

fn block_pos(x: i64, y: i64, z: i64, out: u8[>..]&) {
    let high = ((x & 67108863) << 6) | ((z & 67108863) >> 20);
    let low = ((z & 1048575) << 12) | (y & 4095);
    big_endian(high, 4, out);
    big_endian(low, 4, out);
}

fn block_at(x: i64, y: i64, z: i64) -> u16 {
    if y < -64 || y >= 320 { return 0; }
    if edits.len == 0 { return natural_state(x,y,z); }
    var pos: u8[>..] = [];
    block_pos(x,y,z,pos);
    state_at(pos,y)
}

var custom_home = false;
var home = FlowCell { .. };

fn valid_home(pos: FlowCell) -> bool {
    if pos.y < -63 || pos.y > 318 || abs(pos.x) > 29999999 || abs(pos.z) > 29999999 { return false; }
    let x = pos.x+0.5;
    let z = pos.z+0.5;
    return solid_box(x,pos.y-0.05,z,0.05) && !solid_box(x,pos.y,z,1.8) &&
           !fluid_state(block_at(pos.x,pos.y,pos.z)) && !fluid_state(block_at(pos.x,pos.y+1,pos.z));
}

fn send_home(i: i64,x: i64,y: i64,z: i64) -> bool {
    var data: u8[>..] = [];
    string_bytes("minecraft:overworld",data);
    block_pos(x,y,z,data);
    big_endian(0,8,data);
    send_packet(i,100,data)
}

fn safe_spawn() -> i64,i64,i64 {
    if custom_home && valid_home(home) { return home.x,home.y,home.z; }
    if !extended_world() { return 0,64,0; }
    let dx = [0,1,-1,0,0,1,-1,1,-1];
    let dz = [0,0,0,1,-1,1,1,-1,-1];
    for radius in 1..9 {
        for k in 9 {
            if k == 0 && radius != 1 { continue; }
            let x = dx[k]*radius;
            let z = dz[k]*radius;
            for i in 382 {
                let y = 317-i;
                let state = block_at(x,y,z);
                if state == 0 || farm_crop(state) || state == 4926 || state == TERRAIN_SHORT_GRASS || state == TERRAIN_POPPY { continue; }
                if lava_state(state) || state == FARM_SOIL { break; }
                if water_state(state) {
                    let below = block_at(x,y-1,z);
                    if below != 0 && !fluid_state(below) && block_at(x,y+1,z) == 0 { return x,y,z; }
                    break;
                }
                if !solid_box(x+0.5,y+1,z+0.5,1.8) { return x,y+1,z; }
                break;
            }
        }
    }
    return 0,-100,0;
}

fn build_column(cx: i64, cz: i64, out: u8[>..]&) {
    let index = cache_column(cx,cz);
    var cells: u16[>..] = [];
    cells.append(base_blocks[index*VOLUME..(index+1)*VOLUME]);
    if survival_mode && cx == -1 && cz == 0 { cells[(sea_level+68)*256+46] = oven_state(); }
    if survival_mode && cx == 0 && cz == 0 { cells[(sea_level+4+64)*256+34] = 24929; }
    for i in edits.len/9 {
        let x,y,z = unpack_position(edits[i*9..i*9+8]);
        if y >= -64 && y < 320 && chunk_axis(x) == cx && chunk_axis(z) == cz {
            cells[(y+64)*256+(z&15)*16+(x&15)] = placed_state(edits[i*9+8],x,y,z);
        }
    }
    encode_chunk(index,cells,out);
}

fn signed_field(value: i64, width: i64) -> i64 {
    let sign = 1 << (width - 1);
    (value ^ sign) - sign
}

fn unpack_position(bytes: const u8[:]) -> i64, i64, i64 {
    var bits: u64 = 0;
    for byte in bytes { bits = (bits << 8) | byte; }
    let x = signed_field((bits >> 38) as i64, 26);
    let z = signed_field(((bits >> 12) & 67108863) as i64, 26);
    let y = signed_field((bits & 4095) as i64, 12);
    return x, y, z;
}

fn find_edit(pos: const u8[:]) -> i64 {
    for i in edits.len / 9 {
        if edits[i*9..i*9+8] == pos { return i*9; }
    }
    -1
}

fn state_at(pos: const u8[:], y: i64) -> u16 {
    let index = find_edit(pos);
    let x, height, z = unpack_position(pos);
    if index >= 0 { return placed_state(edits[index+8],x,y,z); }
    natural_state(x, y, z)
}

// Only the main loop owns committed edits. One snapshot may be in flight.
// The writer receives a private copy and never touches sockets or session data.
struct Snapshot {
    stop: bool,
    bytes: u8[>..],
}
struct Action {
    slot: i64,
    id: i64,
    x: f64,
    y: f64,
    z: f64,
    stone: bool,
    packet: u8[..512],
}
var actions: Action[256] = [Action { .. }; 256];
var head: i64 = 0;
var count_actions: i64 = 0;
// Goose starts native worker IDs at zero.
var writer: i64 = -1;
var saving = false;
var manual = false;
var snapshot = Snapshot { .. };
var target: u8[..9] = [];
var ack_sequence: i64 = 0;

thread_fn write_world(port: i32) {
    var path: u8[>..] = [];
    world_path(port, path);
    loop {
        let job = qget<Snapshot>();
        if job.stop { return; }
        qput(write_file_atomic(path, job.bytes));
    }
}

fn start_save() {
    change_bytes = snapshot.bytes.len;
    if extended_world() {
        var encoded: u8[>..] = [];
        world_header(encoded);
        big_endian(change_bytes, 4, encoded);
        encoded.append(snapshot.bytes);
        let extra = if account_dirty && account_offset(account_key) < 0 { ACCOUNT_SIZE } else { 0 };
        big_endian(saved_players.len + extra,4,encoded);
        encode_accounts(encoded);
        account_end = encoded.len;
        encode_station(0,encoded);
        if procedural && survival_mode {
            encode_station(1,encoded);
            big_endian(world_time,2,encoded);
            encoded.push(rain_level);
            for i in peers.len { if peers[i].state == PLAY { remember_player(peers[i]); } }
            let food_profile = if pending_food > 0 { profile_index(account_key) } else { -1 };
            var prior = Vitals { .. };
            if food_profile >= 0 {
                prior = profiles[food_profile].life;
                eat(profiles[food_profile].life,pending_food,3.0);
            }
            if xp_profile >= 0 { profiles[xp_profile].xp += xp_pending; }
            encode_profiles(encoded);
            if food_profile >= 0 { profiles[food_profile].life = prior; }
            encode_fauna(encoded);
            encoded.push(if custom_home { 1 } else { 0 });
            block_pos(home.x,home.y,home.z,encoded);
            encode_rules(encoded);
            encode_stations(encoded);
            if xp_profile >= 0 { profiles[xp_profile].xp -= xp_pending; }
        }
        write_drops(encoded);
        snapshot.bytes.resize(0);
        snapshot.bytes.append(encoded);
    }
    if writer < 0 {
        qlimit<Snapshot>(1);
        qlimit<bool>(1);
        writer = thread_spawn(write_world, server_port);
    }
    if !qput(snapshot) { abort("unexpected full save queue"); }
    saving = true;
}


let ACCOUNT_SIZE = 16 + INVENTORY_BYTES + 45;
var staging_table = Workbench { .. };

fn decode_player(data: const u8[:], bag: Inventory&, table: Workbench&) -> bool {
    if data.len != ACCOUNT_SIZE-16 || !inventory_decode(data[..INVENTORY_BYTES],bag) { return false; }
    for k in 9 {
        let start = INVENTORY_BYTES + k*5;
        let stack, ok = inv_load_stack(data[start..start+5]);
        if !ok { return false; }
        table.grid[k] = stack;
    }
    true
}

fn encode_player(out: u8[>..]&) {
    inventory_encode(staging_inventory,out);
    for stack in staging_table.grid { inv_save_stack(stack,out); }
}
var staging_inventory = Inventory { .. };
var account_key: u8[16] = [0; 16];
var account_dirty = false;
var menu_action = false;
var pending_food: i32 = 0;

fn account_offset(uuid: const u8[:]) -> i64 {
    for i in saved_players.len / ACCOUNT_SIZE {
        let start = i * ACCOUNT_SIZE;
        if saved_players[start..start+16] == uuid { return start; }
    }
    -1
}

var next_barrel = Barrel { .. };
var barrel_pending = false;

var next_oven = Furnace { .. };
var oven_pending = false;
var oven_dirty = false;

fn is_oven(x: i64,y: i64,z: i64) -> bool {
    survival_mode && procedural && x == -2 && y == sea_level+4 && z == 2
}

fn oven_state() -> u16 { if stations[1].heat.burn_left > 0 { 6883 } else { 6884 } }


fn oven_properties(i: i64) {
    let oven .= stations[peers[i].station].heat;
    let values = [oven.burn_left,oven.burn_total,oven.progress,FURNACE_COOK_TICKS];
    for k in 4 {
        var data: u8[>..] = [FURNACE_WINDOW];
        big_endian(k,2,data);
        big_endian(values[k],2,data);
        send_packet(i,20,data);
    }
}

fn open_oven(i: i64) {
    var data: u8[>..] = [FURNACE_WINDOW,15,8,0,5];
    data.append("Horno");
    send_packet(i,61,data);
    peers[i].at_furnace = true;
    inv_changed(peers[i].bag);
    send_inventory(i);
    oven_properties(i);
}

var light_changed = false;
var sky_changed = false;

fn light_column(cx: i64, cz: i64, sky: bool) {
    var data: u8[>..] = [];
    for i in peers.len {
        let p .= peers[i];
        if p.state != PLAY || !in_view(cx,cz,chunk_axis(p.x),chunk_axis(p.z)) { continue; }
        if data.len == 0 {
            if sky { encode_sky_light_update(cx,cz,data); }
            else { encode_block_light_update(cx,cz,data); }
        }
        send_packet(i,50,data);
    }
}

fn update_lights(changes: const FlowCell[:], sky: bool) {
    for k in changes.len {
        let c = changes[k];
        for cx in chunk_axis(c.x-LIGHT_RANGE)..chunk_axis(c.x+LIGHT_RANGE)+1 {
            for cz in chunk_axis(c.z-LIGHT_RANGE)..chunk_axis(c.z+LIGHT_RANGE)+1 {
                var sent = false;
                for j in k {
                    if source_in_light_area(changes[j].x,changes[j].z,cx*16-LIGHT_RANGE,cz*16-LIGHT_RANGE) {
                        sent = true;
                        break;
                    }
                }
                if !sent { light_column(cx,cz,sky); }
            }
        }
    }
}

fn update_light(x: i64,z: i64) {
    update_lights([FlowCell { x:x,y:0,z:z }],false);
}

fn notify_block(x: i64,y: i64,z: i64) {
    var data: u8[>..] = [];
    block_pos(x,y,z,data);
    write_varint(block_at(x,y,z),data);
    for i in peers.len {
        let p .= peers[i];
        if p.state == PLAY && in_view(chunk_axis(x),chunk_axis(z),chunk_axis(p.x),chunk_axis(p.z)) {
            send_packet(i,9,data);
        }
    }
}

var oven_cursor: i64 = 1;

fn step_oven() {
    if saving { return; }
    for j in stations.len {
        let index = (oven_cursor+j)%stations.len;
        if stations[index].kind != KILN { continue; }
        advance_oven(index);
        if saving { oven_cursor = (index+1)%stations.len; return; }
    }
}

fn advance_oven(index: i64) {
    let oven .= stations[index].heat;
    if saving || (oven.burn_left == 0 && oven.progress == 0 && (oven.slots[0].count == 0 || oven.slots[1].count == 0)) { return; }
    next_oven = oven;
    let done = furnace_step(next_oven);
    if done || next_oven.slots[1].item != oven.slots[1].item || next_oven.slots[1].count != oven.slots[1].count || (oven.burn_left == 1 && next_oven.burn_left == 0) {
        oven_pending = true;
        pending_station = index;
        manual = true;
        snapshot.bytes.resize(0);
        snapshot.bytes.append(edits);
        start_save();
    } else if next_oven.burn_left != oven.burn_left || next_oven.progress != oven.progress {
        oven = next_oven;
        oven_dirty = true;
        if ticks%4 == 0 {
            for i in peers.len { if peers[i].state == PLAY && peers[i].at_furnace && peers[i].station == index { oven_properties(i); } }
        }
    }
}

fn is_barrel(x: i64,y: i64,z: i64) -> bool {
    survival_mode && procedural && x == 2 && y == sea_level+4 && z == 2
}


fn near_table(p: Session&) -> bool {
    let dx = p.x-p.table_x-0.5;
    let dy = p.y+1.62-p.table_y-0.5;
    let dz = p.z-p.table_z-0.5;
    dx*dx+dy*dy+dz*dz <= 25.0 && block_at(p.table_x,p.table_y,p.table_z) == 6866
}

fn open_table(i: i64,x: i64,y: i64,z: i64) {
    let p .= peers[i];
    p.table_x = x;
    p.table_y = y;
    p.table_z = z;
    if !near_table(p) { return; }
    p.at_table = true;
    p.at_barrel = false;
    inv_changed(p.bag);
    var data: u8[>..] = [2,13,8];
    let title = "Mesa de trabajo";
    big_endian(title.len,2,data);
    data.append(title);
    send_packet(i,61,data);
    send_inventory(i);
}

fn open_barrel(i: i64) {
    let hopper = hopper_kind(stations[peers[i].station].kind);
    let title = if hopper { "Hopper" } else { "Shared barrel" };
    var data: u8[>..] = [1,if hopper { 17 } else { 2 },8];
    big_endian(title.len,2,data);
    data.append(title);
    send_packet(i,61,data);
    peers[i].at_barrel = true;
    peers[i].at_table = false;
    inv_changed(peers[i].bag);
    send_inventory(i);
}

fn send_inventory(i: i64) -> bool {
    var data: u8[>..] = [];
    if peers[i].at_furnace { furnace_content(stations[peers[i].station].heat,peers[i].bag,data); }
    else if peers[i].at_table { workbench_content(peers[i].table,peers[i].bag,data); }
    else if peers[i].at_barrel { barrel_content(stations[peers[i].station].contents,storage_size(stations[peers[i].station].kind),peers[i].bag,data); }
    else { inventory_content(peers[i].bag,175,75,data); }
    send_packet(i,19,data)
}

fn remember_player(p: Session&) {
    if p.profile < 0 { return; }
    profiles[p.profile] = Profile { uuid:p.uuid, x:p.x, y:p.y, z:p.z, yaw:p.yaw, pitch:p.pitch, life:p.life, xp:p.xp };
}

fn resume_player(p: Session&) -> bool {
    p.profile = profile_index(p.uuid);
    if p.profile < 0 {
        if profiles.len >= PROFILE_LIMIT { return false; }
        p.profile = profiles.len;
        profiles.push(Profile { .. });
        remember_player(p);
        return true;
    }
    let last = profiles[p.profile];
    p.xp = last.xp;
    if dead(last.life) { return true; }
    p.life = last.life;
    if last.y >= -63 && last.y <= 318 && !lava_state(block_at(floor(last.x) as i64,floor(last.y) as i64,floor(last.z) as i64)) &&
       !lava_state(block_at(floor(last.x) as i64,floor(last.y+1.62) as i64,floor(last.z) as i64)) && !solid_box(last.x,last.y,last.z,1.8) &&
       (solid_box(last.x,last.y-0.05,last.z,0.05) || water_state(block_at(floor(last.x) as i64,floor(last.y) as i64,floor(last.z) as i64))) {
        p.x = last.x;
        p.y = last.y;
        p.z = last.z;
        p.yaw = last.yaw;
        p.pitch = last.pitch;
    } else { p.life.fall_distance = 0.0; }
    true
}

fn restore_account(i: i64) -> bool {
    let p .= peers[i];
    let offset = account_offset(p.uuid);
    if offset >= 0 && !decode_player(saved_players[offset+16..offset+ACCOUNT_SIZE],p.bag,p.table) { return false; }
    send_packet(i,108,[p.bag.hotbar]) && send_inventory(i)
}

fn stage_account(i: i64) -> bool {
    let p .= peers[i];
    if saved_players.len + ACCOUNT_SIZE > 4194304 && account_offset(p.uuid) < 0 { return false; }
    account_key = p.uuid;
    staging_inventory = p.bag;
    staging_table = p.table;
    true
}

fn encode_accounts(out: u8[>..]&) {
    out.append(saved_players);
    if !account_dirty { return; }
    let offset = account_offset(account_key);
    if offset < 0 {
        out.append(account_key);
        encode_player(out);
    } else {
        var data: u8[>..] = [];
        encode_player(data);
        let start = out.len - saved_players.len + offset + 16;
        out[start..start+ACCOUNT_SIZE-16].move_from(data[..]);
    }
}

fn commit_account(ok: bool) {
    if !account_dirty { return; }
    if ok && pending_food > 0 {
        let idx = profile_index(account_key);
        if idx >= 0 { eat(profiles[idx].life,pending_food,3.0); }
    }
    if ok && barrel_pending {
        stations[pending_station].contents = next_barrel;
        for j in peers.len {
            if peers[j].state == PLAY && peers[j].at_barrel && peers[j].station == pending_station && peers[j].uuid != account_key {
                inv_changed(peers[j].bag);
                send_inventory(j);
            }
        }
    }
    barrel_pending = false;
    if ok {
        saved_players.resize(0);
        saved_players.append(snapshot.bytes[26+change_bytes..account_end]);
    }
    for i in peers.len {
        let p .= peers[i];
        if p.state != PLAY || p.uuid != account_key { continue; }
        if ok {
            var old: u8[>..] = [];
            var current: u8[>..] = [];
            equipment_packet(p.id,p.bag,old);
            equipment_packet(p.id,staging_inventory,current);
            if old != current {
                for j in peers.len {
                    if peers[j].state == PLAY && peers[j].tracked[i] { send_packet(j,105,current); }
                }
            }
            p.bag = staging_inventory;
            p.table = staging_table;
            if pending_food > 0 { eat(p.life,pending_food,3.0); }
        }
        send_inventory(i);
    }
    pending_food = 0;
    account_dirty = false;
}

fn item_for(id: u16) -> i64 {
    if id == FARM_SOIL { return 67; }
    if id == TERRAIN_SHORT_GRASS { return FARM_SEEDS; }
    if hopper_state(id) { return HOPPER_ITEM; }
    if id == 24929 { return 1532; }
    if id == 6883 || id == 6884 { return 419; }
    if id == 4926 { return 407; }
    if id == 9 || id == 10 { return 67; }
    if id == 1 || id == 14 || id == 35891 { return 74; }
    if id >= 139 && id <= 141 { return 175; }
    if id == 6866 { return 417; }
    if id == 9901 { return 465; }
    if id == 15 { return 75; }
    if id == 121 { return 100; }
    if id == 127 { return 104; }
    if id == 136 || id == 137 { return 1033; }
    if id == 134 || id == 135 { return 1040; }
    0
}

fn place_state(item: i64) -> u8 {
    if procedural && item == HOPPER_ITEM { return HOPPER; }
    if procedural && item == 1532 { return KEG; }
    if procedural && item == 419 { return KILN; }
    if item == 406 { return 250; }
    if item == 407 { return 251; }
    if item == 243 { return 252; }
    if item == 417 { return 254; }
    if item == 465 { return 253; }
    if item == 1 { return 1; }
    if item == 67 { return 10; }
    if item == 74 { return 14; }
    if item == 175 { return 140; }
    if item == 75 { return 15; }
    if item == 100 { return 121; }
    if item == 104 { return 127; }
    0
}


// A drop and its owner's inventory change share one durable snapshot.
let DROP_LIMIT = 256;
struct Drop {
    entity: i64,
    item: ItemStack,
    x: i64,
    y: i64,
    z: i64,
    owner: i64,
    since: i64,
}
var drops: Drop[DROP_LIMIT] = [Drop { .. }; DROP_LIMIT];
var drop_slot: i64 = -1;
var proposed = Drop { .. };
var account_end: i64 = 0;

fn read_drops(raw: const u8[:]) -> bool {
    if raw.len%13 != 0 || raw.len/13 > DROP_LIMIT { return false; }
    for i in raw.len/13 {
        let record = raw[i*13..i*13+13];
        let x,y,z = unpack_position(record[..8]);
        let stack, ok = inv_load_stack(record[8..]);
        if !ok || stack.count == 0 || y < -64 || y >= 320 || abs(x)>30000000 || abs(z)>30000000 { return false; }
        drops[i] = Drop { entity: next_id, item: stack, x: x, y: y, z: z, .. };
        next_id++;
        drop_count++;
    }
    true
}

fn write_drops(out: u8[>..]&) {
    for i in DROP_LIMIT {
        let d = if i == drop_slot { proposed } else { drops[i] };
        if d.entity == 0 { continue; }
        block_pos(d.x,d.y,d.z,out);
        inv_save_stack(d.item,out);
    }
}

fn show_drop(i: i64, d: Drop) {
    var data: u8[>..] = [];
    write_varint(d.entity,data);
    big_endian(0x50494E4755494000,8,data);
    data.push(128);
    big_endian(d.entity,7,data);
    write_varint(74,data);
    binary::write_f64be(data,d.x+0.5);
    binary::write_f64be(data,d.y+0.1);
    binary::write_f64be(data,d.z+0.5);
    data.append([0,0,0,0,0]);
    send_packet(i,1,data);
    data.resize(0);
    write_varint(d.entity,data);
    data.append([8,7]);
    inv_write_slot(d.item,data);
    data.push(255);
    send_packet(i,102,data);
}

fn remove_drop(i: i64, d: Drop, collector: i64) {
    var data: u8[>..] = [];
    if collector > 0 {
        write_varint(d.entity,data);
        write_varint(collector,data);
        write_varint(d.item.count,data);
        send_packet(i,128,data);
        data.resize(0);
    }
    data.push(1);
    write_varint(d.entity,data);
    send_packet(i,79,data);
}

fn can_pick(p: Session&, d: Drop) -> bool {
    if ticks-d.since < (if d.owner == p.id { 40 } else { 5 }) { return false; }
    let dx = p.x-d.x-0.5;
    let dz = p.z-d.z-0.5;
    dx*dx+dz*dz < 1.6 && abs(p.y-d.y) < 1.5
}

fn track_drops(i: i64) {
    let p .= peers[i];
    for j in DROP_LIMIT {
        let d = drops[j];
        if d.entity == 0 { continue; }
        let seen = in_view(chunk_axis(d.x),chunk_axis(d.z),chunk_axis(p.x),chunk_axis(p.z));
        if seen != p.visible_drops[j] {
            if seen { show_drop(i,d); } else { remove_drop(i,d,0); }
            p.visible_drops[j] = seen;
        }
        if seen && ticks%5 == 0 && can_pick(p,d) && count_actions < actions.len {
            var request: u8[>..] = [253,j as u8];
            write_varint(d.entity,request);
            enqueue_action(i,request);
            break;
        }
    }
}

fn take_drop(i: i64, packet: const u8[:], inv: Inventory&) -> bool {
    let j = packet[1];
    let d = drops[j];
    var cursor: i64 = 2;
    if d.entity == 0 || decode_varint(packet,cursor) != d.entity || !can_pick(peers[i],d) { return false; }
    if !inventory_add_worn(inv,d.item.item,d.item.count,d.item.damage) { return false; }
    drop_slot = j;
    proposed = Drop { .. };
    true
}

fn toss(i: i64, inv: Inventory&, all: bool) -> bool {
    let p .= peers[i];
    let stack = inventory_selected(inv);
    if stack.count == 0 || next_id > 2147483647 { return false; }
    let amount: u8 = if all { stack.count } else { 1 };
    let x = floor(p.x) as i64;
    var y = floor(p.y) as i64;
    let z = floor(p.z) as i64;
    if y < -63 || y >= 320 { return false; }
    y = drop_rest_y(x,y,z);
    for j in DROP_LIMIT {
        if drops[j].entity != 0 { continue; }
        if !inventory_take_selected(inv,amount) { return false; }
        proposed = Drop { entity: next_id, item: ItemStack { item: stack.item, count: amount, damage: stack.damage },
                          x: x, y: y, z: z, owner: p.id, since: ticks };
        next_id++;
        drop_slot = j;
        return true;
    }
    false
}

fn finish_drop(ok: bool) {
    if drop_slot < 0 { return; }
    if ok {
        let old = drops[drop_slot];
        if old.entity != 0 {
            for i in peers.len {
                if peers[i].visible_drops[drop_slot] {
                    remove_drop(i,old,if manual { 0 } else { actions[head].id });
                    peers[i].visible_drops[drop_slot] = false;
                }
            }
            drop_count--;
        } else { drop_count++; }
        drops[drop_slot] = proposed;
    }
    drop_slot = -1;
}

var bucket_pending = false;

fn use_bucket(i: i64, packet: const u8[:], item: i64) -> bool {
    let p .= peers[i];
    let yaw,ok = binary::read_f32be(packet,packet.len-8);
    let pitch,valid = binary::read_f32be(packet,packet.len-4);
    if !ok || !valid || !(yaw >= -1.0e9 && yaw <= 1.0e9 && pitch >= -90.0 && pitch <= 90.0) { return false; }
    let h = (yaw as f64)*0.017453292519943295;
    let v = (pitch as f64)*0.017453292519943295;
    let dx = -sin(h)*cos(v);
    let dy = -sin(v);
    let dz = cos(h)*cos(v);
    var x = floor(p.x) as i64;
    var y = floor(p.y+1.62) as i64;
    var z = floor(p.z) as i64;
    for k in 100 {
        let t = (k+1)*0.05;
        let bx = floor(p.x+t*dx) as i64;
        let by = floor(p.y+1.62+t*dy) as i64;
        let bz = floor(p.z+t*dz) as i64;
        let state = block_at(bx,by,bz);
        if state == 0 || (fluid_state(state) && (item != 1151 || (state != 89 && state != 105))) {
            x = bx;
            y = by;
            z = bz;
            continue;
        }
        if item == 1151 {
            if state != 89 && state != 105 { return false; }
            x = bx;
            y = by;
            z = bz;
        } else {
            let prior = block_at(x,y,z);
            if prior != 0 && (!fluid_state(prior) || prior == 89 || prior == 105) { return false; }
        }
        if y <= -64 || y >= 320 || abs(x)>30000000 || abs(z)>30000000 { return false; }
        if !inventory_take_selected(staging_inventory,1) ||
           !inventory_add(staging_inventory,if item != 1151 { 1151 } else if state == 105 { 1153 } else { 1152 },1) { return false; }
        var pos: u8[>..] = [];
        block_pos(x,y,z,pos);
        target.resize(0);
        target.append(pos);
        account_dirty = true;
        save_edit(pos,if item == 1152 { 89 } else if item == 1153 { 105 } else { 0 });
        account_dirty = saving;
        bucket_pending = saving;
        menu_action = saving;
        return saving;
    }
    false
}

fn menu(i: i64, packet: const u8[:]) {
    let op = packet[0];
    if !stage_account(i) {
        if op == 248 { hurt(peers[i].life,2.0); send_life(i); }
        else { send_inventory(i); }
        return;
    }
    if (op == 67 || op == 41) && (peers[i].at_furnace || peers[i].at_barrel || peers[i].at_table) { send_inventory(i); return; }
    let inv .= staging_inventory;
    var changed = false;
    if op == 249 {
        var cursor: i64 = 1;
        reward(peers[i],decode_varint(packet,cursor));
        if xp_profile < 0 { return; }
        menu_action = true;
        snapshot.bytes.resize(0);
        snapshot.bytes.append(edits);
        start_save();
        return;
    } else if op == 248 {
        let revision = inv.state;
        let damage = armor_hit(inv,2.0);
        hurt(peers[i].life,damage);
        send_life(i);
        if inv.state == revision { return; }
        changed = true;
    } else if op == 253 {
        if !take_drop(i,packet,inv) { return; }
        changed = true;
    } else if op == 41 {
        if packet[1] == 6 {
            let slot = HOTBAR_START + inv.hotbar;
            let held = inv.slots[slot];
            inv.slots[slot] = inv.slots[45];
            inv.slots[45] = held;
            inv_changed(inv);
            changed = true;
        } else { changed = toss(i,inv,packet[1] == 3); }
    } else if op == 54 {
        changed = inventory_select(inv,packet[2]);
    } else if op == 18 {
        if peers[i].at_furnace {
            if near_station(peers[i]) {
                let oven .= stations[peers[i].station].heat;
                next_oven = oven;
                changed = furnace_click(next_oven,inv,packet[1..]);
                if changed {
                    if next_oven.slots[2].count < oven.slots[2].count {
                        reward(peers[i],(oven.slots[2].count as i64)-next_oven.slots[2].count);
                    }
                    for k in 3 {
                        if next_oven.slots[k].item != oven.slots[k].item || next_oven.slots[k].count != oven.slots[k].count { oven_pending = true; }
                    }
                }
            }
        } else if peers[i].at_table {
            if near_table(peers[i]) { changed = workbench_click(staging_table,inv,packet[1..]); }
        } else if peers[i].at_barrel && near_station(peers[i]) {
            next_barrel = stations[peers[i].station].contents;
            changed = barrel_click(next_barrel,storage_size(stations[peers[i].station].kind),inv,packet[1..]);
            barrel_pending = changed;
        } else if !peers[i].at_barrel {
            changed = inventory_click(inv, packet[1..], 175, 75);
        }
    } else if op == 19 && packet.len == 2 && packet[1] == 2 && peers[i].at_table {
        peers[i].at_table = false;
        changed = workbench_close(staging_table,inv);
    } else if op == 19 && peers[i].at_furnace && packet.len == 2 && packet[1] == FURNACE_WINDOW {
        peers[i].at_furnace = false;
        changed = inventory_close(inv);
    } else if op == 19 && !peers[i].at_furnace && !peers[i].at_table && packet.len == 2 && packet[1] == (if peers[i].at_barrel { 1 } else { 0 }) {
        peers[i].at_barrel = false;
        changed = inventory_close(inv);
    } else if op == 250 {
        var cursor: i64 = 1;
        let item = decode_varint(packet,cursor);
        changed = inventory_add(inv,item,packet[cursor]);
    } else if op == 251 {
        let state = inv.state;
        inv = Inventory { .. };
        staging_table = Workbench { .. };
        inv.state = (state+1)&32767;
        changed = true;
    } else if op == 252 {
        changed = inventory_craft(inv,175,75);
    } else if procedural && op == 67 && packet[1] == 0 && (inventory_selected(inv).item == 1151 || inventory_selected(inv).item == 1152 || inventory_selected(inv).item == 1153) {
        if !use_bucket(i,packet,inventory_selected(inv).item) { send_inventory(i); }
        return;
    } else if op == 67 && packet.len >= 3 && packet[1] == 0 && peers[i].life.food < 20 {
        let held = inventory_selected(inv);
        let meat = held.item == 1121 || held.item == 1285 || held.item == 1287 || held.item == 1441;
        let vegetable = (held.item >= 1403 && held.item <= 1405) || held.item == FARM_BEETROOT_ITEM;
        if held.item == 1030 || held.item == 1090 || meat || vegetable {
            changed = inventory_take_selected(inv,1);
            if changed { pending_food = if meat { if held.item == 1121 || held.item == 1285 { 8 } else { 6 } } else if held.item == 1030 { 4 } else if held.item == 1403 { 3 } else if held.item == 1404 || held.item == FARM_BEETROOT_ITEM { 1 } else { 5 }; }
        }
    }
    if !changed { send_inventory(i); return; }
    if oven_pending || barrel_pending { pending_station = peers[i].station; }
    menu_action = true;
    account_dirty = true;
    snapshot.bytes.resize(0);
    snapshot.bytes.append(edits);
    start_save();
}

fn enqueue_action(i: i64, packet: const u8[:]) -> bool {
    // Reserve a slot per hostile so client traffic cannot bypass armor processing.
    let limit = if packet[0] == 248 { actions.len } else { actions.len-FAUNA_LIMIT };
    if count_actions >= limit || packet.len > 512 { return false; }
    let p .= peers[i];
    let a .= actions[(head+count_actions) % actions.len];
    a.slot = i;
    a.id = p.id;
    a.x = p.x;
    a.y = p.y;
    a.z = p.z;
    a.stone = p.stone;
    a.packet.resize(0);
    a.packet.append(packet);
    count_actions++;
    true
}

fn publish_action(changed: bool) {
    let a .= actions[head];
    let x, y, z = unpack_position(target[..8]);
    var message: u8[>..] = [];
    message.append(target[..8]);
    write_varint(state_at(target[..8],y), message);
    for i in peers.len {
        let p .= peers[i];
        if p.state != PLAY { continue; }
        if p.id == a.id || (changed && in_view(chunk_axis(x), chunk_axis(z), chunk_axis(p.x), chunk_axis(p.z))) {
            send_packet(i, 9, message);
        }
        if p.id == a.id {
            var ack: u8[>..] = [];
            write_varint(ack_sequence, ack);
            send_packet(i, 5, ack);
        }
    }
}

fn finish_save(ok: bool) {
    var changed_lights: FlowCell[>..] = [];
    var changed_sky: FlowCell[>..] = [];
    if ok {
        for cell in flow_changes {
            if lava_state(block_at(cell.x,cell.y,cell.z)) { changed_lights.push(cell); }
        }
        edits.resize(0);
        let offset = if extended_world() { 22 } else { 0 };
        edits.append(snapshot.bytes[offset..offset+change_bytes]);
    } else { write_stderr("Could not save block changes\n"); }
    if ok && removing >= 2 { stations[removing] = Station { .. }; }
    if ok && !manual && (!menu_action || bucket_pending) && procedural && survival_mode {
        let x,y,z = unpack_position(target[..8]);
        if !bucket_pending && storage_kind(target[8]) {
            station_slot(x,y,z,target[8]);
        }
        wake_water(x,y,z);
        if bucket_pending { notify_block(x,y,z); update_light(x,z); }
        for h in settled { wake_water(x,h,z); }
    }
    bucket_pending = false;
    if ok { oven_dirty = false; }
    if ok && oven_pending {
        let entry .= stations[pending_station];
        let lit = entry.heat.burn_left > 0;
        entry.heat = next_oven;
        if lit != (entry.heat.burn_left > 0) { notify_block(entry.x,entry.y,entry.z); update_light(entry.x,entry.z); }
        for j in peers.len {
            if peers[j].state != PLAY || !peers[j].at_furnace || peers[j].station != pending_station { continue; }
            if !account_dirty || peers[j].uuid != account_key { inv_changed(peers[j].bag); send_inventory(j); }
            oven_properties(j);
        }
    }
    if hit_pending >= 0 {
        if !ok { fauna_mobs[hit_pending] = before_hit; }
        hit_pending = -1;
    }
    finish_reward(ok);
    finish_drop(ok);
    if manual {
        if ok && !oven_pending && flow_changes.len == 0 && farm_changes.len == 0 && transfer_ids.len == 0 { print("[INFO] World saved"); }
        manual = false;
    } else {
        if !menu_action {
            publish_action(ok);
            if ok && (light_changed || sky_changed) {
                let x,y,z = unpack_position(target[..8]);
                if light_changed { update_light(x,z); }
                if sky_changed { changed_sky.push(FlowCell { x:x,y:y,z:z }); }
            }
            light_changed = false;
            sky_changed = false;
            if ok && settled.len > 0 {
                let x,y,z = unpack_position(target[..8]);
                for h in settled { if h != y { notify_block(x,h,z); } }
            }
            settled.resize(0);
        }
        menu_action = false;
        head = (head+1) % actions.len;
        count_actions--;
    }
    if ok && flow_changes.len > 0 {
        for c in flow_changes {
            let new_state = block_at(c.x,c.y,c.z);
            if lava_state(new_state) { changed_lights.push(c); }
            if procedural && !light_passes(new_state) { changed_sky.push(c); }
        }
        update_lights(changed_lights,false);
    }
    finish_water(ok);
    if changed_sky.len > 0 { update_lights(changed_sky,true); }
    finish_farm(ok);
    finish_hoppers(ok);
    oven_pending = false;
    commit_account(ok);
    pending_station = -1;
    removing = -1;
    saving = false;
}

fn poll_storage() {
    if saving {
        let ok, done = qpoll<bool>();
        if !done { return; }
        finish_save(ok);
    }
    if save_requested {
        manual = true;
        save_requested = false;
        snapshot.bytes.resize(0);
        snapshot.bytes.append(edits);
        start_save();
        return;
    }
    while count_actions > 0 {
        let a .= actions[head];
        if peers[a.slot].id != a.id || dead(peers[a.slot].life) {
            head = (head+1) % actions.len;
            count_actions--;
            continue;
        }
        let item_action = survival_mode && a.packet[0] == 41 && a.packet.len >= 12 &&
                          (a.packet[1] == 3 || a.packet[1] == 4 || a.packet[1] == 6);
        if item_action || (a.packet[0] != 41 && a.packet[0] != 66) {
            if a.packet[0] == 1 { melee(a.slot,a.packet); }
            else { menu(a.slot, a.packet); }
            if saving { return; }
        } else if !block_action(a.packet, a.x, a.y, a.z, a.stone) {
            if peers[a.slot].id == a.id { disconnect(a.slot); }
        } else if saving { return; }
        else { publish_action(false); }
        head = (head+1) % actions.len;
        count_actions--;
    }
}

fn close_storage() {
    if oven_dirty || (survival_mode && procedural && (profiles.len > 0 || environment_changed || file_exists(save_path))) { save_requested = true; }
    while saving || count_actions > 0 || save_requested {
        if saving { finish_save(qget<bool>()); }
        poll_storage();
    }
    if writer >= 0 {
        snapshot.stop = true;
        snapshot.bytes.resize(0);
        qput(snapshot);
        thread_wait(writer);
    }
}

var settled: i64[>..] = [];

fn stage_cell(x: i64, y: i64, z: i64, state: u8) -> bool {
    var pos: u8[>..] = [];
    block_pos(x,y,z,pos);
    let bytes .= snapshot.bytes;
    for i in bytes.len/9 {
        let at = i*9;
        if bytes[at..at+8] != pos { continue; }
        let last = bytes.len-9;
        if at != last { for j in 9 { bytes[at+j] = bytes[last+j]; } }
        bytes.resize(last);
        break;
    }
    if state != natural_state(x,y,z) {
        if bytes.len >= edit_limit*9 { return false; }
        bytes.append(pos);
        bytes.push(state);
    }
    true
}

// Compact the affected vertical run into the same transaction as the edit.
fn settle_column(x: i64, y: i64, z: i64, state: u8) -> bool {
    let source = if state == 0 { y+1 } else { y };
    let first = if state == 0 { block_at(x,source,z) } else { state as u16 };
    if state == 0 && farm_crop(first) {
        if !harvest(staging_inventory,first) || !stage_cell(x,source,z,0) { return false; }
        settled.push(source);
        return true;
    }
    if first == 4926 && state == 0 {
        if !inventory_add(staging_inventory,407,1) || !stage_cell(x,source,z,0) { return false; }
        settled.push(source);
        return true;
    }
    if first != 121 && first != 127 { return true; }
    var bottom = y;
    while bottom > -63 && block_at(x,bottom-1,z) == 0 { bottom--; }
    if bottom == source { return true; }
    var top = source+1;
    while top < 320 {
        let id = block_at(x,top,z);
        if id != 121 && id != 127 { break; }
        top++;
    }
    for h in bottom..top {
        let from = source+h-bottom;
        if from >= top && h < source { continue; }
        let id = if from >= top { 0 } else if from == source { first as u8 } else { block_at(x,from,z) as u8 };
        if id != 0 {
            for p in peers {
                if p.state == PLAY && p.x+0.30 > x && p.x-0.30 < x+1 && p.z+0.30 > z && p.z-0.30 < z+1 &&
                    p.y+1.8 > h && p.y < h+1 { return false; }
            }
        }
        if !stage_cell(x,h,z,id) { return false; }
        settled.push(h);
    }
    true
}

fn save_edit(pos: const u8[:], state: u8) {
    settled.resize(0);
    let index = find_edit(pos);
    if index < 0 && edits.len >= edit_limit * 9 { return; }
    snapshot.bytes.resize(0);
    if index >= 0 {
        snapshot.bytes.append(edits[..index]);
        snapshot.bytes.append(edits[index+9..]);
    } else { snapshot.bytes.append(edits); }
    let x,y,z = unpack_position(pos);
    if edit_state(state) != natural_state(x,y,z) {
        snapshot.bytes.append(pos);
        snapshot.bytes.push(state);
    }
    if survival_mode && !settle_column(x,y,z,state) { settled.resize(0); return; }
    start_save();
}

fn harvest(inv: Inventory&, state: u16) -> bool {
    if state == FARM_WHEAT+7 {
        return inventory_add(inv,FARM_GRAIN,1) && inventory_add(inv,FARM_SEEDS,2);
    }
    if state == FARM_BEETROOT+3 {
        return inventory_add(inv,FARM_BEETROOT_ITEM,1) && inventory_add(inv,FARM_BEETROOT_SEEDS,2);
    }
    inventory_add(inv,crop_item(state),if crop_ripe(state) { 3 } else { 1 })
}

fn cultivate(i: i64,x: i64,base_y: i64,z: i64,state: u16,item: i64,face: u8,sequence: i64,within: bool) {
    var y = base_y;
    var tag: u8 = 0;
    if hoe_tool(item) && face == 1 && (state == 9 || state == 10) && block_at(x,y+1,z) == 0 {
        tag = FARM_SOIL_TAG;
    } else if farm_tag(item) != 0 && face == 1 && state == FARM_SOIL && block_at(x,y+1,z) == 0 {
        y++;
        tag = farm_tag(item);
    } else if item == FARM_MEAL && farm_crop(state) && !crop_ripe(state) {
        tag = crop_tag(state)+1;
    }
    var pos: u8[>..] = [];
    block_pos(x,y,z,pos);
    target.resize(0);
    target.append(pos);
    target.push(tag);
    ack_sequence = sequence;
    if !within || tag == 0 || y <= -64 || y >= 319 || !stage_account(i) { send_inventory(i); return; }
    if hoe_tool(item) { wear_tool(staging_inventory); }
    else if !inventory_take_selected(staging_inventory,1) { return; }
    account_dirty = true;
    save_edit(pos,tag);
    if !saving { account_dirty = false; send_inventory(i); }
}

fn block_action(packet: const u8[:], px: f64, py: f64, pz: f64, stone_selected: bool) -> bool {
    let actor .= peers[actions[head].slot];
    let placing = packet[0] == 66;
    var cursor: i64 = 1;
    let action = decode_varint(packet, cursor);
    if action < 0 || cursor + 9 >= packet.len { return false; }
    let hit = packet[cursor..cursor+8];
    var x, y, z = unpack_position(hit);
    cursor += 8;
    let face = packet[cursor];
    cursor++;
    if face > 5 { return false; }
    if placing {
        if cursor+14 >= packet.len { return false; }
        for k in 3 {
            let component, valid = binary::read_f32be(packet,cursor+4*k);
            if !valid || !(component >= -0.01 && component <= 1.01) { return false; }
        }
        if packet[cursor+12] > 1 || packet[cursor+13] > 1 { return false; }
        cursor += 14;
    }
    let sequence = decode_varint(packet, cursor);
    if sequence < 0 || sequence > 2147483647 || cursor != packet.len { return false; }

    let dx = px - x - 0.5;
    let dy = py + 1.62 - y - 0.5;
    let dz = pz - z - 0.5;
    var allowed = dx*dx + dy*dy + dz*dz <= 49.0 && action == 0;
    let support = state_at(hit,y);
    if actor.at_barrel || actor.at_table || actor.at_furnace {
        target.resize(0);
        target.append(hit);
        target.push(0);
        ack_sequence = sequence;
        return true;
    }
    let container = hopper_state(support) || support == 24929 || support == 6883 || support == 6884;
    let opened = if container { station_index(x,y,z) } else { -1 };
    let held_tag = place_state(inventory_selected(actor.bag).item);
    let stacking = placing && (hopper_kind(held_tag) || (face == 1 && storage_kind(held_tag)));
    if survival_mode && ((placing && !stacking && (container || support == 6866)) || (!placing && container && !can_remove_station(opened))) {
        let i = actions[head].slot;
        if placing && action == 0 && dx*dx+dy*dy+dz*dz <= 25.0 {
            if support == 6866 { open_table(i,x,y,z); }
            else {
                actor.station = opened;
                if near_station(actor) {
                    if support == 24929 || hopper_state(support) { open_barrel(i); } else { open_oven(i); }
                }
            }
        }
        target.resize(0);
        target.append(hit);
        target.push(0);
        ack_sequence = sequence;
        return true;
    }
    if procedural && survival_mode && placing && action == 0 {
        let item = inventory_selected(actor.bag).item;
        if hoe_tool(item) || item == FARM_MEAL || farm_tag(item) != 0 {
            cultivate(actions[head].slot,x,y,z,support,item,face,sequence,dx*dx+dy*dy+dz*dz <= 25.0);
            return true;
        }
    }
    if placing {
        allowed = allowed && stone_selected && support != 0;
        if face == 0 { y--; }
        if face == 1 { y++; }
        if face == 2 { z--; }
        if face == 3 { z++; }
        if face == 4 { x--; }
        if face == 5 { x++; }
    }
    var update: u8[>..] = [];
    block_pos(x,y,z,update);
    let state = state_at(update, y);
    let slot = actions[head].slot;
    let p .= peers[slot];
    var desired: u8 = if placing { 1 } else { 0 };
    if survival_mode {
        let held = inventory_selected(p.bag);
        if placing {
            desired = place_state(held.item);
            if desired == HOPPER { desired = hopper_attachment(face); }
            if storage_kind(desired) && !station_available() { desired = 0; }
            if desired == 251 && (face != 1 || support == 4926 || support == TERRAIN_SHORT_GRASS || support == TERRAIN_POPPY) { desired = 0; }
            if desired == 140 && face >= 2 { desired = if face < 4 { 141 } else { 139 }; }
            allowed = action == 0 && dx*dx+dy*dy+dz*dz <= 25.0 && desired > 0 &&
                      support != 0 && !fluid_state(support) &&
                      (state == 0 || fluid_state(state) || state == TERRAIN_POPPY || state == TERRAIN_SHORT_GRASS);
        } else {
            let pick = pick_life(held.item);
            let rock = state == 1 || state == 14 || state == 35891 || (state >= 134 && state <= 137);
            const soil = state == 9 || state == 10 || state == 121 || state == 127;
            const wood = state == 15 || (state >= 139 && state <= 141);
            let duration = if shovel_tool(held.item) && soil { 2 }
                           else if axe_tool(held.item) && wood { 4 }
                           else if state == 9 || state == 10 || state == 121 { 5 }
                           else if state >= 139 && state <= 141 { 12 }
                           else if rock && pick > 0 { if pick >= 131 { 4 } else { 8 } }
                           else if farm_crop(state) || state == 4926 || state == TERRAIN_SHORT_GRASS || state == TERRAIN_POPPY { 0 }
                           else { 20 };
            if action == 0 {
                p.mining.resize(0);
                p.mining.append(hit);
                p.mining_tick = ticks;
            }
            allowed = action == 2 && p.mining == hit && ticks-p.mining_tick >= duration &&
                      dx*dx+dy*dy+dz*dz <= 25.0 && state != 88 && !fluid_state(state);
            if duration == 0 && action == 0 && dx*dx+dy*dy+dz*dz <= 25.0 { allowed = true; }
            if action != 0 { p.mining.resize(0); }
        }
    }
    if placing && extended_world() {
        if state != 0 && !fluid_state(state) && state != TERRAIN_POPPY && state != TERRAIN_SHORT_GRASS { allowed = false; }
        for other in peers {
            if other.state == PLAY && other.x+0.30 > x && other.x-0.30 < x+1 &&
               other.z+0.30 > z && other.z-0.30 < z+1 && other.y+1.8 > y && other.y < y+1 { allowed = false; }
        }
    }
    target.resize(0);
    target.append(update);
    target.push(desired);
    ack_sequence = sequence;
    if allowed && y > -64 && y < 320 && state != desired {
        if survival_mode {
            if !stage_account(slot) { return true; }
            if placing {
                if !inventory_take_selected(staging_inventory,1) { return true; }
            } else {
                let held = inventory_selected(staging_inventory);
                let tier = pick_life(held.item);
                let needs_tool = state == 1 || state == 14 || state == 35891 || state == 9901 || (state >= 134 && state <= 137);
                let iron = state == 134 || state == 135;
                let drop = if needs_tool && (tier == 0 || (iron && tier < 131)) { 0 } else if state == TERRAIN_LEAVES && (terrain_hash(x,y,z,73)&7) == 0 { 1030 }
                           else if state == TERRAIN_SHORT_GRASS && (terrain_hash(x,y,z,91)&7) == 0 { [FARM_CARROT_ITEM,FARM_POTATO_ITEM,FARM_BEETROOT_SEEDS][terrain_hash(x,y,z,97)%3] }
                           else { item_for(state) };
                if farm_crop(state) && !harvest(staging_inventory,state) { return true; }
                if !farm_crop(state) && (tier > 0 || shovel_tool(held.item) || axe_tool(held.item)) { wear_tool(staging_inventory); }
                if drop > 0 && !inventory_add(staging_inventory,drop,1) { return true; }
            }
            account_dirty = true;
        }
        if container && !placing { removing = opened; }
        if survival_mode && !placing && (state == 136 || state == 137) && pick_life(inventory_selected(p.bag).item) > 0 { reward(p,1); }
        save_edit(update, desired);
        if !saving { account_dirty = false; removing = -1; finish_reward(false); }
        else {
            sky_changed = procedural && (light_passes(state) != light_passes(edit_state(desired)) || settled.len > 0);
            light_changed = desired == 251 || state == 4926 || state == 6883;
            if survival_mode && !light_changed {
                var nearby: LightSource[>..] = [];
                find_light_sources(x-LIGHT_RANGE,z-LIGHT_RANGE,nearby);
                light_changed = nearby.len > 0;
            }
        }
    }
    true
}

fn stream_chunks(client: i64, column: const u8[:], old_x: i64, old_z: i64,
                 center_x: i64, center_z: i64, initial: bool) -> bool {
    var center: u8[>..] = [];
    write_varint(center_x & 4294967295, center);
    write_varint(center_z & 4294967295, center);
    if !send_packet(client, 97, center) { return false; }
    if !initial {
        for dz in 3 {
            for dx in 3 {
                let x = old_x + dx - 1;
                let z = old_z + dz - 1;
                if in_view(x, z, center_x, center_z) { continue; }
                var forget: u8[>..] = [];
                big_endian(z, 4, forget);
                big_endian(x, 4, forget);
                if !send_packet(client, 39, forget) { return false; }
            }
        }
    }
    if !send_packet(client, 13, []) { return false; }
    var count: u8 = 0;
    for dz in 3 {
        for dx in 3 {
            let x = center_x + dx - 1;
            let z = center_z + dz - 1;
            if !initial && in_view(x, z, old_x, old_z) { continue; }
            var chunk: u8[>..] = [];
            big_endian(x, 4, chunk);
            big_endian(z, 4, chunk);
            if procedural { build_column(x,z,chunk); } else { chunk.append(column); }
            if !send_packet(client, 47, chunk) { return false; }
            count++;
            sent_chunks++;
        }
    }
    if !send_packet(client, 12, [count]) { return false; }
    if procedural { return true; }
    for i in edits.len / 9 {
        let record = edits[i*9..i*9+9];
        let x, y, z = unpack_position(record[..8]);
        let cx = chunk_axis(x);
        let cz = chunk_axis(z);
        if in_view(cx, cz, center_x, center_z) && (initial || !in_view(cx, cz, old_x, old_z)) {
            var change: u8[>..] = [];
            change.append(record[..8]);
            write_varint(edit_state(record[8]),change);
            if !send_packet(client, 9, change) { return false; }
        }
    }
    true
}

fn read_coord(bytes: const u8[:]) -> f64 {
    var bits: u64 = 0;
    for byte in bytes { bits = (bits << 8) | byte; }
    binary::f64_of_bits(bits)
}

fn chunk_axis(position: f64) -> i64 {
    floor(position / 16.0) as i64
}


fn angle(degrees: f32) -> u8 {
    ((floor(degrees * 256.0 / 360.0) as i64) & 255) as u8
}

fn send_fire(viewer: i64,id: i64,burning: bool) {
    var data: u8[>..] = [];
    write_varint(id,data);
    data.append([0,0,if burning { 1 } else { 0 },255]);
    send_packet(viewer,102,data);
}

fn show_player(viewer: i64, p: Session&) {
    var info: u8[>..] = [13, 1];
    info.append(p.uuid);
    string_bytes(p.name, info);
    info.append([0, if survival_mode { 0 } else { 1 }, 1]);
    send_packet(viewer, 72, info);
    var body: u8[>..] = [];
    write_varint(p.id, body);
    body.append(p.uuid);
    write_varint(161, body);
    binary::write_f64be(body, p.x);
    binary::write_f64be(body, p.y);
    binary::write_f64be(body, p.z);
    body.append([0, angle(p.pitch), angle(p.yaw), angle(p.yaw), 0]);
    send_packet(viewer, 1, body);
    if survival_mode {
        body.resize(0);
        equipment_packet(p.id,p.bag,body);
        send_packet(viewer,105,body);
        if p.life.fire_ticks > 0 { send_fire(viewer,p.id,true); }
    }
}

fn hide_player(viewer: i64, p: Session&) {
    var body: u8[>..] = [1];
    write_varint(p.id, body);
    send_packet(viewer, 79, body);
    body.resize(1);
    body.append(p.uuid);
    send_packet(viewer, 71, body);
}

fn delta(now: f64, previous: f64) -> i64 {
    (floor(now * 4096.0 + 0.5) as i64) - (floor(previous * 4096.0 + 0.5) as i64)
}

fn move_player(viewer: i64, p: Session&) {
    var body: u8[>..] = [];
    write_varint(p.id, body);
    let dx = delta(p.x, p.last_x);
    let dy = delta(p.y, p.last_y);
    let dz = delta(p.z, p.last_z);
    let turn = p.yaw != p.last_yaw || p.pitch != p.last_pitch;
    let ground: u8 = if p.ground { 1 } else { 0 };
    if dx < -32768 || dx > 32767 || dy < -32768 || dy > 32767 || dz < -32768 || dz > 32767 {
        body.push(0);
        binary::write_f64be(body, p.x);
        binary::write_f64be(body, p.y);
        binary::write_f64be(body, p.z);
        binary::write_f32be(body, p.yaw);
        binary::write_f32be(body, p.pitch);
        binary::write_f32be(body, p.yaw);
        body.push(ground);
        send_packet(viewer, 36, body);
        return;
    }
    body.push(ground);
    let moved = dx != 0 || dy != 0 || dz != 0;
    if moved {
        big_endian(dx, 2, body);
        big_endian(dy, 2, body);
        big_endian(dz, 2, body);
    }
    if turn || !moved { body.append([angle(p.yaw), angle(p.pitch)]); }
    send_packet(viewer, if !moved { 58 } else if turn { 56 } else { 55 }, body);
    if p.yaw != p.last_yaw {
        body.resize(0);
        write_varint(p.id, body);
        body.push(angle(p.yaw));
        send_packet(viewer, 86, body);
    }
}

// Reconcile both directions after every movement batch. Visibility belongs to the viewer.

fn send_xp(i: i64) {
    var out: u8[>..] = [];
    experience_packet(peers[i].xp,out);
    send_packet(i,106,out);
}

var xp_pending: i64 = 0;
var xp_profile: i64 = -1;

fn reward(p: Session&, points: i64) {
    if p.profile < 0 || p.xp >= XP_LIMIT { return; }
    xp_pending = min(points,XP_LIMIT-p.xp);
    xp_profile = p.profile;
}

fn finish_reward(ok: bool) {
    if ok && xp_profile >= 0 {
        profiles[xp_profile].xp += xp_pending;
        for i in peers.len {
            if peers[i].state == PLAY && peers[i].profile == xp_profile {
                peers[i].xp = profiles[xp_profile].xp;
                send_xp(i);
            }
        }
    }
    xp_pending = 0;
    xp_profile = -1;
}

fn send_life(i: i64) {
    let p .= peers[i];
    if p.sent_health == p.life.health && p.sent_food == p.life.food && p.sent_sat == p.life.saturation { return; }
    var data: u8[>..] = [];
    binary::write_f32be(data,p.life.health);
    write_varint(p.life.food,data);
    binary::write_f32be(data,p.life.saturation);
    send_packet(i,107,data);
    p.sent_health = p.life.health;
    p.sent_food = p.life.food;
    p.sent_sat = p.life.saturation;
    if dead(p.life) {
        data.resize(0);
        write_varint(p.id,data);
        let message = "You died. You can respawn.";
        data.push(8);
        big_endian(message.len,2,data);
        data.append(message);
        send_packet(i,70,data);
    }
}

var environment_changed = false;
var rain_level: u8 = 0;

fn send_weather(i: i64) {
    var event: u8[>..] = [7];
    binary::write_f32be(event,if rain_level > 0 { 1.0 } else { 0.0 });
    send_packet(i,40,event);
    event.resize(0);
    event.push(8);
    binary::write_f32be(event,if rain_level == 2 { 1.0 } else { 0.0 });
    send_packet(i,40,event);
}

fn send_time(i: i64) {
    var data: u8[>..] = [];
    big_endian(ticks,8,data);
    data.append([1,0]);
    write_varint(world_time,data);
    binary::write_f32be(data,0.0);
    binary::write_f32be(data,if daylight { 1.0 } else { 0.0 });
    send_packet(i,116,data);
}

fn correct_position(i: i64) -> bool {
    let p .= peers[i];
    p.teleport = p.teleport % 127 + 1;
    send_position(i)
}

fn return_home(i: i64, revive: bool) -> bool {
    let p .= peers[i];
    let home_x,height,home_z = safe_spawn();
    if height < -63 { return false; }
    if revive {
        let dimension = "minecraft:overworld";
        var data: u8[>..] = [];
        write_varint(spawn_registry_id("minecraft:dimension_type",dimension),data);
        string_bytes(dimension,data);
        data.append([0,1,if procedural { 0 } else { 1 },0,0,if procedural { sea_level as u8 } else { 63 },0]);
        if !send_packet(i,85,data) { return false; }
        p.life = fresh_vitals();
        p.sent_health = -1.0;
        p.mining.resize(0);
        for j in peers.len { p.tracked[j] = false; }
        send_life(i);
        send_xp(i);
        send_inventory(i);
        send_time(i);
        send_weather(i);
    }
    let cx = chunk_axis(p.x);
    let cz = chunk_axis(p.z);
    p.x = home_x+0.5;
    p.y = height;
    p.z = home_z+0.5;
    p.ground = true;
    p.dirty = true;
    p.life.fall_distance = 0.0;
    correct_position(i) && stream_chunks(i,column,cx,cz,chunk_axis(p.x),chunk_axis(p.z),revive)
}

fn solid_box(x: f64, y: f64, z: f64, height: f64) -> bool {
    let left = floor(x-0.29999) as i64;
    let right = floor(x+0.29999) as i64;
    let back = floor(z-0.29999) as i64;
    let front = floor(z+0.29999) as i64;
    let bottom = floor(y+0.00001) as i64;
    let top = floor(y+height-0.00001) as i64;
    for bx in left..right+1 {
        for bz in back..front+1 {
            for by in bottom..top+1 {
                let id = block_at(bx,by,bz);
                if farm_crop(id) || (id == FARM_SOIL && y >= by+0.93749) { continue; }
                if id != 0 && !fluid_state(id) && id != 4926 && id != TERRAIN_SHORT_GRASS && id != TERRAIN_POPPY { return true; }
            }
        }
    }
    false
}

fn update_life(i: i64) {
    let p .= peers[i];
    if p.at_furnace && (dead(p.life) || !near_station(p)) {
        p.at_furnace = false;
        send_packet(i,18,[FURNACE_WINDOW]);
        send_inventory(i);
    }
    if p.at_table && (dead(p.life) || !near_table(p)) {
        p.at_table = false;
        send_packet(i,18,[2]);
        send_inventory(i);
    }
    if p.at_barrel && (dead(p.life) || !near_station(p)) {
        p.at_barrel = false;
        send_packet(i,18,[1]);
        send_inventory(i);
    }
    if !p.confirmed || dead(p.life) { return; }
    let head = block_at(floor(p.x) as i64,floor(p.y+1.62) as i64,floor(p.z) as i64);
    let feet = block_at(floor(p.x) as i64,floor(p.y) as i64,floor(p.z) as i64);
    survival_fire(p.life,lava_state(head)||lava_state(feet),water_state(head)||water_state(feet),ticks%10==0);
    if p.y < -66.0 { hurt(p.life,20.0); }
    survival_tick(p.life,water_state(head),false);
    send_life(i);
}

fn item_name(key: const u8[:]) -> i64 {
    if key == "wooden_shovel" { return 1049; }
    if key == "stone_shovel" { return 1059; }
    if key == "iron_shovel" { return 1069; }
    if key == "wooden_axe" { return 1051; }
    if key == "stone_axe" { return 1061; }
    if key == "iron_axe" { return 1071; }
    if key == "stone_hoe" { return 1062; }
    if key == "iron_hoe" { return 1072; }
    if key == "wooden_hoe" { return FARM_HOE; }
    if key == "wheat" { return FARM_GRAIN; }
    if key == "beetroot" { return FARM_BEETROOT_ITEM; }
    if key == "beetroot_seeds" { return FARM_BEETROOT_SEEDS; }
    if key == "carrot" { return 1403; }
    if key == "potato" { return 1404; }
    if key == "baked_potato" { return 1405; }
    if key == "seeds" || key == "wheat_seeds" { return FARM_SEEDS; }
    if key == "bone" { return 1240; }
    if key == "bone_meal" { return FARM_MEAL; }
    if key == "hopper" { return HOPPER_ITEM; }
    if key == "barrel" { return 1532; }
    if key == "furnace" { return 419; }
    if key == "wooden_sword" { return 1048; }
    if key == "stone_sword" { return 1058; }
    if key == "iron_sword" { return 1068; }
    if key == "iron_helmet" { return 1103; }
    if key == "iron_chestplate" { return 1104; }
    if key == "iron_leggings" { return 1105; }
    if key == "iron_boots" { return 1106; }
    if key == "lava_bucket" { return 1153; }
    if key == "water_bucket" { return 1152; }
    if key == "bucket" { return 1151; }
    if key == "torch" { return 407; }
    if key == "coal" { return 1033; }
    if key == "raw_iron" { return 1040; }
    if key == "gravel" { return 104; }
    if key == "glass" { return 243; }
    if key == "table" { return 417; }
    if key == "stick" { return 1083; }
    if key == "iron" { return 1041; }
    if key == "stone" { return 1; }
    if key == "dirt" { return 67; }
    if key == "log" { return 175; }
    if key == "planks" { return 75; }
    if key == "apple" { return 1030; }
    if key == "bread" { return 1090; }
    if key == "cobblestone" { return 74; }
    if key == "sand" { return 100; }
    0
}

fn teleport_player(i: i64, coords: const u8[:]) -> bool {
    let xs, yz, first = split_once(coords,' ');
    let ys, zs, second = split_once(yz,' ');
    if !first || !second { return false; }
    let x, a = parse_int(xs);
    let y, b = parse_int(ys);
    let z, c = parse_int(zs);
    if !a || !b || !c || x < -29999999 || x > 29999999 || z < -29999999 || z > 29999999 ||
       y < -63 || y > 318 || solid_box(x+0.5,y,z+0.5,1.8) { return false; }
    let p .= peers[i];
    let old_x = chunk_axis(p.x);
    let old_z = chunk_axis(p.z);
    p.x = x+0.5;
    p.y = y;
    p.z = z+0.5;
    p.dirty = true;
    p.life.fall_distance = 0.0;
    if old_x != chunk_axis(p.x) || old_z != chunk_axis(p.z) {
        if !stream_chunks(i,column,old_x,old_z,chunk_axis(p.x),chunk_axis(p.z),false) { return false; }
    }
    correct_position(i)
}

fn operator_command(line: const u8[:]) -> bool {
    let cmd, args, split_ok = split_once(line,' ');
    if !split_ok { return false; }
    if cmd == "weather" { return set_weather(args); }
    if cmd == "gamerule" && procedural && survival_mode { return change_rule(args); }
    if cmd == "time" {
        let value, valid = parse_int(args);
        if !valid || value < 0 || value >= 24000 { return false; }
        environment_changed = true;
        world_time = value;
        for i in peers.len { if peers[i].state == PLAY { send_time(i); } }
        return true;
    }
    let name, rest, has_rest = split_once(args,' ');
    for i in peers.len {
        let p .= peers[i];
        if p.state != PLAY || p.name != (if has_rest { name } else { args }) { continue; }
        if has_rest && cmd == "teleport" && p.confirmed && !dead(p.life) { return teleport_player(i,rest); }
        if !has_rest && cmd == "spawn" && !dead(p.life) { return return_home(i,false); }
        if !survival_mode || dead(p.life) { return false; }
        if !has_rest {
            if cmd == "setspawn" && procedural && p.confirmed {
                let pos = FlowCell { x:floor(p.x) as i64,y:floor(p.y) as i64,z:floor(p.z) as i64 };
                if !valid_home(pos) { return false; }
                home = pos;
                custom_home = true;
                save_requested = true;
                for j in peers.len { if peers[j].state == PLAY { send_home(j,home.x,home.y,home.z); } }
                return true;
            }
            if cmd == "kill" { hurt(p.life,20.0); send_life(i); return true; }
            if cmd == "clear" { return enqueue_action(i,[251]); }
            if cmd == "craft" { return enqueue_action(i,[252]); }
        }
        if has_rest && cmd == "experience" && procedural {
            let points, valid = parse_int(rest);
            if !valid || points <= 0 || points > XP_LIMIT { return false; }
            var message: u8[>..] = [249];
            write_varint(points,message);
            return enqueue_action(i,message);
        }
        if has_rest && cmd == "give" {
            let key, number, ok = split_once(rest,' ');
            if !ok { return false; }
            let item = item_name(key);
            let amount, valid = parse_int(number);
            if !valid || amount < 1 || amount > 64 || item == 0 { return false; }
            var payload: u8[>..] = [250];
            write_varint(item,payload);
            payload.push(amount as u8);
            return enqueue_action(i,payload);
        }
    }
    false
}

var mob_ids: i64[FAUNA_LIMIT] = [0; FAUNA_LIMIT];
var generations: i64[FAUNA_LIMIT] = [0; FAUNA_LIMIT];
var hit_pending: i64 = -1;
var before_hit = FaunaMob { .. };

fn melee(i: i64, packet: const u8[:]) {
    let p .= peers[i];
    if !p.confirmed || ticks < p.next_attack || next_id > 2147483647 { return; }
    var cursor: i64 = 1;
    let id = decode_varint(packet,cursor);
    for k in FAUNA_LIMIT {
        if mob_ids[k] != id || p.seen_mobs[k] != id { continue; }
        for j in DROP_LIMIT {
            if drops[j].entity != 0 { continue; }
            before_hit = fauna_mobs[k];
            let sword = sword_damage(inventory_selected(p.bag).item);
            if sword > 0.0 && !stage_account(i) { return; }
            let loot = hit_fauna(k,p.x,p.y,p.z,max(sword,4.0));
            if loot < 0 { return; }
            p.next_attack = ticks+10;
            if sword > 0.0 {
                wear_tool(staging_inventory);
                account_dirty = true;
            }
            if loot == 0 && !account_dirty { return; }
            if loot > 0 {
                proposed = Drop { entity: next_id, item: ItemStack { item: loot, count: 1, .. },
                    x: floor(before_hit.x) as i64, y: floor(before_hit.y) as i64, z: floor(before_hit.z) as i64, since: ticks, .. };
                next_id++;
                reward(p,if loot == 1240 { 5 } else { 2 });
                drop_slot = j;
            }
            hit_pending = k;
            snapshot.bytes.resize(0);
            snapshot.bytes.append(edits);
            menu_action = true;
            start_save();
            return;
        }
    }
}

fn track_mob(i: i64, k: i64) {
    let p .= peers[i];
    let m .= fauna_mobs[k];
    let visible = m.active && !dead(p.life) && in_view(chunk_axis(m.x),chunk_axis(m.z),chunk_axis(p.x),chunk_axis(p.z));
    let id = if visible { mob_ids[k] } else { 0 };
    let old = p.seen_mobs[k];
    if id == old && (id == 0 || !m.changed) { return; }
    var data: u8[>..] = [];
    if old != 0 && id != old {
        data.push(1);
        write_varint(old,data);
        send_packet(i,79,data);
        data.resize(0);
    }
    p.seen_mobs[k] = id;
    if id == 0 { return; }
    write_varint(id,data);
    if id != old {
        big_endian(0x50494E4755494001,8,data);
        data.push(128);
        big_endian(id,7,data);
        write_varint(m.kind,data);
    } else { data.push(0); }
    binary::write_f64be(data,m.x);
    binary::write_f64be(data,m.y);
    binary::write_f64be(data,m.z);
    if id != old {
        data.append([0,0,angle(m.yaw),angle(m.yaw),0]);
        send_packet(i,1,data);
    } else {
        binary::write_f32be(data,m.yaw);
        binary::write_f32be(data,0.0);
        binary::write_f32be(data,m.yaw);
        data.push(1);
        send_packet(i,36,data);
    }
}

var fauna_targets: FaunaTarget[>..] = [];

fn wildlife() {
    fauna_targets.resize(0);
    for i in peers.len {
        let p .= peers[i];
        if p.state == PLAY && p.confirmed && !dead(p.life) {
            fauna_targets.push(FaunaTarget { slot:i,x:p.x,y:p.y,z:p.z });
        }
    }
    tick_fauna(fauna_targets,ticks,world_time);
    fauna_count = 0;
    for k in FAUNA_LIMIT {
        let m .= fauna_mobs[k];
        if k == hit_pending { continue; }
        if m.active {
            if generations[k] != m.generation {
                if next_id > 2147483647 { continue; }
                generations[k] = m.generation;
                mob_ids[k] = next_id;
                next_id++;
            }
            fauna_count++;
            if m.attack_slot >= 0 { enqueue_action(m.attack_slot,[248]); }
        }
        for i in peers.len { if peers[i].state == PLAY && peers[i].confirmed { track_mob(i,k); } }
    }
}

fn simulate() {
    tick_weather();
    if survival_mode { step_drop_gravity(); }
    if procedural && survival_mode && online > 0 && ticks > 0 && ticks%600 == 0 { save_requested = true; }
    if survival_mode && procedural {
        wildlife();
        step_oven();
        step_water();
        step_farm();
        step_hoppers();
    }
    if daylight { world_time = (world_time+1)%24000; }
    for i in peers.len {
        if peers[i].state != PLAY { continue; }
        if survival_mode {
            update_life(i);
            let burning = peers[i].life.fire_ticks > 0 && !dead(peers[i].life);
            if peers[i].confirmed && burning != peers[i].sent_fire {
                peers[i].sent_fire = burning;
                for j in peers.len {
                    if j == i || (peers[j].state == PLAY && peers[j].tracked[i]) {
                        send_fire(j,peers[i].id,burning);
                    }
                }
            }
        }
        if drop_count > 0 && peers[i].confirmed && !dead(peers[i].life) { track_drops(i); }
        if ticks % 100 == 0 { send_time(i); }
    }
    for i in peers.len {
        let p .= peers[i];
        if p.state != PLAY || !p.confirmed { continue; }
        for j in peers.len {
            if i == j || peers[j].state != PLAY || !peers[j].confirmed { continue; }
            let visible = !dead(p.life) && in_view(chunk_axis(p.x), chunk_axis(p.z), chunk_axis(peers[j].x), chunk_axis(peers[j].z));
            if visible != peers[j].tracked[i] {
                if visible { show_player(j, p); } else { hide_player(j, p); }
                peers[j].tracked[i] = visible;
            } else if visible && p.dirty { move_player(j, p); }
        }
        p.last_x = p.x;
        p.last_y = p.y;
        p.last_z = p.z;
        p.last_yaw = p.yaw;
        p.last_pitch = p.pitch;
        p.dirty = false;
    }
}

fn play(client: i64, packet: const u8[:]) -> bool {
    let p .= peers[client];
    let id = packet[0];
    if id == 28 {
        var expected: u8[>..] = [];
        big_endian(p.pending, 8, expected);
        if p.pending == 0 || packet[1..] != expected { return false; }
        p.pending = 0;
        return true;
    }
    if id == 0 {
        if p.confirmed || packet.len != 34 || packet[1] != p.teleport { return false; }
        p.confirmed = read_coord(packet[2..10]) == p.x && read_coord(packet[10..18]) == p.y &&
                      read_coord(packet[18..26]) == p.z;
        return p.confirmed;
    }
    if dead(p.life) {
        if id == 12 && packet.len == 2 && packet[1] == 0 { return return_home(client,true); }
        return true;
    }
    if survival_mode && p.confirmed && (id == 18 || id == 19 || id == 67) {
        if id == 67 {
            var cursor: i64 = 1;
            let hand = decode_varint(packet,cursor);
            let sequence = decode_varint(packet,cursor);
            if hand < 0 || hand > 1 || sequence < 0 || sequence > 2147483647 || cursor+8 != packet.len { return false; }
            var ack: u8[>..] = [];
            write_varint(sequence,ack);
            send_packet(client,5,ack);
        }
        if packet.len > 512 { return send_inventory(client); }
        return enqueue_action(client,packet);
    }
    if id == 54 {
        if packet.len != 3 || packet[1] != 0 || packet[2] >= 9 { return false; }
        if survival_mode { return enqueue_action(client,packet); }
        p.stone = packet[2] == 0;
    }
    if !p.confirmed { return true; }
    if id == 1 && survival_mode && procedural {
        var cursor: i64 = 1;
        let entity = decode_varint(packet,cursor);
        if entity <= 0 || cursor != packet.len { return false; }
        if ticks >= p.next_attack && !p.at_barrel && !p.at_table && !p.at_furnace {
            return enqueue_action(client,packet);
        }
        return true;
    }
    if id == 41 || id == 66 {
        if p.at_furnace || p.at_barrel || p.at_table { return true; }
        return enqueue_action(client, packet);
    }
    if id < 30 || id > 33 { return true; }
    let pos = id == 30 || id == 31;
    let rot = id == 31 || id == 32;
    let at = if pos { 25 } else { 1 };
    if packet.len != at + (if rot { 9 } else { 1 }) { return false; }
    if rot {
        let yaw, ok = binary::read_f32be(packet, at);
        let pitch, valid = binary::read_f32be(packet, at+4);
        if !ok || !valid || !(yaw >= -1.0e9 && yaw <= 1.0e9 && pitch >= -90.0 && pitch <= 90.0) { return false; }
        if p.yaw != yaw || p.pitch != pitch { p.dirty = true; }
        p.yaw = yaw;
        p.pitch = pitch;
    }
    let ground = (packet[packet.len-1] & 1) != 0;
    if !survival_mode {
        if p.ground != ground { p.dirty = true; }
        p.ground = ground;
    }
    if !pos { return true; }
    let x = read_coord(packet[1..9]);
    let y = read_coord(packet[9..17]);
    let z = read_coord(packet[17..25]);
    if !(x >= -30000000.0 && x <= 30000000.0 && z >= -30000000.0 && z <= 30000000.0 &&
         y >= -4096.0 && y <= 4096.0) { return false; }
    if x == p.x && y == p.y && z == p.z { return true; }
    if survival_mode {
        let dx = x-p.x;
        let dz = z-p.z;
        let dy = y-p.y;
        if dx*dx+dz*dz > 16.0 || dy > 1.25 || dy < -8.0 { return correct_position(client); }
        let steps = (floor(max(abs(dx),max(abs(dy),abs(dz)))*4.0) as i64)+1;
        for k in steps {
            let t = (k+1)*1.0/steps;
            if solid_box(p.x+dx*t,p.y+dy*t,p.z+dz*t,1.8) { return correct_position(client); }
        }
        p.ground = solid_box(x,y-0.025,z,0.025);
        let water = water_state(block_at(floor(x) as i64,floor(y) as i64,floor(z) as i64));
        if water { p.life.fall_distance = 0.0; }
        let distance = sqrt(dx*dx+dz*dz);
        survival_move(p.life,p.y,y,p.ground && !water,distance,distance > 0.26);
        send_life(client);
    }
    let cx = chunk_axis(p.x);
    let cz = chunk_axis(p.z);
    p.x = x;
    p.y = y;
    p.z = z;
    p.dirty = true;
    if chunk_axis(x) == cx && chunk_axis(z) == cz { return true; }
    stream_chunks(client, column, cx, cz, chunk_axis(x), chunk_axis(z), false)
}

fn login(client: i64, packet: const u8[:]) -> bool {
    let n = packet.len;
    var cursor: i64 = 0;
    if decode_varint(packet[..n], cursor) != 0 { return false; }
    let size = decode_varint(packet[..n], cursor);
    if size < 1 || size > 16 || cursor + size + 16 != n { return false; }
    let name = packet[cursor..cursor+size];
    for c in name {
        if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_') { return false; }
    }

    for i in peers.len {
        if peers[i].state >= ACK && peers[i].state <= PLAY &&
           (peers[i].uuid == packet[n-16..] || peers[i].name == name) { return false; }
    }
    let p .= peers[client];
    p.name.append(name);
    for i in 16 { p.uuid[i] = packet[n-16+i]; }
    p.state = ACK;
    var profile: u8[>..] = [];
    profile.append(packet[n-16..n]);
    string_bytes(name, profile);
    for i in 18 { profile.push(0); } // No properties, zero session UUID, default connection options.
    send_packet(client, 2, profile)
}

fn send_status(client: i64) -> bool {
    var description: u8[>..] = [];
    json_motd(description);
    let old = peers[client].protocol == 778;
    let status = str("{\"version\":{\"name\":\"Pingüin ", if old { "26.4" } else { "26.4.1" },
                     "\",\"protocol\":", if old { 778 } else { PROTOCOL },
                     "},\"players\":{\"max\":", MAX_PLAYERS, ",\"online\":", online, "},",
                     "\"description\":{\"text\":\"", description, "\"}}");
    var payload: u8[>..] = [];
    string_bytes(status, payload);
    send_packet(client, 0, payload)
}

fn dispatch(client: i64, packet: const u8[:], now: i64) -> bool {
    let p .= peers[client];
    if p.state == 0 {
        let protocol, state = handshake_state(packet);
        p.protocol = protocol;
        if state == 2 && (protocol == PROTOCOL || protocol == 778) { p.state = HELLO; }
        else if state == 1 { p.state = 1; }
        else { return false; }
        return true;
    }
    if p.state == 1 {
        p.state = 2;
        p.expires = now + 2000;
        return packet.len == 1 && packet[0] == 0 && send_status(client);
    }
    if p.state == 2 {
        p.state = DRAIN;
        return packet.len == 9 && packet[0] == 1 && send_packet(client, 1, packet[1..]);
    }
    if p.state == HELLO { return login(client, packet); }
    if p.state == ACK {
        p.state = PACKS;
        p.expires = now + 15000;
        return packet.len == 1 && packet[0] == 3 && request_packs(client);
    }
    if p.state == PLAY { return play(client, packet); }
    if packet[0] == 0 || packet[0] == 2 { return true; }
    if p.state == PACKS {
        p.state = FINISH;
        return same_pack(client, packet) && registries(client);
    }
    if online >= MAX_PLAYERS || p.state != FINISH || packet.len != 1 || packet[0] != 3 || next_id > 2147483647 { return false; }
    p.id = next_id;
    next_id++;
    let start_x,start_y,start_z = safe_spawn();
    if start_y < -63 { return false; }
    p.x = start_x+0.5;
    p.y = start_y;
    p.z = start_z+0.5;
    p.life = fresh_vitals();
    if procedural && survival_mode && !resume_player(p) { return false; }
    p.last_x = p.x;
    p.last_y = p.y;
    p.last_z = p.z;
    p.last_yaw = p.yaw;
    p.last_pitch = p.pitch;
    if !send_world(client,start_x,start_y,start_z) || !stream_chunks(client, column, 0, 0, chunk_axis(p.x), chunk_axis(p.z), true) { return false; }
    if survival_mode && !restore_account(client) { return false; }
    if survival_mode { send_life(client); send_xp(client); }
    if extended_world() { send_time(client); }
    if rain_level != 0 { send_weather(client); }
    p.state = PLAY;
    p.expires = now + 15000;
    names[client] = p.name;
    online++;
    sessions++;
    true
}

// One bounded read per readiness event. Keep any incomplete frame for the next poll.
fn receive_pending(client: i64, now: i64) -> bool {
    let p .= peers[client];
    let n = tcp_receive(sockets[client], p.data[p.used..]);
    if n == -2 { return true; }
    if n <= 0 { return false; }
    rx += n;
    p.used += n;
    var start: i64 = 0;
    while start < p.used {
        var cursor = start;
        let size = decode_varint(p.data[..p.used], cursor);
        if size < 0 && p.used-start < 5 && p.data[p.used-1] >= 128 { break; }
        if size <= 0 || size > MAX_PACKET { return false; }
        if p.used-cursor < size { break; }
        received_packets++;
        if !dispatch(client, p.data[cursor..cursor+size], now) { return false; }
        start = cursor + size;
        if p.state == DRAIN { break; }
    }
    p.used -= start;
    if start > 0 { for i in p.used { p.data[i] = p.data[start+i]; } }
    true
}

fn disconnect(i: i64) {
    let p .= peers[i];
    if p.state == PLAY {
        if p.profile >= 0 { remember_player(p); save_requested = true; }
        online--;
        names[i].resize(0);
        for j in peers.len {
            if peers[j].tracked[i] {
                hide_player(j, p);
                peers[j].tracked[i] = false;
            }
        }
    }
    tcp_close(sockets[i]);
    sockets[i] = -1;
    queued -= outputs[i].used - outputs[i].offset;
    release_buffer(outputs[i]);
    outputs[i] = Output { .. };
    peers[i] = Session { .. };
}

fn service(i: i64, now: i64, flags: u8) -> bool {
    let p .= peers[i];
    if (!p.confirmed && now >= p.expires) || outputs[i].failed { return false; }
    if p.state != DRAIN && (flags & 1) != 0 && !receive_pending(i, now) { return false; }
    if p.state == PLAY {
        if p.pending != 0 && now - p.pending > 15000 { return false; }
        if p.pending == 0 && now >= p.next_ping {
            p.pending = now;
            p.next_ping = now + 5000;
            var ping: u8[>..] = [];
            big_endian(now, 8, ping);
            if !send_packet(i, 46, ping) { return false; }
        }
    }
    let q .= outputs[i];
    if q.used > 0 {
        if q.blocked != 0 && now - q.blocked > 5000 { return false; }
        if q.blocked == 0 || (flags & 2) != 0 {
            let n = tcp_send(sockets[i], pool.items[q.base+q.offset..q.base+q.used]);
            if n < 0 { return false; }
            tx += n;
            queued -= n;
            q.offset += n;
            if q.offset == q.used {
                q.used = 0;
                if q.capacity > 16384 { release_buffer(q); }
                q.offset = 0;
                q.blocked = 0;
            } else if q.blocked == 0 || n > 0 { q.blocked = now; }
        }
    }
    p.state != DRAIN || q.used > 0
}

fn accept_client(listener: i64, now: i64) {
    let socket = tcp_accept(listener);
    if socket < 0 { return; }
    for i in SLOTS {
        if sockets[i] >= 0 { continue; }
        if i == peers.len {
            peers.push(Session { .. });
            outputs.push(Output { .. });
        }
        sockets[i] = socket;
        peers[i].expires = now + 10000;
        return;
    }
    tcp_close(socket);
}


fn main() {
    let argv = args();
    if !read_settings() {
        write_stderr("[ERROR] invalid config/server.conf\n");
        exit(1);
    }
    var port = server_port;
    if argv.len == 2 {
        let value, ok = parse_int(argv[1]);
        if !ok || value < 1 || value > 65535 {
            write_stderr("Port must be 1..65535\n");
            exit(1);
        }
        port = value as i32;
    } else if argv.len != 1 {
        write_stderr("Usage: Pinguin [port]\n");
        exit(1);
    }
    if !read_registries() {
        write_stderr("Missing or invalid registry-779.txt. Run Setup-Pinguin.ps1 or see docs/BUILD.md.\n");
        exit(1);
    }
    server_port = port;
    if survival_mode && procedural { init_fauna(world_seed,sea_level+4); }
    init_stations();
    if !load_world() { write_stderr("World invalid or generator settings differ. Use a new port or restore settings.\n"); exit(1); }
    if procedural && survival_mode { flow_scan = 0; }
    let listener = tcp_listen(port);
    if listener < 0 {
        write_stderr(str("Cannot listen on 127.0.0.1:", port, "\n"));
        exit(1);
    }
    defer tcp_cleanup();
    defer tcp_close(listener);
    let biome = spawn_registry_id("minecraft:worldgen/biome", "minecraft:plains");
    if biome < 0 { exit(1); }
    let column_start = clock_ns();
    if procedural {
        init_terrain(world_seed,sea_level,caves_enabled,trees_enabled);
        let labels = ["minecraft:plains", "minecraft:forest", "minecraft:stony_peaks", "minecraft:river", "minecraft:ocean", "minecraft:desert"];
        for i in 6 {
            let code = spawn_registry_id("minecraft:worldgen/biome",labels[i]);
            if code < 0 { exit(1); }
            biome_ids[i] = code as u16;
        }
    } else { flat_column(biome, column); }
    column_ns = clock_ns() - column_start;
    var flags: u8[SLOTS] = [0; SLOTS];
    stamps[0] = clock_ns();
    started_ms = stamps[0] / 1000000;
    var due = stamps[0] + 50000000;
    var active: i64 = 0;
    print("PINGÜIN SERVER ", VERSION, " | Goose | Windows x64 | Java 26.4 / 26.4.1");
    print("[INFO] 127.0.0.1:", port, " | Experimental, no authentication | help");
    var begin = clock_ns();
    while !stopping {
        for i in peers.len { flags[i] = if outputs[i].used > 0 { 1 } else { 0 }; }
        let before = clock_ns();
        active += before - begin;
        let wait = if due > before { (due-before+999999)/1000000 } else { 0 };
        let ready = tcp_poll(listener, sockets[..peers.len], flags[..peers.len], wait as i32);
        begin = clock_ns();
        if ready < 0 { write_stderr("TCP poll failed\n"); exit(1); }
        let now = begin / 1000000;
        for i in peers.len {
            if sockets[i] >= 0 && !service(i, now, flags[i]) { disconnect(i); }
        }
        poll_storage();
        if ready > 0 { accept_client(listener, now); }
        if begin >= due {
            simulate();
            let end = clock_ns();
            record_tick(end, active + end - begin, begin - due);
            due += 50000000;
            if due <= end { due = end + 50000000; }
            begin = end;
            active = 0;
        }
        admin_poll(now, edits);
        if operator_request.len > 0 {
            if !operator_command(operator_request) { print("[WARN] Invalid command. Type help."); }
            else { print("[INFO] Request accepted"); }
            operator_request.resize(0);
        }
    }
    close_storage();
    for client in sockets { if client >= 0 { tcp_close(client); } }
}