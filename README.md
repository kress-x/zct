# zig-comment-types

zct checks Zig code against rules written in Zig itself: the `assert` calls the code already has, and `//@` comments. It reads them as dependent types and proves that the code obeys them, or fails with a Zig-style `file:line:col` error. The rules are comments and plain asserts, so the Zig compiler builds the same program with or without zct.

`zig-comment-types`, `zct` and most other names in this repository are provisional. This is a private project of kxress: keep the repository private.

## Status

zct checks Zig with integer arithmetic, comparisons, `if`, `switch`, slices and arrays, calls between checked functions, contracts, ghost code, loops, recursion, optionals, error unions, structs, tagged unions, pointers, generic functions, `@min` and `@max`, and the parts of the standard library in its contract table, allocators and `ArrayList` included, and `defer` and `errdefer`. Laws and ownership come next, planned in the OpenSpec change [`add-zct-v1`](openspec/changes/add-zct-v1/). Until then, a checked function that uses one of them fails with an `unsupported construct` error.

## Example

```zig
const std = @import("std");
const assert = std.debug.assert;

//@ check
//@ ensures |r| lo <= r and r <= hi
fn middle(lo: usize, hi: usize) usize {
    assert(lo <= hi);
    return lo + (hi - lo) / 2;
}

//@ check
fn pivot(xs: []const u8) u8 {
    assert(xs.len > 0);
    return xs[middle(0, xs.len - 1)];
}

//@ check
fn pivotOf(line: []const u8) u8 {
    // expect: 23:12: error: cannot prove line.len > 0 (precondition)
    // expect: 23:12: note: known facts: line.len >= 0, line.len <= 18446744073709551615
    // expect: 23:12: note: the facts allow line.len = 0
    // expect: 13:5: note: precondition of 'pivot' declared here
    return pivot(line);
}

test "pivot" {
    try std.testing.expectEqual(4, pivotOf(&.{ 3, 1, 4, 1, 5 }));
}
```

This file is [`tests/cases/readme.zig`](tests/cases/readme.zig). `zig build test` checks that zct prints what its `// expect:` lines say, and that this README still shows the file as it is. `zct check tests/cases/readme.zig` prints each expected line after the file's path, such as `tests/cases/readme.zig:23:12: error: cannot prove line.len > 0 (precondition)`, then `zct: 3 functions checked, 0 trusted, 0 unchecked calls, 0 calls from unchecked code`, and exits with status 1.

- `middle` is proven. Its precondition `lo <= hi` keeps `hi - lo` from going below zero, and the result stays between `lo` and `hi`, as its `ensures` line promises.
- `pivot` is proven. `xs.len > 0` keeps `xs.len - 1` from going below zero and meets `middle`'s precondition, and `middle`'s `ensures` line keeps the index below `xs.len`.
- `pivotOf` is not: `line` may be empty, and `pivot` must not get an empty slice. To fix it, test `if (line.len == 0)` first, or start `pivotOf` with `assert(line.len > 0)`, which makes it a precondition that callers of `pivotOf` must prove in turn.

## Writing rules

A function is checked when its file starts with `//@ check`, or when an annotation other than `trusted` comes before it. An annotation is a `//@` line before the function that starts with one of these words:

- `//@ check`: check this function. As the first line of a file, it checks every function in the file.
- `//@ ensures |r| P`: the postcondition. `P` holds for the result `r` at every return. A function may have several `ensures` lines.
- `//@ trusted`: assume the contract without checking the body, for code zct cannot read yet. The summary line counts trusted functions.
- `//@ decreases m`: the measure of a recursive function, an integer expression of its parameters. At each recursive call, including one through other functions that call back, `m` must be at least zero and the callee's measure must be smaller than `m`. A recursive function without one is still checked, but zct does not prove that it ends.
- `law`, `lemma` and `spec` are reserved for laws and proofs. zct reports them as unsupported for now.

Before a `while` or `for` loop, `//@ invariant P` states what holds at the start of each iteration, and `//@ decreases m` gives the loop's measure. A `while` loop needs a `decreases` for zct to prove that it ends, and so does a `for` over an open range such as `0..`.

In a checked function:

- The `assert` calls at the start of the body are the precondition. The body may rely on them, and every checked caller must prove them.
- A later `assert` is a claim. zct proves it from what it knows at that point, and it is a fact after it.
- A `comptime assert` is a fact, since the compiler checks it.
- Every operation must be safe for every input the precondition allows: arithmetic must not overflow, a divisor must not be zero, a shift must fit the type, `@intCast` must fit its target, indexes and slices must stay in bounds, `@memcpy` lengths must match, `unreachable` must not be reached, `.?` must not unwrap `null`, and `catch unreachable` must not catch an error. A function without asserts must be safe for every value of its parameter types.

Ghost code is a `//@` line in a body that holds Zig code instead of an annotation word: `//@ assert(...)`, `//@ const`, `//@ if` and `//@ switch`. zct checks it, and the compiler never sees it. Ghost code may read real variables, but must not assign them, write memory or return. [`tests/cases/ghost.zig`](tests/cases/ghost.zig) shows each form.

## Running zct

[`mise.toml`](mise.toml) pins Zig and the `openspec` CLI. Run `mise install` once, then:

```sh
zig build                         # builds zig-out/bin/zct
zig-out/bin/zct check <paths...>  # or: zig build run -- check <paths...>
zig build test                    # unit tests, cases and examples
zig build bench                   # times zct, failing at one second
mise run ci                       # every check CI runs
```

`zct check` reads each `.zig` file it is given, and every `.zig` file under each directory it is given. It also reads and checks each file that one of those imports with a relative `@import("x.zig")`, and each file named by `--module <name>=<path>`, which `@import("<name>")` then resolves to, as `zig build` modules do. A call through an `@import` that zct cannot resolve is a call to a function zct does not check: its result may be any value of the type the code declares for it, as in `const n: u32 = extra.count(s);`. It exits with status 0 when it finds no error, 1 when it finds one (a parse error counts), and 2 when it cannot run, such as with bad arguments or a path it cannot read.

Each error is a Zig-style `file:line:col: error:` line with notes after it: the facts zct knew, values those facts allow that break the claim, the declaration a precondition comes from, and a hint to fix it. Notes after the errors name each trusted function, and each function zct does not check that checked code calls. A `warning:` line marks a call from code zct does not check to a checked function with a precondition, as the known gaps below say. The last line counts the functions checked and trusted, the calls from checked code to functions zct does not check, and the calls that zct warns about.

## Checking a project

[`examples/consumer/`](examples/consumer/) is a sample project that checks its code with zct. Its `build.zig.zon` depends on zct:

```zig
    .dependencies = .{
        // A project outside this repository names a URL and hash instead.
        .zct = .{ .path = "../.." },
    },
```

Its `build.zig` adds a `check` step, and makes installing wait for it:

```zig
    const zct = b.dependency("zct", .{});
    const check = b.addRunArtifact(zct.artifact("zct"));
    check.addArg("check");
    check.addDirectoryArg(b.path("src"));
    const check_step = b.step("check", "Prove //@ annotations");
    check_step.dependOn(&check.step);
```

```zig
    const install = b.addInstallArtifact(exe, .{});
    install.step.dependOn(check_step);
    b.getInstallStep().dependOn(&install.step);
```

`zig build check` runs zct on `src/`, and plain `zig build` fails too when zct finds an error, so a program zct rejects is never installed. zct warns at `main`'s call of `middle`, since it does not check `main`, and a warning does not stop the build. `mise run ci` builds this project.

## Known gaps

A passing run proves less than it seems in these cases:

- zct assumes that `trusted` functions meet their contracts.
- A call to a function zct does not check gives any value of its return type. The summary line counts these calls, and a note names each such function.
- Code zct does not check may call a checked function without meeting its precondition. zct warns at each such call that it can name without type inference, as in `f(...)`, `mod.f(...)` and `Type.f(...)`, and the summary line counts these calls. It does not see other calls, such as method calls `x.f()`, calls through an alias such as `const fetch = get;` and paths of more than two names such as `mod.Type.f(...)`, and calls in a `test` block, such as the example's, are exempt. Warnings leave the exit status 0.
- zct takes `usize` and `isize` as 64 bits wide.
- zct checks a generic function only for the types that checked code calls it with. It lists a generic function that no checked code calls as unchecked.
- `@memcpy` does not check that its source and destination do not overlap.
- A call writes only what its slice and pointer arguments reach: zct does not see an unchecked callee write through a pointer it kept in a global variable.
- zct assumes one thread: it does not see another thread change memory.
- Floats are opaque: zct proves nothing about them, and float literals are unsupported.
- Neither the translation from Zig to zct's core nor the checker is verified.

zct tracks what slices and pointers point at, by type. A write through a slice or pointer, or a call that may write through a mutable slice or pointer argument, forgets what zct knew about every value of a type the write may reach: the same type, `const` aside, a type that contains it, or one it contains. Lengths survive, and so does an integer just written. Values of types that cannot overlap never share memory, which holds while `@ptrCast` is unsupported. A local whose address a call took may change at any such write, for the rest of the function. A loop that may write forgets all of this at its start, judged from its tokens, and so does an arm of an `if`, `switch`, `orelse`, `catch`, `and` or `or` that writes. Once ownership lands (task 5.10), a write through a unique buffer will keep facts about other memory.

These constructs are `unsupported construct` errors for now: labeled blocks, `defer` and `errdefer` in ghost code, `@as`, bitwise operators such as `&`, calls of a function whose return type zct could only tell by running comptime code, such as `Pair(u8)`, and calls into the standard library outside its contract table. The table, [`src/std_table.zig`](src/std_table.zig), holds `std.math.maxInt`, `std.math.minInt`, `std.mem.eql`, `std.mem.indexOfScalar`, `std.mem.Allocator`, `std.heap.ArenaAllocator` and `std.ArrayList` for now, and only through a `std` imported at the top of the file, not inside a container. The facts it gives the index `std.mem.indexOfScalar` finds hold after `if`, `orelse return` and `.?`, but not after an `orelse` with a value, as in `orelse 0`, which leaves only the type's range. An error about a call to the standard library notes the way around it: wrap the call in a `//@ trusted` function with a contract.

Optionals and error unions have limits for now: `try`, and a `catch` or `orelse` that returns, breaks or runs a block, work only at the top of a statement, not inside a larger expression. zct does not know which error a value holds or when a callee fails, so `switch` on an error is unsupported and `catch unreachable` is always an error. A caller learns a callee's `ensures` only where it unwraps or returns the call directly. `if (x) |v| else |e|`, `while (x) |v|` and pointer captures `|*v|` are unsupported.

Structs and tagged unions have limits for now. Reading a union's field claims that it is the active one, which a `switch`, a capture or a test such as `if (u == .circle)` proves. Assigning a union's field, method calls on the file's own types such as `q.get()`, `==` between two unions, `packed` and `extern` types, `@This()`, declarations such as `Shape.none`, `@intFromEnum`, and captures on `else`, of the tag or by pointer are unsupported, and a contract cannot read a field. zct forgets a struct literal's optional and union fields, so `p.label.?` needs a test even right after `.label = 3`.

Pointers have limits for now. `&` works only on a local, as a direct argument of a call for a pointer parameter, outside an arm of an `if`, `switch`, `orelse`, `catch`, `and` or `or`; `&xs[i]`, `&s.f` and `const p = &x` are unsupported. So are pointer captures `|*v|`, many-item pointers `[*]T`, indexing through a `*[n]T` or passing one for a `[]T`, `==` between pointers, assigning a field through a pointer field as in `o.q.a = v`, a type that reaches itself through a pointer, such as a list node with `next: ?*Node`, and global `var`s. A leading `assert` that reads through a pointer is not part of the precondition: callers need not prove it, and only its runtime check guards the body.

Allocators and `ArrayList` have limits for now. zct knows that `gpa.alloc(u8, n)` gives `n` items and `gpa.dupe(u8, s)` as many as `s`, but not yet who must free what (task 5.8). A method that takes its receiver by pointer, such as `list.append(gpa, x)`, `list.deinit(gpa)` or `arena.allocator()`, may change it, so zct forgets what it knew about the receiver, even that `append` made the list longer: test `list.items.len` before indexing. `.empty` says nothing about the list either. The receiver must be a local or a parameter, not a field such as `h.list`, and not a pointer when the method takes a value, as `p.alloc(...)` does for `p: *Allocator`. A call that takes its receiver by pointer is unsupported inside an expression that branches, such as `if (c) a.allocator() else gpa`. An `ArrayList` literal, `std.heap.page_allocator` and the methods the table does not declare, such as `ensureTotalCapacity`, are unsupported.

Generic functions have limits for now. zct checks one once for each list of types that checked code calls it with, and stops with an error at 32 instances of one function. Error unions with the same payload share an instance, since zct does not track error sets, and so do `u64` and `usize`. A `comptime` parameter that is not a type, a `noalias` parameter, and an address such as `&x` passed for an `anytype` parameter are unsupported, and so is `@TypeOf` of anything but a parameter. An error in an instance repeats once per instance that has it, and its note names only the call that made the instance, not the calls that led there.

Loops have limits for now. A local that a loop assigns keeps only its type's range, the loop's invariants and, in the body, the loop's condition: after `var i: usize = 1;` the loop does not know that `i >= 1` unless an `//@ invariant i >= 1` says so. A slice's length may be any `usize`, so zct reports `xs.len + 1` as a possible overflow, though no slice of bytes is that long. `inline` loops, loops in ghost code, a `for` over unbounded ranges only, such as `for (0..) |i|`, and a loop used as a value, with a `break` that gives one, are unsupported, and so are `while (x) |v|` and pointer captures, as above.

Imports have limits for now. An `@import` counts only as a `const` at the top of a file. A call through an import that zct cannot resolve takes its result's type from where it stands: as the value of a `const` with a type, of a `return` or of `_ =`, or as a statement. As an operand, under `try` or as the value of a `const` without a type, it is unsupported. Through an import that zct resolves, the other file's struct, enum and union types and its generic functions are unsupported, and a constant in its contracts must have a literal value.

An error can repeat. zct takes a failed `assert` or arithmetic claim as a fact after it, but not a failed index, slice or `.?` claim, so each later use that needs the same claim fails again, as when `xs[i]` is read twice. Errors can also follow from values that only the first mistake allows, such as an overflow of `i + 1` when `i` indexed past the end.
