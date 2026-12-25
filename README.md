# zig-comment-types

zct checks Zig code against rules written in Zig itself: the `assert` calls the code already has, and `//@` comments. It reads them as dependent types and proves that the code obeys them, or fails with a Zig-style `file:line:col` error. The rules are comments and plain asserts, so the Zig compiler builds the same program with or without zct.

`zig-comment-types`, `zct` and most other names in this repository are provisional. This is a private project of kxress: keep the repository private.

## Status

zct checks ordinary Zig: integers, slices, arrays, optionals, error unions, structs, tagged unions, pointers, loops, methods, generic functions, `defer`, several files that import each other, and calls into the standard library. It reads every file of Zig 0.17.1's own library without a crash or a hang, and checks its own source of about 24,000 lines in 1.5 seconds on a Mac with 12 cores, or 3 seconds on one core. About half of its 1,099 functions there pass without any annotation, though they rest on about 2,200 calls and 500 operations that zct counts as unchecked. Most of the others need a precondition or an `ensures` that nobody has written yet.

It also proves laws: claims about whole functions, such as that `count(xs, v)` is never more than `xs.len`, written as Zig functions that a test can run. And it checks who owns memory, without any annotation: it finds leaks, double frees, uses after a free, and pointers into a list or map that has moved its buffer since. See [Memory](#memory). The plan is the OpenSpec change [`add-zct-v1`](openspec/changes/add-zct-v1/).

zct evaluates types with an ordinary evaluator. The repository also holds one that reduces interaction nets, ported from Victor Taelin's [abstract-algorithm](https://github.com/VictorTaelin/abstract-algorithm), to compare the two on every term that the tests and the benchmark evaluate. [`docs/comparison.md`](docs/comparison.md) has the result: they agree wherever both finish, and the ordinary one is faster.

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

This file is [`tests/cases/readme.zig`](tests/cases/readme.zig). `zig build test` checks that zct prints what its `// expect:` lines say, and that this README still shows the file as it is. `zct check tests/cases/readme.zig` prints each expected line after the file's path, such as `tests/cases/readme.zig:23:12: error: cannot prove line.len > 0 (precondition)`, then `zct: 3 functions checked, 0 laws proven, 0 trusted, 0 unchecked calls, 0 calls from unchecked code, 0 ownership gaps, laws digest be553333`, and exits with status 1.

- `middle` is proven. Its precondition `lo <= hi` keeps `hi - lo` from going below zero, and the result stays between `lo` and `hi`, as its `ensures` line promises.
- `pivot` is proven. `xs.len > 0` keeps `xs.len - 1` from going below zero and meets `middle`'s precondition, and `middle`'s `ensures` line keeps the index below `xs.len`.
- `pivotOf` is not: `line` may be empty, and `pivot` must not get an empty slice. To fix it, test `if (line.len == 0)` first, or start `pivotOf` with `assert(line.len > 0)`, which makes it a precondition that callers of `pivotOf` must prove in turn.

## Writing rules

A function is checked when its file starts with `//@ check`, or when an annotation other than `trusted` comes before it. An annotation is a `//@` line before the function that starts with one of these words:

- `//@ check`: check this function. As the first line of a file, it checks every function in the file.
- `//@ ensures |r| P`: the postcondition. `P` holds for the result `r` at every return. For a function that returns `E!T` or `?T`, `r` is the `T`, so `P` says nothing about an error or `null`. Without a capture, as in `//@ ensures self.len <= self.buf.len`, `P` holds for `null` too. A function may have several `ensures` lines.
- `//@ trusted`: assume the contract without checking the body, for code zct cannot read yet, or an `extern fn`, which has no body. The summary line counts trusted functions.
- `//@ decreases m`: the measure of a recursive function, an integer expression of its parameters. At each recursive call, including one through other functions that call back, `m` must be at least zero and the callee's measure must be smaller than `m`. A recursive function without one is still checked, but zct does not prove that it ends.
- `//@ law`, `//@ lemma` and `//@ spec`: the function states or proves something about others. See [Laws](#laws).

Before a `while` or `for` loop, `//@ invariant P` states what holds at the start of each iteration, and `//@ decreases m` gives the loop's measure. A `while` loop needs a `decreases` for zct to prove that it ends, and so does a `for` over an open range such as `0..`.

Before a struct, `//@ invariant |s| P` states what holds for each of its values. See [Struct rules](#struct-rules).

Before a statement, `//@ ignore borrow "why"` hides a borrow conflict in it. See [Memory](#memory).

In a checked function:

- The `assert` calls at the start of the body are the precondition. The body may rely on them, and every checked caller must prove them.
- A later `assert` is a claim. zct proves it from what it knows at that point, and it is a fact after it.
- A `comptime assert` is a fact, since the compiler checks it.
- Every operation must be safe for every input the precondition allows: arithmetic must not overflow, a divisor must not be zero, a shift must fit the type, `@intCast` must fit its target, indexes and slices must stay in bounds, `@memcpy` and `@memmove` lengths must match, `unreachable` and `@panic` must not be reached, `.?` must not unwrap `null`, and `catch unreachable` must not catch an error. A function without asserts must be safe for every value of its parameter types.

Ghost code is a `//@` line in a body that holds Zig code instead of an annotation word: `//@ assert(...)`, `//@ const`, `//@ if`, `//@ switch` and calls. zct checks it, and the compiler never sees it. Ghost code may read real variables, but must not assign them, write memory or return. It may call a checked function that changes nothing and that zct proves to end. Its arithmetic is exact: `x + y` in ghost code never overflows. [`tests/cases/ghost.zig`](tests/cases/ghost.zig) shows each form.

To see what zct knows at a place, put `//@ @compileLog(x);` there, with any number of values. zct prints the known facts about each, and its value if only one is possible, or that no run gets there:

```zig
//@ check
fn digit(digits: [10]u8, i: u8) u8 {
    // expect: 10:9: error: found compile log statement
    // expect: 10:21: note: known facts about 'i': i >= 0, i <= 255, i <= 10
    // expect: 11:18: error: cannot prove i < 10 (index out of bounds)
    // expect: 11:18: note: known facts: i >= 0, i <= 255, i <= 10
    // expect: 11:18: note: the facts allow i = 10
    // expect: 11:18: note: to fix: test 'if (i < 10)' first, or assert it at the start of the function
    if (i > 10) return 0;
    //@ @compileLog(i);
    return digits[i];
}
```

Here the test lets 10 through. After an `if` whose paths know different things, there is a note for each path. A fact may name a value that has changed since, which then reads `n (earlier)`. An operation zct cannot read, such as `a -| b`, prints as its source, with the values it had then. As in Zig, a compile log is an error, so that none stays in the code, but it changes nothing else that zct reports. [`tests/cases/compile_log.zig`](tests/cases/compile_log.zig) has more.

### Struct rules

`//@ invariant |s| P` before a struct says that `P` holds for every value `s` of it. Then no method has to assert it:

```zig
//@ check
//@ invariant |s| s.len <= s.buf.len
const Stack = struct {
    buf: []u8,
    len: usize,

    fn items(self: *const Stack) []const u8 {
        return self.buf[0..self.len];
    }

    fn reset(self: *Stack, buf: []u8) void {
        self.buf = buf;
        self.len = 0;
    }

    fn shrink(self: *Stack, max: usize) void {
        // expect: 19:9: error: cannot prove self.len <= self.buf.len (struct rule)
        if (max >= self.buf.len) return;
        self.buf = self.buf[0..max];
    }
};
```

`items` may rely on the rule, and `reset` breaks it only between its two assignments. `shrink` leaves `len` as it was, and zct prints values for which that is wrong: `the facts allow max = 0, self.*.len = 1, self.*.buf.len = 1`.

- zct relies on the rule for each value that checked code gets: a parameter, what a pointer or a slice leads to, a field, the result of a call, and a value in memory after a call that may have changed it.
- zct proves the rule where checked code makes or changes a value: at a struct literal, at an assignment to a field that the rule names, and after a call that got the address of such a field. A constant or variable of a checked file is held to it too.
- Assignments to fields of one value that follow each other directly count as one change, and so do the items of a destructuring such as `s.len, s.buf = .{ 0, new };`. zct proves the rule at the last. What they assign may be any expression without a call, `&` or a choice such as `if`. Each assignment is a change of its own when the value is behind a pointer that is itself in memory, as in `self.next.len = 0;`, since the first could change where `self.next` leads.
- A local declared as `undefined` meets its rule where code first uses it for more than assigning its fields.
- The capture is needed, since the value has no other name. `P` may use its fields, those of structs in it, the lengths of its slices, constants, and calls that zct can evaluate. It may not name a `var`, an element of a slice, or what a pointer leads to. Several lines must all hold.
- Only a struct that a `const` names at the top level or in another such type can have a rule, not an enum, a union or the struct that a generic function returns.
- zct assumes that code it does not check keeps the rule, `trusted` functions included. It still proves the rule after a call that gives a `trusted` function the address of a field, from what its `ensures` says, if it has one. A note names each unchecked function that assigns a field the rule names, and the summary line counts them.

[`tests/cases/struct_rules.zig`](tests/cases/struct_rules.zig) and [`struct_rules_broken.zig`](tests/cases/struct_rules_broken.zig) have more, and [`struct_rule_words.zig`](tests/cases/struct_rule_words.zig) shows what a rule cannot say.

## Laws

A law is a function marked `//@ law` that says what is true of other functions, for every argument:

```zig
//@ ensures |n| n <= xs.len
//@ decreases xs.len
fn count(xs: []const u8, v: u8) usize {
    if (xs.len == 0) return 0;
    const rest = count(xs[1..], v);
    return if (xs[0] == v) rest + 1 else rest;
}

/// No byte is counted for two values.
//@ law
//@ decreases xs.len
fn countTwo(xs: []const u8, v: u8, w: u8) void {
    assert(v != w);
    //@ if (xs.len > 0) countTwo(xs[1..], v, w);
    assert(count(xs, v) + count(xs, w) <= xs.len);
}
```

- A law returns `void` and holds only `const` declarations, `assert` calls and ghost code. Its leading asserts are its hypotheses, up to the first one that calls code or the last one, and the other asserts are its claims. zct proves every claim for all arguments that meet the hypotheses, and the summary line counts the laws proven.
- A claim that calls a function sees one level into its body, on each of its paths, if the function always ends: its `while` loops and its recursion have a `decreases`. Of any other function, zct knows only what its `ensures` says.
- When a claim needs more, write the steps in ghost code. A ghost `assert` is a step on the way. A ghost call of another law proves its hypotheses and gives its claims. A ghost `if` or `switch` splits the proof into cases.
- A law with a `decreases` may call itself in ghost code on smaller arguments, which is a proof by induction, as `countTwo` does above.
- `//@ lemma` marks a law that only helps to prove others.
- `//@ spec` marks a function that exists to state rules, such as `isSorted(xs)`. It must end and change nothing. An `ensures`, a ghost `assert` at the start of a body, and a claim may call it, and it unfolds there.
- A law is still a Zig function, so call each one from a `test` block with a few arguments. A false claim then panics at its `assert`.
- Ordinary code can use a law too: a ghost call such as `//@ countTwo(xs, 'a', 'b');` proves its hypotheses there and gives its claims.

[`tests/cases/laws.zig`](tests/cases/laws.zig) and [`tests/cases/specs.zig`](tests/cases/specs.zig) show each form, and what zct says when a law is false.

### The laws digest

An agent that cannot prove a law could weaken it instead. The laws digest is a hash of everything that states what the code must do:

- each `//@ check` line, and each `trusted` function with its contract,
- each law, without its ghost code, and each spec function,
- the signature, leading asserts and `ensures` lines of each `pub` or `export` function that zct checks,
- the rule of each struct, with the struct's name,
- each `//@ ignore` comment, with its reason and the code it covers.

Lemmas, proof steps, function bodies and private contracts are left out, so writing a proof or changing an implementation keeps the digest. Comments and formatting do not change it either.

`zct laws src` prints all of this, then the digest. A person reviews it and saves the digest, and the build then fails when the code no longer has it:

```sh
zct laws src                                      # review what it prints
zct laws src | tail -1 > laws.digest              # accept it
zct check --expect-digest laws.digest src         # fails if a law or contract changed
```

Commit `laws.digest`, and treat a change to it in a diff as a change to the rules. Nothing stops an agent from updating the file too, so a person must review that change.

## Memory

zct follows each allocation through a checked function, and reports it when the code gets it wrong on some path:

```zig
fn withTotal(gpa: Allocator, counts: []const u8) !std.ArrayList(u64) {
    var list: std.ArrayList(u64) = .empty;
    errdefer list.deinit(gpa);
    const total = try list.addOne(gpa);
    var sum: u64 = 0;
    for (counts) |count| {
        try list.append(gpa, count); // error: 'list' changes while 'total' still borrows from it
        sum +|= count;
    }
    total.* = sum;                   // note: 'total' is used later here
    return list;
}
```

- **What must be freed**: what `alloc`, `create` or `dupe` returns, and each value of a type with a `deinit` method. It must be freed, returned, or stored in something that owns it, exactly once on every path, those of a failed `try` included. `defer` and `errdefer` count where they run.
- **Calls**: zct works out what each checked function frees, keeps and returns, so a function that frees its argument needs no annotation, and neither does its caller. A function that frees an argument on some paths only is a doubt (see below).
- **Borrows**: a pointer or slice borrows from what it points into until the code uses it for the last time. Until then, nothing may end that memory: free it, move it, fill its buffer again, or take the item out of its container. This is looser than Rust's rule: writing through another name is fine, and so is changing another field.
- **Copies**: a copy of a list or a struct is another name of the same value until one of them changes. Free it through one of the names, not both.
- **Results**: a pointer or slice that a function returns borrows from the parameter it came from. When it may come from several, `//@ ensures |r| borrows(r, a)` says which. Repeat the line if it may be more than one. Without it, that is a doubt, and callers count each of them.
- **Fields**: a field that the type's `deinit` frees is owned. Any other pointer or slice field is a borrow, so the value may not outlive what the field points at.
- **Arenas**: what an `ArenaAllocator` or a `FixedBufferAllocator` makes needs no `free`, and may not be used once the arena ends. What a `std.Build` makes with its `allocator` needs none either. An `Allocator` parameter is an arena if each call in checked code passes one, and an `Allocator` field is one if each value in checked code gets one there. If zct cannot tell, or nothing calls the function, it goes by the name: one that contains `arena` is an arena.
- **Fresh memory**: a write to what a `const x = try gpa.alloc(...)` made keeps what zct knows about all other memory, as long as nothing else can point there.
- **Not allowed**: storing a pointer where what it points at leads back to it, such as a parent pointer. Put such code in a `//@ trusted` function.

[`examples/bugs/`](examples/bugs/) has a buggy and a fixed version of each kind of bug, and [`tests/cases/ownership.zig`](tests/cases/ownership.zig) and [`borrows.zig`](tests/cases/borrows.zig) show most of the messages.

Where zct cannot tell whether something is an error, it counts a doubt: a call it cannot read while a pointer into the argument lives on, a `free` that a flag decides, or an allocator that may be an arena's. A doubt says `may` or `possible`, and does not fail the run. The summary line counts them, `zct check --doubts note src` lists them, and `--doubts error` makes them errors. The six projects that zct is tried on have fewer than 2 for each 100 functions.

Some errors are about code that happens to be right, such as a slice of `self.names` that lives across a `self.add(...)` which adds a name only in cases that cannot come up there. Copy what you need first, or take the slice again after the call. When neither will do, ignore the conflict and say why, right before the statement that has it:

```zig
    fn first(self: *Table, gpa: Allocator) ![]const []const u8 {
        const names = self.names.items;
        //@ ignore borrow "hit() only adds a name for a count over 1000"
        try self.hit(gpa, 1);
        return names;
    }
```

- The reason is required, and zct prints it in a note on every run. The summary line counts the conflicts ignored, and the laws digest covers the comment and its statement.
- The comment covers one statement. Before an `if`, a loop or a `switch`, it covers only what comes before the first block. One that hides nothing is a warning, so that it gets removed.
- It hides only conflicts, which say that something `changes while` or `changes through` something else, and doubts about them. Freeing or moving what is still borrowed is always an error.
- `zct check --borrows warning src` reports every conflict as a warning, for a project that is not ready to fix them. It hides none.

[`examples/borrows/ignored.zig`](examples/borrows/ignored.zig) is the whole example.

What zct does not see yet: which item of a container was freed, what a function that it reads only in part changes, and what code outside of the files it was given does. It can also be wrong about right code, most often where a value is rebuilt from the parts of another. [`openspec/changes/quiet-ownership/evidence/`](openspec/changes/quiet-ownership/evidence/README.md) has the counts.

## Running zct

[`mise.toml`](mise.toml) pins Zig and the `openspec` CLI. Run `mise install` once, then:

```sh
zig build                         # builds zig-out/bin/zct
zig-out/bin/zct check <paths...>  # or: zig build run -- check <paths...>
zig-out/bin/zct suggest <paths...> # proposes asserts for what it cannot prove
zig-out/bin/zct laws <paths...>   # prints what the laws digest covers
zig build test                    # unit tests, cases and examples
zig build bench                   # times zct, failing at one second
zig build compare                 # rewrites docs/comparison.md, in about three minutes
mise run ci                       # every check CI runs
```

`zct check` reads each `.zig` file it is given, and every `.zig` file under each directory it is given. It also reads and checks each file that one of those imports with a relative `@import("x.zig")`, and each file named by `--module <name>=<path>`, which `@import("<name>")` then resolves to, as `zig build` modules do. A call through an `@import` that zct cannot resolve is a call to a function zct does not check: its result may be any value of the type the code declares for it, as in `const n: u32 = extra.count(s);`. It exits with status 0 when it finds no error, 1 when it finds one (a parse error counts), and 2 when it cannot run, such as with bad arguments or a path it cannot read.

Give it every file of the project, as in `zct check src`, not only the ones you changed. A callee or a type in a file that it was not given is unknown to it, and some errors then go unseen.

A run starts on one core. One that is still checking after 10 ms goes on with a thread for each core of the machine, or with at most `n` threads under `zct check --jobs <n> <paths...>`. The output is the same for every number of threads.

Each error is a Zig-style `file:line:col: error:` line with notes after it: the facts zct knew, values those facts allow that break the claim, the declaration a precondition comes from, and a hint to fix it. Notes after the errors name each trusted function, and each function zct does not check that checked code calls. A `warning:` line marks a call from code zct does not check to a checked function with a precondition, as the known gaps below say, an `ignore` comment that hides nothing, or a borrow conflict under `--borrows warning`. The last line counts the functions checked, the laws proven, the trusted functions, the calls from checked code to functions zct does not check, the calls that zct warns about, and the ownership gaps, and ends with the start of the [laws digest](#the-laws-digest).

### Suggested preconditions

When zct cannot prove something, often a function needs a rule that nobody wrote. `zct suggest` looks for it:

```
a.zig:12:5: suggestion: assert(line.len > 0);
a.zig:13:19: note: it removes the error 'cannot prove n - 1 >= 0 (usize overflow)'
a.zig:17:12: note: but this call would then fail: cannot prove b.len > 0 (precondition)
```

It guesses conditions from the claim, checks the function again with each, and prints one only if it proves the claim, adds no error to the function and can be met. It also asks for no more than the code needs: behind an `if (i == 0) return 0;` it suggests `assert(i == 0 or ...)`. The function may be wrong rather than its callers, so zct changes no file.

It takes the paths and options of `zct check`, except `--expect-digest`, and exits with status 0 whether or not it finds anything. It finds a rule for about one error in twelve on zct's own source, and one in ten on [TigerBeetle](https://github.com/tigerbeetle/tigerbeetle). It suggests no loop invariants and no postconditions.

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
    check.addArgs(&.{ "check", "--expect-digest" });
    check.addFileArg(b.path("laws.digest"));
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

- zct does not see a read of `undefined` memory: such a value counts as any value of its type.
- An operation on a value whose type zct cannot read, such as a field of an untagged union or arithmetic on a `c_long`, is assumed not to trap. The summary line counts these places as unchecked operations, and a note names each such type.
- A leading `assert` that zct cannot state, such as one that calls a function zct does not check, is no condition that callers must prove. The summary line counts each call of such a function as an unchecked call, and a note names the function. The same holds for the asserts inside the standard library's functions.
- zct assumes that `trusted` functions meet their contracts, and that its contracts for standard library functions in [`src/std_table.zig`](src/std_table.zig) are right.
- zct assumes that a function it does not check only borrows its arguments: it misses a double free when that function frees one. The summary line counts each such function that could free or keep a pointer as an ownership gap, and a note names it.
- Of memory that a value reaches only through an element of a list, a slice or a map, zct does not know who owns it. Such memory is neither a leak nor a double free. The same holds for memory stored where zct has no name for the place.
- Assigning a field behind a pointer, as in `self.buf = try gpa.alloc(u8, n);`, does not report what the field owned before as a leak.
- An `Allocator` parameter that gets an arena in each call that zct sees counts as one. A call through a function pointer, or from unchecked code or a test, may still pass a general allocator, whose memory then leaks unseen. So may one with `arena` in its name, where no call says otherwise.
- zct assumes that code it does not check, `trusted` code and the standard library keep the rule of a struct. So it misses a `std.mem.swap(usize, &a.len, &b.len)` that breaks one. Its notes name the unchecked functions that assign a field of a value directly, but not one that does so through a capture such as `|*s|`.
- A call to a function zct does not check gives any value of its return type. The summary line counts these calls, and a note names each such function.
- Code zct does not check may call a checked function without meeting its precondition. zct warns at each such call that it can name without type inference, as in `f(...)`, `mod.f(...)` and `Type.f(...)`, and the summary line counts these calls. It does not see other calls, such as method calls `x.f()`, calls through an alias such as `const fetch = get;` and paths of more than two names such as `mod.Type.f(...)`, and calls in a `test` block, such as the example's, are exempt. Warnings leave the exit status 0.
- zct takes `usize` and `isize` as 64 bits wide.
- zct checks a generic function for the types that checked code of its file calls it with. One that no such code calls gets checked once, for any type: zct then assumes that operations on values of that type do not trap, so an overflow of `a + b` with two values of type `T` goes unseen.
- `@memcpy` does not check that its source and destination do not overlap.
- A call writes only what its slice and pointer arguments reach: zct does not see an unchecked callee write through a pointer it kept in a global variable.
- zct assumes one thread: it does not see another thread change memory.
- The laws digest does not cover a constant, a type or a function that a law or contract names, unless it is covered itself. After `const max = 10;` changes to `20`, an `assert(x < max)` means something else, but the digest stays the same.
- Floats are opaque: zct proves nothing about them, and float literals are unsupported.
- Neither the translation from Zig to zct's core nor the checker is verified.

zct tracks what slices and pointers point at, by type. A write through a slice or pointer, or a call that may write through a mutable slice or pointer argument, forgets what zct knew about every value of a type the write may reach: the same type, `const` aside, a type that contains it, or one it contains. Lengths survive, and so does an integer just written. Values of types that cannot overlap never share memory, which holds while `@ptrCast` is unsupported. A local whose address a call took may change at any such write, for the rest of the function. A loop that may write forgets all of this at its start, judged from its tokens, and so does an arm of an `if`, `switch`, `orelse`, `catch`, `and` or `or` that writes. A write through a buffer that the function has just made keeps what zct knew about other memory, unless it is in a loop. See "Fresh memory" [above](#memory).

A checked function that uses one of these gets an `unsupported construct` error:

- `inline` loops, `comptime` blocks, `@typeInfo`, `@field` and other compile-time reflection
- `@ptrCast`, `@bitCast`, `asm`, and an index into a many-item pointer `[*]T` or its address
- float literals, and comparisons of floats
- a capture by pointer in a `switch`, `|*v|`, a capture of the tag, `|v, tag|`, and an assignment to a union's field
- a `for` over unbounded ranges only, such as `for (0..) |i|`
- an `@import` inside a function, a `noalias` parameter, and a struct literal of `std.ArrayList`
- in ghost code: `var`, loops and `defer`

zct still checks what runs before the construct, and the paths that do not reach it. It says nothing about the code after it on the same path, and nothing about ownership in that function. If such a function has very many paths, zct stops after 2,000 statements, counted on each path, and says so in a note. To keep the function out, put `//@ trusted` on it, or move the construct into a small `trusted` function of its own.

What to write instead when zct cannot prove something true:

- **A law about a loop** knows of the loop's result only what the function's `ensures` says, since zct does not look into a loop's iterations. State the fact as an `invariant` and an `ensures`, or write the function with recursion.
- **A law about a function that writes memory** can call it only in its claims, not as a statement of its own, and no ghost code can call it.
- **An `ensures |r|` of a function that returns `E!?T`**, when it calls a function or reads through a pointer, is proven but not known to callers. It is for `?T` and `E!T`.
- **After a call that takes `&x`**, zct knows of the local `x` its types and what the callee's `ensures` says, nothing else. Say in an `ensures` what the function leaves true, such as `self.len <= self.buf.len`. The same goes for `&p.field`, but not for `&xs[i]`.
- **After a loop**, zct knows of a local that the loop assigns only its type's range, the loop's `invariant`s and that the loop's condition is false. An unsigned local that the loop only adds to is also at least what it was before. For anything more, write an `//@ invariant`.
- **After a call of a standard library function**, zct knows only the result's type, unless its contract table, [`src/std_table.zig`](src/std_table.zig), has the function. The table holds `std.mem.eql`, `startsWith`, `endsWith`, `trim`, `trimStart`, `trimEnd`, the searches for one item or for a part, such as `findScalar`, `findScalarPos` and `find`, also under their older names such as `indexOfScalar`, `std.math.maxInt`, `std.math.minInt`, and the usual methods of `std.mem.Allocator`, `std.heap.ArenaAllocator` and `std.ArrayList`. It does not know that `append` makes a list longer. To say more, wrap the call in a `//@ trusted` function with an `ensures`.
- **After a write to memory**, zct keeps what it knew only about values that the write cannot reach, as the paragraph above says. Copy a value into a `const` before the write to keep it.
- **In a long function**, past 200 statements counted once per path, zct merges the paths after an `if` or `switch`. Of a local that the paths assign, it then knows only the type. Move part of the function into another one, or assert what you need after the merge.
- **Memory that one `if` frees and another does not**, as in `if (own) gpa.free(x);` under a flag, is an error either way: zct does not compare the conditions of two `if`s. Use an optional instead of the flag, as in `if (x) |buf| gpa.free(buf);`.
- **`catch unreachable`** is always an error, since zct does not know when a callee fails. Errors have no identity: a `switch` on one takes every prong.
- **A product of three variables**, such as `a * b * c`, is unproven unless a fact names two of them together: write `const ab = a * b;` and assert its bound first. zct does prove a claim about `a * b` from what it knows of `a` and of `b`, such as that `y * w + x` is below `w * h` when `x < w` and `y < h`.
- **`xs.len + 1`** may overflow as far as zct knows, since a slice of zero-sized items can be that long. Write `i < xs.len` instead of `i + 1 < xs.len + 1`.
- **`@divTrunc` and `@rem` of signed integers**, and `@divFloor` and `@mod` by anything but a positive literal, give any value of the type.
- **A slice of a literal**, such as `"abc"`, has a known length, but its items are any bytes. A sentinel slice `[:0]const u8` counts as a plain slice, so `s[s.len]` is an error.

zct checks a generic function once for each list of types that checked code calls it with, and stops with an error at 32 instances of one function. An error in an instance repeats once per instance that has it, and its note names only the call that made the instance.
