# The repository's own guard: scripts/only_track.sh runs before every
# tests/run.sh and in CI, so a second language creeping back in fails the
# build. A case pattern's `*` matches `/`, so the test plants files a loose
# pattern would have let through, one level down from the directories that
# take a `*`.

# plant REPO PATH...: REPO holds an empty file at each PATH, directories made.
# A top-level PATH has no directory to make: `${f%/*}` is then the path itself,
# so only a PATH with a slash gets one.
plant() {
    local repo=$1 f
    shift
    for f in "$@"; do
        case $f in
            */*) mkdir -p "$repo/${f%/*}" ;;
        esac
        : >"$repo/$f" || fail "plant: cannot write $repo/$f"
    done
}

# only_track REPO: run the guard from REPO's root, as CI does.
only_track() {
    cap_in "$1" sh scripts/only_track.sh
}

# guard_repo DIR: DIR is a git repository with the guard at scripts/.
guard_repo() {
    mkdir -p "$1/scripts"
    cp "$ROOT/scripts/only_track.sh" "$1/scripts/only_track.sh"
    [ -s "$1/scripts/only_track.sh" ] || fail "guard copy is empty"
    git -C "$1" init -q || fail "git init in $1"
}

t_only_track_allowlist() {
    have git || skip "git not found"
    local bad="$T/bad" clean="$T/clean" f
    guard_repo "$bad"
    plant "$bad" editor/vscode/ext.ts bootstrap/seed/a.py tests/x/y.rs tests/x/z.c \
        compiler/src/q.js
    git -C "$bad" add -A || fail "git add in $bad"
    only_track "$bad"
    rc_is 1 "code outside the allowlist fails"
    eq "$OUT" "" "the guard writes nothing to stdout"
    for f in editor/vscode/ext.ts bootstrap/seed/a.py tests/x/y.rs tests/x/z.c \
        compiler/src/q.js; do
        has "$ERR" "$f" "the guard names $f"
    done

    # A tree of only allowed files is quiet and exits 0.
    guard_repo "$clean"
    plant "$clean" main.trk docs/design.md \
        editor/vscode/package.json editor/vscode/images/track-icon.png \
        editor/nvim/syntax/track.vim bootstrap/seed/trackc \
        bootstrap/seed/README.md grammars/track.json assets/logo.svg \
        compiler/Track.toml tests/x/y.out tests/x/z.txt
    git -C "$clean" add -A || fail "git add in $clean"
    only_track "$clean"
    rc_ok "allowed files pass"
    eq "$OUT" "" "nothing on stdout"
    eq "$ERR" "" "nothing on stderr"
}
