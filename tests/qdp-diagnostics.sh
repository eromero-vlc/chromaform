#!/bin/bash
# Exercise diagnostic preparation in a standalone fixture, never build QDP++.
set -euo pipefail
repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT
sed -n '/^prepare_qdp_diagnostics() {/,/^# Add extra flags/{ /^# Add extra flags/d; p; }' "$repo_dir/chromaform" > "$test_dir/helper.sh"
source "$test_dir/helper.sh"
mkdir "$test_dir/lib"
{
    printf '#include <cstdarg>\n'
    for name in QDP_info QDP_error QDP_error_exit; do
        if [ "$name" = QDP_error_exit ]; then echo void; else echo int; fi
        printf '%s (const char* format, ...)\n{\n' "$name"
        printf '  char info[128], hostname[256], buffer[1024];\n'
        printf '  sprintf(info, "old");\n  vsprintf(buffer, format, argp);\n}\n'
    done
} > "$test_dir/lib/qdp_util.cc"
prepare_qdp_diagnostics "$test_dir"
cp "$test_dir/lib/qdp_util.cc" "$test_dir/once.cc"
prepare_qdp_diagnostics "$test_dir"
cmp "$test_dir/once.cc" "$test_dir/lib/qdp_util.cc"
! grep -E '(^|[^[:alnum:]_])(sprintf|vsprintf)[[:space:]]*\(' "$test_dir/lib/qdp_util.cc"
# An unexpected source layout must fail without altering the original.
cp "$test_dir/lib/qdp_util.cc" "$test_dir/good.cc"
printf 'unexpected source\n' > "$test_dir/lib/qdp_util.cc"
if prepare_qdp_diagnostics "$test_dir"; then exit 1; fi
[ "$(cat "$test_dir/lib/qdp_util.cc")" = 'unexpected source' ]
cat > "$test_dir/check.cc" <<'CPP'
#include <cstdio>
#include <cstdarg>
#include <cstring>
#include <string>
#include <cassert>
#include <unistd.h>
static int hostname_mode = 0;
static int mock_gethostname(char* out, size_t size) {
    if (hostname_mode == 1) { std::memset(out, 'h', size); return 0; }
    if (hostname_mode == 2) { std::memset(out, 'x', size); return -1; }
    std::snprintf(out, size, "host"); return 0;
}
#define gethostname mock_gethostname
namespace Layout {
int nodeNumber() { return 3; }
int numNodes() { return 8; }
}
void QDP_abort(int code) { throw code; }
CPP
cat "$test_dir/good.cc" >> "$test_dir/check.cc"
cat >> "$test_dir/check.cc" <<'CPP'
static std::string capture(FILE* file) {
    std::fflush(file);
    std::rewind(file);
    std::string result;
    char chunk[512];
    size_t count;
    while ((count = std::fread(chunk, 1, sizeof(chunk), file))) result.append(chunk, count);
    return result;
}
int main() {
    std::setvbuf(stdout, nullptr, _IONBF, 0);
    std::setvbuf(stderr, nullptr, _IONBF, 0);
    const int saved_out = dup(fileno(stdout)), saved_err = dup(fileno(stderr));
    FILE* out = std::tmpfile(); FILE* err = std::tmpfile();
    assert(out && err && saved_out >= 0 && saved_err >= 0);
    assert(dup2(fileno(out), fileno(stdout)) >= 0);
    assert(dup2(fileno(err), fileno(stderr)) >= 0);
    assert(QDP_info("value=%d", 42) == 8);
    assert(QDP_error("%s", "") == 0);
    const std::string long_message(8192, 'z');
    hostname_mode = 1;
    assert(QDP_info("%s", long_message.c_str()) == 8192);
    hostname_mode = 2;
    assert(QDP_error("%s", long_message.c_str()) == 8192);
    bool aborted = false;
    try { QDP_error_exit("%s", long_message.c_str()); }
    catch (int code) { assert(code == 1); aborted = true; }
    assert(aborted);
    const std::string expected_out = "QDP m3,n8@host info:  value=42\nQDP m3,n8@" + std::string(255, 'h') + " info:  " + long_message + "\n";
    const std::string expected_err = "QDP m3,n8@host error:  \nQDP m3,n8@unknown error:  " + long_message + "\nQDP m3,n8@unknown fatal error:  " + long_message + "\n";
    assert(capture(out) == expected_out);
    assert(capture(err) == expected_err);
    // An output failure must remain observable as a negative return value.
    close(fileno(stdout));
    assert(QDP_info("message") < 0);
    assert(dup2(saved_out, fileno(stdout)) >= 0);
    assert(dup2(saved_err, fileno(stderr)) >= 0);
    std::clearerr(stdout);
    close(saved_out); close(saved_err);
    std::fclose(out); std::fclose(err);
}
CPP
"${SERIAL_CXX:-c++}" -std=c++20 -Wall -Wextra -Werror -Wdeprecated-declarations "$test_dir/check.cc" -o "$test_dir/check"
"$test_dir/check"
printf 'QDP diagnostic preparation is idempotent; full long messages, bounded hostnames, output errors, and fatal abort verified; no packages rebuilt\n'
