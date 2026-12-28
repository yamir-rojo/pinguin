import std;
import math;

let INVENTORY_SLOTS = 46;
let INVENTORY_BYTES = 1 + (INVENTORY_SLOTS + 1) * 5;
let HOTBAR_START = 36;
let ARMOR_START = 5;
let ARMOR_SLOTS = 4;
let IRON_HELMET = 1103;
let CRAFT_HOE_ITEM = 1052;
let ARMOR_DURABILITY = [165,240,225,195];
let ARMOR_PROTECTION = [2,6,5,2];

struct ItemStack {
    item: i64,
    count: u8,
    damage: u8 = 0,
}

// Slots use the player's container menu indices. The result is derived, never stored.
struct Inventory {
    slots: ItemStack[INVENTORY_SLOTS],
    cursor: ItemStack,
    hotbar: u8,
    state: i64,
}

struct GridRecipe {
    ingredient: i64,
    shapes: i64,
    output: ItemStack,
}

fn pick_life(item: i64) -> i64 {
    if item == 1050 { return 59; }
    if item == 1060 { return 131; }
    if item == 1070 { return 250; }
    0
}

fn shovel_tool(item: i64) -> bool { item == 1049 || item == 1059 || item == 1069 }
fn axe_tool(item: i64) -> bool { item == 1051 || item == 1061 || item == 1071 }
fn hoe_tool(item: i64) -> bool { item == CRAFT_HOE_ITEM || item == 1062 || item == 1072 }

fn sword_damage(item: i64) -> f32 {
    if item == 1048 { return 5.0; }
    if item == 1058 { return 6.0; }
    if item == 1068 { return 7.0; }
    0.0
}

fn wear_tool(inv: Inventory&) {
    let stack .= inv.slots[HOTBAR_START+inv.hotbar];
    let limit = inv_item_life(stack.item);
    if limit == 0 { return; }
    stack.damage++;
    if stack.damage >= limit { stack = ItemStack { .. }; }
    inv_changed(inv);
}

fn armor_slot(item: i64) -> i64 {
    if item < IRON_HELMET || item >= IRON_HELMET+ARMOR_SLOTS { return -1; }
    ARMOR_START+item-IRON_HELMET
}

fn inv_item_life(item: i64) -> i64 {
    let slot = armor_slot(item);
    if slot >= ARMOR_START { return ARMOR_DURABILITY[slot-ARMOR_START]; }
    if shovel_tool(item) { return pick_life(item+1); }
    if axe_tool(item) { return pick_life(item-1); }
    if hoe_tool(item) { return pick_life(item-2); }
    if sword_damage(item) > 0.0 { return pick_life(item+2); }
    pick_life(item)
}

fn armor_hit(inv: Inventory&, damage: f32) -> f32 {
    if !(damage > 0.0) { return damage; }
    let wear = max(1, floor(min(damage,960.0)/4.0) as i64);
    var protection: i64 = 0;
    for part in ARMOR_SLOTS {
        let slot = ARMOR_START+part;
        let stack .= inv.slots[slot];
        if stack.count != 1 || armor_slot(stack.item) != slot { continue; }
        protection += ARMOR_PROTECTION[part];
        let next = stack.damage+wear;
        if next >= ARMOR_DURABILITY[part] { stack = ItemStack { .. }; }
        else { stack.damage = next as u8; }
    }
    if protection > 0 { inv_changed(inv); }
    damage*(1.0-protection*0.04)
}

fn inv_limit(item: i64) -> i64 {
    if inv_item_life(item) > 0 || item == 1152 || item == 1153 { return 1; }
    if item == 1151 { return 16; }
    64
}

fn inv_changed(inv: Inventory&) {
    inv.state = (inv.state + 1) & 32767;
}

fn inv_index(i: i64) -> i64 {
    if i < 9 { return HOTBAR_START + i; }
    i
}

fn inventory_select(inv: Inventory&, slot: i64) -> bool {
    if slot < 0 || slot >= 9 { return false; }
    inv.hotbar = slot as u8;
    true
}

fn inventory_selected(inv: Inventory&) -> ItemStack {
    inv.slots[HOTBAR_START + inv.hotbar]
}

fn inventory_add(inv: Inventory&, item: i64, count: i64) -> bool {
    inventory_add_worn(inv,item,count,0)
}

fn inventory_add_worn(inv: Inventory&, item: i64, count: i64, damage: u8) -> bool {
    if item <= 0 || item > 16777215 || count <= 0 { return false; }
    let limit = inv_limit(item);
    var available: i64 = 0;
    for i in 36 {
        let s = inv.slots[inv_index(i)];
        if s.count == 0 || s.item == item { available += limit - s.count; }
    }
    if available < count { return false; }

    var remaining = count;
    for pass in 2 {
        for i in 36 {
            let slot = inv_index(i);
            let s .= inv.slots[slot];
            if (pass == 0 && s.item != item) || (pass == 1 && s.count != 0) { continue; }
            let moved = min(remaining, limit - s.count);
            if moved == 0 { continue; }
            s.item = item;
            s.damage = damage;
            s.count = (s.count + moved) as u8;
            remaining -= moved;
            if remaining == 0 {
                inv_changed(inv);
                return true;
            }
        }
    }
    false
}

fn inv_take(stack: ItemStack&, count: i64) {
    stack.count = (stack.count - count) as u8;
    if stack.count == 0 { stack.item = 0; stack.damage = 0; }
}

fn inventory_take_selected(inv: Inventory&, count: i64) -> bool {
    let stack .= inv.slots[HOTBAR_START + inv.hotbar];
    if count <= 0 || count > stack.count { return false; }
    inv_take(stack, count);
    inv_changed(inv);
    true
}

fn inventory_craft(inv: Inventory&, log_item: i64, plank_item: i64) -> bool {
    let held = inventory_selected(inv);
    if held.item != log_item || held.count == 0 { return false; }
    var candidate = inv;
    if !inventory_take_selected(candidate, 1) || !inventory_add(candidate, plank_item, 4) { return false; }
    candidate.state = (inv.state + 1) & 32767;
    inv = candidate;
    true
}

fn inv_grid_recipe(inv: Inventory&, log_item: i64, plank_item: i64) -> ItemStack, i64 {
    for column in 2 {
        let coal = inv.slots[1+column];
        let stick = inv.slots[3+column];
        if coal.count > 0 && coal.item == 1033 && stick.count > 0 && stick.item == 1083 &&
           inv.slots[2-column].count == 0 && inv.slots[4-column].count == 0 {
            return ItemStack { item: 407, count: 4 }, 5 << column;
        }
    }
    var ingredient: i64 = 0;
    var occupied: i64 = 0;
    for i in 4 {
        let stack = inv.slots[i+1];
        if stack.count == 0 { continue; }
        if stack.item <= 0 || (ingredient != 0 && ingredient != stack.item) {
            return ItemStack { .. }, 0;
        }
        ingredient = stack.item;
        occupied |= 1 << i;
    }

    // Each set bit in shapes accepts the corresponding four-cell occupancy mask.
    let single = (1 << 1) | (1 << 2) | (1 << 4) | (1 << 8);
    let vertical = (1 << 5) | (1 << 10);
    let square = 1 << 15;
    let recipes = [
        GridRecipe { ingredient: log_item, shapes: single, output: ItemStack { item: plank_item, count: 4 } },
        GridRecipe { ingredient: plank_item, shapes: vertical, output: ItemStack { item: 1083, count: 4 } },
        GridRecipe { ingredient: plank_item, shapes: square, output: ItemStack { item: 417, count: 1 } },
        GridRecipe { ingredient: 74, shapes: square, output: ItemStack { item: 465, count: 4 } },
        GridRecipe { ingredient: 1240, shapes: single, output: ItemStack { item: 1239, count: 3 } },
    ];
    for recipe in recipes {
        if recipe.ingredient == ingredient && (recipe.shapes & (1 << occupied)) != 0 &&
           recipe.output.item > 0 && recipe.output.item <= 2147483647 {
            return recipe.output, occupied;
        }
    }
    return ItemStack { .. }, 0;
}

fn inv_write_varint(value: i64, out: u8[>..]&) {
    var n = value;
    while n >= 128 {
        out.push(((n & 127) | 128) as u8);
        n = n >> 7;
    }
    out.push(n as u8);
}

fn inv_write_slot(stack: ItemStack, out: u8[>..]&) {
    inv_write_varint(stack.count, out);
    if stack.count != 0 {
        inv_write_varint(stack.item, out);
        if stack.damage == 0 { out.append([0,0]); }
        else { out.append([1,0,3]); inv_write_varint(stack.damage,out); }
    }
}

fn inventory_content(inv: Inventory&, log_item: i64, plank_item: i64, out: u8[>..]&) {
    out.push(0); // Player's inventory menu.
    inv_write_varint(inv.state, out);
    inv_write_varint(INVENTORY_SLOTS, out);
    let result, used = inv_grid_recipe(inv, log_item, plank_item);
    inv_write_slot(result, out);
    for i in INVENTORY_SLOTS - 1 { inv_write_slot(inv.slots[i+1], out); }
    inv_write_slot(inv.cursor, out);
}

fn inv_read_varint(bytes: const u8[:], cursor: i64&) -> i64 {
    var value: i64 = 0;
    for i in 5 {
        if cursor >= bytes.len { return -1; }
        let byte = bytes[cursor];
        cursor++;
        if i == 4 && byte > 7 { return -1; }
        value |= ((byte as i64) & 127) << (i * 7);
        if byte < 128 { return value; }
    }
    -1
}

fn inv_skip_hashed(bytes: const u8[:], cursor: i64&) -> bool {
    if cursor >= bytes.len { return false; }
    let present = bytes[cursor];
    cursor++;
    if present == 0 { return true; }
    if present != 1 || inv_read_varint(bytes, cursor) <= 0 || inv_read_varint(bytes, cursor) <= 0 {
        return false;
    }
    let added = inv_read_varint(bytes, cursor);
    if added < 0 || added > 256 { return false; }
    for i in added {
        if inv_read_varint(bytes, cursor) < 0 || cursor + 4 > bytes.len { return false; }
        cursor += 4;
    }
    let removed = inv_read_varint(bytes, cursor);
    if removed < 0 || removed > 256 { return false; }
    for i in removed { if inv_read_varint(bytes, cursor) < 0 { return false; } }
    true
}

fn inv_click_prediction(bytes: const u8[:], cursor: i64&) -> bool {
    let changed = inv_read_varint(bytes, cursor);
    if changed < 0 || changed > 128 { return false; }
    for i in changed {
        if cursor + 2 > bytes.len { return false; }
        cursor += 2;
        if !inv_skip_hashed(bytes, cursor) { return false; }
    }
    inv_skip_hashed(bytes, cursor) && cursor == bytes.len
}

fn inv_pickup(inv: Inventory&, slot: i64, right: bool) -> bool {
    let target .= inv.slots[slot];
    let cursor .= inv.cursor;
    if cursor.count == 0 {
        if target.count == 0 { return false; }
        cursor.item = target.item;
        cursor.damage = target.damage;
        cursor.count = if right { ((target.count as i64 + 1) / 2) as u8 } else { target.count };
        inv_take(target, cursor.count);
    } else if target.count == 0 || target.item == cursor.item {
        let wanted = if right { 1 } else { cursor.count as i64 };
        let moved = min(wanted, inv_limit(cursor.item) - target.count);
        if moved == 0 { return false; }
        target.item = cursor.item;
        target.damage = cursor.damage;
        target.count = (target.count + moved) as u8;
        inv_take(cursor, moved);
    } else {
        let old = target;
        target = cursor;
        cursor = old;
    }
    inv_changed(inv);
    true
}

fn inv_transfer(source: ItemStack&, target: ItemStack[:], reverse: bool) -> bool {
    if source.count == 0 { return false; }
    let limit = inv_limit(source.item);
    var remaining = source.count as i64;
    for pass in 2 {
        for i in target.len {
            let index = if reverse { target.len - i - 1 } else { i };
            let slot .= target[index];
            if (pass == 0 && slot.item != source.item) || (pass == 1 && slot.count != 0) { continue; }
            let count = min(remaining, limit - slot.count);
            if count <= 0 { continue; }
            slot.item = source.item;
            slot.damage = source.damage;
            slot.count = (slot.count + count) as u8;
            remaining -= count;
            if remaining == 0 {
                inv_take(source, source.count);
                return true;
            }
        }
    }
    let count = source.count - remaining;
    if count == 0 { return false; }
    inv_take(source, count);
    true
}

fn inv_quick_move(inv: Inventory&, slot: i64) -> bool {
    if slot < 1 || slot >= INVENTORY_SLOTS { return false; }
    let moved = if slot < 9 || slot == 45 {
        inv_transfer(inv.slots[slot],inv.slots[9..45],true)
    } else if slot < HOTBAR_START {
        inv_transfer(inv.slots[slot],inv.slots[HOTBAR_START..45],false)
    } else {
        inv_transfer(inv.slots[slot],inv.slots[9..HOTBAR_START],false)
    };
    if moved { inv_changed(inv); }
    moved
}

fn inv_shift_armor(inv: Inventory&, slot: i64) -> bool {
    if slot < ARMOR_START { return false; }
    let stack = inv.slots[slot];
    let equipment = armor_slot(stack.item);
    if stack.count != 1 || equipment < ARMOR_START { return false; }
    if slot == equipment {
        if !inventory_add_worn(inv,stack.item,1,stack.damage) { return false; }
        inv.slots[slot] = ItemStack { .. };
        return true;
    }
    if slot < ARMOR_START+ARMOR_SLOTS || inv.slots[equipment].count != 0 { return false; }
    inv.slots[equipment] = stack;
    inv.slots[slot] = ItemStack { .. };
    inv_changed(inv);
    true
}

fn inventory_click(inv: Inventory&, payload: const u8[:], log_item: i64, plank_item: i64) -> bool {
    var cursor: i64 = 0;
    if inv_read_varint(payload, cursor) != 0 || inv_read_varint(payload, cursor) != inv.state ||
        cursor + 3 > payload.len { return false; }
    let slot = (payload[cursor] as i64) * 256 + payload[cursor+1];
    let button = payload[cursor+2];
    cursor += 3;
    let input = inv_read_varint(payload, cursor);
    if slot >= INVENTORY_SLOTS || button > 1 || (input != 0 && input != 1) ||
        !inv_click_prediction(payload, cursor) { return false; }
    if input == 1 && slot != 0 {
        if inv_shift_armor(inv,slot) { return true; }
        return inv_quick_move(inv,slot);
    }
    if slot >= ARMOR_START && slot < ARMOR_START+ARMOR_SLOTS && inv.cursor.count > 0 {
        if inv.cursor.count != 1 || armor_slot(inv.cursor.item) != slot { return false; }
        let old = inv.slots[slot];
        inv.slots[slot] = inv.cursor;
        inv.cursor = old;
        inv_changed(inv);
        return true;
    }
    if slot != 0 { return inv_pickup(inv, slot, button != 0); }

    let result, used = inv_grid_recipe(inv, log_item, plank_item);
    if input == 1 { return craft_stack(inv,inv.slots[1..5],result,used); }
    if result.count == 0 ||
        (inv.cursor.count != 0 && inv.cursor.item != result.item) ||
        inv.cursor.count > inv_limit(result.item) - result.count { return false; }
    inv.cursor.item = result.item;
    inv.cursor.count += result.count;
    for i in 4 {
        if (used & (1 << i)) != 0 { inv_take(inv.slots[i+1], 1); }
    }
    inv_changed(inv);
    true
}

fn inventory_close(inv: Inventory&) -> bool {
    var candidate = inv;
    if candidate.cursor.count != 0 {
        if !inventory_add_worn(candidate, candidate.cursor.item, candidate.cursor.count, candidate.cursor.damage) { return false; }
        candidate.cursor = ItemStack { .. };
    }
    for i in 4 {
        let slot = i + 1;
        let stack = candidate.slots[slot];
        if stack.count == 0 { continue; }
        if !inventory_add_worn(candidate, stack.item, stack.count, stack.damage) { return false; }
        candidate.slots[slot] = ItemStack { .. };
    }
    if candidate.state == inv.state { return false; }
    candidate.state = (inv.state + 1) & 32767;
    inv = candidate;
    true
}

fn inv_save_stack(stack: ItemStack, out: u8[>..]&) {
    out.push(stack.damage);
    for i in 3 { out.push(((stack.item >> ((2-i)*8)) & 255) as u8); }
    out.push(stack.count);
}

fn inventory_encode(inv: Inventory&, out: u8[>..]&) {
    out.push(inv.hotbar);
    for stack in inv.slots { inv_save_stack(stack, out); }
    inv_save_stack(inv.cursor, out);
}

fn inv_load_stack(bytes: const u8[:]) -> ItemStack, bool {
    var item: i64 = 0;
    for i in 1..4 { item = (item << 8) | bytes[i]; }
    let count = bytes[4];
    let stack = ItemStack { item: item, count: count, damage: bytes[0] };
    return stack, (stack.damage == 0 || stack.damage < inv_item_life(item)) &&
           count <= inv_limit(item) && ((item == 0) == (count == 0));
}

fn inventory_decode(bytes: const u8[:], inv: Inventory&) -> bool {
    if bytes.len != INVENTORY_BYTES || bytes[0] >= 9 { return false; }
    var result = Inventory { .. };
    result.hotbar = bytes[0];
    for i in INVENTORY_SLOTS {
        let start = 1 + i * 5;
        let stack, valid = inv_load_stack(bytes[start..start+5]);
        if !valid || (i == 0 && stack.count != 0) { return false; }
        if i >= ARMOR_START && i < ARMOR_START+ARMOR_SLOTS &&
           stack.count != 0 && armor_slot(stack.item) != i { return false; }
        result.slots[i] = stack;
    }
    let carried, valid = inv_load_stack(bytes[INVENTORY_BYTES-5..]);
    if !valid { return false; }
    result.cursor = carried;
    inv = result;
    true
}


// Every supported recipe consumes one item per occupied square. Bound by the
// smallest stack and stop before the first result that would not fit.
fn craft_stack(inv: Inventory&, grid: ItemStack[:], result: ItemStack, used: i64) -> bool {
    if result.count == 0 || used == 0 { return false; }
    var limit: i64 = 64;
    for i in grid.len { if (used & (1<<i)) != 0 { limit = min(limit,grid[i].count); } }
    let revision = inv.state;
    var made: i64 = 0;
    for k in limit {
        if !inventory_add(inv,result.item,result.count) { break; }
        made++;
    }
    if made == 0 { return false; }
    for i in grid.len { if (used & (1<<i)) != 0 { inv_take(grid[i],made); } }
    inv.state = (revision+1)&32767;
    true
}
