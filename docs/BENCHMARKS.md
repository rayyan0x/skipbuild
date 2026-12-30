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
