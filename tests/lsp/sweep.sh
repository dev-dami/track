#!/bin/sh
# Differential sweep of the LSP's incremental checks.
#
#   tests/lsp/sweep.sh [path/to/trackc]
#
# Every tracked .trk file under tests/ and compiler/src/ is opened, then
# edited twice: a function appended at the end, and a comment added in the
# middle. TRACK_LSP_VERIFY=1 makes the server repeat each warm check from
# scratch; a difference is an LSP_VERIFY_DIFF line on stderr and fails the
# sweep, as does a session that does not publish three times or a check
# that runs out of time (it would go uncompared).
set -eu
LC_ALL=C
export LC_ALL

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
        TRACK_LSP_VERIFY=1 TRACKC_LSP_TIMEOUT=60 timeout 150 "$trackc" lsp > "$out.out" 2> "$out.err" || true
    published=$(grep -o '"textDocument/publishDiagnostics"' "$out.out" | wc -l)
    if [ "$published" != 3 ]; then
        echo "SWEEP_FAIL $file: published $published of 3"
    fi
    if grep -q 'check timed out' "$out.out"; then
        echo "SWEEP_FAIL $file: check timed out"
    fi
    if grep -q LSP_VERIFY_DIFF "$out.err"; then
        grep -A2 LSP_VERIFY_DIFF "$out.err" | head -c 2000
    fi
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
git ls-files 'tests/*.trk' 'compiler/src/*.trk' > "$scratch/files"
xargs -n 1 -P 2 sh "$here/sweep.sh" --one "$trackc" "$scratch" < "$scratch/files" > "$scratch/report"
cat "$scratch/report"
diffs=$(grep -c LSP_VERIFY_DIFF "$scratch/report" || true)
fails=$(grep -c SWEEP_FAIL "$scratch/report" || true)
echo "lsp sweep: $(wc -l < "$scratch/files") files, $diffs LSP_VERIFY_DIFF, $fails failed sessions"
[ "$diffs" = 0 ] && [ "$fails" = 0 ]
