import std;

struct FlowCell { x: i64, y: i64, z: i64 }
let FLOW_LIMIT = 4096;
var work_water: FlowCell[FLOW_LIMIT] = [FlowCell { .. }; FLOW_LIMIT];
var flow_head: i64 = 0;
var flow_size: i64 = 0;
var flow_scan: i64 = -1;
var flow_changes: FlowCell[>..] = [];
let FLOW_X = [0,1,-1,0,0,0,0];
let FLOW_Z = [0,0,0,1,-1,0,0];
let FLOW_Y = [0,0,0,0,0,1,-1];

fn water_state(id: u16) -> bool { id >= 89 && id <= 104 }
fn lava_state(id: u16) -> bool { id >= 105 && id <= 120 }
fn fluid_state(id: u16) -> bool { water_state(id) || lava_state(id) }

fn flow_enqueue(cell: FlowCell) {
    work_water[(flow_head+flow_size)%FLOW_LIMIT] = cell;
    flow_size++;
}

fn wake_water(x: i64,y: i64,z: i64) {
    for d in 7 {
        let cell = FlowCell { x:x+FLOW_X[d],y:y+FLOW_Y[d],z:z+FLOW_Z[d] };
        if cell.y <= -64 || cell.y >= 320 || abs(cell.x) > 30000000 || abs(cell.z) > 30000000 { continue; }
        if flow_size == FLOW_LIMIT { flow_scan = 0; return; }
        var queued = false;
        for j in flow_size {
            let other .= work_water[(flow_head+j)%FLOW_LIMIT];
            if other.x == cell.x && other.y == cell.y && other.z == cell.z { queued = true; break; }
        }
        if queued { continue; }
        flow_enqueue(cell);
    }
}

// A downward stream takes precedence. Horizontal runoff loses one level per cell.
fn flow_state(x: i64,y: i64,z: i64,source: i64,reach: i64) -> u8 {
    let above = block_at(x,y+1,z);
    if above >= source && above <= source+15 { return (source+8) as u8; }
    var best = source+reach+1;
    for d in 1..5 {
        let nx = x+FLOW_X[d];
        let nz = z+FLOW_Z[d];
        let id = block_at(nx,y,nz);
        if id < source || id > source+15 { continue; }
        if id != source {
            let under = block_at(nx,y-1,nz);
            if under == 0 || fluid_state(under) { continue; }
        }
        best = min(best,if id >= source+8 { source+1 } else { (id as i64)+1 });
    }
    if best > source+reach { 0 } else { best as u8 }
}

fn next_fluid(cell: FlowCell,id: u16) -> u8 {
    if lava_state(id) {
        for direction in 1..7 {
            if water_state(block_at(cell.x+FLOW_X[direction],
                                    cell.y+FLOW_Y[direction],
                                    cell.z+FLOW_Z[direction])) {
                return if id == 105 { 250 } else { 14 };
            }
        }
        if id == 105 { return 105; }
        return flow_state(cell.x,cell.y,cell.z,105,3);
    }
    if id == 89 { return 89; }
    let water = flow_state(cell.x,cell.y,cell.z,89,7);
    if id != 0 || water != 0 { return water; }
    flow_state(cell.x,cell.y,cell.z,105,3)
}

fn step_water() {
    if saving || ticks%3 != 0 { return; }
    if flow_size < 64 && flow_scan >= 0 {
        for j in 8 {
            if flow_scan >= edits.len { flow_scan = -1; break; }
            let x,y,z = unpack_position(edits[flow_scan..flow_scan+8]);
            wake_water(x,y,z);
            flow_scan += 9;
        }
    }
    for j in min(flow_size,32) {
        let cell = work_water[flow_head];
        flow_head = (flow_head+1)%FLOW_LIMIT;
        flow_size--;
        let id = block_at(cell.x,cell.y,cell.z);
        if id != 0 && !fluid_state(id) { continue; }
        let next = next_fluid(cell,id);
        if next == id { continue; }
        // Mixing reacts on the water cadence. Lava spread and decay wait for every fourth pass.
        if ticks%12 != 0 && (lava_state(next) || (lava_state(id) && next == 0)) {
            flow_enqueue(cell);
            continue;
        }
        if flow_changes.len == 0 {
            snapshot.bytes.resize(0);
            snapshot.bytes.append(edits);
        }
        if stage_cell(cell.x,cell.y,cell.z,next) { flow_changes.push(cell); }
    }
    if flow_changes.len > 0 {
        manual = true;
        start_save();
    }
}

fn finish_water(ok: bool) {
    for c in flow_changes {
        if ok { notify_block(c.x,c.y,c.z); }
        wake_water(c.x,c.y,c.z);
    }
    flow_changes.resize(0);
}
