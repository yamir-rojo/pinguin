import std;
import .inventory;

let WORKBENCH_WINDOW = 2;
let WORKBENCH_GRID = 9;
let WORKBENCH_SLOTS = 1 + WORKBENCH_GRID + 36;

struct Workbench {
    grid: ItemStack[WORKBENCH_GRID],
}

fn tool_material(item: i64) -> i64 {
    if item == 75 { return 0; }
    if item == 74 { return 10; }
    if item == 1041 { return 20; }
    -1
}

fn workbench_recipe(table: Workbench&) -> ItemStack, i64 {
    var used: i64 = 0;
    var row_min: i64 = 3;
    var row_max: i64 = -1;
    var col_min: i64 = 3;
    var col_max: i64 = -1;
    var ingredient: i64 = 0;
    for i in WORKBENCH_GRID {
        if table.grid[i].count == 0 { continue; }
        let item = table.grid[i].item;
        if used == 0 { ingredient = item; }
        else if ingredient != item { ingredient = -1; }
        used |= 1 << i;
        row_min = min(row_min, i / 3);
        row_max = max(row_max, i / 3);
        col_min = min(col_min, i % 3);
        col_max = max(col_max, i % 3);
    }
    if used == 0 { return ItemStack { .. }, 0; }

    if row_max - row_min < 2 && col_max - col_min < 2 {
        var scratch = Inventory { .. };
        let row = min(row_min, 1);
        let col = min(col_min, 1);
        for y in 2 {
            for x in 2 { scratch.slots[1+y*2+x] = table.grid[(row+y)*3+col+x]; }
        }
        let result, matched = inv_grid_recipe(scratch, 175, 75);
        if matched != 0 { return result, used; }
    }

    for row in 2 {
        let start = row*3;
        if used == (21 << start) && table.grid[start].item == 1041 &&
           table.grid[start+2].item == 1041 && table.grid[start+4].item == 1041 {
            return ItemStack { item: 1151, count: 1 }, used;
        }
    }

    // A complete ring of planks or cobblestone surrounds an empty center.
    let ring = ((1 << WORKBENCH_GRID) - 1) ^ (1 << 4);
    // Five ingots in a funnel around a barrel.
    if used == 189 && table.grid[4].item == 1532 && table.grid[0].item == 1041 &&
       table.grid[2].item == 1041 && table.grid[3].item == 1041 && table.grid[5].item == 1041 &&
       table.grid[7].item == 1041 { return ItemStack { item:857,count:1 },used; }
    if used == ring {
        if ingredient == 75 { return ItemStack { item: 1532, count: 1 }, used; }
        if ingredient == 74 { return ItemStack { item: 419, count: 1 }, used; }
    }
    if ingredient == 1089 && used == (7 << (row_min * 3)) {
        return ItemStack { item: 1090, count: 1 }, used;
    }
    if ingredient == 1041 {
        // Top-aligned masks for helmet, chestplate, leggings and boots.
        let shapes = [47,509,367,45];
        for part in ARMOR_SLOTS {
            let mask = shapes[part];
            if used == mask || ((part == 0 || part == 3) && used == (mask << 3)) {
                return ItemStack { item: IRON_HELMET+part, count: 1 }, used;
            }
        }
    }

    for col in 3 {
        if used != (73 << col) || table.grid[col+6].item != 1083 { continue; }
        let item = table.grid[col].item;
        if item != table.grid[col+3].item { continue; }
        if item == 75 { return ItemStack { item:1048,count:1 },used; }
        if item == 74 { return ItemStack { item:1058,count:1 },used; }
        if item == 1041 { return ItemStack { item:1068,count:1 },used; }
    }

    // Shovels use one head and two sticks in any column.
    for col in 3 {
        let material = tool_material(table.grid[col].item);
        if material >= 0 && used == (73 << col) &&
           table.grid[col+3].item == 1083 && table.grid[col+6].item == 1083 {
            return ItemStack { item:1049+material,count:1 },used;
        }
    }

    // Hoes and axes share a two-wide head. The axe has an extra piece opposite the handle.
    for col in 2 {
        let item = table.grid[col].item;
        let material = tool_material(item);
        if material < 0 || table.grid[col+1].item != item { continue; }
        let head = 3 << col;
        for side in 2 {
            let handle = col+side;
            if table.grid[handle+3].item != 1083 || table.grid[handle+6].item != 1083 { continue; }
            let shape = head | (1 << (handle+3)) | (1 << (handle+6));
            if used == shape { return ItemStack { item:CRAFT_HOE_ITEM+material,count:1 },used; }
            let corner = col+1-side+3;
            if used == (shape | (1 << corner)) && table.grid[corner].item == item {
                return ItemStack { item:1051+material,count:1 },used;
            }
        }
    }

    // Picks require three head materials across the top and two sticks centered below.
    if used == 151 && table.grid[4].item == 1083 && table.grid[7].item == 1083 {
        let material = table.grid[0].item;
        if table.grid[1].item == material && table.grid[2].item == material {
            if material == 75 { return ItemStack { item: 1050, count: 1 }, used; }
            if material == 74 { return ItemStack { item: 1060, count: 1 }, used; }
            if material == 1041 { return ItemStack { item: 1070, count: 1 }, used; }
        }
    }

    return ItemStack { .. }, 0;
}

fn workbench_content(table: Workbench&, inv: Inventory&, out: u8[>..]&) {
    inv_write_varint(WORKBENCH_WINDOW, out);
    inv_write_varint(inv.state, out);
    inv_write_varint(WORKBENCH_SLOTS, out);
    let result, used = workbench_recipe(table);
    inv_write_slot(result, out);
    for stack in table.grid { inv_write_slot(stack, out); }
    for stack in inv.slots[9..45] { inv_write_slot(stack, out); }
    inv_write_slot(inv.cursor, out);
}

fn workbench_click(table: Workbench&, inv: Inventory&, payload: const u8[:]) -> bool {
    var cursor: i64 = 0;
    if inv_read_varint(payload, cursor) != WORKBENCH_WINDOW || inv_read_varint(payload, cursor) != inv.state ||
        cursor + 3 > payload.len { return false; }
    let slot = (payload[cursor] as i64) * 256 + payload[cursor+1];
    let button = payload[cursor+2];
    cursor += 3;
    let input = inv_read_varint(payload, cursor);
    if slot >= WORKBENCH_SLOTS || button > 1 || (input != 0 && input != 1) ||
        !inv_click_prediction(payload, cursor) { return false; }

    if slot > WORKBENCH_GRID {
        if input == 1 { return inv_quick_move(inv,slot-1); }
        return inv_pickup(inv, slot-1, button != 0);
    }
    if slot > 0 {
        let target .= table.grid[slot-1];
        if input == 1 {
            if !inventory_add_worn(inv, target.item, target.count, target.damage) { return false; }
            target = ItemStack { .. };
            return true;
        }
        var scratch = Inventory { cursor: inv.cursor, .. };
        scratch.slots[0] = target;
        if !inv_pickup(scratch, 0, button != 0) { return false; }
        target = scratch.slots[0];
        inv.cursor = scratch.cursor;
        inv_changed(inv);
        return true;
    }

    let result, used = workbench_recipe(table);
    if result.count == 0 { return false; }
    if input == 1 {
        return craft_stack(inv,table.grid,result,used);
    } else {
        if (inv.cursor.count != 0 && inv.cursor.item != result.item) ||
            inv.cursor.count > inv_limit(result.item) - result.count { return false; }
        inv.cursor.item = result.item;
        inv.cursor.damage = result.damage;
        inv.cursor.count += result.count;
        inv_changed(inv);
    }
    for i in WORKBENCH_GRID {
        if (used & (1 << i)) != 0 { inv_take(table.grid[i], 1); }
    }
    true
}

fn workbench_close(table: Workbench&, inv: Inventory&) -> bool {
    var candidate = inv;
    if candidate.cursor.count != 0 {
        if !inventory_add_worn(candidate, candidate.cursor.item, candidate.cursor.count, candidate.cursor.damage) { return false; }
        candidate.cursor = ItemStack { .. };
    }
    for stack in table.grid {
        if stack.count != 0 && !inventory_add_worn(candidate, stack.item, stack.count, stack.damage) { return false; }
    }
    if candidate.state == inv.state { return false; }
    candidate.state = (inv.state + 1) & 32767;
    inv = candidate;
    table = Workbench { .. };
    true
}
