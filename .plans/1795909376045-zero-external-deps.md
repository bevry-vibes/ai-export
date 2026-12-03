# Zero external dependencies: agent-detect, Desert Ant Redact, and the remaining tools

* Assisted-by: OpenCode · DeepSeek V4.1 Flash <opencode-opencodego-deepseekv41flash@local>
* Companion: [1795909376045-zero-external-deps.session.md](1795909376045-zero-external-deps.session.md)

Status: proposal — discernment only, nothing implemented

## Context

The primary question is whether `ai-export` can stop depending on two external programs:

| Dependency | Used for | Required? |
| --- | --- | --- |
| `agent-detect` binary | turns a `(harness, provider, model)` triple into an `agent_id`; live harness detection for the cwd fallback | yes, for write modes |
| `desertant` (or `da`) CLI | PII redaction of `ai-export session` bodies | yes, unless `--unsafe` |

Because the same question applies to the rest of the toolchain, this plan also inventories the cheaper wins. The section order is deliberate: agent-detect and Redact are the hard cases; SQLite, zip handling, title generation and the harness CLIs are context for what "zero external deps" would actually mean.

| Other dependency | Used for | Required? |
| --- | --- | --- |
| `sqlite3` CLI | reading opencode, kilo, anythingllm, goose, crush and copilot stores | yes, for SQL stores |
| `unzip` CLI | listing/extracting ChatGPT/OpenAI zip exports | only when ingesting zips |
| `fm` CLI | on-device title summarisation | no, `--no-title-generation` already skips it |

Harness CLIs (`opencode session delete`, `kilo session delete`, …) are intentionally out of scope for removal: `AGENTS.md` requires deletions to go through each harness's own API, and `ai-export` must never write a harness store directly.

## Decision summary

| Dependency | Decision |
| --- | --- |
| `agent-detect` | **Keep the binary for now.** Direct Zig linkage is feasible; revisit as its own change. |
| `desertant` | **Keep the CLI for now.** Embedding is blocked on licensing and a credible inference/tokenizer path. |
| `sqlite3` | **Best first win:** vendor the SQLite amalgamation and link it, removing the CLI. |
| `unzip` | **Cheap win:** Zig 0.17 ships `std.zip`; replace the CLI. |
| `fm` | **Make optional/off by default** or drop it; titles already fall back to harness titles and the opening prompt. |
| Harness CLIs | Keep: required by the safety policy for deletion, not part of export. |

---

## 1. agent-detect

### What we need from it

Two operations only:

1. **Recipe resolution** — `agent-detect identify --harness=H --provider=P --model=M` → `agent_id` (`<harness>-<provider>-<model>`).
2. **Live harness detection** — bare `agent-detect identify` → `harness_id`, used when no session env marker exists and the cwd fallback needs to know which store to search.

### Direct-link feasibility

Verified against the checkout:

- `agent-detect/src/lib/core.zig` imports only `std`, `builtin` and `rules.zig`.
- It does **not** import `build_options`, `dev.zig`, or the embedded index JSON.
- `core.resolveRecipe(a, h, p, m) !?Detection` is public and sets `Detection.agent_id`.
- `core.detect(init: std.process.Init, d: *Detection) !bool` is public and sets `d.harness_id`.
- `rules.zig` is pure data + lookups.
- Both projects pin Zig 0.17.0; agent-detect already cross-compiles to all six targets.

So the whole binary dependency can be replaced by a Zig module:

```zig
// build.zig.zon
.dependencies = .{
    .agent_detect = .{ .path = "../agent-detect" },
},

// build.zig
const dep = b.dependency("agent_detect", .{ .target = target, .optimize = optimize });
const core = b.createModule(.{
    .root_source_file = dep.path("src/lib/core.zig"),
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("agent_detect", core);

// identity.zig
const d = (try agent_detect.resolveRecipe(a, harness, provider, model)) orelse return null;
return d.agent_id;
```

### Trade-offs

| Dimension | Binary (now) | Linked core |
| --- | --- | --- |
| Runtime install | Needed (or a sibling checkout build) | None |
| Registry freshness | Whatever binary is installed | Frozen at ai-export build time |
| Historical ids | Depend on the installed registry | Stable for that binary; rebuild to update |
| Spawn cost | One process per distinct triple | Pure in-process lookup |
| Build coupling | None | Requires the agent-detect checkout (or a pinned git dep) |
| Binary size | Smaller | Larger (core + rule tables) |
| Cross-compile | Binary is per-platform | Compiles with ai-export |
| Policy fit | Uses agent-detect's own recipe mode | Uses agent-detect's own code — still not reimplemented |

### Why defer

- The decision is to keep the binary for now.
- It avoids making ai-export's build depend on a sibling checkout while the session feature is still settling.
- The existing resolver caches per triple, so spawn cost is bounded.
- When revisited, the change is contained: `identity.zig` drops `exec`/`locate`/`probe`, `session.run` takes `std.process.Init`, `main` drops the probe, and `README.md`/`AGENTS.md` stop claiming a binary requirement.

### Code impact if revisited

| File | Change |
| --- | --- |
| `build.zig.zon` | pin the agent-detect dependency |
| `build.zig` | import `src/lib/core.zig` as a module for native, tests and every dist target |
| `src/lib/identity.zig` | replace `exec.run` with `resolveRecipe`; replace `detectHarness` with `core.detect`; drop lookup/probe/cache-key plumbing |
| `src/lib/session.zig`, `src/main.zig` | pass `std.process.Init` through; remove the binary preflight |
| `README.md`, `AGENTS.md` | drop the runtime binary requirement |

---

## 2. Desert Ant Redact

### What we need

Given a UTF-8 string, return the redacted string with PII replaced by placeholders. The `items` map (label, original, placeholder) is intentionally discarded.

### Distribution surfaces

| Surface | What ships | Usable from Zig? |
| --- | --- | --- |
| Swift package | Core ML on Apple (11.6 MB), Swift 6.2+/macOS 15+ | Only through a C shim we write; Apple-only |
| Kotlin / Maven | LiteRT, Android | No |
| JS/TS (browser) | WASM + LiteRT.js | Needs an embedded JS/WASM runtime |
| JS/TS (Node) | `@desert-ant-labs/redact/native`, prebuilt `linux-x64`, `linux-arm64`, `darwin-arm64` | Only through Node (another runtime) |
| CLI (`desertant`, `da`) | Swift binary, macOS Apple silicon / Linux; weights downloaded on first use | Yes, today's path |
| Model weights | `redact.tflite` 24.5 MB int8 LiteRT; `redact.mlmodelc` 11.6 MB; tokenizer JSON 2.3 MB + `redact_tokenizer.bin` 391 KB | Only with our own inference plumbing |

There is no published C ABI, and the JS native addon is a `.node` binary, not a C library.

### License gate

The model card declares:

- `license: other`
- `license_name: desert-ant-labs-source-available`
- `license_link: https://license.desertant.com/`

The SDK repo's license is not a standard OSI identifier. This is **source-available**, not a blanket redistribution license. Before bundling weights or SDK code into ai-export, the terms must be reviewed: redistribution, embedding in a CLI, commercial use, and the free-tier MAU cap (100k) all matter. This alone blocks an implementation decision.

### Embedding options

| Option | How | Effort | Platforms | Notes |
| --- | --- | --- | --- | --- |
| Bundle the CLI | Ship `desertant` + weights alongside ai-export | Low | macOS arm64, Linux | Still an external binary; Windows unsupported |
| Swift C shim | Build a small Swift static library exposing `@_cdecl` `redact_text()`, link into Zig | Medium | Apple only | Requires Swift toolchain; Core ML model; not portable |
| LiteRT C API + Zig | Load `redact.tflite` via LiteRT's C API, implement tokenizer + label aggregation + placeholders in Zig | High | macOS, Linux, Windows, Node | Truly portable; requires tokenizer parity, label mapping, checksum validators (Luhn, IBAN, national IDs), and model runtime |
| Node native addon | Embed or require Node, call the `/native` package | Medium | linux-x64/arm64, darwin-arm64 | Replaces one external dep with Node + npm |
| WASM | Embed a JS/WASM runtime and the browser build | Very high | All | Largest complexity and binary size |
| Keep the CLI | Current | None | macOS arm64, Linux | Fails closed with an install message; `--unsafe` remains |

The tokenizer is the hidden cost: the model directory carries `tokenizer.json` (2.3 MB) and a compact `redact_tokenizer.bin` (391 KB); reproducing the SDK's exact tokenisation and label/placeholder behaviour is where parity bugs will live. The checksum validators are also SDK logic, not model output.

### Why keep the CLI for now

- Licensing is unresolved and may prohibit redistribution.
- No C ABI exists; every path either adds another runtime (Node/Swift) or reimplements tokenisation + LiteRT inference.
- The model is 24.5 MB (LiteRT) / 11.6 MB (Core ML); bundling changes release size and update flow.
- The CLI already runs fully on-device, synchronously, and reads stdin; the current wrapper is small and fails closed.
- Windows is not covered by the CLI today; if Windows redaction becomes a requirement, that is the strongest argument to revisit embedding.

### Code impact if revisited

| File | Change |
| --- | --- |
| `build.zig` | add the model/runtime dependency and any C shim; cross-compile per target |
| `src/lib/redact.zig` | replace `exec.run` with the linked entry point; keep the body-only and fail-closed behaviour |
| release packaging | ship or fetch weights; document cache location and version |
| `README.md`, `AGENTS.md` | change the Redact requirement from CLI to linked/embedded |

---

## 3. SQLite

### Current

`readers.zig` spawns `sqlite3 -json -batch <db> <sql>` for every store and parses the JSON rows. It relies on the CLI's JSON typing and requires `sqlite3` on PATH.

### Option: vendor the amalgamation

- Drop `sqlite3.c` + `sqlite3.h` (public domain) into `vendor/sqlite/`.
- Compile with `b.addCSourceFile` and `linkLibC`.
- Replace `sqliteJson` with a small Zig wrapper using `sqlite3_open_v2`, `sqlite3_prepare_v2`, `sqlite3_step`, `sqlite3_column_*`.
- Build the same `std.json.Value` row array, or return rows as typed structs.

| Dimension | Assessment |
| --- | --- |
| Effort | Low–medium; one module, no new runtime concepts |
| Cross-compile | Works; SQLite is portable C |
| License | Public domain |
| Binary size | +~1 MB |
| Maintenance | Pin an amalgamation version; update rarely |
| Behaviour parity | Must replicate `-json` typing (integers vs text, NULL) and quoting carefully |

This is the recommended first step toward zero external deps.

### Rejected alternatives

- `linkSystemLibrary("sqlite3")`: removes the CLI but keeps a build-time system dependency and complicates cross-compilation.
- A pure-Zig SQLite reader: not worth it; the file format plus SQL engine surface is huge.

---

## 4. unzip

Zig 0.17 ships `std.zip` with `Iterator`, `Entry.extract`, and `extract` options. The archive ingest only needs:

- list `.json` members,
- read each member into memory.

Replacing `unzip -Z1` / `unzip -p` in `archives.zig` is a contained change. Caveats: only `store` and `deflate` compression (matching typical ChatGPT exports), no encryption, and zip64 handling from `std.zip`.

Recommendation: do it after SQLite, or alongside.

---

## 5. fm (title generation)

`fm respond` is only used to invent a title when the harness title is missing/generic and the opening prompt is poor. It is already optional (`--no-title-generation`).

Options:

1. Keep as an opt-in enhancement (`--title-generation`), default off.
2. Remove it; use the harness title or the first prompt line.
3. Replace it with a different local model.

Recommendation: make it opt-in and document that zero-dep builds do not use it.

---

## 6. Harness CLIs

`ai-export noise delete --from-harness` invokes each harness's own delete API. This is a **policy requirement**, not an accident: never write a harness store directly, and skip harnesses without a delete API. These CLIs stay.

---

## 7. Cross-cutting concerns

- **Reproducibility:** vendored SQLite and std.zip make exports deterministic; agent-detect linkage freezes the identity registry at build time, which is good for historical ids but requires rebuilding to learn new models.
- **Licensing:** SQLite is public domain; agent-detect is RPL (compatible with this project); Redact is source-available and needs review before any embedding.
- **Binary size:** SQLite +~1 MB; agent-detect core + rules add more; Redact weights 11.6–24.5 MB.
- **Cross-compilation:** SQLite and agent-detect core are already portable; the Redact CLI is macOS/Linux only; a LiteRT path would need per-platform runtime libraries.
- **Policy:** identity ids must come from agent-detect's own code, never a reimplementation. Linking `core.zig` satisfies that; copying `rules.zig` into ai-export would not.

## 8. Recommended sequence

1. **Vendor SQLite** and delete the `sqlite3` CLI requirement. (Best value, lowest risk.)
2. **Replace `unzip` with `std.zip`.** (Small, self-contained.)
3. **Make `fm` opt-in** or remove it.
4. **Revisit agent-detect linkage** as its own change: path dependency first, pinned git dependency for releases.
5. **Do not embed Redact** until the license is reviewed and either a C ABI exists or a Zig LiteRT + tokenizer implementation is justified.
6. **Keep harness CLIs** for deletion.

## 9. Acceptance criteria

- A release build runs every export mode with no `sqlite3` CLI and no `unzip` on PATH.
- SQL outputs are byte-identical to the CLI-based reader on a fixture set of real stores.
- Zip ingest produces the same catalog and sessions as the `unzip` implementation.
- `ai-export session` resolves historical ids without spawning `agent-detect`, using agent-detect's own rule tables.
- Live harness detection works without the binary (cwd fallback included).
- Redaction still runs on message bodies only, fails closed, and never prints the `items` originals.
- Cross-compilation still succeeds for all six targets.

## 10. Open questions

- What do the Desert Ant license terms allow for redistributing `redact.tflite` and the SDK code inside a CLI?
- Is Desert Ant planning a C ABI, or is a Swift `@_cdecl` shim the intended embedding route?
- Can the compact `redact_tokenizer.bin` be reused, or must tokenisation be rebuilt from `tokenizer.json`?
- Does Redact parity require the checksum validators and category filters, or is model output alone acceptable?
- Is Windows redaction a requirement? If yes, the CLI is a dead end and embedding becomes higher priority.
- For agent-detect, is a pinned git dependency acceptable, or must the release build vendor the core?
- Which SQLite amalgamation version should be pinned, and how is it refreshed?
