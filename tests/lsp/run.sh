#!/bin/sh
# Recorded JSON-RPC sessions against `trackc lsp`; no Rust or C toolchain needed.
#
#   tests/lsp/run.sh [path/to/trackc]      compare every session
#   tests/lsp/run.sh --update [trackc]     re-record the expected output
#
# Each tests/lsp/cases/NAME.in holds one JSON message per line (`#` lines
# are comments). The runner frames every message with a Content-Length
# header, pipes the session to `trackc lsp`, checks that every reply is
# framed with the right byte count, and compares the reply bodies (one per
# line) plus the exit status with NAME.out. Sessions generated below (a
# slow check, planted links, no scratch dir, a NUL byte) record the same way.
set -eu
LC_ALL=C
export LC_ALL
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
update=0
if [ "${1:-}" = "--update" ]; then
    update=1
    shift
fi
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

frame() {
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            ''|'#'*) continue ;;
        esac
        printf 'Content-Length: %d\r\n\r\n%s' "$(printf %s "$line" | wc -c)" "$line"
    done
}

# Split framed output into one body per line; flag bad framing.
unframe() {
    awk 'BEGIN { RS = "\001" }
    {
        s = $0
        while (length(s) > 0) {
            if (match(s, /^Content-Length: [0-9]+\r\n\r\n/) == 0) {
                print "BAD FRAMING: " substr(s, 1, 60)
                exit
            }
            n = substr(s, 17, RLENGTH - 20) + 0
            body = substr(s, RLENGTH + 1, n)
            if (length(body) != n) { print "SHORT BODY: " body; exit }
            print body
            s = substr(s, RLENGTH + n + 1)
        }
    }'
}

pass=0
fail=0

# Run the framed session in file $2 as case $1 (from tests/lsp/cases, with
# the optional env assignment $3) and compare (or record) the reply bodies
# plus the exit status.
session() {
    name=$1
    expected="$here/cases/$name.out"
    actual="$scratch/$name.out"
    status=0
    (cd "$here/cases" && timeout 60 env ${3:-} "$trackc" lsp < "$2" > "$scratch/$name.raw") || status=$?
    { unframe < "$scratch/$name.raw"; echo "exit=$status"; } > "$actual"
    if [ "$update" = 1 ]; then
        cp "$actual" "$expected"
        echo "recorded $name"
    elif cmp -s "$expected" "$actual"; then
        pass=$((pass + 1))
        echo "ok   $name"
    else
        fail=$((fail + 1))
        echo "FAIL $name"
        diff "$expected" "$actual" | head -n 20 || true
    fi
}

# A shell condition $2 that must hold, named $1.
check() {
    if [ "$update" = 1 ]; then
        return 0
    fi
    if eval "$2"; then
        pass=$((pass + 1))
        echo "ok   $1"
    else
        fail=$((fail + 1))
        echo "FAIL $1"
    fi
}

for case_in in "$here"/cases/*.in; do
    name=$(basename "$case_in" .in)
    frame < "$case_in" > "$scratch/$name.framed"
    session "$name" "$scratch/$name.framed"
done

# Generated sessions. `opened URI TEXT` opens file:///URI with TEXT (JSON
# escaped), hovers at its start, then shuts down.
opened() {
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}'
    printf '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///%s","languageId":"track","version":1,"text":"%s"}}}\n' "$1" "$2"
    printf '{"jsonrpc":"2.0","id":2,"method":"textDocument/hover","params":{"textDocument":{"uri":"file:///%s"},"position":{"line":0,"character":1}}}\n' "$1"
    printf '%s\n' '{"jsonrpc":"2.0","id":3,"method":"shutdown"}' '{"jsonrpc":"2.0","method":"exit"}'
}

# A check the checker needs many seconds for (12000 lets in one fn hit a
# quadratic in the checker) times out after TRACKC_LSP_TIMEOUT seconds
# with one diagnostic, and the hover after it is still answered.
slow=$(awk 'BEGIN { printf "fn main() -> i64 {\\n"; for (i = 0; i < 12000; i++) printf "    let a: i64 = 1;\\n"; printf "    return 0;\\n}\\n" }')
opened slow.trk "$slow" | frame > "$scratch/slow.framed"
started=$(date +%s)
session timeout "$scratch/slow.framed" TRACKC_LSP_TIMEOUT=1
check timeout_bounded '[ $(( $(date +%s) - started )) -lt 15 ]'

# The scratch dir is no longer the predictable trackc-lsp-<ms>-215583
# (monotonic clock_ms, about /proc/uptime, plus the unseeded math_random):
# directories linked in at every such name for the seconds around the
# session never receive the buffer.
victim="$scratch/victim"
mkdir "$victim"
now=$(awk '{ printf "%d", $1 * 1000 }' /proc/uptime)
awk -v n="$now" 'BEGIN { for (i = -5000; i < 10000; i++) print "trackc-lsp-" n + i "-215583" }' > "$scratch/names"
(cd "$victim" && xargs mkdir < "$scratch/names")
sed "s|^|$victim/|" "$scratch/names" | xargs ln -s -t "$TMPDIR"
opened planted.trk 'fn main() -> i64 { return 0; }' | frame > "$scratch/planted.framed"
session planted "$scratch/planted.framed"
check planted_not_followed '[ -z "$(find "$victim" -type f)" ]'
find "$TMPDIR" -maxdepth 1 -name 'trackc-lsp-*-215583' -type l -delete
rm -rf "$victim"
check scratch_removed '[ -z "$(find "$TMPDIR" -maxdepth 1 -name "trackc-lsp-*")" ]'

# No private directory can be made: one logMessage, no diagnostics, and
# requests are still answered.
opened closed.trk 'fn main() -> i64 { return 0; }' | frame > "$scratch/closed.framed"
session fail_closed "$scratch/closed.framed" TMPDIR="$scratch/missing"

# A raw NUL byte (invalid JSON) cuts its body short: a parse error, and the
# session goes on. An escaped \u0000 in a text is dropped.
nul='{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"file:///nul.trk","languageId":"track","version":1,"text":"fn main() -> i64 { return 0; }'
{
    opened esc.trk 'fn main() -> i64 {\u0000 return 0; }' | sed '$d' | sed '$d' | frame
    printf 'Content-Length: %d\r\n\r\n%s\000"}}}' $((${#nul} + 5)) "$nul"
    printf '%s\n' '{"jsonrpc":"2.0","id":4,"method":"textDocument/hover","params":{"textDocument":{"uri":"file:///esc.trk"},"position":{"line":0,"character":1}}}' \
        '{"jsonrpc":"2.0","id":3,"method":"shutdown"}' '{"jsonrpc":"2.0","method":"exit"}' | frame
} > "$scratch/nul.framed"
session nul_byte "$scratch/nul.framed"

# The server keeps the parsed imports between checks: an import that changes
# on disk between two edits must be seen. The same buffer is checked three
# times, over a good helper, one with another signature, and the good one.
stale="$scratch/stale"
mkdir "$stale"
printf 'fn helper() -> i64 { return 1; }\n' > "$stale/dep.trk"
stale_doc='import \"dep\";\nfn main() -> i64 { return helper(); }\n'
# `edit N` sends the buffer, then waits for the Nth publishDiagnostics.
edit() {
    printf '{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"file://%s/main.trk"},"contentChanges":[{"text":"%s"}]}}\n' "$stale" "$stale_doc" | frame
    tries=0
    while [ "$(grep -o publishDiagnostics "$scratch/stale.raw" | wc -l)" -lt "$1" ] && [ $tries -lt 100 ]; do
        sleep 0.1
        tries=$((tries + 1))
    done
}
: > "$scratch/stale.raw"
{
    printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}' | frame
    edit 1
    printf 'fn helper(a: i64) -> i64 { return a; }\n' > "$stale/dep.trk"
    edit 2
    printf 'fn helper() -> i64 { return 2; }\n' > "$stale/dep.trk"
    edit 3
    printf '%s\n' '{"jsonrpc":"2.0","id":3,"method":"shutdown"}' '{"jsonrpc":"2.0","method":"exit"}' | frame
} | timeout 60 "$trackc" lsp > "$scratch/stale.raw" || true
unframe < "$scratch/stale.raw" | grep publishDiagnostics > "$scratch/stale.out" || true
check stale_import '[ "$(sed -n 1p "$scratch/stale.out" | grep -c "\"diagnostics\":\[\]")" = 1 ] &&
    sed -n 2p "$scratch/stale.out" | grep -q "expects 1 argument" &&
    [ "$(sed -n 3p "$scratch/stale.out" | grep -c "\"diagnostics\":\[\]")" = 1 ]'

# `doc METHOD URI TEXT` sends TEXT as didOpen or didChange, framed.
doc() {
    if [ "$1" = didOpen ]; then
        printf '{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":"%s","languageId":"track","version":1,"text":"%s"}}}\n' "$2" "$3"
    else
        printf '{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"textDocument":{"uri":"%s"},"contentChanges":[{"text":"%s"}]}}\n' "$2" "$3"
    fi | frame
}
hello() { printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}' | frame; }
bye() { printf '%s\n' '{"jsonrpc":"2.0","id":3,"method":"shutdown"}' '{"jsonrpc":"2.0","method":"exit"}' | frame; }

# Broken edits end the zygote early. No process of the server may remain.
# A private copy of trackc tells its processes apart, under a name of this
# run's own: a copy named the same in a parallel run would be counted here.
own="$scratch/own.$$"
cp "$trackc" "$own"
# ps truncates comm to 15 bytes, so compare the name it would print.
own_comm=$(printf %.15s "$(basename "$own")")
running() {
    n=0
    for exe in /proc/[0-9]*/exe; do
        [ "$(readlink "$exe" 2>/dev/null)" = "$own" ] && n=$((n + 1))
    done
    echo "$n"
}
{
    hello
    doc didOpen file:///bad.trk 'fn main( {'
    doc didChange file:///bad.trk 'import \"no_such_module\";\nfn main() -> i64 { return 0; }'
    doc didChange file:///bad.trk 'fn main() -> i64 { return 0'
    bye
} | TRACKC_LSP_TIMEOUT=30 timeout 60 "$own" lsp > "$scratch/orphan.raw" || true
left=$(running)
check no_orphans '[ "$left" = 0 ] && [ "$(unframe < "$scratch/orphan.raw" | grep -c publishDiagnostics)" = 3 ]'

# `await FILE N` waits for the Nth publishDiagnostics in FILE.
await() {
    tries=0
    while [ "$(grep -o publishDiagnostics "$1" | wc -l)" -lt "$2" ] && [ $tries -lt 100 ]; do
        sleep 0.1
        tries=$((tries + 1))
    done
}

# `sample_zombies SESSION N`: wait for the Nth publishDiagnostics of that
# session, then count the dead processes of this run's private copy. A zombie
# keeps its name but loses its exe, so `comm` is what tells it apart, and the
# copy's name is this run's own.
sample_zombies() {
    await "$scratch/$1.raw" "$2"
    ps -e -o stat=,comm= | awk -v own="$own_comm" '$2 == own && $1 ~ /^Z/ { n++ } END { print n + 0 }' >> "$scratch/$1.zombies"
}

# A prefix helper dies when the imports it holds already fail: the zygote
# must reap it, close its pipes and retire it, leaving no zombie child for
# the rest of the session, and the edits after it are checked by its own
# fallback. The second edit keeps the import: the fallback must notice that
# the prefix it holds no longer matches the files on disk and check the
# buffer from scratch instead of replaying the dead helper's error.
dead="$scratch/deadprefix"
mkdir "$dead"
printf 'fn dep_fn() -> i64 { return undeclared_name; }\n' > "$dead/dep.trk"
: > "$scratch/deadprefix.raw"
: > "$scratch/deadprefix.zombies"
{
    hello
    doc didOpen "file://$dead/main.trk" 'import \"dep\";\nfn main() -> i64 { return dep_fn(); }\n'
    sample_zombies deadprefix 1
    printf 'fn dep_fn() -> i64 { return 7; }\n' > "$dead/dep.trk"
    doc didChange "file://$dead/main.trk" 'import \"dep\";\nfn main() -> i64 { return dep_fn() + 1; }\n'
    sample_zombies deadprefix 2
    bye
} | timeout 60 "$own" lsp > "$scratch/deadprefix.raw" || true
unframe < "$scratch/deadprefix.raw" | grep publishDiagnostics > "$scratch/deadprefix.out" || true
check prefix_helper_reaped '[ "$(sort -u "$scratch/deadprefix.zombies" | tr -d "\n")" = 0 ] &&
    [ "$(wc -l < "$scratch/deadprefix.out")" = 2 ] &&
    grep -q "undeclared_name" "$scratch/deadprefix.out" &&
    sed -n 2p "$scratch/deadprefix.out" | grep -q "\"diagnostics\":\[\]"'

# The scratch directory vanishes mid-session: warm (.trk) and cold (.md)
# checks each publish a framed diagnostic, and nothing else reaches stdout.
gone="$scratch/gone"
mkdir "$gone"
: > "$scratch/gone.raw"
{
    hello
    doc didOpen file:///a.trk 'fn main() -> i64 { return 0; }'
    await "$scratch/gone.raw" 1
    rm -rf "$gone"/trackc-lsp-*
    doc didChange file:///a.trk 'fn main() -> i64 { return 1; }'
    doc didOpen file:///a.md '```track\nfn main() -> i64 { return 1; }\n```'
    bye
} | TMPDIR="$gone" timeout 60 "$trackc" lsp > "$scratch/gone.raw" || true
unframe < "$scratch/gone.raw" > "$scratch/gone.out"
check scratch_gone '! grep -q "BAD FRAMING\|SHORT BODY\|#syms" "$scratch/gone.out" &&
    [ "$(grep -c "cannot write to the scratch directory" "$scratch/gone.out")" = 2 ]'

# An import that never finishes loading (a FIFO nobody writes) costs the
# time limit once, not once warm and once cold.
hang="$scratch/hang"
mkdir "$hang"
mkfifo "$hang/dep.trk"
{
    hello
    doc didOpen "file://$hang/main.trk" 'import \"dep\";\nfn main() -> i64 { return 0; }'
    bye
} > "$scratch/hang.framed"
started=$(date +%s%N)
TRACKC_LSP_TIMEOUT=1 timeout 60 "$trackc" lsp < "$scratch/hang.framed" > "$scratch/hang.raw" || true
took=$(( ($(date +%s%N) - started) / 1000000 ))
check slow_import_once '[ "$took" -ge 900 ] && [ "$took" -lt 1700 ] &&
    unframe < "$scratch/hang.raw" | grep -q "check timed out after 1s"'

# Start with an idle zygote, then block in either a replacement loader or
# a cold markdown check. signals.sh synchronizes on opening the FIFO.
if [ "$update" = 0 ]; then
    for mode in load cold deadline release; do
        blocked="$hang/$mode"
        mkdir "$blocked"
        mkfifo "$blocked/dep.trk"
        {
            hello
            doc didOpen "file://$blocked/main.trk" 'fn main() -> i64 { return 0; }'
            if [ "$mode" = cold ]; then
                doc didOpen "file://$blocked/main.md" '```track\nimport \"dep\";\nfn main() -> i64 { return 0; }\n```'
            else
                doc didChange "file://$blocked/main.trk" 'import \"dep\";\nfn main() -> i64 { return 0; }'
            fi
            bye
        } > "$blocked/messages"
        check "signal_$mode" 'bash "$here/signals.sh" "$own" "$blocked/dep.trk" "$mode" < "$blocked/messages"'
    done
fi

# A write in the buffer can give a local an imported handle: the check that
# reuses the imports' results must see it, as `trackc check` does.
reused="$scratch/reused"
mkdir "$reused"
printf 'struct P { x: i64 }\nfn mk() -> P { return P { x: 7 }; }\nfn dep_init() -> i64 { let mut a = 0; a = 1; return a; }\n' > "$reused/dep.trk"
reused_doc='import \"dep\";\nfn main() -> i64 {\n    let mut v = 0;\n    v = mk();\n    return match v { P { x } => x, _ => 0 };\n}\n'
{
    hello
    doc didOpen "file://$reused/main.trk" "$reused_doc"
    await "$scratch/reused.raw" 1
    doc didChange "file://$reused/main.trk" "$reused_doc"
    bye
} | timeout 60 "$trackc" lsp > "$scratch/reused.raw" || true
unframe < "$scratch/reused.raw" | grep publishDiagnostics > "$scratch/reused.out" || true
check reused_import '[ "$(grep -c "\"diagnostics\":\[\]" "$scratch/reused.out")" = 2 ]'

# An error in both an import and the buffer is reported where `trackc check`
# reports it: in the import.
arity="$scratch/arity"
mkdir "$arity"
printf 'struct Box<T, U> { val: T, other: U }\nfn wrap<T>(x: T) -> Box<T> { return Box<T> { val: x }; }\n' > "$arity/lib.trk"
{
    hello
    doc didOpen "file://$arity/main.trk" 'import \"lib\";\nfn main() -> i64 {\n    let b = Box<i64> { val: 3 };\n    return b.val;\n}\n'
    bye
} | timeout 60 "$trackc" lsp > "$scratch/arity.raw" || true
unframe < "$scratch/arity.raw" | grep publishDiagnostics > "$scratch/arity.out" || true
check import_error_first 'grep -q "expects 2 type argument" "$scratch/arity.out" && grep -q "lib.trk" "$scratch/arity.out"'

# `parity NAME DIR BUFFER`: the diagnostic the LSP publishes for BUFFER (a
# JSON string body) is the one `trackc check` prints: the same message at the
# same position, written into the message when it is in an import.
parity() {
    printf '%b' "$(printf %s "$3" | sed 's/\\"/"/g')" > "$2/main.trk"
    { hello; doc didOpen "file://$2/main.trk" "$3"; bye; } |
        timeout 60 "$trackc" lsp > "$scratch/$1.raw" || true
    unframe < "$scratch/$1.raw" | grep publishDiagnostics > "$scratch/$1.out" || true
    (cd "$2" && "$trackc" check main.trk) > "$scratch/$1.cli" 2>&1 || true
    message=$(sed -n 's/^error\[[A-Z0-9]*\]: //p' "$scratch/$1.cli" | head -1)
    at=$(sed -n 's/^ *--> //p' "$scratch/$1.cli" | head -1)
    published="$scratch/$1.out"
    case $at in
        main.trk:*)
            line=${at#*:}
            want="$message"
            start="\"start\":{\"line\":$((${line%:*} - 1)),\"character\":$((${line#*:} - 1))}" ;;
        *)
            want="$at: $message"
            start='"start":{"line":0,"character":0}' ;;
    esac
    check "$1" '[ -n "$message" ] && grep -qF -- "$want" "$published" &&
        grep -qF -- "$start" "$published"'
}

# Array sizes are folded in the order `trackc check` meets them.
sizes="$scratch/sizes"
mkdir "$sizes"
printf 'const N = -1; fn dep_f(a: [i64; N]) -> i64 { return 0; }\n' > "$sizes/dep.trk"
parity size_order "$sizes" 'import \"dep\";\nconst M = -2;\nfn main() -> i64 { let a: [i64; M] = [1]; return 0; }\n'

# An aliased std import changes what an import's call means.
aliased="$scratch/aliased"
mkdir "$aliased"
printf 'fn dep_f(x: i64) -> i64 { return qxqxz(x); }\n' > "$aliased/dep.trk"
parity alias_import "$aliased" 'import \"dep\";\nimport \"std/fs\" as qxqxz :: { file_close };\nfn main() -> i64 { return dep_f(0); }\n'

# A plain std import registers functions the imports' calls then resolve to:
# a near name becomes an error, and a call gets its return type. Each is
# checked on open and after an edit (`parity` opens, `edited` edits).
edited() {
    printf '%b' "$(printf %s "$3" | sed 's/\\"/"/g')" > "$2/main.trk"
    : > "$scratch/$1.raw"
    { hello
      doc didOpen "file://$2/main.trk" "$3"
      await "$scratch/$1.raw" 1
      doc didChange "file://$2/main.trk" "$3// edit\\n"
      await "$scratch/$1.raw" 2
      bye
    } | timeout 60 "$trackc" lsp > "$scratch/$1.raw" || true
    unframe < "$scratch/$1.raw" | grep publishDiagnostics | sed -n 2p > "$scratch/$1.edit"
    (cd "$2" && "$trackc" check main.trk) > "$scratch/$1.cli" 2>&1 || true
    message=$(sed -n 's/^error\[[A-Z0-9]*\]: //p' "$scratch/$1.cli" | head -1)
    at=$(sed -n 's/^ *--> //p' "$scratch/$1.cli" | head -1)
    # an error in the buffer is published without its position in the message
    want="$at: $message"
    case $at in main.trk:*) want="\"$message\"" ;; esac
    check "$1" '[ -n "$message" ] && grep -qF -- "$want" "$scratch/$1.edit"'
}
std_main='import \"dep\";\nimport \"std/fs\";\nfn main() -> i64 { return dep_f(); }\n'
near="$scratch/std_near"
mkdir "$near"
printf 'fn dep_f() -> i64 { return fsfile_close(0); }\n' > "$near/dep.trk"
parity std_near_name "$near" "$std_main"
edited std_near_name_edit "$near" "$std_main"
ret="$scratch/std_ret"
mkdir "$ret"
printf 'fn dep_f() -> i64 { for i in fs::file_exists("a") { return i; } return 0; }\n' > "$ret/dep.trk"
parity std_return_type "$ret" "$std_main"
edited std_return_type_edit "$ret" "$std_main"

# A std import before a file import registers its functions first, which
# picks the suggestion among equally near names.
tie="$scratch/std_tie"
mkdir "$tie"
printf 'fn fsxyfile_close() -> i64 { return 0; }\nimport "std/fs";\n' > "$tie/dep.trk"
tie_main='import \"std/fs\";\nimport \"dep\";\nfn main() -> i64 { return fsabfile_close(0); }\n'
parity std_tie "$tie" "$tie_main"
edited std_tie_edit "$tie" "$tie_main"

# A function of the buffer named like a qualified call of an import takes
# that call: its argument count is checked against the buffer's function.
tail_dir="$scratch/call_tail"
mkdir "$tail_dir"
printf 'import "math/vec";\nfn dep_f() -> i64 { return vec::dot(1); }\n' > "$tail_dir/dep.trk"
tail_main='import \"dep\";\nfn dot(a: i64, b: i64) -> i64 { return a + b; }\nfn main() -> i64 { return dep_f(); }\n'
parity call_tail "$tail_dir" "$tail_main"
edited call_tail_edit "$tail_dir" "$tail_main"

# A runtime function only the buffer names has its summary there too:
# without it `exit(s)` reads as a callee that may mutate `s`.
late="$scratch/rt_late"
mkdir "$late"
printf 'fn d() -> i64 { return 0; }\n' > "$late/dep.trk"
late_main='import \"dep\";\nfn g(s: &Str) { exit(s); }\nfn main() -> i64 { let s = str_concat(\"a\", \"b\"); g(&s); return d(); }\n'
: > "$scratch/rt_late.raw"
{ hello; doc didOpen "file://$late/main.trk" "$late_main"; bye; } |
    timeout 60 "$trackc" lsp > "$scratch/rt_late.raw" || true
unframe < "$scratch/rt_late.raw" | grep publishDiagnostics > "$scratch/rt_late.out" || true
check rt_late_name 'grep -q "\"diagnostics\":\[\]" "$scratch/rt_late.out"'

# A runtime name used only by qualified calls in generics nothing
# instantiates: the full check and the incremental one see the same summary.
gtail="$scratch/generic_tail"
mkdir "$gtail"
printf 'fn u<T>(x: T) { foo::exit(1); }\nfn d() -> i64 { return 0; }\n' > "$gtail/dep.trk"
gtail_main='import \"dep\";\nfn h<T>(s: &Str, x: T) { bar::exit(s); }\nfn g<T>(x: T) { let s = str_concat(\"a\", \"b\"); h(&s, x); }\nfn main() -> i64 { return d(); }\n'
printf '%b' "$(printf %s "$gtail_main" | sed 's/\\"/"/g')" > "$gtail/main.trk"
(cd "$gtail" && "$trackc" check main.trk) > "$scratch/generic_tail.cli" 2>&1 || true
{ hello; doc didOpen "file://$gtail/main.trk" "$gtail_main"; bye; } |
    timeout 60 "$trackc" lsp > "$scratch/generic_tail.raw" || true
unframe < "$scratch/generic_tail.raw" | grep publishDiagnostics > "$scratch/generic_tail.out" || true
check generic_tail '! grep -q "warning\[\|error\[" "$scratch/generic_tail.cli" &&
    grep -q "\"diagnostics\":\[\]" "$scratch/generic_tail.out"'

if [ "$update" = 0 ]; then
    echo "lsp sessions: $pass passed, $fail failed"
    [ "$fail" = 0 ]
fi
