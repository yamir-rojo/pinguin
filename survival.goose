import std;
import math;

const MAX_HEALTH: f32 = 20.0;
const MAX_FOOD: i32 = 20;
const MAX_AIR: i32 = 300;
const LAVA_FIRE_TICKS: i32 = 300;

struct Vitals {
    health: f32,
    food: i32,
    saturation: f32,
    air: i32,
    exhaustion: f32,
    fall_distance: f64,
    food_ticks: i32,
    drowning_ticks: i32,
    fire_ticks: i32,
}

fn fresh_vitals() -> Vitals {
    Vitals {
        health: MAX_HEALTH,
        food: MAX_FOOD,
        saturation: 5.0,
        air: MAX_AIR,
        exhaustion: 0.0,
        fall_distance: 0.0,
        food_ticks: 0,
        drowning_ticks: 0,
        fire_ticks: 0,
    }
}

fn dead(v: Vitals&) -> bool {
    v.health <= 0.0
}

fn hurt(v: Vitals&, damage: f32) {
    if !dead(v) && damage > 0.0 {
        v.health = max(0.0, v.health - damage);
    }
}

fn survival_fire(v: Vitals&, in_lava: bool, wet: bool, lava_hit: bool) {
    if dead(v) { return; }
    if in_lava && lava_hit { hurt(v, 4.0); }
    if wet {
        v.fire_ticks = 0;
    } else if in_lava {
        v.fire_ticks = LAVA_FIRE_TICKS;
    } else if v.fire_ticks > 0 {
        v.fire_ticks--;
        if v.fire_ticks%20 == 0 { hurt(v, 1.0); }
    }
}

fn eat(v: Vitals&, nutrition: i32, saturation: f32) {
    if dead(v) || nutrition <= 0 || !(saturation >= 0.0) { return; }
    v.food += min(MAX_FOOD - v.food, nutrition);
    v.saturation = min(v.food as f32, v.saturation + saturation);
}

fn add_exhaustion(v: Vitals&, amount: f32) {
    if dead(v) || !(amount > 0.0) { return; }
    v.exhaustion = min(40.0, v.exhaustion + amount);
}

fn survival_move(v: Vitals&, from_y: f64, to_y: f64, on_ground: bool, distance: f64, sprinting: bool) {
    if dead(v) { return; }
    if sprinting && distance > 0.0 {
        add_exhaustion(v, min(16.0, distance) as f32 * 0.1);
    }
    let descent = from_y - to_y;
    if descent > 0.0 {
        v.fall_distance = min(4096.0, v.fall_distance + descent);
    }
    if on_ground {
        if fall_damage { hurt(v, ceil(max(0.0, v.fall_distance - 3.0)) as f32); }
        v.fall_distance = 0.0;
    }
}

// Tick once per 50ms. Pass authoritative head immersion and ground contact
// resolved from terrain, rather than treating client movement flags as truth.
fn survival_tick(v: Vitals&, submersed: bool, sprinting: bool) {
    if dead(v) { return; }
    if submersed {
        v.fall_distance = 0.0;
        if v.air > 0 { v.air--; }
        else {
            v.drowning_ticks++;
            if v.drowning_ticks >= 20 {
                v.drowning_ticks = 0;
                hurt(v, 2.0);
            }
        }
    } else {
        v.air = min(MAX_AIR, v.air + 4);
        v.drowning_ticks = 0;
    }
    if dead(v) { return; }

    while v.exhaustion >= 4.0 {
        v.exhaustion -= 4.0;
        if v.saturation > 0.0 { v.saturation = max(0.0, v.saturation - 1.0); }
        else if v.food > 0 { v.food--; }
    }
    if v.food == 0 {
        v.food_ticks++;
        if v.food_ticks >= 80 {
            v.food_ticks = 0;
            hurt(v, 1.0);
        }
        return;
    }
    if !regenerate || v.food < 18 || v.health >= MAX_HEALTH || sprinting {
        v.food_ticks = 0;
        return;
    }
    v.food_ticks++;
    if v.food_ticks >= 80 {
        v.food_ticks = 0;
        v.health = min(MAX_HEALTH, v.health + 1.0);
        add_exhaustion(v, 6.0);
    }
}
