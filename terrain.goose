import std;

let TERRAIN_SIZE = 16;
let TERRAIN_BOTTOM = -64;
let TERRAIN_TOP = 319;
let TERRAIN_AREA = TERRAIN_SIZE * TERRAIN_SIZE;
let TERRAIN_VOLUME = TERRAIN_AREA * (TERRAIN_TOP - TERRAIN_BOTTOM + 1);
let TERRAIN_CAVE_CELL = 8;
let TERRAIN_CAVE_LEVELS = 49;
let TERRAIN_CAVE_SAMPLES = TERRAIN_CAVE_LEVELS * 9;

// Protocol block-state IDs for Java 26.4 and 26.4.1.
let TERRAIN_AIR: u16 = 0;
let TERRAIN_STONE: u16 = 1;
let TERRAIN_GRASS_BLOCK: u16 = 9;
let TERRAIN_DIRT: u16 = 10;
let TERRAIN_BEDROCK: u16 = 88;
let TERRAIN_WATER: u16 = 89;
let TERRAIN_LAVA: u16 = 105;
let TERRAIN_SAND: u16 = 121;
let TERRAIN_GRAVEL: u16 = 127;
let TERRAIN_IRON: u16 = 134;
let TERRAIN_DEEP_IRON: u16 = 135;
let TERRAIN_COAL: u16 = 136;
let TERRAIN_DEEP_COAL: u16 = 137;
let TERRAIN_LOG: u16 = 140;
let TERRAIN_LEAVES: u16 = 292;
let TERRAIN_SHORT_GRASS: u16 = 2363;
let TERRAIN_POPPY: u16 = 3816;
let TERRAIN_DEEPSLATE: u16 = 35891;

struct TerrainProfile {
    ground: i64,
    biome: u8,
}

struct TerrainLavaPool {
    x: i64,
    y: i64,
    z: i64,
    rx: i64,
    rz: i64,
}

var terrain_seed_lo: i64 = 0;
var terrain_seed_hi: i64 = 0;
var terrain_sea: i64 = 63;
var terrain_caves: bool = true;
var terrain_vegetation: bool = true;
var natural_lava = false;

fn init_terrain(seed: i64, sea: i64, caves: bool, vegetation: bool) {
    terrain_seed_lo = seed & 4294967295;
    terrain_seed_hi = (seed >> 32) & 4294967295;
    terrain_sea = max(TERRAIN_BOTTOM + 8, min(TERRAIN_TOP - 24, sea));
    terrain_caves = caves;
    terrain_vegetation = vegetation;
}

fn terrain_cell(value: i64, size: i64) -> i64 {
    (value - value % size) / size
}

fn terrain_hash(x: i64, y: i64, z: i64, salt: i64) -> i64 {
    var value = ((x * 374761393) ^ (y * 668265263) ^ (z * 1274126177) ^
                 (salt * 69069) ^ terrain_seed_lo) & 4294967295;
    value = ((value ^ (value >> 13)) * 1274126177) & 4294967295;
    value = value ^ terrain_seed_hi;
    value = ((value ^ (value >> 16)) * 1597334677) & 4294967295;
    value ^ (value >> 13)
}

fn terrain_ease(offset: i64, size: i64) -> i64 {
    let t = offset * 1024 / size;
    (t * t * (3072 - 2 * t)) >> 20
}

fn terrain_lerp(a: i64, b: i64, weight: i64) -> i64 {
    a + (b - a) * weight / 1024
}

fn terrain_noise(x: i64, z: i64, size: i64, salt: i64) -> i64 {
    let ix = terrain_cell(x, size);
    let iz = terrain_cell(z, size);
    let tx = terrain_ease(x - ix * size, size);
    let tz = terrain_ease(z - iz * size, size);
    let front = terrain_lerp(terrain_hash(ix, 0, iz, salt) & 1023,
                             terrain_hash(ix + 1, 0, iz, salt) & 1023, tx);
    let back = terrain_lerp(terrain_hash(ix, 0, iz + 1, salt) & 1023,
                            terrain_hash(ix + 1, 0, iz + 1, salt) & 1023, tx);
    terrain_lerp(front, back, tz)
}

fn terrain_profile(x: i64, z: i64) -> TerrainProfile {
    let distance = max(abs(x), abs(z));
    if distance <= 3 { return TerrainProfile { ground: terrain_sea + 3, biome: 0 }; }

    let continent = (3 * terrain_noise(x, z, 576, 11) + terrain_noise(x, z, 192, 13)) / 4;
    let detail = terrain_noise(x, z, 24, 17) - 512;
    let hills = terrain_noise(x, z, 80, 19) - 512;
    let mountain = max(0, terrain_noise(x, z, 208, 23) - 575);
    let ridge = 512 - abs(terrain_noise(x, z, 56, 29) - 512);
    var height = terrain_sea + (continent - 430) / 9 + hills / 44 + detail / 90;
    let mountain_weight = terrain_ease(max(0, min(135, continent - 450)), 135);
    height += terrain_lerp(0, mountain * max(0, ridge) / 1900, mountain_weight);
    let temperature = terrain_noise(x, z, 224, 31);
    let moisture = terrain_noise(x, z, 176, 37);
    var biome: u8 = if moisture >= 530 { 1 } else { 0 };
    if temperature > 580 && moisture < 420 { biome = 5; }
    if height > terrain_sea + 49 { biome = 2; }

    // Carve a valley around the contour of a separate low-frequency field.
    let warp = (terrain_noise(x, z, 144, 43) - 512) / 24;
    let river = abs(terrain_noise(x + warp, z, 192, 41) - 512);
    if river < 112 {
        let bottom = min(height, max(terrain_sea - 3, height - 32));
        height = terrain_lerp(bottom, height, terrain_ease(river, 112));
        if river < 26 && height >= terrain_sea - 5 && height <= terrain_sea + 3 { biome = 3; }
    }
    if height < terrain_sea - 5 && biome != 3 { biome = 4; }

    // Blend the safe spawn platform into the regional height field.
    if distance < 36 {
        height = terrain_lerp(terrain_sea + 3, height, terrain_ease(distance - 3, 33));
        if distance < 12 || (height >= terrain_sea && biome == 4) { biome = 0; }
    }
    height = max(TERRAIN_BOTTOM + 4, min(TERRAIN_TOP - 10, height));
    TerrainProfile { ground: height, biome: biome }
}

fn terrain_height(x: i64, z: i64) -> i64 {
    terrain_profile(x, z).ground
}

fn terrain_cave_grid(cx: i64, cz: i64, a: u16[:], b: u16[:]) {
    for y in TERRAIN_CAVE_LEVELS {
        for z in 3 {
            for x in 3 {
                let i = y * 9 + z * 3 + x;
                let gx = cx * 2 + x;
                let gz = cz * 2 + z;
                a[i] = (terrain_hash(gx, y, gz, 47) & 1023) as u16;
                b[i] = (terrain_hash(gx, y, gz, 53) & 1023) as u16;
            }
        }
    }
}

fn terrain_cave_column(grid: const u16[:], x: i64, z: i64, out: i64[:]) {
    let cell = (z / TERRAIN_CAVE_CELL) * 3 + (x / TERRAIN_CAVE_CELL);
    let tx = terrain_ease(x % TERRAIN_CAVE_CELL, TERRAIN_CAVE_CELL);
    let tz = terrain_ease(z % TERRAIN_CAVE_CELL, TERRAIN_CAVE_CELL);
    for y in TERRAIN_CAVE_LEVELS {
        let i = y * 9 + cell;
        let front = terrain_lerp(grid[i], grid[i+1], tx);
        let back = terrain_lerp(grid[i+3], grid[i+4], tx);
        out[y] = terrain_lerp(front, back, tz);
    }
}

fn terrain_carve(a: const i64[:], b: const i64[:], layer: i64) -> bool {
    let index = layer / TERRAIN_CAVE_CELL;
    let weight = terrain_ease(layer % TERRAIN_CAVE_CELL, TERRAIN_CAVE_CELL);
    let first = terrain_lerp(a[index], a[index+1], weight);
    if first < 138 { return true; }
    if abs(first - 512) >= 37 { return false; }
    abs(terrain_lerp(b[index], b[index+1], weight) - 512) < 69
}

fn terrain_rock(x: i64, y: i64, z: i64) -> u16 {
    let ix = terrain_cell(x, 4);
    let iy = terrain_cell(y, 4);
    let iz = terrain_cell(z, 4);
    let deposit = terrain_hash(ix, iy, iz, 59);
    let chance = deposit & 127;
    if chance < 12 {
        let dx = x - ix * 4 - 1 - ((deposit >> 7) & 1);
        let dy = y - iy * 4 - 1 - ((deposit >> 8) & 1);
        let dz = z - iz * 4 - 1 - ((deposit >> 9) & 1);
        if dx * dx + dy * dy + dz * dz <= 2 {
            if chance < 6 && y < terrain_sea - 14 {
                return if y < -16 { TERRAIN_DEEP_IRON } else { TERRAIN_IRON };
            }
            if chance >= 6 && y > -36 {
                return if y < -16 { TERRAIN_DEEP_COAL } else { TERRAIN_COAL };
            }
        }
    }
    if y < -16 { return TERRAIN_DEEPSLATE; }
    TERRAIN_STONE
}

fn terrain_index(x: i64, y: i64, z: i64) -> i64 {
    (y - TERRAIN_BOTTOM) * TERRAIN_AREA + z * TERRAIN_SIZE + x
}

fn lava_candidate(cx: i64, cz: i64) -> bool {
    if !natural_lava || (cx == 0 && cz == 0) { return false; }
    let tile_x = terrain_cell(cx, 2);
    let tile_z = terrain_cell(cz, 2);
    let hash = terrain_hash(tile_x, 0, tile_z, 73);
    var choice = hash & 3;
    if tile_x == 0 && tile_z == 0 && choice == 0 { choice = 1 + (hash >> 2) % 3; }
    (cx % 2) + 2 * (cz % 2) == choice
}

fn terrain_lava_pool(cx: i64, cz: i64) -> TerrainLavaPool {
    if !lava_candidate(cx, cz) { return TerrainLavaPool { .. }; }
    let hash = terrain_hash(cx, 0, cz, 79);
    let x = 5 + (hash & 7) % 6;
    let z = 5 + ((hash >> 3) & 7) % 6;
    let rx = 2 + ((hash >> 6) & 3) % 3;
    let rz = 2 + ((hash >> 8) & 3) % 3;
    let world_x = cx * TERRAIN_SIZE + x;
    let world_z = cz * TERRAIN_SIZE + z;
    if abs(world_x) <= rx + 4 && abs(world_z) <= rz + 4 { return TerrainLavaPool { .. }; }

    var y = -52 + ((hash >> 10) & 15) % 13;
    // The profile stays at least sea level minus 63. Only shallow worlds need a local cover check.
    if terrain_sea < 32 {
        for dz in 2 * rz + 3 {
            for dx in 2 * rx + 3 {
                y = min(y, terrain_height(world_x + dx - rx - 1, world_z + dz - rz - 1) - 6);
            }
        }
    }
    if y < -57 { return TerrainLavaPool { .. }; }
    TerrainLavaPool { x: x, y: y, z: z, rx: rx, rz: rz }
}

fn terrain_lava_inside(pool: TerrainLavaPool, x: i64, z: i64) -> bool {
    if pool.rx == 0 { return false; }
    let dx = x - pool.x;
    let dz = z - pool.z;
    let rx = pool.rx * pool.rx;
    let rz = pool.rz * pool.rz;
    dx * dx * rz + dz * dz * rx <= rx * rz
}

fn terrain_add_lava(cx: i64, cz: i64, blocks: u16[:]) {
    let pool = terrain_lava_pool(cx, cz);
    if pool.rx == 0 { return; }
    for dz in 2 * pool.rz + 3 {
        for dx in 2 * pool.rx + 3 {
            let x = pool.x + dx - pool.rx - 1;
            let z = pool.z + dz - pool.rz - 1;
            if terrain_lava_inside(pool, x, z) {
                blocks[terrain_index(x, pool.y - 2, z)] = TERRAIN_DEEPSLATE;
                blocks[terrain_index(x, pool.y - 1, z)] = TERRAIN_LAVA;
                blocks[terrain_index(x, pool.y, z)] = TERRAIN_LAVA;
                blocks[terrain_index(x, pool.y + 1, z)] = TERRAIN_AIR;
                blocks[terrain_index(x, pool.y + 2, z)] = TERRAIN_AIR;
            } else if terrain_lava_inside(pool, x - 1, z) || terrain_lava_inside(pool, x + 1, z) ||
                      terrain_lava_inside(pool, x, z - 1) || terrain_lava_inside(pool, x, z + 1) {
                blocks[terrain_index(x, pool.y - 1, z)] = TERRAIN_DEEPSLATE;
                blocks[terrain_index(x, pool.y, z)] = TERRAIN_DEEPSLATE;
            }
        }
    }
}

fn terrain_tree_block(blocks: u16[:], x: i64, y: i64, z: i64, state: u16) {
    if x < 0 || x >= TERRAIN_SIZE || z < 0 || z >= TERRAIN_SIZE || y > TERRAIN_TOP { return; }
    let i = terrain_index(x, y, z);
    if blocks[i] == TERRAIN_AIR || (state == TERRAIN_LOG &&
        (blocks[i] == TERRAIN_LEAVES || blocks[i] == TERRAIN_SHORT_GRASS || blocks[i] == TERRAIN_POPPY)) {
        blocks[i] = state;
    }
}

fn terrain_trees(cx: i64, cz: i64, blocks: u16[:]) {
    let x0 = cx * TERRAIN_SIZE;
    let z0 = cz * TERRAIN_SIZE;
    let min_x = terrain_cell(x0 - 2, 8);
    let min_z = terrain_cell(z0 - 2, 8);
    let max_x = terrain_cell(x0 + TERRAIN_SIZE + 1, 8);
    let max_z = terrain_cell(z0 + TERRAIN_SIZE + 1, 8);
    for iz in max_z - min_z + 1 {
        for ix in max_x - min_x + 1 {
            let gx = min_x + ix;
            let gz = min_z + iz;
            let candidate = terrain_hash(gx, 0, gz, 61);
            // Reserve one nearby tree for the first tools, including on small islands.
            let starter = gx == 0 && gz == 0;
            if !starter && (candidate & 255) >= 156 { continue; }
            let x = if starter { 6 } else { gx * 8 + ((candidate >> 8) & 7) };
            let z = if starter { 6 } else { gz * 8 + ((candidate >> 11) & 7) };
            if !starter && max(abs(x), abs(z)) <= 8 { continue; }
            let area = terrain_profile(x, z);
            if !starter && area.ground <= terrain_sea + 1 { continue; }
            if !starter && area.biome != 1 && (area.biome != 0 || (candidate & 255) >= 22) { continue; }

            let height = 4 + ((candidate >> 14) & 1);
            let top = area.ground + height;
            for dy in height {
                terrain_tree_block(blocks, x - x0, area.ground + dy + 1, z - z0, TERRAIN_LOG);
            }
            for dy in 4 {
                let radius = if dy < 2 { 2 } else { 1 };
                for dz in 2 * radius + 1 {
                    for dx in 2 * radius + 1 {
                        if dy < 2 && abs(dx - radius) == radius && abs(dz - radius) == radius { continue; }
                        terrain_tree_block(blocks, x - x0 + dx - radius, top + dy - 2,
                                           z - z0 + dz - radius, TERRAIN_LEAVES);
                    }
                }
            }
        }
    }
}

fn terrain_chunk(cx: i64, cz: i64, blocks: u16[:], biomes: u8[:]) {
    if blocks.len != TERRAIN_VOLUME || biomes.len != TERRAIN_AREA { return; }
    for i in blocks.len { blocks[i] = TERRAIN_AIR; }
    var cave_a: u16[TERRAIN_CAVE_SAMPLES] = [0; TERRAIN_CAVE_SAMPLES];
    var cave_b: u16[TERRAIN_CAVE_SAMPLES] = [0; TERRAIN_CAVE_SAMPLES];
    if terrain_caves { terrain_cave_grid(cx, cz, cave_a, cave_b); }
    for z in TERRAIN_SIZE {
        for x in TERRAIN_SIZE {
            let wx = cx * TERRAIN_SIZE + x;
            let wz = cz * TERRAIN_SIZE + z;
            let area = terrain_profile(wx, wz);
            let ground = area.ground;
            biomes[z * TERRAIN_SIZE + x] = area.biome;
            let sandy = area.biome == 5 || area.biome == 4;
            let rocky = area.biome == 2 && ground > terrain_sea + 65;
            let gravel = area.biome == 3 && ground <= terrain_sea;
            let top = if sandy { TERRAIN_SAND }
                      else if gravel { TERRAIN_GRAVEL }
                      else if rocky { TERRAIN_STONE }
                      else { TERRAIN_GRASS_BLOCK };
            let under = if sandy { TERRAIN_SAND }
                        else if gravel { TERRAIN_GRAVEL }
                        else if rocky { TERRAIN_STONE }
                        else { TERRAIN_DIRT };
            let cave_here = terrain_caves && max(abs(wx), abs(wz)) > 4;
            var a: i64[TERRAIN_CAVE_LEVELS] = [0; TERRAIN_CAVE_LEVELS];
            var b: i64[TERRAIN_CAVE_LEVELS] = [0; TERRAIN_CAVE_LEVELS];
            if cave_here {
                terrain_cave_column(cave_a, x, z, a);
                terrain_cave_column(cave_b, x, z, b);
            }

            for layer in max(ground, terrain_sea) - TERRAIN_BOTTOM + 1 {
                let y = layer + TERRAIN_BOTTOM;
                let block_id = if y > ground { TERRAIN_WATER }
                    else if y == ground { top }
                    else if y >= ground - 3 { under }
                    else if layer == 0 || (layer <= 2 && (terrain_hash(wx, y, wz, 67) & 3) < 3 - layer) { TERRAIN_BEDROCK }
                    else if cave_here && layer > 4 && y < ground - 6 && terrain_carve(a, b, layer) { TERRAIN_AIR }
                    else { terrain_rock(wx, y, wz) };
                blocks[terrain_index(x, y, z)] = block_id;
            }
            if terrain_vegetation && top == TERRAIN_GRASS_BLOCK && ground >= terrain_sea &&
               max(abs(wx), abs(wz)) > 4 {
                let plant = terrain_hash(wx, 0, wz, 71) & 255;
                let i = terrain_index(x, ground + 1, z);
                if plant < 5 { blocks[i] = TERRAIN_POPPY; }
                else if plant < 53 { blocks[i] = TERRAIN_SHORT_GRASS; }
            }
        }
    }
    if natural_lava { terrain_add_lava(cx, cz, blocks); }
    if terrain_vegetation { terrain_trees(cx, cz, blocks); }
}
