import std;
import .inventory;

let FURNACE_WINDOW = 3;
let FURNACE_SLOTS = 3;
let FURNACE_COOK_TICKS = 200;
let FURNACE_BYTES = FURNACE_SLOTS * 5 + 6;
let FURNACE_LAVA_BUCKET = 1153;
let FURNACE_EMPTY_BUCKET = 1151;
let FURNACE_LAVA_TICKS = 20000;

struct Furnace {
    slots: ItemStack[FURNACE_SLOTS],
    progress: i64,
    burn_left: i64,
    burn_total: i64,
}

let FURNACE_RECIPES: i64[2][8] = [
    [1040, 1041], // Raw iron.
    [100, 243], // Sand.
    [74, 1], // Cobblestone.
    [1120, 1121],
    [1440, 1441],
    [1284, 1285],
    [1286, 1287],
    [1404, 1405],
];

fn furnace_result(item: i64) -> i64 {
    for recipe in FURNACE_RECIPES { if item == recipe[0] { return recipe[1]; } }
    0
}

fn furnace_valid_output(item: i64) -> bool {
    if item == 0 { return true; }
    for recipe in FURNACE_RECIPES { if item == recipe[1] { return true; } }
    false
}

fn furnace_fuel(item: i64) -> i64 {
    if item == 1033 { return 1600; }
    if item == 175 || item == 75 { return 300; }
    if item == FURNACE_LAVA_BUCKET { return FURNACE_LAVA_TICKS; }
    0
}

fn furnace_step(f: Furnace&) -> bool {
    if f.burn_left > 0 { f.burn_left--; }
    let result = furnace_result(f.slots[0].item);
    let output .= f.slots[2];
    if result == 0 || f.slots[0].count == 0 ||
        (output.count != 0 && output.item != result) || output.count >= inv_limit(result) {
        f.progress = 0;
        return false;
    }

    if f.burn_left == 0 {
        let fuel .= f.slots[1];
        let duration = furnace_fuel(fuel.item);
        let lava = fuel.item == FURNACE_LAVA_BUCKET;
        if fuel.count == 0 || duration == 0 || (lava && fuel.count != 1) {
            f.progress = max(0, f.progress - 2);
            return false;
        }
        if lava { fuel = ItemStack { item: FURNACE_EMPTY_BUCKET, count: 1 }; }
        else { inv_take(fuel, 1); }
        f.burn_left = duration;
        f.burn_total = duration;
    }

    f.progress++;
    if f.progress < FURNACE_COOK_TICKS { return false; }
    f.progress = 0;
    inv_take(f.slots[0], 1);
    output.item = result;
    output.count++;
    true
}

fn furnace_content(f: Furnace&, inv: Inventory&, out: u8[>..]&) {
    inv_write_varint(FURNACE_WINDOW, out);
    inv_write_varint(inv.state, out);
    inv_write_varint(FURNACE_SLOTS + 36, out);
    for stack in f.slots { inv_write_slot(stack, out); }
    for stack in inv.slots[9..45] { inv_write_slot(stack, out); }
    inv_write_slot(inv.cursor, out);
}

fn furnace_fill(source: ItemStack&, target: ItemStack&) -> bool {
    if source.count == 0 || (target.count != 0 && target.item != source.item) { return false; }
    let moved = min(source.count as i64, inv_limit(source.item) - target.count);
    if moved <= 0 { return false; }
    target.item = source.item;
    target.damage = source.damage;
    target.count = (target.count + moved) as u8;
    inv_take(source, moved);
    true
}

fn furnace_take_output(f: Furnace&, inv: Inventory&, right: bool) -> bool {
    let output .= f.slots[2];
    let carried .= inv.cursor;
    if output.count == 0 || (carried.count != 0 && carried.item != output.item) { return false; }
    let wanted = if right { (output.count + 1) / 2 } else { output.count as i64 };
    let moved = min(wanted, inv_limit(output.item) - carried.count);
    if moved <= 0 { return false; }
    carried.item = output.item;
    carried.damage = output.damage;
    carried.count = (carried.count + moved) as u8;
    inv_take(output, moved);
    inv_changed(inv);
    true
}

fn furnace_click(f: Furnace&, inv: Inventory&, payload: const u8[:]) -> bool {
    var cursor: i64 = 0;
    if inv_read_varint(payload, cursor) != FURNACE_WINDOW || inv_read_varint(payload, cursor) != inv.state ||
        cursor + 3 > payload.len { return false; }
    let slot = (payload[cursor] as i64) * 256 + payload[cursor+1];
    let button = payload[cursor+2];
    cursor += 3;
    let input = inv_read_varint(payload, cursor);
    if slot >= FURNACE_SLOTS + 36 || button > 1 || (input != 0 && input != 1) ||
        !inv_click_prediction(payload, cursor) { return false; }

    let before = f.slots[0].item;
    if slot >= FURNACE_SLOTS {
        let index = slot - FURNACE_SLOTS + 9;
        if input == 0 { return inv_pickup(inv, index, button != 0); }
        let stack .= inv.slots[index];
        let target = if furnace_result(stack.item) != 0 { 0 }
            else if furnace_fuel(stack.item) != 0 { 1 }
            else { -1 };
        if target < 0 || !furnace_fill(stack, f.slots[target]) { return false; }
    } else if input == 1 {
        let stack .= f.slots[slot];
        if !inventory_add_worn(inv, stack.item, stack.count, stack.damage) { return false; }
        stack = ItemStack { .. };
        if f.slots[0].item != before { f.progress = 0; }
        return true; // inventory_add_worn advanced the menu revision.
    } else if slot == 2 {
        return furnace_take_output(f, inv, button != 0);
    } else {
        let carried = inv.cursor;
        if carried.count != 0 &&
            ((slot == 0 && furnace_result(carried.item) == 0) ||
             (slot == 1 && furnace_fuel(carried.item) == 0)) { return false; }
        var scratch = Inventory { cursor: carried, .. };
        scratch.slots[0] = f.slots[slot];
        if !inv_pickup(scratch, 0, button != 0) { return false; }
        f.slots[slot] = scratch.slots[0];
        inv.cursor = scratch.cursor;
    }
    if f.slots[0].item != before { f.progress = 0; }
    inv_changed(inv);
    true
}

fn furnace_encode(f: Furnace&, out: u8[>..]&) {
    for stack in f.slots { inv_save_stack(stack, out); }
    let fields = [f.progress, f.burn_left, f.burn_total];
    for value in fields { out.append([(value >> 8) as u8, (value & 255) as u8]); }
}

fn furnace_decode(bytes: const u8[:], f: Furnace&) -> bool {
    if bytes.len != FURNACE_BYTES { return false; }
    var candidate = Furnace { .. };
    for i in FURNACE_SLOTS {
        let stack, ok = inv_load_stack(bytes[i*5..i*5+5]);
        if !ok { return false; }
        candidate.slots[i] = stack;
    }
    let first = FURNACE_SLOTS * 5;
    candidate.progress = (bytes[first] as i64) * 256 + bytes[first+1];
    candidate.burn_left = (bytes[first+2] as i64) * 256 + bytes[first+3];
    candidate.burn_total = (bytes[first+4] as i64) * 256 + bytes[first+5];
    let source = candidate.slots[0].item;
    let fuel = candidate.slots[1].item;
    let output = candidate.slots[2].item;
    let lava_residue = fuel == FURNACE_EMPTY_BUCKET && candidate.slots[1].count == 1 &&
        candidate.burn_total == FURNACE_LAVA_TICKS;
    if (source != 0 && furnace_result(source) == 0) ||
        (fuel != 0 && furnace_fuel(fuel) == 0 && !lava_residue) ||
        !furnace_valid_output(output) ||
        candidate.progress >= FURNACE_COOK_TICKS || (source == 0 && candidate.progress != 0) ||
        candidate.burn_left > candidate.burn_total ||
        (candidate.burn_total > 1600 && candidate.burn_total != FURNACE_LAVA_TICKS) { return false; }
    f = candidate;
    true
}
