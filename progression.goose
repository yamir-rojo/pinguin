import std;
import binary;
import .inventory;

let XP_WIRE_MAX = 2147483647;

fn xp_at_level(level: i64) -> i64 {
    if level <= 16 { return level * (level + 6); }
    if level <= 31 { return (5 * level * level - 81 * level + 720) / 2; }
    (9 * level * level - 325 * level + 4440) / 2
}

fn experience_packet(total: i64, out: u8[>..]&) {
    let amount = max(0, min(total, XP_WIRE_MAX));
    var level = 0;
    // This upper bound already costs more than the largest wire value.
    var upper = 32768;
    while upper - level > 1 {
        let middle = (level + upper) / 2;
        if xp_at_level(middle) <= amount { level = middle; }
        else { upper = middle; }
    }
    let start = xp_at_level(level);
    let next = xp_at_level(level + 1);
    let progress = (amount - start) as f32 / (next - start);
    binary::write_f32be(out, progress);
    inv_write_varint(level, out);
    inv_write_varint(amount, out);
}

fn equipment_packet(entity: i64, inv: Inventory&, out: u8[>..]&) {
    inv_write_varint(entity, out);
    // Wire ordinals 0..5 are main hand, offhand, feet, legs, chest, and head.
    let slots = [HOTBAR_START + inv.hotbar, 45, 8, 7, 6, 5];
    for i in slots.len {
        let continuation = if i + 1 < slots.len { 128 } else { 0 };
        out.push((i | continuation) as u8);
        inv_write_slot(inv.slots[slots[i]], out);
    }
}
