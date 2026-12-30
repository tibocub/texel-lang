# Types as values: what other languages did, and what texel could take

Written before any code, to decide whether texel gets a Zig-like `type` type and compile-time type information. Facts marked **(run)** were checked by
running the language here (Zig 0.16.0, rustc, Go); the rest come from the pages named, and a page that did not say something is listed as not covered.

## What texel has today (tested)

- `fn f[T](x: T)`, `class Box[T]`: a type *parameter*. The checker makes one copy of the function per type (`generic_call`, `instantiate_type`), so the
  interpreter, the JIT and the C backend never see a generic. `sizeof(T)` works inside (`1`, `8`, `24` for `i8`, `f64`, `str`).
- Missing: naming the type yourself (`zero[i32]()` is "not supported yet"), using `T` as an expression (`if T == int`: "unknown name `T`"), keeping a type in a
  variable (`let t = int`), a function that returns a type, any way to ask a type for its fields. `fn f(T: type)` is reserved: "the type `type` is not supported".
- `@` already means a tag or an attribute (`@linux`, `@nogc`), so Zig's `@typeInfo(T)` cannot be spelled that way: it would be a plain function.

## What each language does

**Zig (run).** `type` is an ordinary value that exists only at compile time: `var t: type = i32` is an error ("types are not available at runtime").
`fn zero(comptime T: type) T` takes one; `fn Pair(comptime A: type, comptime B: type) type { return struct { a: A, b: B }; }` returns one, and that is how
every generic container is written. `@typeInfo(T)` returns a tagged value (`.int`, `.float`, `.@"struct" => |s|`) and `inline for (s.fields) |f|` unrolls a
loop over the fields, with `@field(x, f.name)` to read one: a serializer is 15 lines of ordinary code. Errors name the call chain
("referenced by: main: b.zig:7:12"). **Making a type from a description changed:** Zig 0.16 has no `@Type` any more (`invalid builtin function: '@Type'`); a
struct is built with `@Struct(layout, backing, names, types, attrs)` and the other kinds have their own builders. The one-builtin-for-everything design was
replaced, which is a warning about how hard that corner is.

**Nim** (`~/Code/nim-lang`, manual and `lib/`). `typedesc` is "the special type" of type names: `proc new(T: typedesc): ref T`, `int.maxval`, and
`typedesc[SomeInteger]` as a constraint with overloads. Procs taking `typedesc` are implicitly generic. `static[T]` is a *value* known at compile time
(`Matrix[M, N: static int; T]`). `when T is int` picks code at compile time. Fields: the `fields` and `fieldPairs` iterators ("really transforms the `for`
and unrolls the loop. The current implementation also has a bug that affects symbol binding in the loop body", says `lib/system/iterators.nim`), and
macros get types as syntax trees (`getTypeImpl`). Lesson: typedesc is useful; unrolling a loop by rewriting it is where Nim has an admitted bug.

**Odin** (odin-lang.org/docs/overview, read through a subagent; the last part of the page was not read in full). `typeid` is "a unique identifier for an Odin
type" and is comparable; `typeid_of(T)`, `type_of(x)`, `size_of(T)`. A type is passed as `$T: typeid` (`my_new :: proc($T: typeid) -> ^T`), or inferred
(`$T`). **Not shown: a procedure that returns a type**; generic *data* types are written `Table_Slot :: struct($Key, $Value: typeid)`. Compile-time checking
is `where` clauses, `when`, `#assert` and the `intrinsics` (`type_is_integer(T)`, `type_has_field(T, "name")`, `type_field_bit_offset`). `any` is a pointer plus a
`typeid`, and the page says to avoid it except for printing. Run-time type information exists (`type_info_of(id)` gives `^runtime.Type_Info`, `core:reflect`
walks it, `-no-rtti` removes it); field tags such as `json:"username"` are read by `core:encoding/json`. Not covered by the page: how `core:reflect` walks a struct.

**Jai** (only a community primer, secondhand; the author says Jon Blow disagrees with parts of it). `$T` deduces a type from a value
(`sum :: (a: $T, b: T) -> T`); a type table is kept in the program and walked with `for _type_table`; `Any` takes any value; `#run` runs any function at
compile time in a bytecode interpreter. The primer does not show a first-class `Type` value, `type_info(T)`, `#insert` or a serializer, so nothing is
claimed here about them.

**Rust (run, and the nightly docs).** Generics are traits (`fn zero<T: Zero>() -> T`), the type is named with `zero::<i32>()`; `TypeId::of::<T>()`,
`type_name::<T>()` and `size_of::<T>()` work (run), and `dyn Any` downcasts. There is no field reflection in the language: serializers are `#[derive]` proc
macros that read the source. A nightly-only `std::mem::type_info` (tracking issue #146922, every item "Experimental") is being added: `TypeKind`, `FieldId`,
`VariantId`, `Trait`, ... "for a runtime or const-eval processable way". The page does not say how fields are walked or whether a type can be built.

**Go (run).** `func Zero[T Number]() T`, `Zero[int]()` names the type; constraints are interfaces. Types are not values; `reflect.TypeOf(v)` walks fields **at run
time** (`A int`, `B float64`), which costs speed and loses the compile-time checks.

**Mojo** (docs page for `std.reflection.type_info`). It has `reflect[T].name()` and function-name introspection; the page covers no fields, sizes or type
creation, so nothing more is claimed.

**D** (dlang.org/spec/template.html and traits.html, read through a subagent: the type-trait lines and `template t(T : int)` are verbatim, the rest of the
pages was cut off, so constraints and IFTI come from a summary). `template t(T) { ... }`; a caller names the types with `!`: `square!(int)(3)`, or `TFoo!int.Ptr`.
Function templates infer the arguments when they can (IFTI: `square(3)`), and a type that appears in no parameter must be given with `!`. Constraints go after
the parameter list: `void foo(int N)() if (N & 1)`. Specialization is written in the parameter: `template t(T : int)`, and "the template picked is the one that is most
specialized that fits"; ambiguity is an error. Reflection is `__traits(allMembers, S)`, `__traits(getMember, s, "x")`, `__traits(hasMember, S, "m")`,
`__traits(isIntegral, T)`, `.tupleof` for the fields as a sequence, and `static foreach` to unroll. "Semantic analysis is not done until instantiation": a template
body is only parsed until it is used (the same thing texel's generics do). D keeps ordinary overloading next to templates.

**C3** (c3-lang.org/generic-programming/*, through a subagent; short extracts). Generics are a module parameter: `module stack <Type>;` and the user writes
`Stack{int}`; functions and methods inside are generic, and a method can target one instance (`fn int Foo{int}.add(self, int b)`). The pages show inference only from the
assignment target. Constraints: `@require $defined(...)` on the module, `$assert(...)`, `@if(...)` on a member. Compile-time control is a second set of keywords:
`$if`/`$else`/`$endif`, `$switch`, `$for`, `$foreach $field : $Type::members:` with `$field.name`, `$field.offset`, `$field.size`; properties of a type are written
`Foo::size`, `Foo::name`, `Foo::members`, `int::kind`, `Foo::typeid`; `$Typeof(expr)` takes a type without evaluating, `$Typefrom("float")` goes the other way. Runtime:
`any` is "a typed `void*`" and its `.type` compares with `Foo::typeid`; "a much smaller set" of properties exists at run time than at compile time. The pages read do not mention
function overloading (the FAQ was not read).

**Pony** (`~/Code/ponyc`, `design/PONY_LANGUAGE_DESIGN.md` and `packages/`). Generics are written `class Foo[A: Comparable[A] #read]`, `fun apply[X](x: X)`, `Sort[Array[String], String](array)`;
the design doc calls a generic's expansion "reified", and `Name(get())` shows the type argument being inferred. A bound is an **interface, and interfaces are
structural** (`interface Comparable[A: ...]` in `packages/builtin/compare.pony`: any type with `lt`, `eq` fits without declaring it). A compile-time type test is
`iftype X <: U64 then "u64" else "other" end`. There is **no reflection**, and no function overloading (a method name is unique in its type). Pony's own weight sits
elsewhere: *reference capabilities* (`iso`, `val`, `ref`, `box`, `tag`) are part of every type and of every bound (`[A: Any val]`), which is how it proves data-race freedom between actors. That
is a memory/threading model, not a way to name types, and it does not transfer to texel (`own T`, copy-between-threads) without becoming the whole language.

## How they line up (this is what decides the syntax)

|           | name a type at the call                       | inferred from the arguments | compile-time test on a type                          | walk the fields                          | constraint                             | overloading              |
|-----------|-----------------------------------------------|-----------------------------|------------------------------------------------------|------------------------------------------|----------------------------------------|--------------------------|
| Zig (run) | `f(i32)`: an ordinary argument of type `type` | `anytype`                   | plain `if (T == i32)`; dead branch not checked (run) | `inline for (@typeInfo(T)...)`           | none; error shows the call chain (run) | no                       |
| Odin      | `f(i32)` with `$T: typeid`                    | `x: $T`                     | `when`                                               | runtime `reflect`, intrinsics            | `where`                                | explicit groups          |
| D         | `f!int()`                                     | yes (IFTI)                  | `static if`, `is(...)`                               | `__traits`, `.tupleof`, `static foreach` | `if (cond)` after the parameters       | yes, plus specialization |
| C3        | `f{int}()`                                    | assignment target           | `$if`, `$switch`                                     | `$foreach $f : $T::members`              | `@require`, `$defined`                 | not mentioned            |
| Pony      | `f[U64]()`                                    | yes                         | `iftype X <: U64`                                    | none                                     | structural interface                   | no                       |
| Nim       | `f(int)` with `T: typedesc`                   | yes                         | `when T is int`                                      | `fields`/`fieldPairs`                    | `typedesc[SomeInteger]`, concepts      | yes                      |
| Rust / Go | `f::<i32>()` / `f[int]()`                     | yes                         | traits (no test) / no                                | derive macros / run-time `reflect`       | traits / interfaces                    | no                       |

Two families. **The type is an ordinary argument** (Zig, Odin, Nim): `zero(i32)`, one argument list, no second syntax at the call. **A separate list at the call** (D `!`, C3 `{}`, Pony and
Rust and Go `[]`): `zero[i32]()`. texel's first idea (`f[T](x)` at the call) sits in the second family, and that is what the user found unclear: it adds a second list
to learn, and it is redundant whenever the arguments already say the type. The first family needs nothing new at the call.

Another pattern: only Zig reuses the ordinary `if` for the compile-time test. Odin, D, C3, Pony and Nim each add a keyword (`when`, `static if`, `$if`, `iftype`). And
all five that offer a field walk (Zig, D, C3, Nim, Odin's reflect) need a loop that is unrolled at compile time, because each field can have another type; Zig and C3 spell it differently from the
ordinary loop (`inline for`, `$foreach`), D reuses `foreach` under `static`.

## What this means for the three examples

The point is right: reflection at compile time maps to C *because the result is ordinary code*. Whatever the loop over `fields` produces is expanded before the
backends run, as generics are now, so the C is plain structs and functions and the interpreter and the JIT run the same expanded IR. The price is the one
generics already have: one copy per type (code size), and errors that must say which instantiation failed.

1. `generate_documentation(T)`: plain reflection, a loop over fields. (`texelc doc` already does this from the source, outside the language.)
2. `serialize(T: type, value: T): str`: the main use. A loop over the fields with a read of each field by name, a compile-time branch on each field's kind.
3. `bind_to_c(T: type): type`: needs a function that **returns a type** built from fields. It is the hardest piece (see Zig's `@Type` removal) and the only one
   of the three that needs new type creation; the first two need none.

## Design for texel (proposal)

Staged, each stage useful alone, none needing a second evaluator:

1. **`T: type` parameters and `T` as an expression** inside the function. `fn zero(T: type): T`, `zero(i32)`, `zero(f64)`; `T == int` and `sizeof(T)` allowed. It is the
   generic machinery under another spelling, so it adds no evaluator. A compile-time `if` on a type test checks only the branch that is taken (Odin's `when`).
2. **`type_info(T)`** (a plain function, not `@`): a compile-time value with `kind` (an enum), `name`, `size`, `fields` (`name`, `type`, `offset`), `variants`.
   Walked with a compile-time `for` (unrolled by the checker as a first-class construct, not a rewrite of an ordinary loop) and read with `field(x, "name")`.
   Types imported from C headers would have the real libclang offsets.
3. **Functions that return `type`**, last, and only if real code needs it: start with a small closed set (`slice(T)`, `pointer(T)`, `struct_of(fields)`), the way Zig is moving.

Not proposed: run-time type information (Odin's `typeid`/`any`, Go's `reflect`): it costs speed and size, and C has no equivalent. Not proposed: a general compile-time evaluator
(`comptime` blocks running any code): `docs/SURVEY.md` skipped it and stage 1 and 2 do not need it.

## Same name, different code per type (open question, discussed)

`to_json[T](v: T)` suggests a table of functions keyed by type. That is **specialization** (C++ `template<> f<int>`, Rust `impl Trait for i32`, Julia's dispatch,
Odin's explicit `proc{a, b}` groups, Nim's overloading). Two needs hide in it:

1. **Pick the code by the argument types.** Writing the argument's type already does it, so a bracket key is redundant (`to_ascii[int](n: int)`). texel does not overload ordinary
   functions (`docs/DESIGN.md`, "Function overloading: decided against, for now": literals need a tie-break rule, C has one name per function, messages get longer; revisit if
   real programs keep writing `print_int`-style names). std has a little of that today (`to_lower_char` and `to_lower`, `parse_int`), not much.
2. **Name a type that is not in the arguments:** `parse[i32](text)`, `zero[f64]()`, or a marker that is not an argument's type at all (`to_ascii[Utf8](s)` against
   `to_ascii[Latin1](s)`, both taking a `str`). This is the one place the bracket does work that argument types cannot. **Superseded:** see "Revised after review" below, which names such a type as an ordinary argument.

A chain `if T == i32 ... else if T == f64 ...` is *closed*: the function's author lists every type. Specializations (or a compile-time check for a method of the type, as Zig's
convention `@hasDecl(T, "jsonStringify")` does) are *open*: a user adds `to_json[MyType]` without editing the library. If we want open sets, specialization of a generic is cheaper than
free overloading: it reuses the generic's rule for literals (`add(1, 2)` already gives `T = i32`), so there is no new tie-break, and a specialization is an instance of a generic, so
it already gets its own C name. The rule would be exact match on `T` (no partial ordering), declared in the module of the generic or of the type. Not decided; not built.

## Revised after review: types are ordinary arguments (proposal, nothing built)

The user dropped the `f[T](x)` call form. The tables above point to the Zig/Odin family, and it fits texel better than the staged proposal above did.

**1. One rule for type parameters.**
- `fn f[T](x: T)` (today's form): `T` is *worked out from the arguments*. The brackets live only on declarations (and on type applications such as `Box[i32]`, `array[T]`, as now), never on a call.
- `fn zero(T: type): T`: `T` is a normal parameter of the type `type`, and the caller passes it: `zero(i32)`. Any later parameter or the result may use `T`. This is how a type that no argument carries is named.
- If `[T]` cannot be worked out, the error says how to fix it: "cannot work out `T` from the arguments; make it a parameter: `fn zero(T: type): T`".
- `type` is compile-time only: it cannot be stored in a variable, an array or a field at run time (`let t = int` is allowed only as a constant). A call that passes a type is resolved by the checker, as generics are today.

**2. The ordinary `if` does the compile-time test.** `if T == i32 ... else if T == f64 ... else compile_error("no parser for #{T.name}")`. When the condition is built only from compile-time
values, the checker takes the branch that applies and *does not check the others* (verified in Zig: the same body compiles for `i32` and fails for `f64`, with a "referenced by" chain). No `when`, `static if` or `$if`
to learn. The rule is mechanical, and `texelc ast` would show the instance after pruning.

**3. Facts about a type are properties of the type value:** `T.name`, `T.size`, `T.kind`, `T.fields` (and `sizeof(T)` stays, as C). Properties rather than a function so that the REPL and an editor can complete after `T.`. Each field has
`name`, `type`, `offset`. A field is read with `field(x, f.name)`.

**4. A loop over compile-time things is unrolled, and is written so you can see it:** `inline for f in T.fields`. (A plain `for` over a compile-time list would be unrolled silently: the cost is "what does this loop become?" and C programmers cannot
guess it; `inline` is the C word for "expanded here".)

**5. Open sets without specialization:** a type opts in by *having a method*. `if has_method(T, "to_json") return v.to_json()`, and a chain for the primitives. Zig, D (`hasMember`), C3 (`$defined`) and Odin (`type_has_field`) all do this.
It needs no overloading and no table of specializations; a user type adds `to_json` as a normal method.

**6. Constraints: start with none.** The body is checked per instance, as today; `compile_error("...")` gives the message; the error names the call ("`parse(f64, ...)` called from main.texel:12"). A `where` clause (Odin) or an interface bound
(`fn total[T: Shape]`, Pony, Go) is a possible later step if real messages are not good enough. Pony shows why a bound would be *structural* for texel: a C struct cannot declare `< Shape`.

**7. Functions that return a type: last.** `fn Pair(A: type, B: type): type` needs the checker to *run* the function while checking its caller. Zig and Jai wrote a second evaluator for this. texel already has one, the interpreter
(macros are compiled and run by it today), so this stage can reuse the interpreter on the typed IR of the function. That is a real project, so a small closed set of builtins
(`slice(T)`, `pointer(T)`) comes before it.

### Interpreter and JIT

Every step above is finished by the checker, as monomorphization is today: after it, the IR contains no `type` value, no `T`, no reflection, only the instance's plain code. So **backend_c, the interpreter and the JIT need no change**,
and the three tiers run the same instance. For the JIT this is also the best case: the type of every value is known per instance, so there are no type guards to emit (a tracing JIT for a dynamic language spends most of its effort
discovering them), and only the *hot* instances need compiling. What it costs: (a) one copy per type (code size, check time), (b) a first call with a new type in the REPL pays for checking and lowering
that instance (cached by function version and type arguments, and dropped when the generic is redefined), (c) nothing about types can depend on run-time data: a plugin loaded at run time, or a type read from a file, needs the run-time `any`/tag story,
which this does not propose. Macros run before type checking and cannot see types; anything type-driven lives in the checker, not in macros.

### Decisions needed (settled in discussion, see "Built" below)

a. Rule 1: brackets only at declarations, `T: type` for an explicit type? (or keep a call-site form after all)
b. Rule 2: plain `if` pruned at compile time, or a separate keyword?
c. Rule 3: `T.name` properties, or functions `type_name(T)`?
d. Rule 4: `inline for`, or an unrolled plain `for`?
e. Rule 6: no constraint syntax at first, or `where` now?
f. Is a function that returns a type wanted soon, or is the closed set enough for now?

## Decided and built so far

Decided with the user after the comparison above:

- **a.** Brackets only on declarations. `T: type` for a type that no argument carries; no call-site form (`f[i32](x)`).
- **b.** The ordinary `if` does the compile-time test. No `when`, `static if` or `$if`.
- **c.** Properties of a type value (`T.name`, `T.size`, `T.kind`, `T.fields`), `sizeof(T)` stays. *Not built.*
- **d.** `inline for f in T.fields` for the walk over fields. *Not built.*
- **e.** No constraint syntax at first: `compile_error` and a note naming the instance.
- **f.** Functions that return a type come last, after a closed set (`slice(T)`, `pointer(T)`). *Not built.*
- Also: `typeof(x)` and `x: auto` (not `any`, which in Odin and C3 is a run-time value tagged with its type); a one-letter capital that is no type is a type parameter without writing `[T]`.

**Built (stage 1):** `T: type` parameters, `auto`, `typeof(x)` (also in a result type), one-letter placeholders, type tests on `if` that skip the other branch (`prune` and `const_cond` in `selfhost/check.texel`),
`compile_error`, and the error `unknown type` for a misspelled type (it used to say "not supported by the compiler yet"). Tests: `tests/texelc/types_as_args.texel` (compiled, interpreted, jitted, sanitized) and `tests/texelc/error_type_*.texel`.
The user-facing description is in docs/FEATURES.md, "Types as arguments".

**Limits of stage 1:** a `T: type` argument can be named only in its own place (other named arguments are not built for generic functions); a method cannot take a `type` parameter; the `if` is decided early only as a statement (elsewhere a type test is a plain bool and both branches are checked); `T == int` is exact equality, so
there is no "any integer" test yet (that is `T.kind`, stage 2); generic *methods* of non-generic classes and interface methods cannot use these parameters; nothing yet reads a type's fields.
