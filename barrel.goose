import std;
import .inventory;

let BARREL_SLOTS = 27;
let BARREL_WINDOW = 1;

struct Barrel {
    slots: ItemStack[BARREL_SLOTS],
}

fn barrel_content(barrel: Barrel&, size: i64, inv: Inventory&, out: u8[>..]&) {
    inv_write_varint(BARREL_WINDOW, out);
    inv_write_varint(inv.state, out);
    inv_write_varint(size + 36, out);
    for stack in barrel.slots[..size] { inv_write_slot(stack, out); }
    for stack in inv.slots[9..45] { inv_write_slot(stack, out); }
    inv_write_slot(inv.cursor, out);
}

fn barrel_click(barrel: Barrel&, size: i64, inv: Inventory&, payload: const u8[:]) -> bool {
    var cursor: i64 = 0;
    if inv_read_varint(payload, cursor) != BARREL_WINDOW || inv_read_varint(payload, cursor) != inv.state ||
        cursor + 3 > payload.len { return false; }
    let slot = (payload[cursor] as i64) * 256 + payload[cursor+1];
    let button = payload[cursor+2];
    cursor += 3;
    let input = inv_read_varint(payload, cursor);
    if slot >= size + 36 || button > 1 || (input != 0 && input != 1) ||
        !inv_click_prediction(payload, cursor) { return false; }

    if input == 1 {
        let moved = if slot < size {
            inv_transfer(barrel.slots[slot], inv.slots[9..45], true)
        } else {
            inv_transfer(inv.slots[slot-size+9], barrel.slots[..size], false)
        };
        if moved { inv_changed(inv); }
        return moved;
    }

    if slot >= size { return inv_pickup(inv, slot-size+9, button != 0); }

    // Use the same stack semantics as the player menu without touching its private slots.
    var scratch = Inventory { cursor: inv.cursor, .. };
    scratch.slots[0] = barrel.slots[slot];
    if !inv_pickup(scratch, 0, button != 0) { return false; }
    barrel.slots[slot] = scratch.slots[0];
    inv.cursor = scratch.cursor;
    inv_changed(inv);
    true
}
