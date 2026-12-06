#!/bin/bash
# Check Accelerate routing and isolation without compiling any packages.
set -euo pipefail
repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT
script="$repo_dir/chromaform"
sed -n '/^configure_accelerate_backend() {/,/^}/p' "$script" > "$test_dir/backend.sh"
source "$test_dir/backend.sh"
uname() { printf '%s\n' "$test_host"; }
reset_backend() {
    test_host=Darwin use_blas=accelerate use_arch=cpu use_mpi=nop openblas=''
    CXXFLAGS='-O2 -std=c++20' LDFLAGS='-L/keep' LIBS='-lomp' blas_suffix=''
    CC=clang CXX=clang++
}
reset_backend
configure_accelerate_backend
[ "$CC" = clang ] && [ "$CXX" = clang++ ]
[ "$LDFLAGS" = '-L/keep -framework Accelerate' ]
[ "$LIBS" = '-lomp' ]
[ "$CXXFLAGS" = '-O2 -std=c++20 -DSUPERBBLAS_USE_CBLAS' ]
[ "$blas_suffix" = -accelerate ]
configure_accelerate_backend
[ "$LDFLAGS" = '-L/keep -framework Accelerate' ]
[ "$CXXFLAGS" = '-O2 -std=c++20 -DSUPERBBLAS_USE_CBLAS' ]
reset_backend
use_mpi=yes CC=mpicc CXX=mpicxx
configure_accelerate_backend
[ "$CC" = mpicc ] && [ "$CXX" = mpicxx ]
[ "$blas_suffix" = -accelerate ]
for scenario in linux cuda hip openblas; do
    reset_backend
    case "$scenario" in
        linux) test_host=Linux;;
        cuda) use_arch=cuda;;
        hip) use_arch=hip;;
        openblas) openblas=update;;
    esac
    if configure_accelerate_backend > "$test_dir/rejected.log" 2>&1; then
        echo "Accelerate must reject $scenario" >&2; exit 1
    fi
done
reset_backend
use_blas=openblas
configure_accelerate_backend
[ "$blas_suffix" = '' ] && [ "$LDFLAGS" = -L/keep ]
[ "$CXXFLAGS" = '-O2 -std=c++20' ]

# Execute the actual backend-option selection snippets.
awk '/# Honor the selected backend/ { selected=1 }
selected { print }
selected && /^[ \t]*esac$/ { exit }' "$script" > "$test_dir/tensor.sh"
awk '/^[ \t]*hadron_extra=""/ { selected=1 }
selected { print }
selected && /^[ \t]*esac$/ { exit }' "$script" > "$test_dir/hadron.sh"
reset_backend
configure_accelerate_backend
tensor_extra_opts=''
source "$test_dir/tensor.sh"
[ "$tensor_extra_opts" = ' --with-backend=veclib' ]
source "$test_dir/hadron.sh"
[ "$hadron_extra" = ' --enable-macos-blas' ]

# Check the real install-name assignments, not copies of their logic.
use_devel_datalib_reorg=yes use_superb=yes use_superb_next=nop
superbblas_src=superbblas datalib_src=datalib-devel-datalib-reorg
adat_src=adat-devel-datalib-reorg hadron_src=hadron
colorvec_src=colorvec-devel-datalib-reorg redstar_src=redstar-devel-datalib-reorg
for package in tensor superbblas datalib adat hadron colorvec redstar; do
    awk -v name="$package" '
        $0 ~ "^[\t]" name "_install=" { selected=1 }
        selected && /^[\t]sdir=/ { exit }
        selected { print }
    ' "$script" > "$test_dir/install-$package.sh"
    source "$test_dir/install-$package.sh"
    eval 'chosen=${'"$package"'_install}'
    case "$chosen" in *-accelerate*) ;; *) echo "Backend isolation missing for $package" >&2; exit 1;; esac
done
[ "$tensor_install" = tensor-accelerate ]
[ "$superbblas_install" = superbblas-cpu-serial-accelerate ]
[ "$datalib_install" = datalib-devel-datalib-reorg-serial-accelerate ]
[ "$adat_install" = adat-devel-datalib-reorg-superbblas-serial-accelerate ]
[ "$hadron_install" = hadron-cpu-accelerate ]

# Accelerate must not queue an OpenBLAS build in the dependency closure.
awk '/use_blas == openblas.*openblas=/ { print }' "$script" > "$test_dir/dependencies.sh"
tensor=update superbblas=update primme='' mgproto='' chroma='' openblas=''
source "$test_dir/dependencies.sh" || :
[ "$openblas" = '' ]
awk '/^cmake_blas_static=ON/ { selected=1 }
selected { print }
selected && /^CMAKE_EXTRA_FLAGS=/ { exit }' "$script" > "$test_dir/cmake.sh"
cmake_blas_extra='' CMAKE_EXTRA_FLAGS=''
source "$test_dir/cmake.sh"
case "$CMAKE_EXTRA_FLAGS" in *'-DBLA_STATIC=OFF -DBLA_VENDOR=Apple'*) ;; *) exit 1;; esac
# Existing backend choices retain their options and unsuffixed installation names.
use_blas=openblas blas_suffix='' tensor_extra_opts=''
installdir=/install openblas_install=openblas
source "$test_dir/tensor.sh"
[ "$tensor_extra_opts" = ' --with-openblas=/install/openblas' ]
source "$test_dir/install-tensor.sh"
[ "$tensor_install" = tensor ]
printf 'Accelerate platform checks, linker flags, backend routing, dependency closure, and install isolation passed; no builds run\n'

# MPI consumers get backend-specific caches; datalib keeps its serial cache.
use_mpi=yes use_qdpjit=nop quda='' use_arch=cpu
for package in qmp primme; do
    awk -v name="$package" '
        $0 ~ "^[\t]" name "_install=" { selected=1 }
        selected && /^[\t]sdir=/ { exit }
        selected { print }
    ' "$script" > "$test_dir/install-$package.sh"
done
awk '/^\t\tqdp_install=/ { selected=1 }
selected && /^\t\tbdir=/ { exit }
selected { print }' "$script" > "$test_dir/qdp-loop.sh"
awk '/^\tqdp_install=".*-nd4"/ { selected=1 }
selected && /^\tif \[ \$use_qdpjit == yes/ { exit }
selected { print }' "$script" > "$test_dir/qdp-aliases.sh"
qdp_src=qdpxx-devel-datalib-reorg qdp_prec=double
for blas_suffix in '' -accelerate; do
    source "$test_dir/install-qmp.sh"
    source "$test_dir/install-primme.sh"
    [ "$qmp_install" = "qmp-mpi${blas_suffix}" ]
    [ "$primme_install" = "primme-cpu${blas_suffix}" ]
    for use_qdp_cmake in nop yes; do
        for qdp_nd in 3 4; do
            source "$test_dir/qdp-loop.sh"
            loop_install=$qdp_install
            source "$test_dir/qdp-aliases.sh"
            if [ "$qdp_nd" = 3 ]; then
                [ "$loop_install" = "$qdp3d_install" ]
            else
                [ "$loop_install" = "$qdp_install" ]
            fi
            case "$loop_install" in *"nd${qdp_nd}"*"$blas_suffix") ;; *) exit 1;; esac
        done
    done
done
blas_suffix=-accelerate
source "$test_dir/install-superbblas.sh"
source "$test_dir/install-datalib.sh"
[ "$superbblas_install" = superbblas-cpu-mpi-accelerate ]
[ "$datalib_install" = datalib-devel-datalib-reorg-serial-accelerate ]

# Evaluate Chroma's actual dependency closure without installing anything.
awk '/^# Process dependencies/ { selected=1; next }
selected && /^# QDP-JIT has/ { exit }
selected { print }' "$script" > "$test_dir/chroma-dependencies.sh"
chroma=update use_mg=nop use_gmp=gmp-system
qdp='' qmp='' quda='' cpm='' mugiq='' mgproto='' qphix='' primme=''
superbblas='' redstardl='' datalib='' adat='' colorvec='' redstar=''
hadron='' tensor='' analysis='' hdf5='' gsl='' laplace_eigs='' harom='' gcc='' eigen=''
source "$test_dir/chroma-dependencies.sh" || :
[ "$qdp:$qmp:$primme:$superbblas:$datalib" = update:update:update:update:update ]
[ "$adat$colorvec$redstar$hadron$tensor" = '' ]
printf 'MPI Accelerate cache names and standalone Chroma dependencies passed; no builds run\n'
