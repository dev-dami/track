# Windows on ARM (`--target aarch64-windows`, compiler/src/pe.trk with
# arm, ngen_a64.trk ax_import_call_win; docs/native.md "PE32+ layout"):
# structural checks only. Nothing here runs ARM64 Windows code: wine on an
# x86-64 host cannot load an ARM64 PE (CI's windows-arm job runs it).
# llvm-readobj and llvm-objdump must parse every image without a
# complaint. Commands run from the repository root.

need_llvm() {
    have llvm-readobj || skip "llvm-readobj not found"
    have llvm-objdump || skip "llvm-objdump not found"
}

t_winarm_hello_is_an_arm64_pe() {
    need_llvm
    in_repo "$TRACKC" build --target aarch64-windows examples/hello.trk -o "$T/hello.exe"
    rc_ok "build"
    eq "$(od -An -c -N 2 "$T/hello.exe" | tr -d ' ')" "MZ" "DOS magic"
    eq "$(od -An -tx1 -j 132 -N 2 "$T/hello.exe" | tr -d ' ')" "64aa" "COFF machine ARM64"
    cap llvm-readobj --file-headers --sections --coff-imports --coff-basereloc "$T/hello.exe"
    rc_ok "llvm-readobj"
    eq "$ERR" "" "llvm-readobj stderr"
    has "$OUT" "Format: COFF-ARM64" "format"
    has "$OUT" "IMAGE_FILE_MACHINE_ARM64 (0xAA64)" "machine"
    has "$OUT" "Magic: 0x20B" "PE32+"
    has "$OUT" "AddressOfEntryPoint: 0x1000" "entry at .text"
    has "$OUT" "SectionAlignment: 4096" "section alignment"
    has "$OUT" "IMAGE_DLL_CHARACTERISTICS_DYNAMIC_BASE" "dynamic base"
    has "$OUT" "IMAGE_SUBSYSTEM_WINDOWS_CUI" "console subsystem"
    has "$OUT" "Name: .reloc" "relocation section"
    has "$OUT" "Type: ABSOLUTE" "an empty relocation block"
    has "$OUT" "Name: kernel32.dll" "kernel32 imports"
    has "$OUT" "Symbol: WriteFile" "WriteFile imported"
    has "$OUT" "Symbol: ExitProcess" "ExitProcess imported"
    case "$OUT" in *RELOCS_STRIPPED*) fail "relocations marked stripped" ;; esac
}

t_winarm_examples_and_trackc_parse() {
    need_llvm
    local e s n=0
    for e in $(trk_files "$ROOT/examples") "$ROOT/compiler/src/main.trk"; do
        s=$(stem "$e")
        case "$s" in *_err) continue ;; esac
        in_repo "$TRACKC" build --target aarch64-windows "$e" -o "$T/$s.exe"
        rc_ok "$s: build"
        cap llvm-readobj --file-headers --sections --coff-imports "$T/$s.exe"
        rc_ok "$s: llvm-readobj"
        eq "$ERR" "" "$s: llvm-readobj stderr"
        has "$OUT" "IMAGE_FILE_MACHINE_ARM64" "$s: machine"
        cap llvm-objdump -d "$T/$s.exe"
        rc_ok "$s: llvm-objdump"
        eq "$ERR" "" "$s: llvm-objdump stderr"
        n=$((n + 1))
    done
    [ "$n" -ge 15 ] || fail "only $n images"
}

# Every import call is adrp x16 + ldr x16 + blr x16, and the slot the
# pair loads is one of the IAT's slots.
t_winarm_import_calls_load_iat_slots() {
    need_llvm
    in_repo "$TRACKC" build --target aarch64-windows examples/stdlib_demo.trk -o "$T/demo.exe"
    rc_ok "build"
    llvm-readobj --coff-imports "$T/demo.exe" >"$T/imp" || fail "llvm-readobj"
    llvm-objdump -d "$T/demo.exe" >"$T/dis" || fail "llvm-objdump"
    # The IAT slot of every imported symbol is 0x140000000 + its block's
    # ImportAddressTableRVA + 8 * (its index in that block); every `blr x16`
    # must sit right after an `adrp x16` + `ldr x16, [x16, #n]` pair that
    # loads one of those slots.
    cap awk '
function hex(s,   i, v) {
    sub(/^0x/, "", s)
    v = 0
    for (i = 1; i <= length(s); i++) v = v * 16 + index("0123456789abcdef", tolower(substr(s, i, 1))) - 1
    return v
}
function slot_key(n) { return sprintf("%.0f", n) }
function hex0x(n,   h, d) {
    h = ""
    while (n > 0) { d = n % 16; h = substr("0123456789abcdef", d + 1, 1) h; n = int(n / 16) }
    return "0x" (h == "" ? "0" : h)
}
FNR == NR {
    if ($1 == "Import") { nb++; nsym[nb] = 0; next }
    if (nb == 0) next
    if ($1 == "ImportAddressTableRVA:") { iat[nb] = hex($2); next }
    if ($1 == "Symbol:") { nsym[nb]++; sym[nb, nsym[nb]] = $2; next }
}
{ line[FNR] = $0 }
END {
    for (b = 1; b <= nb; b++)
        for (k = 1; k <= nsym[b]; k++)
            slots[slot_key(5368709120 + iat[b] + 8 * (k - 1))] = sym[b, k]
    calls = 0
    for (i = 3; i <= FNR; i++) {
        n = split(line[i], t, "\t")
        if (n != 3 || t[2] != "blr" || t[3] != "x16") continue
        na = split(line[i - 2], a, "\t")
        nl = split(line[i - 1], l, "\t")
        if (na != 3 || a[2] != "adrp" || a[3] !~ /^x16, 0x[0-9a-f]+$/ ||
            nl != 3 || l[2] != "ldr" || l[3] !~ /^x16, \[x16, #0x[0-9a-f]+\]$/) {
            print "blr x16 not after adrp + ldr: " line[i] > "/dev/stderr"
            exit 1
        }
        base = a[3]
        sub(/^x16, /, "", base)
        off = l[3]
        sub(/^.*#/, "", off)
        sub(/\]$/, "", off)
        slot = hex(base) + hex(off)
        if (!(slot_key(slot) in slots)) {
            print "call through " hex0x(slot) ", not an IAT slot" > "/dev/stderr"
            exit 1
        }
        calls++
    }
    print "ok " calls " import calls"
}' "$T/imp" "$T/dis"
    rc_ok "$OUT"
    has "$OUT" "ok " "verdict"
}

t_winarm_never_touches_x18() {
    need_llvm
    in_repo "$TRACKC" build --target aarch64-windows compiler/src/main.trk -o "$T/trackc.exe"
    rc_ok "build"
    llvm-objdump -d "$T/trackc.exe" >"$T/dis" || fail "llvm-objdump"
    grep -qE '\b[xw]18\b' "$T/dis" && fail "x18 (the TEB) is used: $(grep -m3 -E '\b[xw]18\b' "$T/dis")"
    grep -q 'blr' "$T/dis" || fail "no import calls"
    return 0
}

t_winarm_build_is_deterministic() {
    in_repo "$TRACKC" build --target aarch64-windows examples/hello.trk -o "$T/1.exe"
    rc_ok "first build"
    in_repo "$TRACKC" build --target aarch64-windows examples/hello.trk -o "$T/2.exe"
    rc_ok "second build"
    same_file "$T/1.exe" "$T/2.exe" "two builds"
}
