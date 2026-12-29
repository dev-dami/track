#!/usr/bin/env bash
# Differential sweep of the LSP's incremental checks.
#
#   tests/lsp/sweep.sh [path/to/trackc]
#
# Every .trk file under tests/ and compiler/src/ is opened, then
# edited twice: a function appended at the end, and a comment added in the
# middle. TRACK_LSP_VERIFY=1 makes the server repeat each warm check from
# scratch and account for it on stderr: LSP_VERIFY_OK, LSP_VERIFY_DIFF or
# LSP_VERIFY_SKIP <uri> <reason>. The sweep passes only when all three checks
# of every file were compared (or skipped for a reason `known_skip` lists)
# and matched. TRACKC_LSP_TIMEOUT (default 60) is each check's time limit.
set -euo pipefail
LC_ALL=C
export LC_ALL

# Skips that are expected, by "file reason". All are buffers that do not
# lex or parse: the warm checker has no root to check, so the only check is
# the cold one and there is nothing to compare it with. Exact names, so a
# new file that falls back is looked at before it is listed.
known_skip() {
    case "$1 $2" in
        # token lists for the lexer, not programs (E0100)
        "tests/cases/lang/lex_keywords.trk cold fallback" | \
        "tests/cases/lang/lex_operators.trk cold fallback" | \
        "tests/cases/lang/lex_types.trk cold fallback") return 0 ;;
        # rejected literals (E0002, E0003)
        "tests/native_reject/binary_bad_digit.trk cold fallback" | \
        "tests/native_reject/binary_ident_tail.trk cold fallback" | \
        "tests/native_reject/char_empty.trk cold fallback" | \
        "tests/native_reject/char_escape_unterminated.trk cold fallback" | \
        "tests/native_reject/char_raw_cr.trk cold fallback" | \
        "tests/native_reject/char_raw_newline.trk cold fallback" | \
        "tests/native_reject/char_two_bytes.trk cold fallback" | \
        "tests/native_reject/char_unterminated.trk cold fallback" | \
        "tests/native_reject/hex_ident_tail.trk cold fallback" | \
        "tests/native_reject/hex_no_digits.trk cold fallback" | \
        "tests/native_reject/hex_too_large.trk cold fallback") return 0 ;;
    esac
    return 1
}

# `sweep.sh --one trackc dir file`: the session for one file.
if [ "${1:-}" = "--one" ]; then
    trackc=$2 dir=$3 file=$4
    out="$dir/$(printf %s "$file" | tr / _)"
    uri="file://$PWD/$file"
    awk -v uri="$uri" '
        function esc(s) {
            gsub(/\\/, "\\\\", s); gsub(/"/, "\\\"", s)
            gsub(/\t/, "\\t", s); gsub(/\r/, "\\r", s)
            return s
        }
        function send(body) { printf "Content-Length: %d\r\n\r\n%s", length(body), body }
        function change(text) {
            send("{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didChange\",\"params\":{\"textDocument\":{\"uri\":\"" uri "\"},\"contentChanges\":[{\"text\":\"" text "\"}]}}")
        }
        { line[NR] = esc($0) "\\n" }
        END {
            for (i = 1; i <= NR; i++) {
                all = all line[i]
                if (i == int(NR / 2)) head = all
            }
            tail = substr(all, length(head) + 1)
            send("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"capabilities\":{}}}")
            send("{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"" uri "\",\"languageId\":\"track\",\"version\":1,\"text\":\"" all "\"}}}")
            change(all "fn zz_sweep_end() -> i64 { return 0; }\\n")
            change(head "// sweep\\n" tail)
            send("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"shutdown\"}")
            send("{\"jsonrpc\":\"2.0\",\"method\":\"exit\"}")
        }' "$file" |
        TRACK_LSP_VERIFY=1 TRACKC_LSP_TIMEOUT=${TRACKC_LSP_TIMEOUT:-60} timeout 150 "$trackc" lsp > "$out.out" 2> "$out.err" || true
    published=$(grep -o '"textDocument/publishDiagnostics"' "$out.out" | wc -l || true)
    if [ "$published" != 3 ]; then
        echo "SWEEP_FAIL $file: published $published of 3"
    fi
    if grep -q 'check timed out' "$out.out"; then
        echo "SWEEP_FAIL $file: check timed out"
    fi
    if grep -q LSP_VERIFY_DIFF "$out.err"; then
        grep -A2 LSP_VERIFY_DIFF "$out.err" | head -c 2000
    fi
    # the uri holds no spaces, so what follows it is the reason
    while read -r _ _ reason; do
        if known_skip "$file" "$reason"; then
            echo "SWEEP_KNOWN $file: $reason"
        else
            echo "SWEEP_SKIP $file: $reason"
        fi
    done < <(grep '^LSP_VERIFY_SKIP ' "$out.err" || true)
    grep '^LSP_VERIFY_OK ' "$out.err" >> "$dir/ok" || true
    rm -f "$out.out" "$out.err"
    exit 0
fi

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
trackc=${1:-${TRACKC:-$root/build/bootstrap/stage3/trackc}}
case "$trackc" in
    /*) ;;
    *) trackc="$(pwd)/$trackc" ;;
esac
if [ ! -x "$trackc" ]; then
    echo "error: no trackc at $trackc (pass one as the first argument)" >&2
    exit 2
fi
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
TMPDIR=$scratch
export TMPDIR

cd "$root"
find tests compiler/src -type f -name '*.trk' | sort > "$scratch/files"
files=$(wc -l < "$scratch/files")
if [ "$files" = 0 ]; then
    echo "error: no .trk files under tests/ and compiler/src/" >&2
    exit 1
fi
: > "$scratch/ok"
xargs -n 1 -P 2 bash "$here/sweep.sh" --one "$trackc" "$scratch" < "$scratch/files" > "$scratch/report"
cat "$scratch/report"
count() { grep -c "$1" "$2" || true; }
ok=$(count LSP_VERIFY_OK "$scratch/ok")
diffs=$(count LSP_VERIFY_DIFF "$scratch/report")
skips=$(count SWEEP_SKIP "$scratch/report")
known=$(count SWEEP_KNOWN "$scratch/report")
fails=$(count SWEEP_FAIL "$scratch/report")
expected=$((3 * files - known))
echo "lsp sweep: $files files, $ok LSP_VERIFY_OK of $expected, $diffs LSP_VERIFY_DIFF, $skips skipped, $known known skips, $fails failed sessions"
[ "$ok" = "$expected" ] && [ "$diffs" = 0 ] && [ "$skips" = 0 ] && [ "$fails" = 0 ]
