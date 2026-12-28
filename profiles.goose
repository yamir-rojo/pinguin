import std;
import binary;
import .survival;

let PROFILE_SIZE = 77;
let PROFILE_LIMIT = 14122;
let XP_LIMIT = 1000000;

struct Profile {
    uuid: u8[16],
    x: f64, y: f64, z: f64,
    yaw: f32, pitch: f32,
    life: Vitals,
    xp: i64,
}

var profiles: Profile[>..] = [];

fn profile_index(uuid: const u8[:]) -> i64 {
    for i in profiles.len { if profiles[i].uuid == uuid { return i; } }
    -1
}

fn encode_profiles(out: u8[>..]&) {
    binary::write_u32be(out,profiles.len as u32);
    for p in profiles {
        out.append(p.uuid);
        binary::write_f64be(out,p.x);
        binary::write_f64be(out,p.y);
        binary::write_f64be(out,p.z);
        binary::write_f32be(out,p.yaw);
        binary::write_f32be(out,p.pitch);
        binary::write_f32be(out,p.life.health);
        out.push(p.life.food as u8);
        binary::write_f32be(out,p.life.saturation);
        binary::write_u16be(out,p.life.air as u16);
        binary::write_f32be(out,p.life.exhaustion);
        binary::write_f64be(out,p.life.fall_distance);
        out.push(p.life.food_ticks as u8);
        out.push(p.life.drowning_ticks as u8);
        binary::write_u32be(out,p.xp as u32);
    }
}

fn decode_profiles(raw: const u8[:]) -> i64 {
    let n,ok = binary::read_u32be(raw,0);
    if !ok || n > PROFILE_LIMIT || raw.len < 4+n*PROFILE_SIZE { return -1; }
    for i in n {
        let start = 4+i*PROFILE_SIZE;
        let bytes = raw[start..start+PROFILE_SIZE];
        var p = Profile { .. };
        for k in 16 { p.uuid[k] = bytes[k]; }
        p.x = read_coord(bytes[16..24]);
        p.y = read_coord(bytes[24..32]);
        p.z = read_coord(bytes[32..40]);
        let yaw,_ = binary::read_f32be(bytes,40);
        let pitch,_ = binary::read_f32be(bytes,44);
        let hp,_ = binary::read_f32be(bytes,48);
        let saturation,_ = binary::read_f32be(bytes,53);
        let air,_ = binary::read_u16be(bytes,57);
        let exhaustion,_ = binary::read_f32be(bytes,59);
        let xp,_ = binary::read_u32be(bytes,73);
        p.yaw = yaw;
        p.pitch = pitch;
        p.xp = xp;
        p.life = Vitals { health:hp, food:bytes[52], saturation:saturation, air:air,
            exhaustion:exhaustion, fall_distance:read_coord(bytes[63..71]), food_ticks:bytes[71], drowning_ticks:bytes[72], fire_ticks:0 };
        if !(p.x >= -30000000 && p.x <= 30000000 && p.z >= -30000000 && p.z <= 30000000 &&
             p.y >= -4096 && p.y <= 4096 && yaw >= -1.0e9 && yaw <= 1.0e9 && pitch >= -90 && pitch <= 90 &&
             hp >= 0 && hp <= MAX_HEALTH && p.life.food <= MAX_FOOD && saturation >= 0 && saturation <= 20 &&
             air <= MAX_AIR && exhaustion >= 0 && exhaustion <= 40 && p.life.fall_distance >= 0 &&
             p.life.fall_distance <= 4096 && bytes[71] < 80 && bytes[72] < 20 && xp <= XP_LIMIT) { return -1; }
        if profile_index(p.uuid) >= 0 { return -1; }
        profiles.push(p);
    }
    4+n*PROFILE_SIZE
}
