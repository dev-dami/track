#!/bin/sh
# The repository keeps Track code: fail, listing them, on any tracked file
# that is not Track, a shell script, a document, or one of the few files a
# Track repository needs to be built, tested and edited.
#
#   scripts/only_track.sh      quiet and 0 when every tracked file is allowed
#
# Allowed:
#   *.trk anywhere                                   the language and its tests
#   *.sh, *.md, LICENSE, .gitignore, .gitattributes  the tooling and the docs
#   .github/workflows/*.yml, compiler/Track.toml     CI and the package manifest
#   scripts/*.ps1, tests/windows/*.ps1               the Windows bootstrap
#   editor/**  with .lua .vim .json .md .png .svg    editors load Lua, Vim, JSON
#   grammars/*.json                                  syntax data
#   bootstrap/seed/{trackc,trackc.exe,README.md}     the native seed
#   assets/*.svg, assets/*.png                       the logo
#   *.out *.code *.place *.want *.life *.in *.tokens *.path *.txt *.tsv *.json
#       under a tests/ directory                     golden output and test data
#
# A git archive copy has no index to check; there this is a no-op, and the
# worktree and CI do the check.
set -u
cd "$(dirname "$0")/.." || exit 1

git rev-parse --git-dir >/dev/null 2>&1 || exit 0

# `*` and `?` in a case pattern match `/` too, so a rule that does not pin the
# extension (or the whole name) lets any file through at any depth. That is why
# `editor/` and `bootstrap/seed/` below name what they allow instead of a `*`.
allowed() {
    case "$1" in
        *.trk|*.sh|*.md) return 0 ;;
        LICENSE|.gitignore|.gitattributes) return 0 ;;
        */.gitignore|*/.gitattributes) return 0 ;;
        .github/workflows/*.yml) return 0 ;;
        compiler/Track.toml) return 0 ;;
        scripts/*.ps1|tests/windows/*.ps1) return 0 ;;
        editor/*)
            case "$1" in
                *.lua|*.vim|*.json|*.md|*.png|*.svg) return 0 ;;
            esac
            return 1 ;;
        grammars/*.json) return 0 ;;
        bootstrap/seed/trackc|bootstrap/seed/trackc.exe) return 0 ;;
        bootstrap/seed/README.md) return 0 ;;
        assets/*.svg|assets/*.png) return 0 ;;
        tests/*|*/tests/*)
            case "$1" in
                *.out|*.code|*.place|*.want|*.life) return 0 ;;
                *.in|*.tokens|*.path|*.txt|*.tsv|*.json) return 0 ;;
            esac
            return 1 ;;
    esac
    return 1
}

bad=$(git ls-files | while IFS= read -r file; do
    allowed "$file" || printf '%s\n' "$file"
done)

if [ -n "$bad" ]; then
    echo "only_track: tracked files that are not Track code:" >&2
    printf '%s\n' "$bad" | sed 's/^/  /' >&2
    echo "Remove them, or add a rule to scripts/only_track.sh." >&2
    exit 1
fi
exit 0
