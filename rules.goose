import std;
import binary;

var fall_damage = true;
var regenerate = true;
var spawn_mobs = true;
var weather_cycle = false;
var weather_ticks: i64 = 0;
var clock_override = false;

fn broadcast_weather() {
    for i in peers.len { if peers[i].state == PLAY { send_weather(i); } }
}

fn schedule_weather() {
    if !weather_cycle { weather_ticks = 0; return; }
    let extra = terrain_hash(world_time,ticks,rain_level,31)&2047;
    weather_ticks = (if rain_level == 0 { 6000 } else { 2400 })+extra;
}

fn tick_weather() {
    if weather_ticks == 0 { return; }
    weather_ticks--;
    if weather_ticks > 0 { return; }
    rain_level = if rain_level != 0 || !weather_cycle { 0 }
                 else if (terrain_hash(world_time,ticks,0,57)&3) == 0 { 2 } else { 1 };
    schedule_weather();
    environment_changed = true;
    broadcast_weather();
}

fn set_weather(args: const u8[:]) -> bool {
    let kind, seconds, timed = split_once(args,' ');
    let value = if timed { kind } else { args };
    if value != "clear" && value != "rain" && value != "storm" { return false; }
    var duration: i64 = 0;
    if timed {
        let n,ok = parse_int(seconds);
        if !ok || n <= 0 || n > 86400 { return false; }
        duration = n*20;
    }
    rain_level = if value == "storm" { 2 } else if value == "rain" { 1 } else { 0 };
    environment_changed = true;
    if timed { weather_ticks = duration; } else { schedule_weather(); }
    broadcast_weather();
    true
}

fn change_rule(args: const u8[:]) -> bool {
    let name,value,ok = split_once(args,' ');
    if !ok || (value != "true" && value != "false") { return false; }
    let enabled = value == "true";
    if name == "doDaylightCycle" {
        daylight = enabled;
        clock_override = true;
        for i in peers.len { if peers[i].state == PLAY { send_time(i); } }
    } else if name == "fallDamage" { fall_damage = enabled; }
    else if name == "naturalRegeneration" { regenerate = enabled; }
    else if name == "doMobSpawning" { spawn_mobs = enabled; }
    else if name == "doWeatherCycle" { weather_cycle = enabled; schedule_weather(); }
    else { return false; }
    save_requested = true;
    true
}

fn encode_rules(out: u8[>..]&) {
    var flags: u8 = 0;
    if daylight { flags |= 1; }
    if fall_damage { flags |= 2; }
    if regenerate { flags |= 4; }
    if spawn_mobs { flags |= 8; }
    if weather_cycle { flags |= 16; }
    if clock_override { flags |= 32; }
    out.push(flags);
    binary::write_u32be(out,weather_ticks as u32);
}

fn decode_rules(bytes: const u8[:]) -> bool {
    if bytes.len < 5 || bytes[0] >= 64 { return false; }
    let duration,ok = binary::read_u32be(bytes,1);
    if !ok || duration > 1728000 { return false; }
    let flags = bytes[0];
    clock_override = (flags&32) != 0;
    if clock_override { daylight = (flags&1) != 0; }
    fall_damage = (flags&2) != 0;
    regenerate = (flags&4) != 0;
    spawn_mobs = (flags&8) != 0;
    weather_cycle = (flags&16) != 0;
    weather_ticks = duration;
    true
}
