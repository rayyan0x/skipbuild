// Verifies that the cache key actually depends on everything that affects the
// compiled object: preprocessor defines, language-standard and other flags, and
// the content of transitively-included headers.
#include "core.hpp"
#include <iostream>
#include <fstream>
#include <filesystem>
#include <vector>
#include <string>

namespace fs = std::filesystem;

static std::optional<skipbuild::CompileCommand> parse_for(
    const std::string& compiler, const std::vector<std::string>& args) {
    std::vector<std::string> full;
    full.push_back(compiler);
    full.insert(full.end(), args.begin(), args.end());

    std::vector<char*> argv;
    argv.reserve(full.size());
    for (auto& a : full) argv.push_back(const_cast<char*>(a.c_str()));

    return skipbuild::parse_compile_command(static_cast<int>(argv.size()), argv.data());
}

static std::optional<skipbuild::LinkerCommand> parse_linker_for(
    const std::string& linker, const std::vector<std::string>& args) {
    std::vector<std::string> full;
    full.push_back(linker);
    full.insert(full.end(), args.begin(), args.end());

    std::vector<char*> argv;
    argv.reserve(full.size());
    for (auto& a : full) argv.push_back(const_cast<char*>(a.c_str()));

    return skipbuild::parse_linker_command(static_cast<int>(argv.size()), argv.data());
}

static skipbuild::CacheKey key_for(const std::string& compiler,
                                   const std::vector<std::string>& args) {
    auto cmd = parse_for(compiler, args);
    if (!cmd) {
        std::cerr << "parse_compile_command failed for " << compiler << "\n";
        std::exit(2);
    }
    return skipbuild::Cache::compute_key_from_command(*cmd);
}

int main() {
    int failures = 0;
    auto check = [&](bool cond, const char* msg) {
        if (cond) {
            std::cout << "PASS: " << msg << "\n";
        } else {
            std::cerr << "FAIL: " << msg << "\n";
            ++failures;
        }
    };

    // Defines must change the key (attached GCC and MSVC forms).
    check(key_for("fake-g++.exe", {"-c", "a.cpp", "-DFOO=1"}).hash !=
          key_for("fake-g++.exe", {"-c", "a.cpp", "-DFOO=2"}).hash,
          "GCC -DFOO=1 vs -DFOO=2 produce different keys");

    check(key_for("fake-cl.exe", {"/c", "a.cpp", "/DFOO=1"}).hash !=
          key_for("fake-cl.exe", {"/c", "a.cpp", "/DFOO=2"}).hash,
          "MSVC /DFOO=1 vs /DFOO=2 produce different keys");

    // Separate-form define.
    check(key_for("fake-g++.exe", {"-c", "a.cpp", "-D", "FOO=1"}).hash !=
          key_for("fake-g++.exe", {"-c", "a.cpp", "-D", "FOO=2"}).hash,
          "GCC separate -D FOO=1 vs FOO=2 produce different keys");

    // Options whose operand is a separate argv element must key that operand.
    check(key_for("fake-g++.exe", {"-c", "a.cpp", "-arch", "arm64"}).hash !=
          key_for("fake-g++.exe", {"-c", "a.cpp", "-arch", "x86_64"}).hash,
          "GCC -arch arm64 vs -arch x86_64 produce different keys");
    check(key_for("fake-g++.exe", {"-c", "a.cpp", "-target", "aarch64-linux-gnu"}).hash !=
          key_for("fake-g++.exe", {"-c", "a.cpp", "-target", "x86_64-linux-gnu"}).hash,
          "Clang -target values produce different keys");
    check(key_for("fake-g++.exe", {"-c", "a.cpp", "-Xclang", "-fno-exceptions"}).hash !=
          key_for("fake-g++.exe", {"-c", "a.cpp", "-Xclang", "-fexceptions"}).hash,
          "Clang -Xclang values produce different keys");
    check(key_for("fake-g++.exe", {"-c", "a.cpp", "-x", "c++"}).hash !=
          key_for("fake-g++.exe", {"-c", "a.cpp", "-x", "c"}).hash,
          "GCC -x language operands produce different keys");
    check(key_for("fake-cl.exe", {"/c", "a.cpp", "/FI", "one.h"}).hash !=
          key_for("fake-cl.exe", {"/c", "a.cpp", "/FI", "two.h"}).hash,
          "MSVC /FI values produce different keys");

    // Language-standard flags must change the key.
    check(key_for("fake-cl.exe", {"/c", "a.cpp", "/std:c++17"}).hash !=
          key_for("fake-cl.exe", {"/c", "a.cpp", "/std:c++20"}).hash,
          "MSVC /std:c++17 vs /std:c++20 produce different keys");

    // Other previously-unhashed flags must change the key.
    check(key_for("fake-g++.exe", {"-c", "a.cpp", "-O2", "-pthread"}).hash !=
          key_for("fake-g++.exe", {"-c", "a.cpp", "-O2"}).hash,
          "GCC -pthread changes the key");

    check(key_for("fake-cl.exe", {"/c", "a.cpp", "/MD"}).hash !=
          key_for("fake-cl.exe", {"/c", "a.cpp", "/MT"}).hash,
          "MSVC /MD vs /MT produce different keys");

    // Determinism: identical commands produce identical keys.
    check(key_for("fake-g++.exe", {"-c", "a.cpp", "-DFOO=1"}).hash ==
          key_for("fake-g++.exe", {"-c", "a.cpp", "-DFOO=1"}).hash,
          "identical commands produce identical keys");

    // Order sensitivity: -D/-U and include order are semantically significant, so
    // reordering them must change the key.
    check(key_for("fake-g++.exe", {"-c", "a.cpp", "-DFOO", "-UFOO"}).hash !=
          key_for("fake-g++.exe", {"-c", "a.cpp", "-UFOO", "-DFOO"}).hash,
          "GCC -DFOO -UFOO vs -UFOO -DFOO produce different keys");

    check(key_for("fake-g++.exe", {"-c", "a.cpp", "-I", "inc1", "-I", "inc2"}).hash !=
          key_for("fake-g++.exe", {"-c", "a.cpp", "-I", "inc2", "-I", "inc1"}).hash,
          "GCC include order affects the key");

    // Header dependencies: changing header content must change the key.
    fs::path dir = fs::temp_directory_path() / "skipbuild_key_soundness";
    std::error_code ec;
    fs::remove_all(dir, ec);
    fs::create_directories(dir, ec);
    fs::path header = dir / "h.h";
    fs::path source = dir / "a.cpp";
    { std::ofstream(source) << "#include \"h.h\"\nint f(){return 0;}\n"; }
    { std::ofstream(header) << "#define V 1\n"; }

    auto key_with_deps = [&](const std::vector<std::string>& deps) {
        std::vector<std::string> full = {"fake-g++.exe", "-c", source.string()};
        std::vector<char*> argv;
        for (auto& a : full) argv.push_back(const_cast<char*>(a.c_str()));
        auto cmd = skipbuild::parse_compile_command(static_cast<int>(argv.size()), argv.data());
        cmd->dependencies = deps;
        return skipbuild::Cache::compute_key_from_command(*cmd);
    };

    auto k1 = key_with_deps({header.string()});
    { std::ofstream(header) << "#define V 2\n"; }
    auto k2 = key_with_deps({header.string()});
    check(k1.hash != k2.hash, "header content change invalidates the key");

    // Same header content -> same key (stability).
    auto k3 = key_with_deps({header.string()});
    check(k2.hash == k3.hash, "unchanged header keeps the key stable");

    // Absolute POSIX paths start with '/', which must not be mistaken for MSVC
    // flags (/D..., /U..., /I..., /F...). Regression: a source under /Users was
    // parsed as a /U define and every macOS compile bypassed the cache.
    {
        std::vector<std::string> full = {
            "c++", "-c", "-I", "/Users/dev/project",
            "/Users/dev/project/a.cpp", "-o", "a.o"};
        std::vector<char*> argv;
        for (auto& a : full) argv.push_back(const_cast<char*>(a.c_str()));
        auto cmd = skipbuild::parse_compile_command(static_cast<int>(argv.size()), argv.data());
        check(cmd.has_value(), "absolute POSIX source path is recognized as a compile command");
        if (cmd) {
            check(cmd->source == "/Users/dev/project/a.cpp",
                  "absolute POSIX source path is not swallowed as an MSVC /U or /D flag");
            check(cmd->includes.size() == 1 && cmd->includes[0] == "/Users/dev/project",
                  "absolute POSIX -I directory is parsed as an include dir");
        }
    }

    // -gsplit-dwarf must record its .dwo sidecar instead of being swallowed by
    // the generic -g branch.
    {
        auto cmd = parse_for("fake-g++.exe", {"-c", "a.cpp", "-gsplit-dwarf", "-o", "a.o"});
        check(cmd.has_value() && cmd->has_debug_info,
              "-gsplit-dwarf is recognized as a debug compile");
        check(cmd.has_value() && cmd->expected_sidecars.size() == 1 &&
              cmd->expected_sidecar_types.size() == 1 &&
              cmd->expected_sidecars[0].filename() == "a.dwo" &&
              cmd->expected_sidecar_types[0] == skipbuild::SidecarType::DWO,
              "-gsplit-dwarf records a.dwo as a DWO sidecar");
    }

    // MSVC debug sidecars: /Fd directory, explicit PDB file, default PDB name,
    // and /ZI's matching .idb.
    {
        auto cmd = parse_for("fake-cl.exe", {"/c", "a.cpp", "/Zi", "/Fdobjdir/"});
        check(cmd.has_value() && cmd->expected_sidecars.size() == 1 &&
              cmd->expected_sidecars[0] == fs::path("objdir") / "vc140.pdb" &&
              cmd->expected_sidecar_types[0] == skipbuild::SidecarType::PDB,
              "MSVC /Fd directory records objdir/vc140.pdb");

        auto explicit_pdb = parse_for("fake-cl.exe", {"/c", "a.cpp", "/Zi", "/Fdfoo.pdb"});
        check(explicit_pdb.has_value() && explicit_pdb->expected_sidecars.size() == 1 &&
              explicit_pdb->expected_sidecars[0].filename() == "foo.pdb",
              "MSVC /Fdfoo.pdb records foo.pdb");

        auto default_pdb = parse_for("fake-cl.exe", {"/c", "a.cpp", "/Zi"});
        check(default_pdb.has_value() && default_pdb->expected_sidecars.size() == 1 &&
              default_pdb->expected_sidecars[0].filename() == "vc140.pdb",
              "MSVC /Zi defaults to vc140.pdb");

        auto idb = parse_for("fake-cl.exe", {"/c", "a.cpp", "/ZI", "/Fdobjdir/"});
        check(idb.has_value() && idb->expected_sidecars.size() == 2 &&
              idb->expected_sidecar_types[0] == skipbuild::SidecarType::PDB &&
              idb->expected_sidecar_types[1] == skipbuild::SidecarType::IDB &&
              idb->expected_sidecars[1].filename() == "vc140.idb",
              "MSVC /ZI records matching vc140.pdb and vc140.idb sidecars");
    }

    // Direct compile-and-link commands must bypass the linker cache (the link
    // key cannot hash source contents/headers). Object-only links stay cached.
    {
        auto direct = parse_linker_for("fake-g++.exe", {"main.cpp", "-o", "app"});
        check(!direct.has_value(),
              "direct GCC compile-and-link bypasses the linker cache");

        auto with_define = parse_linker_for("fake-g++.exe", {"-DFOO=1", "main.o", "-o", "app"});
        check(!with_define.has_value(),
              "GCC link with compile options bypasses the linker cache");

        auto rsp = parse_linker_for("fake-g++.exe", {"@args.rsp", "-o", "app"});
        check(!rsp.has_value(), "linker response files bypass the linker cache");

        auto objects = parse_linker_for("fake-g++.exe", {"a.o", "b.o", "-o", "app"});
        check(objects.has_value() && objects->inputs.size() == 2,
              "object-only link command stays linker-cacheable");
    }

    fs::remove_all(dir, ec);

    if (failures) {
        std::cerr << failures << " check(s) failed\n";
        return 1;
    }
    std::cout << "All key-soundness checks passed\n";
    return 0;
}
