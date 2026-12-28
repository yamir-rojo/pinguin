import std;

let FARM_SOIL: u16 = 6875;
let FARM_WHEAT: u16 = 6867;
let FARM_CARROT: u16 = 12815;
let FARM_POTATO: u16 = 12823;
let FARM_BEETROOT: u16 = 17617;
let FARM_SEEDS = 1088;
let FARM_GRAIN = 1089;
let FARM_HOE = 1052;
let FARM_MEAL = 1239;
let FARM_CARROT_ITEM = 1403;
let FARM_POTATO_ITEM = 1404;
let FARM_CARROT_TAG = 220;
let FARM_POTATO_TAG = 228;
let FARM_BEETROOT_TAG = 146;
let FARM_BEETROOT_ITEM = 1463;
let FARM_BEETROOT_SEEDS = 1464;
let FARM_SOIL_TAG = 239;
let FARM_CROP_TAG = 240;
let FARM_RIPE_TAG = 247;

struct CropKind { state: u16, tag: u8, item: i64, max_age: u8 }
let FARM_KINDS = [
    CropKind { state: FARM_BEETROOT, tag: FARM_BEETROOT_TAG, item: FARM_BEETROOT_SEEDS, max_age: 3 },
    CropKind { state: FARM_CARROT, tag: FARM_CARROT_TAG, item: FARM_CARROT_ITEM, max_age: 7 },
    CropKind { state: FARM_POTATO, tag: FARM_POTATO_TAG, item: FARM_POTATO_ITEM, max_age: 7 },
    CropKind { state: FARM_WHEAT, tag: FARM_CROP_TAG, item: FARM_SEEDS, max_age: 7 },
];

struct FarmCell { x: i64, y: i64, z: i64 }
var farm_cursor: i64 = 0;
var farm_changes: FarmCell[..4] = [];

fn farm_tag_valid(tag: u8) -> bool {
    if tag == FARM_SOIL_TAG { return true; }
    for crop in FARM_KINDS {
        if tag >= crop.tag && tag <= crop.tag+crop.max_age { return true; }
    }
    false
}

fn farm_state(tag: u8) -> u16 {
    if tag == FARM_SOIL_TAG { return FARM_SOIL; }
    for crop in FARM_KINDS {
        if tag >= crop.tag && tag <= crop.tag+crop.max_age { return crop.state+tag-crop.tag; }
    }
    tag
}

fn farm_tag(item: i64) -> u8 {
    for crop in FARM_KINDS { if crop.item == item { return crop.tag; } }
    0
}

fn crop_tag(state: u16) -> u8 {
    for crop in FARM_KINDS {
        if state >= crop.state && state <= crop.state+crop.max_age { return (crop.tag+state-crop.state) as u8; }
    }
    0
}

fn crop_item(state: u16) -> i64 {
    for crop in FARM_KINDS { if state >= crop.state && state <= crop.state+crop.max_age { return crop.item; } }
    0
}

fn crop_ripe(state: u16) -> bool {
    for crop in FARM_KINDS { if state == crop.state+crop.max_age { return true; } }
    false
}

fn farm_crop(state: u16) -> bool {
    crop_item(state) != 0
}

fn farm_player_near(cell: FarmCell) -> bool {
    for player in peers {
        if player.state != PLAY { continue; }
        let dx = player.x-cell.x-0.5;
        let dz = player.z-cell.z-0.5;
        if dx*dx+dz*dz <= 256.0 && abs(player.y-cell.y) <= 8.0 { return true; }
    }
    false
}

fn farm_hydrated(cell: FarmCell) -> bool {
    for dz in 9 {
        for dx in 9 {
            let x = cell.x+dx-4;
            let z = cell.z+dz-4;
            if water_state(block_at(x,cell.y-1,z)) || water_state(block_at(x,cell.y,z)) { return true; }
        }
    }
    false
}

fn farm_lit(cell: FarmCell) -> bool {
    let phase = world_time%24000;
    if (phase < 13000 || phase >= 23000) && cell.y > terrain_height(cell.x,cell.z) {
        // Limit the overhead probe so dense saved edits cannot monopolize a tick.
        var clear = true;
        for n in 1..9 {
            if !light_passes(block_at(cell.x,cell.y+n,cell.z)) { clear = false; break; }
        }
        if clear { return true; }
    }
    let dx = [1,-1,0,0];
    let dz = [0,0,1,-1];
    for d in 4 {
        for height in 2 {
            for distance in 1..5 {
                let state = block_at(cell.x+dx[d]*distance,cell.y+height,cell.z+dz[d]*distance);
                if emitted_light(state) >= 9+distance { return true; }
                if !light_passes(state) && !farm_crop(state) { break; }
            }
        }
    }
    false
}

fn step_farm() {
    if saving || !survival_mode || !procedural || ticks%40 != 0 { return; }
    let count = edits.len/9;
    if count == 0 { farm_cursor = 0; return; }
    farm_cursor %= count;
    var checked: i64 = 0;
    for i in min(count,64) {
        let at = farm_cursor*9;
        farm_cursor = (farm_cursor+1)%count;
        let tag = edits[at+8];
        let state = farm_state(tag);
        if !farm_crop(state) || crop_ripe(state) { continue; }
        let x,y,z = unpack_position(edits[at..at+8]);
        if y <= -64 || y >= 319 { continue; }
        let crop = FarmCell { x:x,y:y,z:z };
        if !farm_player_near(crop) { continue; }
        checked++;
        if block_at(x,y-1,z) == FARM_SOIL && block_at(x,y+1,z) == 0 &&
           farm_hydrated(crop) && farm_lit(crop) {
            if farm_changes.len == 0 {
                snapshot.bytes.resize(0);
                snapshot.bytes.append(edits);
            }
            if stage_cell(x,y,z,tag+1) { farm_changes.push(crop); }
        }
        if checked == 4 { break; }
    }
    if farm_changes.len > 0 {
        manual = true;
        start_save();
    }
}

fn finish_farm(ok: bool) {
    if ok {
        for crop in farm_changes { notify_block(crop.x,crop.y,crop.z); }
    }
    farm_changes.resize(0);
}
