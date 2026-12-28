import std;
import binary;
import .barrel;
import .furnace;
import .inventory;

let HOPPER = 238;
let HOPPER_NORTH = 142;
let HOPPER_SOUTH = 143;
let HOPPER_WEST = 144;
let HOPPER_EAST = 145;
let HOPPER_DOWN_STATE = 13493;

fn hopper_kind(kind: u8) -> bool { kind == HOPPER || (kind >= HOPPER_NORTH && kind <= HOPPER_EAST) }
fn hopper_state(state: u16) -> bool { state >= HOPPER_DOWN_STATE && state <= HOPPER_DOWN_STATE+4 }

fn hopper_attachment(face: i64) -> u8 {
    if face == 2 { return HOPPER_SOUTH; }
    if face == 3 { return HOPPER_NORTH; }
    if face == 4 { return HOPPER_EAST; }
    if face == 5 { return HOPPER_WEST; }
    HOPPER
}

fn storage_size(kind: u8) -> i64 { if hopper_kind(kind) { 5 } else { BARREL_SLOTS } }
fn storage_kind(kind: u8) -> bool { hopper_kind(kind) || kind == KEG || kind == KILN }

let KEG = 248;
let KILN = 249;
let STATION_LIMIT = 4096;

struct Station {
    kind: u8,
    x: i64,
    y: i64,
    z: i64,
    contents: Barrel,
    heat: Furnace,
}

var stations: Station[>..] = [];
var pending_station: i64 = -1;
var removing: i64 = -1;

fn init_stations() {
    stations.push(Station { kind:KEG,x:2,y:sea_level+4,z:2,.. });
    stations.push(Station { kind:KILN,x:-2,y:sea_level+4,z:2,.. });
}

fn station_index(x: i64,y: i64,z: i64) -> i64 {
    for i in stations.len {
        let s .= stations[i];
        if s.kind != 0 && s.x == x && s.y == y && s.z == z { return i; }
    }
    -1
}

fn station_available() -> bool {
    if stations.len < STATION_LIMIT+2 { return true; }
    for entry in stations { if entry.kind == 0 { return true; } }
    false
}

fn station_slot(x: i64,y: i64,z: i64,kind: u8) -> i64 {
    let idx = station_index(x,y,z);
    if idx >= 0 { return idx; }
    let entry = Station { kind:kind,x:x,y:y,z:z,.. };
    for j in 2..stations.len {
        if stations[j].kind == 0 { stations[j] = entry; return j; }
    }
    if stations.len >= STATION_LIMIT+2 { return -1; }
    stations.push(entry);
    stations.len-1
}

fn station_empty(s: Station&) -> bool {
    if s.kind != KILN {
        for stack in s.contents.slots { if stack.count > 0 { return false; } }
    } else {
        for stack in s.heat.slots { if stack.count > 0 { return false; } }
    }
    true
}

fn can_remove_station(idx: i64) -> bool {
    if idx < 0 { return true; }
    if idx < 2 || !station_empty(stations[idx]) { return false; }
    for p in peers {
        if p.state == PLAY && (p.at_barrel || p.at_furnace) && p.station == idx { return false; }
    }
    true
}

fn near_station(p: Session&) -> bool {
    if p.station < 0 || p.station >= stations.len { return false; }
    let s .= stations[p.station];
    let dx = p.x-s.x-0.5;
    let dy = p.y+1.62-s.y-0.5;
    let dz = p.z-s.z-0.5;
    s.kind != 0 && dx*dx+dy*dy+dz*dz <= 25.0
}

fn encode_station(i: i64,out: u8[>..]&) {
    let entry .= stations[i];
    if entry.kind != KILN {
        for k in storage_size(entry.kind) {
            inv_save_stack(if barrel_pending && pending_station == i { next_barrel.slots[k] } else { entry.contents.slots[k] },out);
        }
    } else if oven_pending && pending_station == i { furnace_encode(next_oven,out); }
    else { furnace_encode(entry.heat,out); }
}

// Empty, unused stations require only a block edit. Coordinates are stable on disk.
fn encode_stations(out: u8[>..]&) {
    let offset = out.len;
    out.append([0,0]);
    var count: i64 = 0;
    for i in 2..stations.len {
        let entry .= stations[i];
        if entry.kind == 0 || i == removing { continue; }
        if i != pending_station && station_empty(entry) && entry.heat.burn_left == 0 { continue; }
        block_pos(entry.x,entry.y,entry.z,out);
        out.push(entry.kind);
        encode_station(i,out);
        count++;
    }
    out[offset] = (count>>8) as u8;
    out[offset+1] = (count&255) as u8;
}

fn decode_stations(raw: const u8[:]) -> i64 {
    let count,ok = binary::read_u16be(raw,0);
    if !ok || count > STATION_LIMIT { return -1; }
    var cursor: i64 = 2;
    for j in count {
        if cursor+9 > raw.len { return -1; }
        let pos = raw[cursor..cursor+8];
        let kind = raw[cursor+8];
        let x,y,z = unpack_position(pos);
        if y <= -64 || y >= 320 || abs(x)>30000000 || abs(z)>30000000 ||
           !storage_kind(kind) || station_index(x,y,z) >= 0 { return -1; }
        let index = find_edit(pos);
        if index < 0 || edits[index+8] != kind { return -1; }
        cursor += 9;
        let i = station_slot(x,y,z,kind);
        if i < 0 { return -1; }
        if kind != KILN {
            if cursor+storage_size(kind)*5 > raw.len { return -1; }
            for k in storage_size(kind) {
                let stack,valid = inv_load_stack(raw[cursor..cursor+5]);
                if !valid { return -1; }
                stations[i].contents.slots[k] = stack;
                cursor += 5;
            }
        } else {
            if cursor+FURNACE_BYTES > raw.len || !furnace_decode(raw[cursor..cursor+FURNACE_BYTES],stations[i].heat) { return -1; }
            cursor += FURNACE_BYTES;
        }
    }
    cursor
}

fn placed_state(tag: u8,x: i64,y: i64,z: i64) -> u16 {
    if tag == KILN {
        let idx = station_index(x,y,z);
        if idx >= 0 && stations[idx].heat.burn_left > 0 { return 6883; }
    }
    edit_state(tag)
}
