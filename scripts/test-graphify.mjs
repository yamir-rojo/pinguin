import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const adapter = fileURLToPath(new URL("./graphify-goose.mjs", import.meta.url));
const root = mkdtempSync(join(tmpdir(), "pinguin-graph-"));
const index = join(root, "graphify-out", "graph.json");
function update() {
    execFileSync(process.execPath, [adapter, root]);
    return JSON.parse(readFileSync(index, "utf8"));
}
try {
    mkdirSync(join(root, "graphify-out"));
    writeFileSync(join(root, "main.goose"), 'import .admin; thread_fn save() {} fn main() { thread_spawn(save); admin::poll(); /* fake() */ }');
    writeFileSync(join(root, "main.build"), 'c_sources = ["console.c"];');
    const admin = join(root, "admin.goose");
    writeFileSync(admin, 'extern fn line(); fn poll() { line(); } // fn fake() {}');
    const native = { id: "c", label: "line()", source_file: "console.c" };
    for (const key of ["links", "edges"]) {
        writeFileSync(index, JSON.stringify({ nodes: [native], [key]: [] }));
        const graph = update();
        assert.deepEqual(update(), graph);
        assert.equal(graph[key].filter(e => e.relation === "spawns").length, 1);
        assert.ok(!graph.nodes.some(n => n.label === "fake()"));
        assert.equal(graph[key].filter(e => e.relation === "calls").length, 2);
        assert.ok(graph[key].some(e => e.relation === "binds_to" && e.target === "c"));
    }
    writeFileSync(admin, '\nextern fn line(); fn changed() { line(); }');
    const changed = update();
    assert.ok(!changed.nodes.some(n => n.label === "poll()"));
    assert.ok(changed.nodes.some(n => n.label === "changed()" && n.source_location === "L2"));
    rmSync(admin);
    const after = update();
    assert.deepEqual(after.nodes[0], native);
    assert.ok(!after.nodes.some(n => n.source_file === "admin.goose"));
    assert.ok(!after.edges.some(e => ["calls", "binds_to"].includes(e.relation)));
    console.log("PASS Graphify Goose");
} finally {
    rmSync(root, { recursive: true, force: true });
}
