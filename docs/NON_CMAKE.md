# Using skipbuild without CMake

You can use skipbuild directly with a compiler or in a GNU Make project. These
examples use Bash, GCC (`g++`), and GNU Make on Linux. Install skipbuild first
and make sure `skipbuild --version` succeeds.

## Direct multi-file build

Create a fresh working directory and cache so the first compile is cold:

```bash
workdir="$(mktemp -d)"
cd "$workdir"
export SKIPBUILD_DIR="$PWD/.skipbuild-cache"
cat > answer.h <<'EOF'
int answer();
EOF
cat > answer.cpp <<'EOF'
#include "answer.h"
int answer() { return 42; }
EOF
cat > main.cpp <<'EOF'
#include "answer.h"
int main() { return answer() == 42 ? 0 : 1; }
EOF
```

Compile each translation unit separately and then link the objects:

```bash
skipbuild -- g++ -c answer.cpp -o answer.o
skipbuild -- g++ -c main.cpp -o main.o
g++ answer.o main.o -o demo
./demo
```

Expect a `MISS` for each compilation. Remove the build outputs (not the
cache) and repeat the exact commands:

```bash
rm -f answer.o main.o demo
skipbuild -- g++ -c answer.cpp -o answer.o
skipbuild -- g++ -c main.cpp -o main.o
g++ answer.o main.o -o demo
./demo
skipbuild --stats
```

Expect a `HIT` for each compile. The executable links normally because
skipbuild caches individual compilation steps (`-c`), not linking.

## GNU Make

In the same directory, create this `Makefile` (each recipe line begins with a
tab):

```makefile
CXX = g++
LINK_CXX = g++

demo: answer.o main.o
	$(LINK_CXX) answer.o main.o -o $@

answer.o: answer.cpp answer.h
	$(CXX) -c answer.cpp -o $@

main.o: main.cpp answer.h
	$(CXX) -c main.cpp -o $@

.PHONY: clean
clean:
	rm -f answer.o main.o demo
```

For a separate cold Make build, select a different cache directory:

```bash
export SKIPBUILD_DIR="$PWD/.skipbuild-make-cache"
make clean
make CXX='skipbuild -- g++' LINK_CXX=g++
./demo
make clean
make CXX='skipbuild -- g++' LINK_CXX=g++
./demo
skipbuild --stats
```

The single quotes make the entire wrapper command the value of Make's `CXX`
variable. Make expands it into `skipbuild -- g++` in each compile recipe.
The separate `LINK_CXX` keeps the link command unwrapped. Expect two
`MISS` messages before the first link and two `HIT` messages on the clean
rebuild. A plain `make` without cleaning may skip compilation completely; that
is normal incremental behavior, not a cache hit.

### Set the wrapper in the Makefile instead

If this is your project's usual compiler command, replace the `CXX` assignment
in the Makefile above with:

```makefile
CXX = skipbuild -- g++
LINK_CXX = g++
```

Now run plain `make` without a command-line compiler override. Use another
fresh cache to see the same cold and warm results:

```bash
export SKIPBUILD_DIR="$PWD/.skipbuild-make-inline-cache"
make clean
make
./demo
make clean
make
./demo
skipbuild --stats
```

The two cold compilations should be `MISS` and the two warm compilations
should be `HIT`. Linking continues to use the unwrapped `LINK_CXX`.
