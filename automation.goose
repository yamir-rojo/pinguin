import std;
import .inventory;
import .stations;
import .furnace;

let HOPPER_ITEM = 857;
var transfer_cursor: i64 = 0;
var transfer_ids: i64[>..] = [];
var transfer_copies: Station[>..] = [];

fn remember_station(index: i64) {
    for i in transfer_ids { if i == index { return; } }
    transfer_ids.push(index);
    transfer_copies.push(stations[index]);
}

fn insert_unit(held: ItemStack, slot: ItemStack&) -> bool {
    if slot.count >= inv_limit(held.item) ||
       (slot.count > 0 && (slot.item != held.item || slot.damage != held.damage)) { return false; }
    slot.item = held.item;
    slot.damage = held.damage;
    slot.count++;
    true
}

fn accept_unit(dst: Station&, held: ItemStack, side: bool) -> bool {
    if dst.kind == KILN {
        if !side && furnace_result(held.item) != 0 { return insert_unit(held,dst.heat.slots[0]); }
        if furnace_fuel(held.item) != 0 { return insert_unit(held,dst.heat.slots[1]); }
        return false;
    }
    for pass in 2 {
        for k in storage_size(dst.kind) {
            let slot .= dst.contents.slots[k];
            if (slot.count == 0) != (pass == 1) { continue; }
            if insert_unit(held,slot) { return true; }
        }
    }
    false
}

fn transfer_one(source: i64,dest: i64,side: bool) -> bool {
    if source < 0 || dest < 0 || source == dest { return false; }
    let src .= stations[source];
    let dst .= stations[dest];
    if station_empty(src) { return false; }
    let count = if src.kind == KILN { 1 } else { storage_size(src.kind) };
    for k in count {
        let item = if src.kind == KILN { src.heat.slots[2] } else { src.contents.slots[k] };
        if item.count == 0 { continue; }
        var candidate = dst;
        if !accept_unit(candidate,item,side) { continue; }
        remember_station(source);
        remember_station(dest);
        dst = candidate;
        if src.kind == KILN { inv_take(src.heat.slots[2],1); }
        else { inv_take(src.contents.slots[k],1); }
        return true;
    }
    false
}

// A single drop can join each atomic batch. Leave the whole stack on the ground
// if there is insufficient room, keeping the entity and count unchanged.
fn collect_above(index: i64) {
    if drop_count == 0 || drop_slot >= 0 { return; }
    let s .= stations[index];
    for j in DROP_LIMIT {
        let d .= drops[j];
        if d.entity == 0 || d.x != s.x || d.y != s.y+1 || d.z != s.z { continue; }
        var stack = d.item;
        var contents = s.contents;
        if !inv_transfer(stack,contents.slots[..storage_size(HOPPER)],false) || stack.count != 0 { continue; }
        remember_station(index);
        s.contents = contents;
        drop_slot = j;
        proposed = Drop { .. };
        return;
    }
}

fn step_hoppers() {
    if saving || ticks%8 != 0 || stations.len <= 2 { return; }
    var checked: i64 = 0;
    for j in min(128,stations.len) {
        let index = transfer_cursor;
        transfer_cursor = (transfer_cursor+1)%stations.len;
        let s .= stations[index];
        if !hopper_kind(s.kind) { continue; }
        checked++;
        let dx = if s.kind == HOPPER_EAST { 1 } else if s.kind == HOPPER_WEST { -1 } else { 0 };
        let dz = if s.kind == HOPPER_SOUTH { 1 } else if s.kind == HOPPER_NORTH { -1 } else { 0 };
        let down = s.kind == HOPPER;
        let output = station_index(s.x+dx,s.y-(if down { 1 } else { 0 }),s.z+dz);
        let upper = station_index(s.x,s.y+1,s.z);
        transfer_one(index,output,!down);
        if upper < 0 { collect_above(index); }
        else if !hopper_kind(stations[upper].kind) { transfer_one(upper,index,false); }
        if checked == 16 { break; }
    }
    if transfer_ids.len == 0 { return; }
    manual = true;
    snapshot.bytes.resize(0);
    snapshot.bytes.append(edits);
    start_save();
    // The writer owns its snapshot. Keep the live menus at their last committed revision.
    for k in transfer_ids.len {
        let index = transfer_ids[k];
        let changed = stations[index];
        stations[index] = transfer_copies[k];
        transfer_copies[k] = changed;
    }
}

fn finish_hoppers(ok: bool) {
    if ok && transfer_ids.len > 0 {
        for k in transfer_ids.len { stations[transfer_ids[k]] = transfer_copies[k]; }
        for i in peers.len {
            let p .= peers[i];
            if p.state != PLAY || (!p.at_barrel && !p.at_furnace) { continue; }
            for index in transfer_ids {
                if p.station != index { continue; }
                inv_changed(p.bag);
                send_inventory(i);
                break;
            }
        }
    }
    transfer_ids.resize(0);
    transfer_copies.resize(0);
}
