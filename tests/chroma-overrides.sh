#!/bin/bash
# Check the targeted header edit without compiling Chroma.
set -euo pipefail
repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT
sed -n '/^prepare_chroma_overrides() {/,/^# Add extra flags/{ /^# Add extra flags/d; p; }' "$repo_dir/chromaform" > "$test_dir/helper.sh"
source "$test_dir/helper.sh"
mkdir "$test_dir/lib"
file="$test_dir/lib/unprec_wilstype_fermact_w.h"
cat > "$file" <<'HEADER'
// Keep neighboring declarations unchanged.
    virtual UnprecLinearOperator<T,P,Q>* linOp(Handle< FermState<T,P,Q> > state) const = 0;
    LinearOperator<T>* genLinOp(Handle<FermState<T, P, Q>> state) const override;
    virtual UnprecLinearOperatorArray<T,P,Q>* linOp(Handle< FermState<T,P,Q> > state) const = 0;
HEADER
sed 's/) const = 0;/) const override = 0;/' "$file" | sed '/UnprecLinearOperatorArray/s/const override/const/' > "$test_dir/expected"
prepare_chroma_overrides "$test_dir"
cmp "$file" "$test_dir/expected"
prepare_chroma_overrides "$test_dir"
cmp "$file" "$test_dir/expected"
printf 'unexpected upstream declaration\n' > "$file"
cp "$file" "$test_dir/unexpected"
if prepare_chroma_overrides "$test_dir"; then exit 1; fi
cmp "$file" "$test_dir/unexpected"
printf 'Chroma override preparation is targeted, idempotent, and rejects unexpected source; no builds run\n'
