# skipbuild ⚡

[![Build and Test](https://github.com/rayyan0x/skipbuild/workflows/Build%20and%20Test/badge.svg)](https://github.com/rayyan0x/skipbuild/actions)
[![Release](https://img.shields.io/github/v/release/rayyan0x/skipbuild)](https://github.com/rayyan0x/skipbuild/releases)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**Never compile the same C++ file twice.** skipbuild is a zero-config build cache for CMake on Windows, Linux, and macOS: it saves finished compile work and brings it back instantly when your code hasn't changed.

---

## What Problem This Solves

C++ builds recompile files that didn't change. Deleting `build/`, switching branches, or starting a fresh CI machine can turn a 3-second task into minutes of waiting.

skipbuild sits in front of your compiler, remembers every finished object file, and restores it on the next build.

## Before and After

Real benchmark — fmtlib (~50 C++ files), MSVC 19.51, Windows 11, 12-core i7:

```
Clean rebuild
  Without skipbuild   ████████████████████████  141 s
  With skipbuild      █                            3.2 s   ~44x faster

Switch branches
  Without skipbuild   ████████████████████████  141 s
  With skipbuild      █                            3.5 s   ~40x faster
```

| Scenario | Without | With | Result |
|---|---|---|---|
| First build (empty cache) | 141 s | 141 s | Same work |
| Clean rebuild | 141 s | **3.2 s** | **~44x faster** |
| Git branch switch | 141 s | **3.5 s** | **~40x faster** |
| Touch one file | 15.6 s | 15.8 s | About the same |
| No-change incremental build | 6.6 s | 10.0 s | Build system already wins here |

**Where it shines:** clean rebuilds, branch switches, deleting `build/`, and CI fresh runners. **Where it doesn't:** day-to-day no-change incremental builds.

Benchmark method and reproduction steps: [docs/BENCHMARKS.md](docs/BENCHMARKS.md) (`scripts/benchmark.ps1` / `scripts/benchmark.sh`).

| Warm clean rebuild, MSVC `/Zi` | Baseline | skipbuild | ccache 4.14.4 | sccache 0.23.0 |
|---|---:|---:|---:|---:|
| fmtlib RelWithDebInfo tests (53 compiles) | 128.5 s | **51.2 s** (53 hits) | 137.3 s (0 hits) | failed (`C1041`, shared PDB) |

Measured on Windows 10, 4-core i5-4570, MSVC 19.51, fmt commit `5c8ebf3`; method and Release/no-`/Zi` numbers: [docs/BENCHMARKS.md](docs/BENCHMARKS.md#launcher-comparison-ccache-and-sccache).

## How It Compares

| Tool | Best fit | Trade-off |
|---|---|---|
| **skipbuild** | CMake + C++ teams, especially Windows/MSVC, who want a fast local cache | Newer project, smaller ecosystem, no distributed compilation; remote cache is experimental and Windows-only |
| **ccache** | Mature general-purpose compiler cache with many storage backends | More configuration; shared/remote caching still needs a backend |
| **sccache** | Shared caches and distributed builds across large CI fleets and multiple languages | Most useful with cloud storage or remote infrastructure; heavier setup |

skipbuild focuses on one job: content-correct C++ caching with native MSVC `.pdb`/`.idb` sidecars and a single `skipbuild --init` setup for CMake/Ninja. If you need multi-language support or distributed builds, sccache is the better fit. If you want the most battle-tested general-purpose compiler cache, use ccache.

## Try It in 3 Steps

**What you need:** CMake, Ninja, and a C++ compiler.
- **Windows:** open **Developer PowerShell for VS** (or run `powershell` inside **x64 Native Tools Command Prompt for VS**). It already has the compiler and Ninja. A normal PowerShell window does not.
- **Linux:** `sudo apt install build-essential cmake ninja-build`
- **macOS:** `xcode-select --install && brew install cmake ninja`

**Step 1 — Install once**

Download the file for your system directly, check it against [`SHA256SUMS`](https://github.com/rayyan0x/skipbuild/releases/download/v0.7.3/SHA256SUMS), and put it on your `PATH` (rename it to `skipbuild.exe` on Windows):

| Platform | Download |
|---|---|
| Windows x64 | [skipbuild-windows-x64.exe](https://github.com/rayyan0x/skipbuild/releases/download/v0.7.3/skipbuild-windows-x64.exe) |
| Windows ARM64 | [skipbuild-windows-arm64.exe](https://github.com/rayyan0x/skipbuild/releases/download/v0.7.3/skipbuild-windows-arm64.exe) |
| Linux x64 | [skipbuild-linux-x64](https://github.com/rayyan0x/skipbuild/releases/download/v0.7.3/skipbuild-linux-x64) |
| Linux ARM64 | [skipbuild-linux-arm64](https://github.com/rayyan0x/skipbuild/releases/download/v0.7.3/skipbuild-linux-arm64) |
| macOS x64 | [skipbuild-macos-x64](https://github.com/rayyan0x/skipbuild/releases/download/v0.7.3/skipbuild-macos-x64) |
| macOS ARM64 | [skipbuild-macos-arm64](https://github.com/rayyan0x/skipbuild/releases/download/v0.7.3/skipbuild-macos-arm64) |

Or use the install script:

```powershell
# Windows (PowerShell 5.1+)
irm https://raw.githubusercontent.com/rayyan0x/skipbuild/main/scripts/install.ps1 | iex
```

```bash
# Linux / macOS — open a new terminal afterwards
curl -fsSL https://raw.githubusercontent.com/rayyan0x/skipbuild/main/scripts/install.sh | bash
```

Confirm it worked:

```bash
skipbuild --version      # -> skipbuild 0.7.3
```

**Step 2 — Turn it on for your project (once)**

From your project root (the folder with the top-level `CMakeLists.txt`):

```bash
skipbuild --init
```

That's it for setup. Not using CMake? Put `skipbuild` in front of your compiler, e.g. `skipbuild -- g++ -c main.cpp -o main.o`. See the [non-CMake compiler wrapper guide](docs/NON_CMAKE.md) for direct multi-file builds and GNU Make.

**Step 3 — Build twice and look for HIT**

```bash
cmake -S . -B build -G Ninja
cmake --build build                  # first build:  [skipbuild] MISS ... -> compiling...
cmake --build build --clean-first    # clean rebuild: [skipbuild] HIT ...
```

`MISS` means "compiled normally"; `HIT` means "restored from cache". A plain rebuild with no changes says `ninja: no work to do` — that is expected. Use `skipbuild --stats` to see hit rate and time saved.

## 30-Second Demo

Three-file CMake project, recorded output:

```text
# First build (cold cache)
$ cmake --build build --clean-first
[1/4] Building CXX object CMakeFiles/demo.dir/a.cpp.obj
[skipbuild] MISS 94b1f73c071a -> compiling...
[2/4] Building CXX object CMakeFiles/demo.dir/b.cpp.obj
[skipbuild] MISS a815d3903e5c -> compiling...
[3/4] Building CXX object CMakeFiles/demo.dir/main.cpp.obj
[skipbuild] MISS fc6f95d7d54e -> compiling...
[4/4] Linking CXX executable demo.exe

# Clean rebuild (warm cache)
$ cmake --build build --clean-first
[1/4] Building CXX object CMakeFiles/demo.dir/main.cpp.obj
[skipbuild] HIT fc6f95d7d54e
[2/4] Building CXX object CMakeFiles/demo.dir/a.cpp.obj
[skipbuild] HIT 94b1f73c071a
[3/4] Building CXX object CMakeFiles/demo.dir/b.cpp.obj
[skipbuild] HIT a815d3903e5c
[4/4] Linking CXX executable demo.exe
```

## How to Help Test It

No code required:

1. Run the 3 steps on one of your real projects.
2. [Open an issue](https://github.com/rayyan0x/skipbuild/issues) and tell us: **did you see `MISS` then `HIT`?**
3. If not, include your OS, compiler (`cl`, `g++`, `clang++`), exact command, and output of `skipbuild --stats`.

If you're a developer:

```bash
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --config Release --parallel
ctest --test-dir build -C Release --output-on-failure
```

All 16 tests pass on Windows, Linux, and macOS in CI. Bug reports and PRs are welcome.

## Who It's For (and Who Should Skip It)

**Great for you if:**
- Your C++ clean rebuilds or branch switches take more than a few seconds.
- You use CMake with Ninja/Make/NMake, or can put a wrapper in front of your compiler.
- You use Windows/MSVC and want native `.pdb`/`.idb` support, or work across Windows/Linux/macOS.
- You run CI and want fresh runners to start from a warm cache.

**Skip it if:**
- You expect everyday no-change incremental builds to get faster — your build system already skips those.
- You need distributed compilation across many machines (use sccache/distcc).
- Your CMake project must keep the Visual Studio generator and cannot switch to Ninja/Make/NMake.
- Your project is tiny and already compiles in a second or two.

## Supported Compilers

| Platform | Compilers tested in CI |
|---|---|
| Windows x64 / ARM64 | MSVC |
| Linux x64 | GCC, Clang (launcher smoke test) |
| Linux ARM64 | GCC |
| macOS x64 / ARM64 | Apple Clang |

Other GCC/Clang toolchains may work, but are not covered by CI yet.

## Use It in GitHub Actions

```yaml
- uses: actions/checkout@v4
- uses: rayyan0x/skipbuild@v0.7.3
- run: |
    cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
    cmake --build build --parallel
```

The action installs skipbuild, sets `CMAKE_C_COMPILER_LAUNCHER` / `CMAKE_CXX_COMPILER_LAUNCHER`, and caches `~/.cache/skipbuild` between runs. The cache key includes the commit SHA and restores the newest cache with the same prefix. Inputs: `version`, `cache-key`, `cache-dir`.

## Security

- **What the cache stores:** compiler outputs (`.obj`/`.o`), debug sidecars (`.pdb`, `.idb`, `.dwo`), and metadata (cache key, toolchain hash, timestamps). Source files are not stored.
- **Remote cache:** experimental and Windows-only; no server is bundled. Auth headers are never sent over plaintext HTTP unless `SKIPBUILD_REMOTE_ALLOW_INSECURE=1` is set explicitly. Non-Windows builds have no TLS client and reject `https://` remote URLs.
- **Untrusted artifacts:** cache entries are validated, remote artifact names are sanitized to bare filenames, remote checksums are verified, and compressed blobs are decompressed with a streaming, size-bounded reader.
- **Reporting:** [SECURITY.md](SECURITY.md) lists supported versions and private vulnerability reporting.

<details>
<summary><strong>Technical Details (for developers)</strong></summary>

### How it works

- **Cache key:** SHA-256 over source file content, every included header (found via `cl /showIncludes` or `cc -MM`), normalized include paths, canonical compiler flags (including operands such as `-arch arm64` and `-target <triple>`), compiler fingerprint/version, and relevant environment.
- **What's cached:** per-file compiles (`-c`/`/c`), precompiled headers, MSVC `/Zi` PDB and `/ZI` PDB+IDB sidecars, and GCC/Clang `-gsplit-dwarf` `.dwo` files. CMake integration sets `CMAKE_C_COMPILER_LAUNCHER` / `CMAKE_CXX_COMPILER_LAUNCHER`; the Visual Studio generator ignores these, so use Ninja/Make/NMake.
- **Link cache:** only object/library inputs, link flags, and the linker are cached. Compiler-driver commands that include sources, compile flags, or response files run natively.
- **Storage:** zstd-compressed blobs in `~/.cache/skipbuild/aa/bb/<hash>/` (Windows: `%USERPROFILE%\.cache\skipbuild`); 5 GB default, 30-day max age, LRU eviction at 85%; atomic writes, file locks, and integrity checks.
- **Failure mode:** fail-open — any cache error falls back to running the native compiler, never breaking the build.

### Build from source

Requires CMake 3.24+ and a C++20 compiler (MSVC 19.30+, GCC 11+, or Clang 13+); zstd is fetched during configure.

```bash
git clone https://github.com/rayyan0x/skipbuild.git && cd skipbuild
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build --config Release --parallel
cmake --install build --config Release
```

### Common settings

Precedence: CLI flags > environment variables > config file (`.skipbuild.conf`).

| Purpose | Setting |
|---|---|
| Cache directory | `SKIPBUILD_DIR` / `--cache-dir` |
| Max size / max age | `SKIPBUILD_MAX_SIZE` (5G) / `SKIPBUILD_MAX_AGE` (30 days) |
| Compression / read-only | `SKIPBUILD_COMPRESSION` / `SKIPBUILD_READ_ONLY` |
| Compiler fingerprint | `SKIPBUILD_COMPILER_CHECK=mtime\|version\|content\|none` |
| Disable entirely | `SKIPBUILD_DISABLE=1` |
| Logging | `SKIPBUILD_LOG=debug\|info\|warn\|error\|none`, `SKIPBUILD_LOG_FILE=<path>` |
| Remote cache | `SKIPBUILD_REMOTE_URL`, `SKIPBUILD_REMOTE_AUTH_HEADER`, `SKIPBUILD_REMOTE_VERIFY_SSL`, `SKIPBUILD_REMOTE_READ_ONLY` |

Other CLI commands: `skipbuild --stats`, `--clear-stats`, `--clean`, `--init [CMakeLists.txt] [--dry-run]`, `--remote-stats`, `--version`, `--help`.

Remote caching uses a plain HTTP(S) artifact endpoint (`PUT`/`GET`/`HEAD`; no server is bundled), verifies artifact checksums, and never sends an auth header over plaintext HTTP unless `SKIPBUILD_REMOTE_ALLOW_INSECURE=1` is set. Non-Windows builds have no TLS client and reject `https://` remote URLs. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for cache-key invariants, dependency discovery per compiler, on-disk layout, eviction, and the remote protocol.

### Supported build environments

Windows/MSVC is the primary platform with native PDB/IDB sidecar support; see [Supported Compilers](#supported-compilers) for the CI matrix.

### If something looks off

- **`skipbuild` not found:** open a new terminal, or run `source ~/.zshrc` / `source ~/.bashrc` (Windows: reopen the window).
- **No `MISS`/`HIT` under CMake:** configure with `-G Ninja` (or Make/NMake) and check configure output for `skipbuild not found on PATH`.
- **Cache always misses:** the compiler must be on `PATH` and be the same compiler each time. A compiler update intentionally invalidates the cache (`SKIPBUILD_COMPILER_CHECK=content` keeps keys stable across re-installs of the same binary).
- **Whole cache clears after compiler update:** expected — keys include the compiler fingerprint so stale objects are never reused.
- **Noisy diagnostics:** set `SKIPBUILD_LOG=debug`.

See [CHANGELOG.md](CHANGELOG.md), [SECURITY.md](SECURITY.md), and [LICENSE](LICENSE) (MIT).

</details>
