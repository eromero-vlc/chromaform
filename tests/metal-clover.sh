#!/bin/bash
# Check MetalClover preparation and package ordering without compiling.
set -eo pipefail
repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
script="$repo_dir/chromaform"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT
sed -n '/^validate_metal_backend() {/,/^}/p' "$script" > "$test_dir/helpers.sh"
sed -n '/^prepare_metal_shaders() {/,/^# Add extra flags/{ /^# Add extra flags/d; p; }' "$script" >> "$test_dir/helpers.sh"
source "$test_dir/helpers.sh"
# Parse the public command exactly as chromaform does.
sed -n '/^n=\$#/,/^# Prompting/{ /^# Prompting/d; p; }' "$script" > "$test_dir/parse.sh"
action=update
set -- --devel-datalib-reorg --mpi=yes --blas=accelerate metal_clover chroma CC=mpicc CXX=mpicxx
source "$test_dir/parse.sh"
[ "$metal_clover:$chroma:$use_mpi:$use_blas" = update:update:yes:accelerate ]
grep -q '^metal_clover *https://github.com/JeffersonLab/MetalClover.git main$' "$script"
grep -q '^\$metal_clover \$metal_clover_src$' "$script"
uname() { case "$1" in -s) echo "$test_host";; -m) echo "$test_machine";; esac; }
reset() {
 test_host=Darwin test_machine=arm64 metal_clover=update metal_home=''
 chroma=update use_arch=cpu use_devel_datalib_reorg=yes use_qdpjit=nop use_float=nop
}
reset
validate_metal_backend
chroma=''
validate_metal_backend
for invalid in linux intel branch jit float conflict; do
 reset
 case "$invalid" in
 linux) test_host=Linux;; intel) test_machine=x86_64;; branch) use_devel_datalib_reorg=nop;;
 jit) use_qdpjit=yes;; float) use_float=yes;; conflict) metal_home="$test_dir";;
 esac
 if validate_metal_backend >/dev/null 2>&1; then echo "Accepted $invalid" >&2; exit 1; fi
done
# Shader embedding preserves byte order, including a missing final newline.
mkdir "$test_dir/prototype"
cd "$test_dir/prototype"
printf '\tpython3 embed_shaders.py $@\n' > Makefile
for shader in kernels bicgstab clover multigrid sparse_coarse compact_clover mg_real_tune packed_clover; do
 printf '%s\n' "$shader" > "$shader.metal"
done
printf 'last' > packed_clover.metal
prepare_metal_shaders "$PWD"
sh embed-shaders.sh output.hpp
{
 printf 'namespace MetalCloverEnv {\nstatic const char metalclover_shader[] = R"MC_SHADER(\n'
 printf 'kernels\n\nbicgstab\n\nclover\n\nmultigrid\n\nsparse_coarse\n\ncompact_clover\n\nmg_real_tune\n\nlast'
 printf ')MC_SHADER";\n} // namespace MetalCloverEnv\n'
} > expected.hpp
cmp expected.hpp output.hpp
! grep -q python Makefile
printf ')MC_SHADER"' > kernels.metal
if sh embed-shaders.sh rejected.hpp >/dev/null 2>&1; then exit 1; fi
# Run the actual install block with fake make; no compiler or clone runs.
awk '/^\tmetal_clover_install=/ {selected=1; print "if [ -n \"$metal_clover\" ]; then"}
selected && /^if \[ x\$\{chroma\}x != xx \]; then/ {exit}
selected {print}' "$script" > "$test_dir/install-run.sh"
reset
srcdir="$test_dir/src" builddir="$test_dir/build" installdir="$test_dir/install"
metal_clover_src=metal_clover do_cleaning=nop MAKE_JN=2
mkdir -p "$srcdir/metal_clover/metal-bsr-prototype"
printf '\tpython3 embed_shaders.py $@\n' > "$srcdir/metal_clover/metal-bsr-prototype/Makefile"
cat > "$test_dir/fake-make" <<'MAKE'
#!/bin/sh
[ -z "${CXX+x}" ] && [ -z "${CXXFLAGS+x}" ] || exit 1
printf '%s\n' "$*" >> "$METAL_TEST_LOG"
for arg do case "$arg" in PREFIX=*) mkdir -p "${arg#PREFIX=}";; esac; done
MAKE
chmod +x "$test_dir/fake-make"
MYMAKE="$test_dir/fake-make"
export METAL_TEST_LOG="$test_dir/make.log"
run() { "$@"; }
info() { :; }
export CC=mpicc CXX=mpicxx CXXFLAGS=-DSUPERBBLAS_USE_MPI
source "$test_dir/install-run.sh"
[ "$metal_home" = "$installdir/metal_clover" ]
[ "$CXX" = mpicxx ] && [ "$CXXFLAGS" = -DSUPERBBLAS_USE_MPI ]
grep -q '^library -j 2 CXX=xcrun clang++$' "$METAL_TEST_LOG"
grep -q '^install PREFIX=.* CXX=xcrun clang++$' "$METAL_TEST_LOG"
source "$test_dir/install-run.sh"
[ "$(wc -l < "$METAL_TEST_LOG" | tr -d ' ')" = 2 ]
do_cleaning=yes metal_clover=clean
source "$test_dir/install-run.sh"
[ ! -d "$srcdir/metal_clover" ] && [ ! -d "$builddir/metal_clover" ] && [ ! -d "$installdir/metal_clover" ]
printf 'MetalClover validation, shell embedding, isolated install/reuse/clean, and MPI flag preservation passed; no builds run\n'
