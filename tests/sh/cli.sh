# trackc CLI behaviour, ported from the stage0 CLI suite (which drove the
# Rust `track` binary; trackc has the same commands and messages).

t_cli_help() {
    trackc --help
    rc_ok "--help"
    has "$OUT$ERR" "USAGE:" "help text"
}

t_cli_check_command() {
    write "$T/test.trk" 'fn main() -> void { print(42); }'
    trackc_in "$T" check test.trk
    rc_ok "check"
    has "$OUT" "Check passed" "stdout"
}

t_cli_invalid_command() {
    trackc nonexistent_command
    rc_fail "unknown command"
    has "$ERR" "Unknown command" "stderr"
}

t_cli_version_reports_1_0_0() {
    trackc --version
    rc_ok "--version"
    has "$OUT$ERR" "1.0.0" "version"
}

t_cli_duplicate_function_is_a_diagnostic() {
    write "$T/dup.trk" 'fn place_root() -> i64 { return 1; }
fn place_root() -> i64 { return 2; }
fn main() -> i64 { print(place_root()); return 0; }
'
    local mode
    for mode in check build; do
        trackc_in "$T" "$mode" dup.trk
        rc_is 1 "$mode"
        has "$ERR" "error[E0201]: duplicate definition of function 'place_root'" "$mode"
        lacks "$ERR" "panicked" "$mode"
    done
}

t_cli_duplicate_function_through_import_is_a_diagnostic() {
    write "$T/other.trk" 'fn place_root() -> i64 { return 1; }
'
    write "$T/main.trk" 'import "other";
fn place_root() -> i64 { return 2; }
fn main() -> i64 { print(place_root()); return 0; }
'
    local mode
    for mode in check build; do
        trackc_in "$T" "$mode" main.trk
        rc_is 1 "$mode"
        has "$ERR" "error[E0201]: duplicate definition of function 'place_root'" "$mode"
    done
}

# Build with no -o: the executable is written next to the source's stem.
t_cli_build_and_run_generics() {
    write "$T/gen.trk" 'fn identity<T>(x: T) -> T { return x; } fn main() -> void { let a: i32 = 7; print(identity(a)); }'
    trackc_in "$T" build gen.trk
    rc_ok "build generics"
    [ -x "$T/gen" ] || fail "no executable gen"
    observe "$T/gen"
    stdout_is '7\n' "run"
}

# `trackc ir`: every construct lowers and verifies; the dump is stable text.
t_cli_ir_dump_lowers_and_verifies() {
    write "$T/ir.trk" 'struct P { x: i64 }
union S { Num(i64), None }
fn pick(n: i64) -> S { if n > 0 && n < 9 { return S::Num(n); } return S::None; }
fn main() -> i64 {
    let a = [1, 2];
    let mut p = P { x: 0 };
    for i in 0..2 { p.x = p.x + a[i]; }
    for v in a { p.x = p.x + v; }
    let x = 1;
    let x = if x > 0 { let x = 5; x } else { 0 };
    match pick(p.x) { S::Num(k) if k > x => print(k), _ => print(x) }
    return 0;
}
'
    trackc_in "$T" ir ir.trk
    rc_ok "ir"
    has "$OUT" "fn pick(v0)" "parameters"
    has "$OUT" "= alloc heap [" "alloc"
    has "$OUT" "setfield " "field store"
    lacks "$OUT$ERR" "unlowered" "unlowered"
    local first=$OUT
    trackc_in "$T" ir ir.trk
    eq "$OUT" "$first" "stable"
}

# `trackc ir` lowers faithfully to ngen: the register each instruction reads.
ir_of() {
    write "$T/ir.trk" "$1"
    trackc_in "$T" ir ir.trk
    rc_ok "ir"
}

t_cli_ir_lens_block_yields_its_value() {
    ir_of 'struct P { x: i64 }
fn get_x(p: P) -> i64 { with p -> l { l.x } }
fn main() -> i64 { let p = P { x: 42 }; print(get_x(p)); return 0; }
'
    has "$OUT" 'fn get_x(v0)
b0:
  v1 = field v0 .x
  ret v1
' "lens value is returned"
}

t_cli_ir_assign_keeps_the_value_from_before_the_index() {
    ir_of 'fn main() -> i64 {
    let mut a = [0, 0];
    let mut x = 1;
    a[if true { x = 99; 0 } else { 0 }] = x;
    print(a[0]);
    return 0;
}
'
    has "$OUT" "v7 = copy v6" "snapshot of x"
    has "$OUT" "v8 = copy v4" "the array is read before the index"
    has "$OUT" "setindex v8 v9 v7" "stores the snapshot"
}

t_cli_ir_binop_reads_a_left_local_before_the_right_side() {
    ir_of 'fn main() -> i64 {
    let mut x = 1;
    print(x - if true { x = 10; 0 } else { 0 });
    return 0;
}
'
    has "$OUT" "v2 = copy v1" "x is copied before the if"
    has "$OUT" "= sub v2 v3" "the sub uses the copy"
}

t_cli_ir_index_reads_a_local_array_after_the_index() {
    ir_of 'fn main() -> i64 {
    let mut a = [1, 2];
    print(a[if true { a = [7, 8]; 0 } else { 0 }]);
    return 0;
}
'
    has "$OUT" "= index v4 v5" "a is v4, not a copy made before the index"
}

t_cli_ir_field_and_tuple_stores_take_a_copy() {
    ir_of 'struct P { x: i64 }
fn main() -> i64 {
    let mut p = P { x: 1 };
    let mut n = 3;
    p.x = if true { n = 9; n } else { 0 };
    let mut t = (1, 2);
    t.1 = n;
    print(p.x);
    return 0;
}
'
    has "$OUT" "setfield v3 .x v10" "field store"
    has "$OUT" "v15 = copy v5" "tuple value copied"
    has "$OUT" "store v14 1 v15" "tuple store"
}

t_cli_ir_let_ending_a_body_is_its_value() {
    ir_of 'fn f() -> i64 { let a = 5; }
fn main() -> i64 { print(f()); return 0; }
'
    has "$OUT" 'v1 = copy v0
  ret v1
' "the let value is returned"
}

t_cli_ir_lens_in_a_branch_is_the_branch_value() {
    ir_of 'struct P { x: i64 }
fn h(n: i64) -> i64 { let p = P { x: n }; if n > 0 { with p -> l { l.x + 1 } } else { 0 } }
fn main() -> i64 { print(h(6)); return 0; }
'
    has "$OUT" "v9 = add v7 v8" "lens expression"
    has "$OUT" "v4 = copy v9" "becomes the if value"
}

t_cli_ir_repeat_literal_statement_is_lowered() {
    ir_of 'fn side() -> i64 { print(1); return 1; }
fn main() -> i64 { [side(); 2]; return 0; }
'
    has "$OUT" "call side" "the value is evaluated"
    has "$OUT" "= alloc " "the array is made"
}

t_cli_ir_prints_xor() {
    ir_of 'fn main() -> i64 { let a = 5; let b = 3; return a ^ b; }
'
    has "$OUT" " = xor v" "xor has its name"
    lacks "$OUT" "?" "no unknown operator"
}

t_cli_all_defined_accepts_a_negative_variant_call() {
    write "$T/neg.trk" 'enum E { Neg = -1 }
fn main() -> i64 { let x = E::Neg(); return x; }
'
    trackc_in "$T" check --all-defined neg.trk
    rc_ok "check --all-defined"
}

# Six runs at once: each `trackc run` builds and runs its own temporary
# binary, so every one prints the number of the program it was given.
t_cli_parallel_runs_keep_their_own_output() {
    local i
    for i in 1 2 3 4 5 6; do
        write "$T/p$i.trk" "fn main() -> void { print($((i * 11))); }
"
    done
    for i in 1 2 3 4 5 6; do
        (cd "$T" && "$TRACKC" run "p$i.trk" >"$T/out$i" 2>"$T/err$i") &
    done
    wait
    for i in 1 2 3 4 5 6; do
        [ -s "$T/out$i" ] || fail "run $i printed nothing: $(head -n 5 "$T/err$i")"
        eq "$(cat "$T/out$i")" "$((i * 11))" "run $i printed another run's program"
    done
}
