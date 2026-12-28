import std;
import math;
import binary;

let FAUNA_LIMIT = 8;
let FAUNA_PASSIVE_LIMIT = 4;
let FAUNA_PIG = 103;
let FAUNA_SHEEP = 116;
let FAUNA_NIGHT_HUNTER = 156;
let FAUNA_PATH_LEN = 8;
let FAUNA_SEARCH_NODES = 96;
let FAUNA_SEARCH_RADIUS = 8;

struct FaunaCell { x: i64, y: i64, z: i64 }

struct FaunaNode {
    cell: FaunaCell,
    parent: i64,
    depth: i64,
    closed: bool,
}

struct FaunaTarget {
    slot: i64,
    x: f64,
    y: f64,
    z: f64,
}

struct FaunaMob {
    active: bool = false,
    kind: i64 = 0,
    generation: i64 = 0,
    x: f64 = 0.0,
    y: f64 = 0.0,
    z: f64 = 0.0,
    yaw: f32 = 0.0,
    health: f32 = 0.0,
    attack_slot: i64 = -1,
    changed: bool = false,
    respawn_at: i64 = 0,
    next_attack: i64 = 0,
    route: FaunaCell[FAUNA_PATH_LEN],
    route_pos: i64 = 0,
    route_len: i64 = 0,
    route_retry: i64 = 0,
    target_slot: i64 = -1,
    target_x: f64 = 0.0,
    target_z: f64 = 0.0,
    progress_at: i64 = 0,
    progress_distance: f64 = 0.0,
}

var fauna_mobs: FaunaMob[FAUNA_LIMIT] = [FaunaMob { .. }; FAUNA_LIMIT];
var fauna_seed: i64 = 0;
var fauna_spawn_y: i64 = 67;
var fauna_clock: i64 = 0;

fn init_fauna(seed: i64, spawn_y: i64) {
    fauna_seed = (seed ^ (seed >> 31)) & 2147483647;
    fauna_spawn_y = spawn_y;
    fauna_clock = 0;
    for index in FAUNA_LIMIT {
        let kind = if index >= FAUNA_PASSIVE_LIMIT { FAUNA_NIGHT_HUNTER }
                   else if index % 2 == 0 { FAUNA_PIG }
                   else { FAUNA_SHEEP };
        fauna_mobs[index] = FaunaMob { kind: kind, .. };
    }
}

fn fauna_free(state: u16) -> bool {
    state == 0 || farm_crop(state) || state == 2363 || state == 3816 || state == 4926
}

fn fauna_standing(x: i64, y: i64, z: i64) -> bool {
    if y < -63 || y >= 319 { return false; }
    let below = block_at(x, y - 1, z);
    if fauna_free(below) || (below >= 89 && below <= 120) { return false; }
    fauna_free(block_at(x, y, z)) && fauna_free(block_at(x, y + 1, z))
}

fn fauna_find_ground(x: i64, y: i64, z: i64, range: i64) -> i64 {
    for d in range + 1 {
        if fauna_standing(x, y + d, z) { return y + d; }
        if d > 0 && fauna_standing(x, y - d, z) { return y - d; }
    }
    -1000
}

fn fauna_dir(index: i64) -> f64, f64 {
    let dx: i64[8] = [1, 1, 0, -1, -1, -1, 0, 1];
    let dz: i64[8] = [0, 1, 1, 1, 0, -1, -1, -1];
    return dx[index & 7], dz[index & 7];
}

fn fauna_spawn(index: i64, target: FaunaTarget, tick: i64) {
    let m .= fauna_mobs[index];
    let hostile = index >= FAUNA_PASSIVE_LIMIT;
    let anchor_x = if hostile { target.x } else { 0.5 };
    let anchor_z = if hostile { target.z } else { 0.5 };
    let anchor_y = if hostile { floor(target.y) as i64 } else { fauna_spawn_y };
    let radius = if hostile { 8.0 + (index-FAUNA_PASSIVE_LIMIT) } else { 4.0 + index };
    var location = FaunaCell { y: -1000, .. };
    var difference: i64 = 13;
    for try_id in 8 {
        let dx, dz = fauna_dir(fauna_seed + index * 2 + try_id + m.generation);
        let x = floor(anchor_x + dx * radius) as i64;
        let z = floor(anchor_z + dz * radius) as i64;
        let y = fauna_find_ground(x, anchor_y, z, 12);
        if y == -1000 { continue; }
        let gap = abs(y-anchor_y);
        if gap < difference {
            difference = gap;
            location = FaunaCell { x:x, y:y, z:z };
        }
        if !hostile || gap <= 1 { break; }
    }
    if location.y == -1000 { m.respawn_at = tick+40; return; }
    m.active = true;
    m.changed = true;
    m.generation++;
    m.health = if hostile { 14.0 } else { 8.0 };
    m.x = location.x+0.5;
    m.y = location.y;
    m.z = location.z+0.5;
    m.next_attack = tick+20;
    m.target_slot = -1;
    m.route_len = 0;
}

fn fauna_walk_height(from: FaunaCell, x: i64, z: i64) -> i64 {
    let y = from.y;
    if fauna_standing(x,y,z) { return y; }
    if fauna_standing(x,y+1,z) && fauna_free(block_at(from.x,y+2,from.z)) { return y+1; }
    if !fauna_free(block_at(x,y+1,z)) { return -1000; }
    for drop in 1..4 {
        if !fauna_free(block_at(x,y-drop+1,z)) { break; }
        if fauna_standing(x,y-drop,z) { return y-drop; }
    }
    -1000
}

fn fauna_step(m: FaunaMob&, dx: f64, dz: f64) -> bool {
    let next_x = m.x + dx;
    let next_z = m.z + dz;
    let bx = floor(next_x) as i64;
    let bz = floor(next_z) as i64;
    let from = FaunaCell { x:floor(m.x) as i64, y:floor(m.y) as i64, z:floor(m.z) as i64 };
    if bx != from.x && bz != from.z &&
       (!fauna_standing(bx,from.y,from.z) || !fauna_standing(from.x,from.y,bz)) {
        return false;
    }
    let next_y = fauna_walk_height(from,bx,bz);
    if next_y == -1000 { return false; }
    m.x = next_x;
    m.y = next_y;
    m.z = next_z;
    m.yaw = (atan2(-dx, dz) * 57.29577951308232) as f32;
    m.changed = true;
    true
}

fn fauna_clear_attack(x: f64, y: f64, z: f64, tx: f64, ty: f64, tz: f64) -> bool {
    for i in 3 {
        let t = (i+1) as f64 / 4.0;
        let bx = floor(x + (tx-x)*t) as i64;
        let by = floor(y + (ty-y)*t + 1.0) as i64;
        let bz = floor(z + (tz-z)*t) as i64;
        if !fauna_free(block_at(bx, by, bz)) { return false; }
    }
    true
}

fn fauna_distance(x: f64, y: f64, z: f64, p: FaunaTarget) -> f64 {
    abs(x-p.x) + abs(z-p.z) + abs(y-p.y)*1.4
}

// Plan a short cardinal route. Cost and search radius stay bounded even if
// the target is behind a wall or has no dry route from the current footing.
fn fauna_plan(m: FaunaMob&, p: FaunaTarget, index: i64) -> bool {
    let start = FaunaCell { x:floor(m.x) as i64, y:floor(m.y) as i64, z:floor(m.z) as i64 };
    var nodes: FaunaNode[FAUNA_SEARCH_NODES] = [FaunaNode { .. }; FAUNA_SEARCH_NODES];
    nodes[0].cell = start;
    var count: i64 = 1;
    var best: i64 = 0;
    var best_dist = fauna_distance(start.x+0.5,start.y,start.z+0.5,p);
    for visit in 64 {
        var next: i64 = -1;
        var priority = 1.0e30;
        for i in count {
            if nodes[i].closed { continue; }
            let node = nodes[i];
            let score = node.depth*0.7 + fauna_distance(node.cell.x+0.5,node.cell.y,node.cell.z+0.5,p);
            if score < priority { priority = score; next = i; }
        }
        if next < 0 { break; }
        nodes[next].closed = true;
        let node = nodes[next];
        let point = node.cell;
        let distance = fauna_distance(point.x+0.5,point.y,point.z+0.5,p);
        if distance < best_dist { best = next; best_dist = distance; }
        let dx = point.x+0.5-p.x;
        let dz = point.z+0.5-p.z;
        if next != 0 && dx*dx+dz*dz <= 2.56 && abs(point.y-p.y) <= 1.5 &&
           fauna_clear_attack(point.x+0.5,point.y,point.z+0.5,p.x,p.y,p.z) {
            best = next;
            break;
        }
        if count >= FAUNA_SEARCH_NODES { continue; }
        for d in 4 {
            let direction = (d+index)&3;
            let x = point.x + (if direction == 0 { 1 } else if direction == 2 { -1 } else { 0 });
            let z = point.z + (if direction == 1 { 1 } else if direction == 3 { -1 } else { 0 });
            if abs(x-start.x) > FAUNA_SEARCH_RADIUS || abs(z-start.z) > FAUNA_SEARCH_RADIUS { continue; }
            let y = fauna_walk_height(point,x,z);
            if y == -1000 { continue; }
            var seen = false;
            for i in count {
                let cell = nodes[i].cell;
                if cell.x == x && cell.y == y && cell.z == z { seen = true; break; }
            }
            if seen { continue; }
            nodes[count] = FaunaNode { cell:FaunaCell { x:x,y:y,z:z },parent:next,depth:node.depth+1,.. };
            count++;
            if count == FAUNA_SEARCH_NODES { break; }
        }
    }
    if best == 0 { return false; }
    m.route_pos = 0;
    m.route_len = min(FAUNA_PATH_LEN,nodes[best].depth);
    while best != 0 {
        let node = nodes[best];
        if node.depth <= FAUNA_PATH_LEN { m.route[node.depth-1] = node.cell; }
        best = node.parent;
    }
    true
}

fn fauna_follow(m: FaunaMob&) -> bool {
    while m.route_pos < m.route_len {
        let point = m.route[m.route_pos];
        let dx = point.x+0.5-m.x;
        let dz = point.z+0.5-m.z;
        let distance = sqrt(dx*dx+dz*dz);
        if distance <= 0.03 {
            m.route_pos++;
            continue;
        }
        let scale = min(1.0,0.16/distance);
        if fauna_step(m,dx*scale,dz*scale) { return true; }
        break;
    }
    m.route_len = 0;
    false
}

fn fauna_chase(m: FaunaMob&, p: FaunaTarget, index: i64, tick: i64) {
    let distance = fauna_distance(m.x,m.y,m.z,p);
    if m.target_slot != p.slot || abs(m.target_x-p.x)+abs(m.target_z-p.z) >= 2.0 {
        m.target_slot = p.slot;
        m.target_x = p.x;
        m.target_z = p.z;
        m.progress_distance = distance;
        m.progress_at = tick;
        m.route_len = 0;
        m.route_retry = 0;
    }
    if distance+0.35 < m.progress_distance {
        m.progress_distance = distance;
        m.progress_at = tick;
    }
    if m.route_len > 0 && fauna_follow(m) { return; }

    let dx = p.x-m.x;
    let dz = p.z-m.z;
    let horizontal = sqrt(dx*dx+dz*dz);
    if horizontal > 0.01 && tick-m.progress_at < 30 {
        let scale = min(1.0,0.13/horizontal);
        if fauna_step(m,dx*scale,dz*scale) { return; }
    }
    if tick < m.route_retry { return; }
    m.route_retry = tick+16;
    if fauna_plan(m,p,index) && fauna_follow(m) { return; }
    if tick-m.progress_at >= 140 {
        m.active = false;
        m.changed = true;
        m.respawn_at = tick+80;
    }
}

fn fauna_wander(index: i64, tick: i64) {
    let m .= fauna_mobs[index];
    if (tick + index * 13) % 80 >= 52 { return; }
    let heading = fauna_seed + index * 17 + tick / 80;
    var dx, dz = fauna_dir(heading);
    if max(abs(m.x), abs(m.z)) > 12.0 {
        dx = if m.x > 0.5 { -1.0 } else { 1.0 };
        dz = if m.z > 0.5 { -1.0 } else { 1.0 };
    }
    if fauna_step(m, dx * 0.035, dz * 0.035) { return; }
    fauna_step(m, -dz * 0.035, dx * 0.035);
}

fn tick_fauna(players: const FaunaTarget[:], tick: i64, day_time: i64) {
    fauna_clock = tick;
    let phase = day_time % 24000;
    let night = phase >= 13500 && phase < 22500;
    for index in FAUNA_LIMIT {
        let m .= fauna_mobs[index];
        m.changed = false;
        m.attack_slot = -1;
        let hostile = index >= FAUNA_PASSIVE_LIMIT;
        if hostile && !night {
            if m.active {
                m.active = false;
                m.changed = true;
                m.respawn_at = tick + 120;
            }
            continue;
        }
        if players.len == 0 { continue; }
        if !m.active {
            if spawn_mobs && tick >= m.respawn_at { fauna_spawn(index, players[index % players.len], tick); }
            continue;
        }

        var best: i64 = -1;
        var closest = if hostile { 28.0 * 28.0 } else { 24.0 * 24.0 };
        for i in players.len {
            let p .= players[i];
            let dx = p.x-m.x;
            let dz = p.z-m.z;
            let distance = dx*dx + dz*dz;
            if distance < closest && abs(p.y-m.y) < 12.0 {
                closest = distance;
                best = i;
            }
        }
        if !hostile {
            if best >= 0 { fauna_wander(index, tick); }
            continue;
        }
        if best < 0 {
            m.active = false;
            m.changed = true;
            m.respawn_at = tick + 100;
            continue;
        }
        let p .= players[best];
        if closest <= 2.56 && abs(p.y-m.y) <= 1.5 &&
           fauna_clear_attack(m.x, m.y, m.z, p.x, p.y, p.z) {
            if tick >= m.next_attack {
                m.attack_slot = p.slot;
                m.next_attack = tick + 34;
            }
            continue;
        }
        fauna_chase(m,p,index,tick);
    }
}

fn hit_fauna(index: i64, x: f64, y: f64, z: f64, damage: f32) -> i64 {
    if index < 0 || index >= FAUNA_LIMIT || !(damage > 0.0 && damage <= 20.0) { return -1; }
    let m .= fauna_mobs[index];
    if !m.active { return -1; }
    let dx = x-m.x;
    let dz = z-m.z;
    if !(dx*dx + dz*dz <= 10.24 && abs(y-m.y) <= 2.5) ||
       !fauna_clear_attack(x, y, z, m.x, m.y, m.z) { return -1; }
    m.health = max(0.0, m.health-damage);
    if m.health > 0.0 { return 0; }
    m.active = false;
    m.changed = true;
    m.attack_slot = -1;
    m.respawn_at = fauna_clock + (if index >= FAUNA_PASSIVE_LIMIT { 200 } else { 360 });
    if m.kind == FAUNA_PIG { return 1120; }
    if m.kind == FAUNA_SHEEP { return 1440; }
    1240
}



let FAUNA_BYTES = FAUNA_LIMIT*37;

// Slot fixes the species. Network IDs and target sessions are always transient.
fn encode_fauna(out: u8[>..]&) {
    for m in fauna_mobs {
        out.push(if m.active { 1 } else { 0 });
        binary::write_f64be(out,m.x);
        binary::write_f64be(out,m.y);
        binary::write_f64be(out,m.z);
        binary::write_f32be(out,m.yaw);
        binary::write_f32be(out,m.health);
        binary::write_u16be(out,max(0,m.respawn_at-fauna_clock) as u16);
        binary::write_u16be(out,max(0,m.next_attack-fauna_clock) as u16);
    }
}

fn decode_fauna(raw: const u8[:]) -> bool {
    if raw.len < FAUNA_BYTES { return false; }
    for k in FAUNA_LIMIT {
        let b = raw[k*37..k*37+37];
        let m .= fauna_mobs[k];
        m.active = b[0] == 1;
        m.generation = 1;
        m.x = read_coord(b[1..9]);
        m.y = read_coord(b[9..17]);
        m.z = read_coord(b[17..25]);
        let yaw,_ = binary::read_f32be(b,25);
        let hp,_ = binary::read_f32be(b,29);
        let wait,_ = binary::read_u16be(b,33);
        let cooldown,_ = binary::read_u16be(b,35);
        if !(b[0] <= 1 && abs(m.x) <= 30000032 && abs(m.z) <= 30000032 &&
             m.y >= -63 && m.y <= 318 && abs(yaw) <= 181 && hp >= 0 && hp <= 14 &&
             (!m.active || hp > 0) && wait <= 360 && cooldown <= 34) { return false; }
        m.yaw = yaw;
        m.health = hp;
        m.respawn_at = wait;
        m.next_attack = cooldown;
        m.target_slot = -1;
        m.route_len = 0;
    }
    true
}
