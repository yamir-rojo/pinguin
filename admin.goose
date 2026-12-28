import std;
import os;

extern fn console_line(output: u8[:]) -> i32;
extern fn resident_bytes() -> i64;

let VERSION = "0.1.0-dev";
var server_port: i32 = 25565;
var edit_limit: i64 = 65536;
var procedural = false;
var world_seed: i64 = 123456789;
var sea_level: i64 = 63;
var caves_enabled = true;
var trees_enabled = true;
var survival_mode = false;
var world_time: i64 = 1000;
var daylight = true;
var operator_request: u8[..256] = [];
var motd: u8[>..] = [];
var stopping = false;
var save_requested = false;
let MAX_PLAYERS = 128;
let SLOTS = MAX_PLAYERS + 8;
var fauna_count: i64 = 0;
var drop_count: i64 = 0;
var online: i64 = 0;
var names: u8[..16][SLOTS] = [[]; SLOTS];
var rx: i64 = 0;
var tx: i64 = 0;
var queued: i64 = 0;
var started_ms: i64 = 0;
var sessions: i64 = 0;
var received_packets: i64 = 0;
var sent_packets: i64 = 0;
var column_ns: i64 = 0;
var sent_chunks: i64 = 0;

fn read_settings() -> bool {
    let path = "config/server.conf";
    var raw: u8[>..] = [];
    if file_exists(path) {
        let length = read_file(path, 0, 8193, raw);
        if length < 0 || length > 8192 { return false; }
    }
    var seen_port = false;
    var seen_limit = false;
    var keys: u8[>..] = [10];
    for source in split(raw, '\n') {
        let line = trim(source);
        if line.len == 0 || line[0] == '#' { continue; }
        let key, value, found = split_once(line, '=');
        if !found || value.len == 0 { return false; }
        let token = str("\n", key, "\n");
        if find(keys, token) >= 0 { return false; }
        keys.append(key);
        keys.push(10);
        if key == "generator" {
            if value != "flat" && value != "procedural" && value != "volcanic" { return false; }
            natural_lava = value == "volcanic";
            procedural = value != "flat";
        } else if key == "gamemode" {
            if value != "creative" && value != "survival" { return false; }
            survival_mode = value == "survival";
        } else if key == "seed" || key == "sea_level" {
            let number, ok = parse_int(value);
            if !ok { return false; }
            if key == "seed" { world_seed = number; }
            else {
                if number < 32 || number > 112 { return false; }
                sea_level = number;
            }
        } else if key == "generate_caves" || key == "generate_vegetation" || key == "daylight_cycle" {
            if value != "true" && value != "false" { return false; }
            if key == "generate_caves" { caves_enabled = value == "true"; }
            if key == "generate_vegetation" { trees_enabled = value == "true"; }
            if key == "daylight_cycle" { daylight = value == "true"; }
        } else if key == "port" && !seen_port {
            let number, ok = parse_int(value);
            if !ok || number < 1 || number > 65535 { return false; }
            server_port = number as i32;
            seen_port = true;
        } else if key == "max_edits" && !seen_limit {
            let number, ok = parse_int(value);
            if !ok || number < 1 || number > 65536 { return false; }
            edit_limit = number;
            seen_limit = true;
        } else if key == "motd" && motd.len == 0 {
            if value.len > 256 { return false; }
            var valid = true;
            each_utf8(value) { cp => if cp < 32 || cp == 65533 { valid = false; } };
            if !valid { return false; }
            motd.append(value);
        } else { return false; }
    }
    if motd.len == 0 { motd.append("Pingüin | Mundo creativo local"); }
    true
}

fn json_motd(out: u8[>..]&) {
    for c in motd {
        if c == 34 || c == 92 { out.push(92); }
        out.push(c);
    }
}

fn admin_poll(now: i64, changes: const u8[:]) {
    var line: u8[256] = [0; 256];
    let n = console_line(line);
    if n == 0 { return; }
    if n < 0 { print("[WARN] Comando demasiado largo"); return; }
    let cmd = trim(line[..n]);
    if cmd == "help" {
        print("version, status, config, list, players, tps, mspt, memory, chunks, entities, save, stop, benchmark, seed, spawn, teleport, time, weather");
        print("spawn <nombre>, teleport <nombre> <x> <y> <z>, time <0..23999>, weather <clear|rain|storm> [segundos]");
        if survival_mode { print("give <nombre> <objeto> <cantidad>, clear <nombre>, craft <nombre>, kill <nombre>"); }
        if survival_mode && procedural { print("experience <nombre> <puntos>, setspawn <nombre>"); }
        if survival_mode && procedural { print("gamerule <fallDamage|naturalRegeneration|doDaylightCycle|doMobSpawning|doWeatherCycle> <true|false>"); }
        print("save guarda los cambios. stop cierra el servidor. benchmark indica cómo medirlo.");
    } else if cmd == "version" {
        print("Pingüin ", VERSION, " | Goose | Java 26.4 / 26.4.1");
    } else if cmd == "seed" {
        print("seed=", world_seed, " generator=", if natural_lava { "volcanic-v2" } else if procedural { "procedural-v1" } else { "flat" });
    } else if cmd == "status" {
        print("Jugadores ", online, "/", MAX_PLAYERS, " | tiempo activo ", now - started_ms, " ms | sesiones ", sessions);
        print("Paquetes recibidos ", received_packets, " | enviados ", sent_packets);
        print("NET rx=", rx, " tx=", tx, " in=", received_packets, " out=", sent_packets, " chunks=", sent_chunks, " queued=", queued, " column_ns=", column_ns);
    } else if cmd == "config" {
        print("127.0.0.1:", server_port, " | max_edits=", edit_limit, " | motd=", motd);
    } else if cmd == "list" || cmd == "players" {
        if online == 0 { print("Sin jugadores"); }
        for name in names { if name.len > 0 { print("Jugador local ", name); } }
    } else if cmd == "memory" {
        let bytes = resident_bytes();
        if bytes < 0 { print("[ERROR] Memoria no disponible"); }
        else { print("RAM residente ", bytes, " bytes"); }
    } else if cmd == "chunks" {
        print("Columnas enviadas ", sent_chunks, " | cambios guardados ", changes.len / 9);
    } else if cmd == "entities" {
        print("Jugadores ", online, " | objetos ", drop_count, " | fauna ", fauna_count);
    } else if cmd == "save" {
        save_requested = true;
    } else if cmd == "stop" {
        print("[INFO] Cerrando Pingüin");
        stopping = true;
    } else if cmd == "benchmark" {
        print("Ejecuta scripts/benchmark.ps1 en una instancia de prueba aislada.");
    } else if cmd == "mspt" || cmd == "tps" {
        report_ticks(cmd == "tps");
    } else {
        operator_request.resize(0);
        operator_request.append(cmd);
    }
}


// Circular history of completed 50 ms frames. Work excludes socket waits.
let HISTORY = 6001;
var stamps: i64[HISTORY] = [0; HISTORY];
var costs: i64[HISTORY] = [0; HISTORY];
var ticks: i64 = 0;
var max_lag: i64 = 0;
var over_budget: i64 = 0;

fn record_tick(now: i64, active: i64, lag: i64) {
    ticks++;
    stamps[ticks % HISTORY] = now;
    costs[ticks % HISTORY] = active;
    if active > 50000000 { over_budget++; }
    if lag > max_lag { max_lag = lag; }
}

// Interpolate only the frame crossing the left edge of a wall-time window.
fn tick_rate(seconds: i64) -> f64 {
    let end = stamps[ticks % HISTORY];
    let cutoff = end - seconds * 1000000000;
    let limit = if ticks < HISTORY-1 { ticks } else { HISTORY-1 };
    for i in limit {
        let previous = stamps[(ticks-i-1) % HISTORY];
        if previous <= cutoff {
            let next = stamps[(ticks-i) % HISTORY];
            return (i + (next-cutoff) * 1.0 / (next-previous)) / seconds;
        }
    }
    let elapsed = end - stamps[(ticks-limit) % HISTORY];
    if elapsed <= 0 { return 0.0; }
    limit * 1000000000.0 / elapsed
}

fn report_ticks(rate: bool) {
    if ticks == 0 { print("No medido"); return; }
    if rate {
        print("TPS t10=", tick_rate(10), " t60=", tick_rate(60), " t300=", tick_rate(300), " ticks=", ticks);
        return;
    }
    let n = if ticks < 6000 { ticks } else { 6000 };
    var sample: i64[>..] = [];
    var total: i64 = 0;
    for i in n {
        let cost = costs[(ticks-i) % HISTORY];
        total += cost;
        sample.push(cost);
    }
    sort(sample[..]);
    print("MSPT avg=", total / 1000000.0 / n, " p50=", sample[(n*50-1)/100] / 1000000.0,
          " p95=", sample[(n*95-1)/100] / 1000000.0, " p99=", sample[(n*99-1)/100] / 1000000.0,
          " max=", sample[n-1] / 1000000.0, " over=", over_budget, " lag=", max_lag / 1000000.0);
}
