import { randomUUID } from "node:crypto";
import { readdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import path from "node:path";

const origin = "pinguin-goose";
const root = path.resolve(process.argv[2] ?? process.cwd());
const graphPath = path.join(root, "graphify-out", "graph.json");
const ignored = new Set([".git", ".goose", ".tools", "build", "dist", "graphify-out", "node_modules", "target"]);
const identifier = /^[A-Za-z_]\w*$/;
const tokensPattern = /\/\/[^\n]*|\/\*[\s\S]*?\*\/|"(?:\\[\s\S]|[^"\\])*"|'(?:\\[\s\S]|[^'\\])*'|[A-Za-z_]\w*|::|->|[^\s]/g;
const nonCalls = new Set(["if", "for", "while", "match", "switch", "return", "yield", "guard", "block"]);

function tokenize(source) {
    const tokens = [];
    let line = 1;
    let offset = 0;
    for (const match of source.matchAll(tokensPattern)) {
        const [text] = match;
        line += source.slice(offset, match.index).split("\n").length - 1;
        if (!text.startsWith("//") && !text.startsWith("/*")) tokens.push({ text, line });
        line += text.split("\n").length - 1;
        offset = match.index + text.length;
    }
    return tokens;
}

function close(tokens, start, open, end) {
    let depth = 0;
    for (let i = start; i < tokens.length; i++) {
        if (tokens[i].text === open) depth++;
        if (tokens[i].text === end && --depth === 0) return i;
    }
    return -1;
}

function readGoose(source) {
    const tokens = tokenize(source);
    const imports = [];
    const declarations = [];
    let depth = 0;
    for (let i = 0; i < tokens.length; i++) {
        const { text, line } = tokens[i];
        if (text === "{") depth++;
        if (text === "}") depth--;
        if (depth !== 0) continue;

        const isLocalImport = text === "import" && tokens[i + 1]?.text === ".";
        const name = tokens[i + (isLocalImport ? 2 : 1)]?.text;
        if (!identifier.test(name ?? "")) continue;
        if (text === "import") imports.push({ name, line, isLocalImport });
        if (text === "struct") declarations.push({ kind: "struct", name, line, calls: [] });
        if (text !== "fn" && text !== "thread_fn") continue;

        let opening = i + 2;
        if (tokens[opening]?.text === "<") opening = close(tokens, opening, "<", ">") + 1;
        if (opening <= i || tokens[opening]?.text !== "(") continue;
        const argumentsEnd = close(tokens, opening, "(", ")");
        if (argumentsEnd < 0) continue;

        const isExtern = tokens[i - 1]?.text === "extern";
        const declaration = { kind: "fn", worker: text === "thread_fn", name, line, calls: [] };
        declarations.push(declaration);
        let next = argumentsEnd + 1;
        while (next < tokens.length && !["{", ";", "="].includes(tokens[next].text)) next++;

        if (isExtern) {
            const alias = tokens[next]?.text === "=" ? tokens[next + 1]?.text : undefined;
            declaration.native = alias?.startsWith('"') ? alias.slice(1, -1) : name;
            continue;
        }
        if (tokens[next]?.text !== "{") continue;
        const end = close(tokens, next, "{", "}");
        if (end < 0) continue;
        for (let k = next + 1; k < end; k++) {
            const callee = tokens[k];
            if (!identifier.test(callee.text) || nonCalls.has(callee.text) || tokens[k - 1]?.text === "fn") {
                continue;
            }
            if (["thread_spawn", "thread_spawn_contained"].includes(callee.text) &&
                tokens[k + 1]?.text === "(" && identifier.test(tokens[k + 2]?.text ?? "")) {
                declaration.calls.push({ name: tokens[k + 2].text, line: callee.line, spawn: true });
                continue;
            }
            let paren = k + 1;
            if (tokens[paren]?.text === "<") paren = close(tokens, paren, "<", ">") + 1;
            if (paren <= k || tokens[paren]?.text !== "(") continue;
            const qualifier = tokens[k - 1]?.text === "::" ? tokens[k - 2]?.text : undefined;
            declaration.calls.push({ name: callee.text, qualifier, line: callee.line });
        }
        i = end;
    }
    return { imports, declarations };
}

async function sourceFiles(directory) {
    const entries = await readdir(directory, { withFileTypes: true });
    const files = [];
    for (const entry of entries) {
        const file = path.join(directory, entry.name);
        if (entry.isDirectory() && !ignored.has(entry.name)) files.push(...await sourceFiles(file));
        if (entry.isFile() && entry.name.endsWith(".goose")) files.push(file);
    }
    return files;
}

function relative(file) {
    return path.relative(root, file).split(path.sep).join("/");
}

async function sidecarSources(file) {
    const sidecar = file.replace(/\.goose$/, ".build");
    let source;
    try { source = await readFile(sidecar, "utf8"); }
    catch (error) {
        if (error.code === "ENOENT") return [];
        throw error;
    }
    const tokens = tokenize(source);
    const i = tokens.findIndex((token, index) => token.text === "c_sources" &&
        tokens[index + 1]?.text === "=" && tokens[index + 2]?.text === "[");
    if (i < 0) return [];
    const end = close(tokens, i + 2, "[", "]");
    return tokens.slice(i + 3, end)
        .filter(token => token.text.startsWith('"'))
        .map(token => relative(path.resolve(path.dirname(file), token.text.slice(1, -1))));
}

const graph = JSON.parse(await readFile(graphPath, "utf8"));
// Graphify extract writes "edges"; an incremental update can write "links".
const edgeKey = Array.isArray(graph.links) ? "links" : "edges";
const removedIds = new Set(graph.nodes.filter(node => node._origin === origin).map(node => node.id));
graph.nodes = graph.nodes.filter(node => !removedIds.has(node.id));
graph[edgeKey] = graph[edgeKey].filter(edge => edge._origin !== origin);
const cNodes = graph.nodes.filter(node => node.source_file && /\.(c|cc|cpp|cxx)$/.test(node.source_file));
const modules = new Map();
const edges = new Set();

function addNode(id, label, file, line) {
    graph.nodes.push({
        id, label, file_type: "code", source_file: file, source_location: line && `L${line}`, _origin: origin,
    });
}

function addEdge(source, target, relation, file, line) {
    const edge = JSON.stringify([source, target, relation]);
    if (edges.has(edge)) return;
    edges.add(edge);
    graph[edgeKey].push({
        source, target, relation, confidence: "EXTRACTED", source_file: file,
        source_location: `L${line}`, weight: 1, _origin: origin,
    });
}

for (const file of (await sourceFiles(root)).sort()) {
    const name = relative(file);
    const id = `goose:file:${name}`;
    const { imports, declarations } = readGoose(await readFile(file, "utf8"));
    modules.set(path.resolve(file), { name, id, imports, declarations, nativeFiles: await sidecarSources(file) });
    addNode(id, path.basename(file), name, 1);
    for (const declaration of declarations) {
        const { kind, name: symbol, line } = declaration;
        declaration.id = `goose:${kind}:${name}:${symbol}:${line}`;
        addNode(declaration.id, kind === "fn" ? `${symbol}()` : symbol, name, line);
        addEdge(id, declaration.id, "contains", name, line);
    }
}

const externalModules = new Set();
function localModule(file, entry) {
    return entry.isLocalImport && modules.get(path.resolve(path.dirname(file), `${entry.name}.goose`));
}

// The root program's sidecar also links the externs in its locally imported modules.
for (const [file, module] of modules) {
    const seen = new Set();
    function inherit(currentFile, currentModule) {
        if (seen.has(currentFile)) return;
        seen.add(currentFile);
        for (const entry of currentModule.imports) {
            const child = localModule(currentFile, entry);
            if (!child) continue;
            child.nativeFiles = [...new Set([...child.nativeFiles, ...module.nativeFiles])];
            inherit(path.resolve(root, child.name), child);
        }
    }
    inherit(file, module);
}

for (const [file, module] of modules) {
    const imported = new Map();
    for (const entry of module.imports) {
        const local = localModule(file, entry);
        const id = local?.id ?? `goose:module:${entry.name}`;
        if (local) imported.set(entry.name, local);
        if (!local && !externalModules.has(id)) {
            externalModules.add(id);
            addNode(id, entry.name, null, null);
        }
        addEdge(module.id, id, "imports", module.name, entry.line);
    }
    for (const declaration of module.declarations) {
        if (declaration.native !== undefined) {
            const candidates = cNodes.filter(node => module.nativeFiles.includes(node.source_file.replaceAll("\\", "/")) &&
                node.label === `${declaration.native}()`);
            if (candidates.length === 1) {
                addEdge(declaration.id, candidates[0].id, "binds_to", module.name, declaration.line);
            }
        }
        for (const call of declaration.calls) {
            const owners = call.qualifier === undefined ? [module, ...imported.values()] : [imported.get(call.qualifier)];
            const targets = owners.flatMap(owner => owner?.declarations.filter(
                target => target.kind === "fn" && target.name === call.name && Boolean(call.spawn) === target.worker) ?? []);
            if (targets.length === 1) {
                addEdge(declaration.id, targets[0].id, call.spawn ? "spawns" : "calls", module.name, call.line);
            }
        }
    }
}

const currentIds = new Set(graph.nodes.map(node => node.id));
graph[edgeKey] = graph[edgeKey].filter(edge => [edge.source, edge.target].every(
    id => !removedIds.has(id) || currentIds.has(id)));

const temporary = `${graphPath}.${randomUUID()}.tmp`;
try {
    await writeFile(temporary, JSON.stringify(graph, null, 2) + "\n", { flag: "wx" });
    await rename(temporary, graphPath);
} finally {
    await rm(temporary, { force: true });
}
console.log(`Graphify Goose: added ${graph.nodes.filter(node => node._origin === origin).length} nodes and ${edges.size} links.`);
