# Architecture and cache invariants

This document describes how `skipbuild` decides when a cached artifact may be
reused. It is the contract new cache features must preserve.

## Scope

`skipbuild` is a transparent compiler/linker launcher. It caches:

- per-file compiles (`-c` on GCC/Clang, `/c` on MSVC);
- precompiled-header creation and use;
- link steps, including MSVC DLL import libraries;
- debug sidecars produced by those steps (`.pdb`, `.idb`, `.dwo`).

It is not a distributed compiler and does not replace the build system. It
never serves a cache entry when it cannot establish that the key is complete.

## Request flow

```
compiler argv
  ├─ compile-only command?
  │    ├─ discover header dependencies ── unavailable ──> run compiler (no cache)
  │    ├─ compute key (source + headers + flags + toolchain + environment)
  │    ├─ local cache lookup ── hit ──> materialize outputs and return 0
  │    ├─ configured remote lookup ── valid hit ──> install locally, materialize
  │    ├─ miss ──> run compiler
  │    ├─ compiler failed ──> return its exit code, cache nothing
  │    └─ store local (and remote) outputs, then enforce cache limits
  └─ linker command (no -c, recognized linker, object/library inputs only)
       └─ same lookup/store flow using the linker key
```

`MISS` means "ran the real tool". `HIT` means "restored without running it".
Every phase is fail-open for cache errors: the normal compiler/linker path is
the fallback.

## Cache-key invariants

1. **Every input that can change an artifact must change the key.** This
   includes source bytes, header bytes, command-line flags, include search
   order, compiler identity, and environment variables listed below.
2. **Order is preserved where the toolchain treats it as significant.** Include
   paths, flags (`-D`/`-U`), link inputs, libraries, library directories, and
   remaining link arguments are not sorted.
3. **Fields are length-prefixed.** A delimiter cannot be used to make two
   different field sequences produce the same hash input.
4. **Only content hashes of headers enter the key.** Header names and SDK
   install paths are not included, so two machines with identical compiler
   inputs share entries. Dependency hashes are de-duplicated and sorted.
5. **Host paths are excluded unless the artifact embeds them.** Source paths
   are normalized relative to the nearest build root. They stay absolute when
   the compile has debug info (`-g` family except `-g0`, `/Zi`, `/ZI`, `/Z7`)
   or an absolute source argument uses `__FILE__`. Debug builds also include the
   normalized current working directory in the key.
6. **A failed compile is never cached.** Non-zero compiler exits are returned
   before storing. Zero-byte outputs and sidecars are skipped.
7. **Unknown dependencies mean no cache, not a guessed key.** If dependency
   discovery fails or returns no usable dependency information, the command is
   executed natively and not cached.

### Compile key composition

The base key is SHA-256 over these length-prefixed fields, in order:

1. source file content hash;
2. normalized source path;
3. normalized include paths (command-line order);
4. flags (command-line order), including operands passed as a separate argv
   element (for example `-arch arm64`, `-target <triple>`, `-x c++`, `/FI <header>`);
5. compiler fingerprint hash;
6. compiler type;
7. relevant-environment hash;
8. normalized compilation directory (empty unless debug info is enabled).

The final key hashes the base-key hash followed by:

- `|dep:<sha256>` for each unique dependency content hash, sorted;
- `|pch:<sha256>` for the precompiled-header source when a PCH mode is active.

The toolchain ID is the compiler fingerprint hash. The linker key separately
hashes a `"link"` domain marker, linker type, normalized inputs with their
content hashes, libraries, library directories, remaining arguments, normalized
output path, linker fingerprint, and the relevant-environment hash. Compiler
drivers invoked with source files, compile options, or response files bypass the
linker cache and run natively.

MSVC debug sidecars are resolved from `/Fd` when present (a `.pdb` file path or a
directory containing `vc140.pdb`), otherwise `vc140.pdb` in the working
directory. `/ZI` additionally records the matching `.idb`. GCC/Clang
`-gsplit-dwarf` records the `.dwo` next to the output object. Sidecars are
restored to those resolved paths, not merely next to the primary output.

### Compiler fingerprinting

Selected with `SKIPBUILD_COMPILER_CHECK` (default `mtime`):

| Mode | Fingerprint | Trade-off |
|---|---|---|
| `mtime` | binary size + mtime + compiler version output | fast, maximally safe; reinstalling the same compiler may invalidate entries |
| `version` | compiler version output only | stable across reinstall/builds of the same version |
| `content` | SHA-256 of the compiler binary | accurate but reads the whole binary |
| `none` | omitted from key | fastest, least safe; not recommended |

The compiler type is included even when fingerprinting is disabled.

### Relevant environment

The environment hash covers only variables known to affect compilation:
`INCLUDE`, `LIB`, `LIBPATH`, `CPATH`, `C_INCLUDE_PATH`, `CPLUS_INCLUDE_PATH`,
`OBJC_INCLUDE_PATH`, `LIBRARY_PATH`, `LD_LIBRARY_PATH`, `DYLD_LIBRARY_PATH`,
`CFLAGS`, `CXXFLAGS`, `CPPFLAGS`, `LDFLAGS`, `CL`, `_CL_`, `CC`, `CXX`,
`VCINSTALLDIR`, `WINDOWSSDKDIR`, `UNIVERSALCRTSDKDIR`, `DEFINES`,
`DEFINES_DEBUG`, `DEFINES_RELEASE`, `CSTD`, `CXXSTD`, `OPTIMIZE`, and `DEBUG`.
Changing any of these creates a new key.

## Compiler and platform discovery

| Toolchain | Dependency probe | Parsing | Failure behavior |
|---|---|---|---|
| MSVC (`cl.exe`, Windows) | original args minus `/Fo*` and `/Fd*`, plus `/nologo /showIncludes /Zs`; probe sets `VSLANG=1033` to get English output | lines containing `Note: including file:` (the include text may itself contain `Note:`, so searching anywhere in the line is intentional) | non-zero exit with no dependencies => bypass cache; non-zero exit with some parsed dependencies is retained as a partial list |
| GCC / Clang (Linux, macOS) | original args minus `-c`, `-o <path>`, `-MF/-MT/-MQ <path>` (and joined forms) plus `-MM -MG` | makefile dependency syntax, joining backslash line continuations without splitting escaped backslashes | non-zero exit => bypass cache |

The probe is a syntax/preprocess-only run (`/Zs`, `-MM`). It never links or
emits an object. PCH modes are preserved in the probe arguments so the header
set matches the real compile. Link commands skip dependency discovery entirely.

### Configuration precedence

Defaults < global config < project config < environment < CLI flags. Project
config is `.skipbuild.conf` or `.skipbuild/config` found by walking up from the
project; legacy `.buildcache*` names and `BUILDCACHE_*` environment variables
are still accepted as fallbacks. `REMAKE_LOG` is a fallback for `SKIPBUILD_LOG`.

## On-disk append-only entry format

Entries live at:

```
<cache-dir>/<hash[0:2]>/<hash[2:4]>/<hash>/
  meta.json                entry metadata (atomic replace via .tmp)
  <output-name>[.zst]      primary output(s)
  <sidecar-name>[.zst]     .pdb/.idb/.dwo sidecars
  .lock                    inter-process lock file
```

- `meta.json` records toolchain ID, timestamp, logical size, compression flag,
  and sidecar name/type/hash records.
- Blobs are stored raw when zstd is unavailable or disabled by config; otherwise
  they are zstd-compressed with a `.zst` suffix. The macro
  `SKIPBUILD_HAVE_ZSTD` controls compile-time support.
- Writes use a temporary file in the entry directory and atomic replacement.
  Stale `*.tmp` files are ignored, never treated as corruption.
- A half-written entry without `meta.json` is unusable. If a store fails and no
  valid entry existed, the newly created entry directory is removed. An existing
  valid entry is left intact.
- Per-entry `.lock` files coordinate concurrent writers and remote-hit
  installs; cache-wide pruning holds the cache mutex and removes entries without
  taking the per-entry lock (so it never deletes a lock it is holding). Reads
  materialize decompressed files into a private staging directory (never inside
  the shared entry directory), and the caller releases that directory after
  copying outputs to their destinations. This keeps concurrent readers from
  clobbering each other.
- Read-only mode (`SKIPBUILD_READ_ONLY=1`) never writes to the local cache.
  Remote hits are still restored from private staging directories.
- Integrity checks cover metadata presence, non-empty artifacts, and, for
  remote downloads, SHA-256 checksums. A corrupt/truncated local entry is purged
  and reported as a miss.

## Retention and pruning

Defaults: 5 GB limit, 30-day max age, LRU eviction target 85% of the limit, and
auto-clear at 95% of the limit.

- `prune` first removes corrupted/zero-byte entries and orphaned stores.
- Entries older than `max_age_days` are removed regardless of total size.
- If usage still exceeds the eviction target, entries are removed oldest
  last-access first until usage is at or below the target.
- On store, if usage reaches `auto_clear_ratio` of the limit, the cache is
  cleared to zero instead of waiting for periodic pruning.
- Pruning is skipped entirely for read-only caches.

## Remote cache protocol

The remote is a plain HTTP(S) artifact store; skipbuild does not bundle a
server. Object layout mirrors the local hash prefixing:

```
<base-url>/<toolchain-id[0:8]>/<hash[0:2]>/<hash[2:4]>/<hash>/
  meta.json
  <hash>.<index>.zst
```

- Uploads send every artifact blob first, then `meta.json`. The metadata lists
  each artifact's original filename, server filename, SHA-256, and sidecar flag.
  A reader therefore never sees a metadata record pointing at missing uploads.
- Downloads fetch `meta.json`, fetch every listed artifact, reject unsafe path
  components, and verify each SHA-256 before installing. A missing or mismatched
  artifact makes the whole remote entry a miss; partial results are never
  restored.
- A legacy hash-named layout (`<hash>.zst` plus fixed sidecar names) is still
  readable, but new uploads use the metadata layout.
- Windows uses WinHTTP (TLS supported). Non-Windows uses a raw-socket HTTP
  client with no TLS and rejects `https://` URLs. Timeouts default to 3 s
  connect, 3 s read, and 1 retry. Authorization headers are not sent over
  plaintext HTTP unless `SKIPBUILD_REMOTE_ALLOW_INSECURE=1` is set.
- Remote failures never fail the build and never prevent a local cache hit or
  local store.

## Verification

`ctest` covers the invariants above: key determinism and path normalization,
soundness of header/flag/source changes, concurrent and multi-process access,
corrupt/truncated entry recovery, stale temp-file handling, eviction and
auto-clear, sidecar round-trips, PCH handling, response files, config
precedence, CLI argument validation, and an end-to-end compiler invocation test.
