import std;
import .farming;
import .terrain;
import .water;

var drop_gravity_cursor: i64 = 0;

fn drop_supports(state: u16) -> bool {
    state != 0 && !fluid_state(state) && !farm_crop(state) &&
        state != TERRAIN_SHORT_GRASS && state != TERRAIN_POPPY &&
        (state < 4926 || state > 4930)
}

fn drop_rest_y(x: i64, y: i64, z: i64) -> i64 {
    var rest = y;
    while rest > -64 && !drop_supports(block_at(x,rest-1,z)) { rest--; }
    rest
}

fn step_drop_gravity() {
    if saving || drop_count == 0 || online == 0 { return; }
    // Check at most one sixteenth of the item slots per tick.
    for slot in DROP_LIMIT/16 {
        let index = drop_gravity_cursor;
        drop_gravity_cursor = (index+1)%DROP_LIMIT;
        let drop .= drops[index];
        if drop.entity == 0 { continue; }
        let rest = drop_rest_y(drop.x,drop.y,drop.z);
        if rest == drop.y { continue; }
        for i in peers.len {
            if peers[i].visible_drops[index] { remove_drop(i,drop,0); }
        }
        drop.y = rest;
        for i in peers.len {
            if peers[i].visible_drops[index] { show_drop(i,drop); }
        }
        save_requested = true;
    }
}
