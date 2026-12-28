import std;
import binary;
import .terrain;

let VOLUME = 98304;
let CACHE_SIZE = 12;
var base_blocks: u16[>..] = [];
var climates: u8[>..] = [];
var chunk_x: i64[CACHE_SIZE] = [0; CACHE_SIZE];
var chunk_z: i64[CACHE_SIZE] = [0; CACHE_SIZE];
var recent: i64[CACHE_SIZE] = [0; CACHE_SIZE];
var serial: i64 = 0;
var biome_ids: u16[6] = [0; 6];

// Only immutable generated blocks are cached. Edits are overlaid on a scratch copy.
fn cache_column(cx: i64, cz: i64) -> i64 {
    serial++;
    var victim: i64 = 0;
    for i in CACHE_SIZE {
        if recent[i] > 0 && chunk_x[i] == cx && chunk_z[i] == cz {
            recent[i] = serial;
            return i;
        }
        if recent[i] < recent[victim] { victim = i; }
    }
    let end = victim + 1;
    if end * VOLUME > base_blocks.len {
        base_blocks.resize(end*VOLUME, 0);
        climates.resize(end*256, 0);
    }
    chunk_x[victim] = cx;
    chunk_z[victim] = cz;
    recent[victim] = serial;
    terrain_chunk(cx, cz, base_blocks[victim*VOLUME..end*VOLUME], climates[victim*256..end*256]);
    victim
}

fn generated_block(x: i64, y: i64, z: i64) -> u16 {
    if y < -64 || y >= 320 { return 0; }
    let index = cache_column((x-(x&15))/16, (z-(z&15))/16);
    base_blocks[index*VOLUME + (y+64)*256 + (z&15)*16 + (x&15)]
}

fn put_id(out: u8[>..]&, value: i64) {
    var n = value;
    while n >= 128 {
        out.push(((n&127)|128) as u8);
        n = n >> 7;
    }
    out.push(n as u8);
}

// Protocol 778/779 packs entries low bits first, with no cross-word straddling.
fn packed_words(out: u8[>..]&, values: const u16[:], bits: i64) {
    let per = 64 / bits;
    var word: u64 = 0;
    for i in values.len {
        word |= (values[i] as u64) << ((i % per)*bits);
        if (i+1) % per == 0 || i+1 == values.len {
            binary::write_u64be(out, word);
            word = 0;
        }
    }
}

fn palette(out: u8[>..]&, values: const u16[:], minimum: i64) {
    var keys: u16[..64] = [];
    var indices: u16[4096] = [0; 4096];
    for i in values.len {
        var k: i64 = 0;
        while k < keys.len && keys[k] != values[i] { k++; }
        if k == keys.len { keys.push(values[i]); }
        indices[i] = k as u16;
    }
    if keys.len == 1 {
        out.push(0);
        put_id(out, keys[0]);
        return;
    }
    var bits = minimum;
    while (1 << bits) < keys.len { bits++; }
    out.push(bits as u8);
    put_id(out, keys.len);
    for key in keys { put_id(out, key); }
    packed_words(out, indices[..values.len], bits);
}

fn write_mask(out: u8[>..]&, mask: i64) {
    var n = mask;
    var size: u8 = 0;
    while n > 0 { size++; n = n >> 8; }
    out.push(size);
    for i in size { out.push(((mask >> (i*8)) & 255) as u8); }
}

let LIGHT_RANGE = 14;
let LIGHT_WIDTH = 16 + 2*LIGHT_RANGE;
let LIGHT_PLANE = LIGHT_WIDTH*LIGHT_WIDTH;

struct LightSource { x: i64, y: i64, z: i64, level: u8 }

fn emitted_light(state: u16) -> u8 {
    if lava_state(state) { return 15; }
    if state == 6883 { return 13; }
    if state >= 4926 && state <= 4930 { return 14; }
    0
}

fn light_passes(state: u16) -> bool {
    state == 0 || farm_crop(state) || state == 661 || state == TERRAIN_LEAVES ||
    state == TERRAIN_SHORT_GRASS || state == TERRAIN_POPPY ||
    fluid_state(state) || (state >= 4926 && state <= 4930)
}

fn source_in_light_area(x: i64, z: i64, left: i64, front: i64) -> bool {
    x >= left && x < left+LIGHT_WIDTH && z >= front && z < front+LIGHT_WIDTH
}

fn find_light_sources(left: i64, front: i64, sources: LightSource[>..]&) {
    if natural_lava {
        for cx in chunk_axis(left)..chunk_axis(left+LIGHT_WIDTH-1)+1 {
            for cz in chunk_axis(front)..chunk_axis(front+LIGHT_WIDTH-1)+1 {
                let pool = terrain_lava_pool(cx,cz);
                if pool.rx == 0 { continue; }
                for lx in pool.x-pool.rx..pool.x+pool.rx+1 {
                    for lz in pool.z-pool.rz..pool.z+pool.rz+1 {
                        let x = cx*16+lx;
                        let z = cz*16+lz;
                        if !source_in_light_area(x,z,left,front) || !terrain_lava_inside(pool,lx,lz) { continue; }
                        for y in pool.y-1..pool.y+1 {
                            if block_at(x,y,z) == TERRAIN_LAVA { sources.push(LightSource { x:x,y:y,z:z,level:15 }); }
                        }
                    }
                }
            }
        }
    }
    for station in stations {
        if station.kind == KILN && station.heat.burn_left > 0 && source_in_light_area(station.x,station.z,left,front) {
            sources.push(LightSource { x:station.x,y:station.y,z:station.z,level:13 });
        }
    }
    for i in edits.len/9 {
        let edit = i*9;
        let level = emitted_light(edit_state(edits[edit+8]));
        if level == 0 { continue; }
        let x,y,z = unpack_position(edits[edit..edit+8]);
        if y >= -64 && y < 320 && source_in_light_area(x,z,left,front) {
            sources.push(LightSource { x: x, y: y, z: z, level: level });
        }
    }
}

// One wavefront covers the column and a margin at least as wide as the light's reach.
// Stronger sources enter first. Every edge loses one level and opaque blocks stop the wave.
fn column_block_light(cx: i64, cz: i64, blocks: const u16[:], layers: u8[>..]&) -> i64 {
    let left = cx*16-LIGHT_RANGE;
    let front = cz*16-LIGHT_RANGE;
    var sources: LightSource[>..] = [];
    find_light_sources(left,front,sources);
    if sources.len == 0 { return 0; }

    var bottom = 336;
    var top = -80;
    for source in sources {
        bottom = min(bottom,source.y-LIGHT_RANGE);
        top = max(top,source.y+LIGHT_RANGE+1);
    }
    let height = top-bottom;
    var field: u8[>..] = [];
    field.resize(height*LIGHT_PLANE,0);
    var queue: u32[>..] = [];
    for step in 3 {
        let strength = 15-step;
        for source in sources {
            if source.level != strength { continue; }
            let index = (source.y-bottom)*LIGHT_PLANE+(source.z-front)*LIGHT_WIDTH+source.x-left;
            if field[index] >= strength { continue; }
            field[index] = source.level;
            queue.push(index as u32);
        }
    }

    let dx = [1,-1,0,0,0,0];
    let dz = [0,0,1,-1,0,0];
    let dy = [0,0,0,0,1,-1];
    var head: i64 = 0;
    while head < queue.len {
        let current = queue[head] as i64;
        head++;
        let next_level = field[current]-1;
        if next_level == 0 { continue; }
        let x = current%LIGHT_WIDTH;
        let z = (current%LIGHT_PLANE)/LIGHT_WIDTH;
        let y = current/LIGHT_PLANE;
        for direction in 6 {
            let nx = x+dx[direction];
            let nz = z+dz[direction];
            let ny = y+dy[direction];
            if nx < 0 || nx >= LIGHT_WIDTH || nz < 0 || nz >= LIGHT_WIDTH || ny < 0 || ny >= height { continue; }
            let index = ny*LIGHT_PLANE+nz*LIGHT_WIDTH+nx;
            if field[index] >= next_level { continue; }
            let world_y = ny+bottom;
            let local_x = nx-LIGHT_RANGE;
            let local_z = nz-LIGHT_RANGE;
            let state = if blocks.len > 0 && local_x >= 0 && local_x < 16 &&
                            local_z >= 0 && local_z < 16 && world_y >= -64 && world_y < 320 {
                blocks[(world_y+64)*256+local_z*16+local_x]
            } else {
                block_at(nx+left,world_y,nz+front)
            };
            if !light_passes(state) { continue; }
            field[index] = next_level;
            queue.push(index as u32);
        }
    }

    var mask: i64 = 0;
    for section in 26 {
        let base_y = section*16-80-bottom;
        if base_y+16 <= 0 || base_y >= height { continue; }
        var bytes: u8[2048] = [0; 2048];
        var present = false;
        for sy in 16 {
            let y = base_y+sy;
            if y < 0 || y >= height { continue; }
            for z in 16 {
                let start = y*LIGHT_PLANE+(z+LIGHT_RANGE)*LIGHT_WIDTH+LIGHT_RANGE;
                for pair in 8 {
                    let n = field[start+pair*2] | (field[start+pair*2+1] << 4);
                    bytes[sy*128+z*8+pair] = n;
                    if n != 0 { present = true; }
                }
            }
        }
        if !present { continue; }
        mask |= 1 << section;
        put_id(layers,bytes.len);
        layers.append(bytes);
    }
    mask
}

fn light_count(mask: i64) -> i64 {
    var count: i64 = 0;
    for i in 26 { count += (mask >> i) & 1; }
    count
}

fn encode_block_light_update(cx: i64, cz: i64, out: u8[>..]&) {
    var layers: u8[>..] = [];
    let block_mask = column_block_light(cx,cz,[],layers);
    let all = (1 << 26) - 1;
    put_id(out,cx & 4294967295);
    put_id(out,cz & 4294967295);
    write_mask(out,0); // No changes to skylight.
    write_mask(out,block_mask);
    write_mask(out,0);
    write_mask(out,all ^ block_mask);
    put_id(out,0);
    put_id(out,light_count(block_mask));
    out.append(layers);
}

// The direct sky beam is implicit above each column's highest opaque voxel.
// Seed only its boundary with shadow, then flood through shadow with one loss per edge.
let SKY_HEIGHT = 384;
let SKY_OPAQUE: u8 = 255;

fn sky_cell(x: i64,z: i64,left: i64,front: i64) -> i64 {
    (z-front)*LIGHT_WIDTH+x-left
}

fn sky_obstacles(left: i64, front: i64, field: u8[:]) {
    for cz in chunk_axis(front)..chunk_axis(front+LIGHT_WIDTH-1)+1 {
        let z0 = max(front,cz*16);
        let z1 = min(front+LIGHT_WIDTH,cz*16+16);
        for cx in chunk_axis(left)..chunk_axis(left+LIGHT_WIDTH-1)+1 {
            let x0 = max(left,cx*16);
            let x1 = min(left+LIGHT_WIDTH,cx*16+16);
            let column = cache_column(cx,cz)*VOLUME;
            for y in SKY_HEIGHT {
                for z in z0..z1 {
                    let start = column+y*256+(z&15)*16;
                    for x in x0..x1 {
                        if !light_passes(base_blocks[start+(x&15)]) {
                            field[sky_cell(x,z,left,front)*SKY_HEIGHT+y] = SKY_OPAQUE;
                        }
                    }
                }
            }
        }
    }

    if survival_mode {
        for i in 2 {
            let station .= stations[i];
            if source_in_light_area(station.x,station.z,left,front) {
                field[sky_cell(station.x,station.z,left,front)*SKY_HEIGHT+station.y+64] = SKY_OPAQUE;
            }
        }
    }
    for i in edits.len/9 {
        let offset = i*9;
        let x,y,z = unpack_position(edits[offset..offset+8]);
        if y >= -64 && y < 320 && source_in_light_area(x,z,left,front) {
            field[sky_cell(x,z,left,front)*SKY_HEIGHT+y+64] =
                if light_passes(edit_state(edits[offset+8])) { 0 } else { SKY_OPAQUE };
        }
    }
}

fn spread_sky(field: u8[:], beam: const i64[:]) {
    let dx = [1,-1,0,0,0,0];
    let dz = [0,0,1,-1,0,0];
    let dy = [0,0,0,0,1,-1];
    var queue: u32[>..] = [];
    for z in LIGHT_WIDTH {
        for x in LIGHT_WIDTH {
            let cell = z*LIGHT_WIDTH+x;
            var start = beam[cell];
            for d in 4 {
                let nx = x+dx[d];
                let nz = z+dz[d];
                if nx >= 0 && nx < LIGHT_WIDTH && nz >= 0 && nz < LIGHT_WIDTH {
                    start = min(start,beam[nz*LIGHT_WIDTH+nx]);
                }
            }
            for y in start..beam[cell] {
                let index = cell*SKY_HEIGHT+y;
                if field[index] == SKY_OPAQUE { continue; }
                field[index] = 14;
                queue.push(index as u32);
            }
        }
    }

    var head: i64 = 0;
    while head < queue.len {
        let index = queue[head] as i64;
        head++;
        let level = field[index]-1;
        if level == 0 { break; }
        let x = (index/SKY_HEIGHT)%LIGHT_WIDTH;
        let z = index/(SKY_HEIGHT*LIGHT_WIDTH);
        let y = index%SKY_HEIGHT;
        for d in 6 {
            let nx = x+dx[d];
            let nz = z+dz[d];
            let ny = y+dy[d];
            if nx < 0 || nx >= LIGHT_WIDTH || nz < 0 || nz >= LIGHT_WIDTH || ny < 0 { continue; }
            let cell = nz*LIGHT_WIDTH+nx;
            if ny >= beam[cell] { continue; }
            let neighbor = cell*SKY_HEIGHT+ny;
            if field[neighbor] != 0 { continue; }
            field[neighbor] = level;
            queue.push(neighbor as u32);
        }
    }
}

fn sky_level(field: const u8[:], beam: const i64[:], cell: i64, y: i64) -> u8 {
    if y >= beam[cell] { return 15; }
    if y < 0 { return 0; }
    let level = field[cell*SKY_HEIGHT+y];
    if level == SKY_OPAQUE { 0 } else { level }
}

fn column_sky_light(cx: i64, cz: i64, layers: u8[>..]&) -> i64 {
    var field: u8[>..] = [];
    field.resize(SKY_HEIGHT*LIGHT_PLANE,0);
    sky_obstacles(cx*16-LIGHT_RANGE,cz*16-LIGHT_RANGE,field);
    var beam: i64[LIGHT_PLANE] = [0;LIGHT_PLANE];
    for cell in LIGHT_PLANE {
        for depth in SKY_HEIGHT {
            let y = SKY_HEIGHT-1-depth;
            if field[cell*SKY_HEIGHT+y] == SKY_OPAQUE { beam[cell] = y+1; break; }
        }
    }
    spread_sky(field,beam);
    var mask: i64 = 0;
    for section in 1..26 {
        var bytes: u8[2048] = [0;2048];
        var present = false;
        for sy in 16 {
            let y = (section-1)*16+sy;
            for z in 16 {
                let start = (z+LIGHT_RANGE)*LIGHT_WIDTH+LIGHT_RANGE;
                for pair in 8 {
                    let cell = start+pair*2;
                    let n = sky_level(field,beam,cell,y) | (sky_level(field,beam,cell+1,y) << 4);
                    bytes[sy*128+z*8+pair] = n;
                    if n != 0 { present = true; }
                }
            }
        }
        if !present { continue; }
        mask |= 1 << section;
        put_id(layers,bytes.len);
        layers.append(bytes);
    }
    mask
}

fn encode_sky_light_update(cx: i64, cz: i64, out: u8[>..]&) {
    var sky_layers: u8[>..] = [];
    let sky_mask = column_sky_light(cx,cz,sky_layers);
    let all = (1 << 26)-1;
    put_id(out,cx & 4294967295);
    put_id(out,cz & 4294967295);
    write_mask(out,sky_mask);
    write_mask(out,0);
    write_mask(out,all ^ sky_mask);
    write_mask(out,0);
    put_id(out,light_count(sky_mask));
    out.append(sky_layers);
    put_id(out,0);
}

fn encode_chunk_light(cx: i64, cz: i64, blocks: const u16[:], out: u8[>..]&) {
    var sky_layers: u8[>..] = [];
    var block_layers: u8[>..] = [];
    let sky_mask = column_sky_light(cx,cz,sky_layers);
    let block_mask = column_block_light(cx,cz,blocks,block_layers);
    let all = (1 << 26)-1;
    write_mask(out,sky_mask);
    write_mask(out,block_mask);
    write_mask(out,all ^ sky_mask);
    write_mask(out,all ^ block_mask);
    put_id(out,light_count(sky_mask));
    out.append(sky_layers);
    put_id(out,light_count(block_mask));
    out.append(block_layers);
}

fn encode_chunk(index: i64, blocks: const u16[:], out: u8[>..]&) {
    var surface: u16[256] = [0; 256];
    var motion: u16[256] = [0; 256];
    var biomes: u16[4096] = [0; 4096];
    for i in 256 {
        for d in 384 {
            let id = blocks[(383-d)*256+i];
            if id == 0 { continue; }
            if surface[i] == 0 { surface[i] = (384-d) as u16; }
            if farm_crop(id) || id == TERRAIN_SHORT_GRASS || id == TERRAIN_POPPY { continue; }
            if motion[i] == 0 { motion[i] = (384-d) as u16; }
            if motion[i] != 0 { break; }
        }
    }
    for i in 4096 {
        let cell = i%256;
        biomes[i] = biome_ids[climates[index*256+cell]];
    }
    var biome_data: u8[>..] = [];
    palette(biome_data,biomes,1);
    var sections: u8[>..] = [];
    for sy in 24 {
        let section = blocks[sy*4096..sy*4096+4096];
        var solid: u16 = 0;
        var fluids: u16 = 0;
        for id in section {
            if id != 0 { solid++; }
            if fluid_state(id) { fluids++; }
        }
        binary::write_u16be(sections, solid);
        binary::write_u16be(sections, fluids);
        palette(sections, section, 4);
        sections.append(biome_data);
    }
    out.append([2,1,37]);
    packed_words(out,surface,9);
    out.append([4,37]);
    packed_words(out,motion,9);
    put_id(out, sections.len);
    out.append(sections);
    out.push(0);
    encode_chunk_light(chunk_x[index],chunk_z[index],blocks,out);
}
