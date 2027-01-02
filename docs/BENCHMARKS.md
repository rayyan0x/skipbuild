# Benchmarks

The numbers in the README are a historical run of the benchmark method below,
not a guarantee for every machine or project.

## What the benchmark measures

`scripts/benchmark.ps1` (Windows) and `scripts/benchmark.sh` (Linux/macOS)
measure three full clean builds of the same CMake project:

1. **Baseline clean build** — no compiler launcher, separate empty build tree.
2. **First skipbuild build** — empty cache and a separate empty build tree.
   This should be roughly equal to the baseline.
3. **Warm-cache clean rebuild** — same build tree and cache as step 2.

Each measurement runs `cmake --build <dir> --clean-first --parallel` and times
only the build, not configure. The scripts also count `[skipbuild] ... HIT`
lines in the warm rebuild log so you can confirm the cache was used.

The benchmark is intentionally end-to-end: it measures launcher overhead,
dependency discovery, cache lookup, artifact restore, and cache writes, not a
synthetic hash or copy operation.

## Reproduce the fmtlib run

The README table was measured on Windows 11, a 12-core i7, MSVC 19.51, with
fmtlib (~50 C++ source files). The exact fmtlib commit was not recorded for
that early run; pin a tag or commit when comparing your own results.

```powershell
# Windows, from a Developer PowerShell for VS
git clone https://github.com/fmtlib/fmt.git $env:TEMP\fmt
git -C $env:TEMP\fmt rev-parse HEAD
.\scripts\benchmark.ps1 $env:TEMP\fmt -CMakeArgs "-DFMT_TEST=OFF","-DFMT_DOC=OFF"
```

```bash
# Linux / macOS
git clone https://github.com/fmtlib/fmt.git /tmp/fmt
git -C /tmp/fmt rev-parse HEAD
./scripts/benchmark.sh /tmp/fmt -- -DFMT_TEST=OFF -DFMT_DOC=OFF
```

Requirements: CMake, Ninja, the compiler toolchain for your shell, and
`skipbuild` on `PATH` (or pass `-Skipbuild` / set `SKIPBUILD`). On Windows use
the **x64 Native Tools Command Prompt for VS** or a **Developer PowerShell for
VS**; a normal PowerShell window may not have `cl` or `ninja`.

Each run prints a table and writes logs plus `results.json` under a fresh
temporary benchmark directory. Pass `-BenchDir` (PowerShell) or set `BENCH_DIR`
(bash) to keep the logs somewhere specific; the directory must not already
exist.

## Launcher comparison: ccache and sccache

Measured on 2027-01-02 on Windows 10 Pro (19045), a 4-core Intel i5-4570 with
8 GB RAM, CMake 4.4.3, Ninja, MSVC 19.51.36260, and fmt commit `5c8ebf3`
(fmt 12.2.2) with its test suite enabled (`FMT_TEST=ON`, 53 compile steps per
build). Each launcher used its own build tree and cache directory. Configure
time is excluded; the warm measurement runs
`cmake --build <dir> --clean-first --parallel`.

`RelWithDebInfo` uses MSVC's default `/Zi` shared PDB
(`/O2 /Ob1 /DNDEBUG -MD -Zi -FS`), the case where ccache and sccache differ from
skipbuild:

| Launcher | First build (empty cache) | Warm clean rebuild | Second-build cache hits |
|---|---:|---:|---:|
| Baseline (no launcher) | 133.1 s | 128.5 s | — |
| skipbuild 0.7.2 | 180.9 s | **51.2 s** | 53 |
| ccache 4.14.4 | 130.0 s | 137.3 s | 0 (`/Zi` uncacheable) |
| sccache 0.23.0 | failed (`C1041`) | — | 0 (`shared pdb`) |

ccache reported all 106 compile calls across the two builds uncacheable (0
cacheable), because MSVC's `/Zi` shared PDB is not supported for caching.
sccache reported `shared pdb` as non-cacheable on a single-file check and failed
the parallel build with `C1041: cannot open program database` even though CMake
passed `/FS`. Its documentation recommends
`CMAKE_MSVC_DEBUG_INFORMATION_FORMAT=Embedded` (`/Z7`) for MSVC with CMake
3.25+, which changes the debug-information format.

For contrast, `Release` on this machine does not use `/Zi` (`/O2 /Ob2 /DNDEBUG
-MD`), so ccache and sccache do cache and are faster on this workload:
baseline 153.4 s, skipbuild 58.6 s (53 hits), ccache 8.6-9.5 s (53/53 hits),
sccache 5.7-9.1 s (53/53 hits). skipbuild's differentiator is not raw warm-build
speed when `/Zi` is off; it is native `/Zi`/`/ZI` PDB and IDB sidecar caching
on MSVC plus a single executable with zstd linked in.

## Scenarios in the README

- **First build (empty cache):** step 2 above.
- **Clean rebuild:** step 1 versus step 3 above.
- **Switch branches:** warm the cache on branch A, switch to branch B and build
  both ways, then switch back. A clean rebuild after switching is approximated
  by the clean-rebuild benchmark; files whose contents differ between branches
  are recompiled only the first time each branch is seen.
- **Touch one file / no-change incremental build:** these are controlled by the
  build system (Ninja), not by skipbuild. Launcher overhead can make an unchanged
  incremental build slightly slower; skipbuild is aimed at clean builds, branch
  switches, and fresh CI runners.

## Reporting results

To make a benchmark comparable, include:

- skipbuild version (`skipbuild --version`) and project commit;
- OS, CPU core count, compiler and version (`cl`, `g++ --version`, or
  `clang++ --version`);
- CMake generator and build type;
- whether you used the scripts in this repository;
- all timings and the warm-cache `HIT` count.

Run the benchmark more than once on a quiet machine. The baseline and warm-cache
builds both benefit from the OS file cache; compare relative speedup and avoid
reporting a sub-second build as a meaningful large speedup.
