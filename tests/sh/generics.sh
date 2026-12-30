# Generic structs must agree on field types even when values are nested.
t_composite_members() {
    local init
    for init in 'Box<[Str; 1]> { val: [7] }' 'Box<(i64, Str)> { val: (1, 7) }' 'Box<(i64, i64)> { val: (1, 2, 3) }'; do
        write "$T/box.trk" "struct Box<T> { val: T }
fn main() { let b = $init; }"
        trackc check "$T/box.trk"
        rc_is 1 "$init"
        has "$ERR" "Field 'val' of struct" "$init"
    done

    write "$T/arg.trk" 'struct Box<T> { val: T }
fn use_box(b: Box<[Str; 1]>) { print_str(&b.val[0]); }
fn main() { let b = Box<[i64; 1]> { val: [7] }; use_box(b); }'
    trackc check "$T/arg.trk"
    rc_is 1 "array argument"
    has "$ERR" "Argument 1 of 'use_box' expects struct" "array argument"

    write "$T/width.trk" 'struct Box<T> { val: T }
fn main() {
    let b = Box<([i32; 1], i32)> { val: ([7], 8) };
    print(b.val.0[0] + b.val.1);
}'
    trackc_in "$T" run width.trk
    rc_ok "integer widths"
    stdout_is '15\n' "integer widths"
}

t_instance_result() {
    write "$T/wrap.trk" 'struct Box<T> { val: T }
fn wrap<T>(x: T) -> Box<T> { return Box<T> { val: x }; }
fn use_box(b: Box<Str>) { print_str(&b.val); }
fn main() { let b = wrap(7); use_box(b); }'
    trackc check "$T/wrap.trk"
    rc_is 1 "generic return"
    has "$ERR" "Argument 1 of 'use_box' expects struct" "generic return"
}

t_long_type_argument() {
    local types values
    printf -v types 'i64,%.0s' {1..31}
    printf -v values '7,%.0s' {1..31}
    write "$T/long.trk" "struct Box<T> { val: T }
fn main() {
    let b = Box<(${types%,})> { val: (${values%,}) };
    print(b.val.30);
}"
    trackc_in "$T" run long.trk
    rc_ok "31-element tuple type"
    stdout_is '7\n' "last tuple member"
}

t_void_argument() {
    write "$T/void.trk" 'struct Marker<T> {}
fn main() { let _m = Marker<void> {}; }'
    trackc check "$T/void.trk"
    rc_ok "void type argument"
}

t_composite_names() {
    local ty
    for ty in 'ptr<Missing>' '&Missing' '[]Missing' '[Missing; 1]' '(i64, Missing)'; do
        write "$T/arg.trk" "struct Box<T> { val: T }
fn read(b: Box<$ty>) {}"
        trackc check "$T/arg.trk"
        rc_is 1 "$ty"
        has "$ERR" "Unknown type 'Missing'" "$ty"
    done

    write "$T/field.trk" 'struct Box<T> { val: (T, [ptr<Missing>; 2]) }'
    trackc check "$T/field.trk"
    rc_is 1 "template field"
    has "$ERR" "Unknown type 'Missing'" "template field"

    write "$T/known.trk" 'struct Box<T> { val: (T, [ptr<T>; 2]) }
fn read<U>(b: Box<(&U, []U)>) {}'
    trackc check "$T/known.trk"
    rc_ok "owner type parameters"
}

t_parameter_shadow() {
    write "$T/shadow.trk" 'struct T<X> { val: X }
struct Box<T> { val: T }
fn identity<T>(x: T) -> T { return x; }
fn main() {
    let a = T<i64> { val: 7 };
    let b = Box<i64> { val: identity(a.val) };
    print(b.val);
}'
    trackc_in "$T" run shadow.trk
    rc_ok "local type parameters shadow a template"
    stdout_is '7\n' "global template outside the declarations"

    write "$T/bare.trk" 'struct T<X> { val: X }
fn identity<T>(x: T) -> T { return x; }
fn bad(x: T) {}'
    trackc check "$T/bare.trk"
    rc_is 1 "bare template"
    has "$ERR" "Type 'T' expects 1 type argument(s) but got 0." "bare template"
}

# A generic body is checked once per instantiation, so a call to a
# single-item import alias is checked more than once: the rewrite to the
# export is for the backends, and the export stays unregistered, so the
# second walk must still validate the alias the call was written with.
t_alias_call_in_generic_body() {
    write "$T/inst.trk" 'import "std/io" as say :: { println };
fn f<T>(x: T) { say("hello"); }
fn main() { f(7); f("x"); }'
    trackc_in "$T" run inst.trk
    rc_ok "two instantiations"
    stdout_is 'hello\nhello\n' "each instantiation"

    write "$T/bare.trk" 'import "std/io" as say :: { println };
fn main() { println("hello"); }'
    trackc check "$T/bare.trk"
    rc_is 1 "bare export"
    has "$ERR" "Undefined function 'println'" "bare export"

    # The managed guard judges the export the alias reaches, on the walk that
    # rewrites it.
    write "$T/managed.trk" 'import "std/fs" as qx :: { file_close };
fn f<T>(x: T) { qx(0); }
fn main() { f(1); f("x"); }'
    trackc check "$T/managed.trk"
    rc_is 1 "managed alias in a generic body"
    has "$ERR" "'file_close' is managed automatically by the compiler" "managed alias in a generic body"
}

# The rewrite records the alias the call was written with, and stops there:
# the export it rewrote to may itself be an alias name in the same file, so
# a second walk must not follow that chain to a third name.
t_alias_chain_in_generic_body() {
    write "$T/chain.trk" 'import "std/io" as say :: { println };
import "std/fs" as println :: { file_close };
fn f<T>(x: T) { say("hello"); }
fn main() { f(7); f("x"); }'
    trackc_in "$T" run chain.trk
    rc_ok "export that is another alias, managed"
    stdout_is 'hello\nhello\n' "each instantiation"

    write "$T/eprint.trk" 'import "std/io" as say :: { println };
import "std/io" as println :: { eprint };
fn f<T>(x: T) { say("hello"); }
fn main() { f(7); f("x"); }'
    trackc_in "$T" run eprint.trk
    rc_ok "export that is another alias, kept"
    stdout_is 'hello\nhello\n' "say stays println"
    eq "$ERR" "" "say stays println"
}

# A loop that carries a borrow is walked again while its borrows grow, so a
# rewritten alias call inside its body is checked twice as well.
t_alias_call_in_loop_body() {
    write "$T/loop.trk" 'import "std/io" as say :: { println };
fn main() -> void {
    let a = 1;
    let b = 2;
    let mut r = &a;
    let mut i = 0;
    while i < 3 {
        say("hi");
        r = &b;
        i = i + 1;
    }
    print_int(*r);
}'
    trackc_in "$T" run loop.trk
    rc_ok "loop walked twice"
    stdout_is 'hi\nhi\nhi\n2\n' "each iteration"
}

# A generic struct's array and tuple literal fields are checked element by
# element against the instance's type arguments.
t_literal_elements_fit_instance() {
    write "$T/bad.trk" 'struct Box<T> { val: T }
fn main() { let b = Box<[Str; 2]> { val: ["hello", 7] }; }'
    trackc check "$T/bad.trk"
    rc_is 1 "mixed array"
    has "$ERR" "Field 'val' of struct" "mixed array"

    write "$T/tup.trk" 'struct Box<T> { val: T }
fn main() { let b = Box<([Str; 2], i64)> { val: (["a", 7], 1) }; }'
    trackc check "$T/tup.trk"
    rc_is 1 "mixed array in a tuple"

    write "$T/ok.trk" 'struct Box<T> { val: T }
fn main() {
    let a = Box<[Str; 2]> { val: ["hello", "world"] };
    let b = Box { val: (1, "x") };
    let c = Box { val: [1, 2, 3] };
    print_int(c.val[2]);
}'
    trackc_in "$T" run ok.trk
    rc_ok "same-typed elements"
    stdout_is '3\n' "same-typed elements"
}

# The arguments of a generic call agree on each type parameter.
t_generic_args_agree() {
    write "$T/bad.trk" 'struct Box<T> { val: T }
fn pick<T>(a: Box<T>, b: Box<T>) -> Box<T> { return b; }
fn use_box(b: Box<Str>) { print_str(&b.val); }
fn main() {
    let a = Box<Str> { val: "hello" };
    let b = Box<i64> { val: 7 };
    let c = pick(a, b);
    use_box(c);
}'
    trackc check "$T/bad.trk"
    rc_is 1 "conflicting boxes"
    has "$ERR" "Argument 2 of 'pick' expects 'Str' but got 'i64'." "conflicting boxes"

    write "$T/ok.trk" 'struct Box<T> { val: T }
fn pick<T>(a: Box<T>, b: Box<T>) -> Box<T> { return b; }
fn one<T>(x: &T) { print_int(1); }
fn show<T>(b: &Box<T>) { print_int(2); }
fn add(a: i64, b: i64) -> i64 { return a + b; }
union U { A(i64), B }
fn main() {
    let x = pick(Box { val: 1 }, Box { val: 2 });
    print_int(x.val);
    one(1);
    let b = Box { val: 7 };
    show(b);
    let u = U::A(3);
    match u {
        U::A(y) => print_int(add(y, y)),
        U::B => print_int(0),
    }
}'
    trackc_in "$T" run ok.trk
    rc_ok "matching arguments"
    stdout_is '2\n1\n2\n6\n' "matching arguments"

    # rej_vec: an untyped first argument binds nothing to check against.
    write "$T/vec.trk" 'struct P { x: i64 }
fn p<T>(a: T, b: T) -> void { }
fn f(v: i64, x: P) -> void { p(vec_get(v, 0), x); }
fn main() -> void { }'
    trackc check "$T/vec.trk"
    rc_ok "unknown argument first"
}

# A type that was only guessed never conflicts with another argument.
t_guessed_types_do_not_conflict() {
    write "$T/unk_instance.trk" 'struct B<T> { v: T }
fn m<T>(x: (T, i64)) -> B<T> { let (v, _) = x; return B<T> { v: v }; }
fn p<T>(a: B<T>, b: B<T>) { }
fn main() {
    let _k = B<i32> { v: 1 };
    p(m(("a", 1)), B<Str> { v: "b" });
}'
    trackc check "$T/unk_instance.trk"
    rc_ok "unk_instance"

    write "$T/let_guess.trk" 'struct B<T> { v: T }
fn p<T>(a: B<T>, b: B<T>) { }
fn go(v: i64) {
    let a = B { v: vec_get(v, 0) };
    p(a, B<Str> { v: "b" });
}
fn main() { }'
    trackc check "$T/let_guess.trk"
    rc_ok "let_guess"

    write "$T/wrap_guess.trk" 'struct B<T> { v: T }
fn wrap<T>(x: T) -> B<T> { return B<T> { v: x }; }
fn p<T>(a: B<T>, b: B<T>) { }
fn go(v: i64) {
    let a = wrap(vec_get(v, 0));
    p(a, B<Str> { v: "b" });
}
fn main() { }'
    trackc check "$T/wrap_guess.trk"
    rc_ok "wrap_guess"

    write "$T/branch_locals.trk" 'struct B<T> { v: T }
fn f<T>(a: T, b: T) { }
fn main() {
    let a = B<i32> { v: 1 };
    f(a, if true { let x: i32 = 2; B { v: x } } else { B { v: 3 } });
}'
    trackc check "$T/branch_locals.trk"
    rc_ok "branch_locals"

    write "$T/if_guess.trk" 'struct B<T> { v: T }
fn p<T>(a: B<T>, b: B<T>) { }
fn go(v: i64, c: bool, h: i64) {
    let y = if c { "s" } else { vec_get(v, 0) };
    let a = B { v: y };
    p(a, B<i64> { v: h });
}
fn main() { }'
    trackc check "$T/if_guess.trk"
    rc_ok "if_guess"
}

# A function-local type alias works as a type argument.
t_local_alias_type_argument() {
    write "$T/local.trk" 'struct Box<T> { val: T }
fn main() {
    type N = i64;
    let b = Box<N> { val: 7 };
    print_int(b.val);
}'
    trackc_in "$T" run local.trk
    rc_ok "local alias"
    stdout_is '7\n' "local alias"
}

# A negated literal, and arithmetic on literals and consts, is a known integer.
t_integer_expressions_are_known() {
    local elem
    for elem in '-7' '1 + 2' '-(3 * 2)' 'SEVEN' '-SEVEN + 1'; do
        write "$T/lit.trk" "struct Box<T> { val: T }
const SEVEN = 7;
fn main() { let b = Box<[Str; 2]> { val: [\"hello\", $elem] }; print_str(&b.val[1]); }"
        trackc check "$T/lit.trk"
        rc_is 1 "element $elem"
        has "$ERR" "Field 'val' of struct" "element $elem"

        write "$T/arg.trk" "const SEVEN = 7;
fn pick<T>(a: T, b: T) -> T { return b; }
fn main() { let x = pick(\"hello\", $elem); print_str(&x); }"
        trackc check "$T/arg.trk"
        rc_is 1 "argument $elem"
        has "$ERR" "Argument 2 of 'pick'" "argument $elem"
    done

    write "$T/ok.trk" 'struct Box<T> { val: T }
const SEVEN = 7;
fn pick<T>(a: T, b: T) -> T { return b; }
fn main() {
    let b = Box<[Str; 2]> { val: ["hello", "world"] };
    print_str(&b.val[1]);
    let n = Box<[i64; 3]> { val: [1, -7, -SEVEN + 1] };
    print_int(n.val[1]);
    print_int(pick(-1, SEVEN * 2));
}'
    trackc_in "$T" run ok.trk
    rc_ok "known integers that agree"
    stdout_is 'world\n-7\n14\n' "known integers that agree"

    # A negated guess is still only a guess.
    write "$T/guess.trk" 'struct Box<T> { val: T }
fn go(v: i64) { let b = Box<[Str; 2]> { val: ["hello", -vec_get(v, 0)] }; }
fn main() { }'
    trackc check "$T/guess.trk"
    rc_ok "negated guess"

    # A comparison, a logical operator and `!` yield a bool whatever their
    # operands are, so none of them is an integer expression.
    write "$T/logic.trk" 'struct Box<T> { val: T }
fn pick<T>(a: T, b: T) -> T { return b; }
fn main() {
    let a = Box<[bool; 2]> { val: [true, 1 && 2] };
    if a.val[1] { print("and"); }
    let o = Box<[bool; 2]> { val: [true, 1 || 0] };
    if o.val[1] { print("or"); }
    if pick(true, 1 && 2) { print("pick"); }
    if pick(true, !false) { print("not"); }
}'
    trackc_in "$T" run logic.trk
    rc_ok "logical operators are bools"
    stdout_is 'and\nor\npick\nnot\n' "logical operators are bools"

    # An inferred instance must agree with that: the type it is built from is
    # the bool the logical operator answers, not its left operand's integer.
    write "$T/inferlogic.trk" 'struct Box<T> { val: T }
fn main() {
    let b = Box { val: 1 && 2 };
    if b.val { print("ok"); }
}'
    trackc_in "$T" run inferlogic.trk
    rc_ok "inferred logical value"
    stdout_is 'ok\n' "inferred logical value"

    # An untyped let carries the bool into an instance and a generic call.
    write "$T/inferlet.trk" 'struct Box<T> { val: T }
fn pick<T>(a: T, b: T) -> T { return b; }
fn main() {
    let x = 1 && 2;
    if pick(true, x) { print("ok"); }
    let b = Box { val: x };
    if b.val { print("ok"); }
}'
    trackc_in "$T" run inferlet.trk
    rc_ok "untyped let logical value"
    stdout_is 'ok\nok\n' "untyped let logical value"

    # An inferred array and repeat are [bool; 2] whichever element holds the
    # logical operator.
    write "$T/inferarray.trk" 'struct Box<T> { val: T }
fn main() {
    let b = Box { val: [true, 1 || 0] };
    if b.val[1] { print("ok"); }
    let c = Box { val: [1 && 2, false] };
    if c.val[0] { print("ok"); }
    let r = Box { val: [0 || 1; 2] };
    if r.val[1] { print("ok"); }
}'
    trackc_in "$T" run inferarray.trk
    rc_ok "inferred bool array"
    stdout_is 'ok\nok\nok\n' "inferred bool array"

    # Being no integer, a bool still conflicts with a string element.
    local bad
    for bad in '-7' '!false'; do
        write "$T/conflict.trk" "struct Box<T> { val: T }
fn main() { let b = Box<[Str; 2]> { val: [\"hello\", $bad] }; print_str(&b.val[1]); }"
        trackc check "$T/conflict.trk"
        rc_is 1 "conflict with $bad"
        has "$ERR" "Field 'val' of struct" "conflict with $bad"
    done
}

# Every occurrence of `T` is checked, also inside the argument that bound it.
t_binding_argument_is_checked() {
    local prelude='struct Box<T> { val: T }
struct Pair<A, B> { first: A, second: B }
fn pick<T>(p: Pair<T, T>) -> Box<T> { return Box<T> { val: p.second }; }
fn use_box(b: Box<Str>) { print_str(&b.val); }'
    write "$T/bad.trk" "$prelude
fn main() {
    let p = Pair<Str, i64> { first: \"hello\", second: 7 };
    use_box(pick(p));
}"
    trackc check "$T/bad.trk"
    rc_is 1 "conflict inside one argument"
    has "$ERR" "Argument 1 of 'pick'" "conflict inside one argument"

    write "$T/ok.trk" "$prelude
fn main() {
    let p = Pair<Str, Str> { first: \"hello\", second: \"world\" };
    use_box(pick(p));
}"
    trackc_in "$T" run ok.trk
    rc_ok "agreeing pair"
    stdout_is 'world\n' "agreeing pair"
}

# An alias of a Copy type is Copy; an alias of a linear type stays linear.
t_alias_copy_class() {
    local decl
    for decl in global local; do
        local g='' l=''
        if [ $decl = global ]; then g='type N = i64;'; else l='type N = i64;'; fi
        write "$T/copy.trk" "struct Box<T> { val: T }
$g
fn twice<T>(x: T) { print_int(x); print_int(x); }
fn main() {
    $l
    let b = Box<N> { val: 7 };
    twice(b.val);
    let r = [b.val; 2];
    print_int(r[1]);
}"
        trackc_in "$T" run copy.trk
        rc_ok "$decl alias"
        stdout_is '7\n7\n7\n' "$decl alias"
    done

    write "$T/linear.trk" 'struct Box<T> { val: T }
fn once<T>(x: T) { let a = x; let b = x; }
fn main() { type N = Str; let b = Box<N> { val: "a" }; once(b.val); }'
    trackc check "$T/linear.trk"
    rc_is 1 "linear alias argument"
    has "$ERR" "already spent" "linear alias argument"

    write "$T/repeat.trk" 'struct Box<T> { val: T }
fn main() { type N = Str; let b = Box<N> { val: "a" }; let r = [b.val; 2]; }'
    trackc check "$T/repeat.trk"
    rc_is 1 "linear alias repeat"
    has "$ERR" "Cannot repeat" "linear alias repeat"
}
