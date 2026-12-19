# Rattle on Apple Silicon

This experiment turns a single `.rt` file into a native **arm64 Mach-O** executable on macOS.
It runs AnTT locally and uses Apple's assembler and linker. It needs neither Rosetta nor a
Linux VM. It does **not** build the self-hosted `rattle` compiler or verify the executable.
Use only trusted local examples.

## Try it

From the repository root on an Apple Silicon Mac, with Xcode Command Line Tools and
Rust installed via rustup, build the native AnTT evaluator. The commands below use
Rust 1.99.1 without changing the default toolchain or the upstream nightly pin.

```sh
rustup toolchain install 1.99.1 --profile minimal  # if not already installed
(
  cd antt && cargo +1.99.1 build --locked --release -p antt \
    --config profile.release.lto=false --config profile.release.codegen-units=16
)
file antt/target/release/antt
```

Compile [the example](example.rt), inspect its architecture, then run it:

```sh
tools=rattle/tools/macos-arm64
mkdir -p rattle/build
/usr/bin/python3 "$tools/compile.py" "$tools/example.rt" -o rattle/build/answer
file rattle/build/answer                 # Mach-O 64-bit executable arm64
rc=0
rattle/build/answer || rc=$?
echo "$rc"                             # 42
```

The example returns `(10 - 3) * (2 + 4)` as its **exit status**. It doesn't print to stdout.

## Trace a color from source to machine code

[rgb332.rt](rgb332.rt) packs three pre-quantized color channels into one byte. Red and green
get three bits each and blue gets two: `101 010 11` is `0xAB` (171). Change the channel
values in the source to try another color; keep red and green in `0..=7` and blue in `0..=3`.

```sh
tools=rattle/tools/macos-arm64
mkdir -p rattle/build
/usr/bin/python3 "$tools/compile.py" -S "$tools/rgb332.rt" -o rattle/build/rgb332.s
cat rattle/build/rgb332.s
/usr/bin/clang -arch arm64 rattle/build/rgb332.s -o rattle/build/rgb332
rc=0
rattle/build/rgb332 || rc=$?
printf 'RGB332: 0x%02X\n' "$rc"   # RGB332: 0xAB
```

To inspect the typed MIR that the ARM64 emitter consumes, stop after the reference front end:

```sh
/usr/bin/python3 "$tools/compile.py" --emit-mir "$tools/rgb332.rt" -o rattle/build/rgb332.mir
```

`--emit-mir` writes the AnTT normal form of the accepted `main` function. This dump is for
inspection, not a stable interchange format. Native compilation uses the typed `Function`
value directly in AnTT; it never reparses the dump. A successful dump does not guarantee
the ARM64 backend can lower every operation in it.

Run the native tests, assembly round trip, reference check and rejection cases with:

```sh
rattle/tools/macos-arm64/smoke.sh
```

## What runs

The input must be a single `fn main() -> u8` with zero to eight local declarations
and a final expression without a semicolon. Use `let name: u8 = expression;` or `let mut name: u8 = expression;` with a distinct
name for each binding. Initializers can reference earlier locals. Shadowing is not supported.

Expressions support decimal integers (`7` or `7u8`), local names, parentheses, `+`, `-` and `*`.
They also support `if left op right { a } else { b }` with `==`, `<` or `>` on bytes. Each branch is one
expression in braces, and `else if` needs braces (`else { if … }`). [branch.rt](branch.rt) is an example.
Comparing two bare literals is rejected, because they have type `i32`; compare a typed local.

`while left op right { x = expression; … }` loops while the comparison holds. The body holds only
assignments to `mut` locals (no `let`, `if` statements or nested loops). [loop.rt](loop.rt) is an example.
The source check runs the program, since it takes no input, and refuses any overflow, any assignment
to a local without `mut` and any loop that is still going after 1,000 iterations.
Every intermediate result must fit in a byte, even in an unused initializer or the branch that is not taken. The source check
rejects overflow, underflow, unsupported syntax and contracts before code generation.

## From source to ARM64

1. [The driver](compile.py) passes the file bytes as a list of numbers to a temporary AnTT
   project. It checks imports from source (`--no-cache`) because upstream's executable
   cache identity relies on Linux ELF build IDs.
2. [The source check](src/Lib.antt) uses upstream's [grammar](../../compiler/syntax/specs/Grammar.antt)
   to restrict input to the subset above. It checks each intermediate value, but does not
   use the computed result to emit instructions.
3. [The reference front end](src/Reference.antt) compiles the original bytes with an empty
   `core` crate and no system calls, then looks up the typed entry point. The reference
   [still selects x86-64](../../reference/src/Program/Linking.antt). The supported subset
   uses only scalar byte values, not Linux syscalls or target-specific object layouts.
4. [The ARM64 emitter](src/Machine.antt) walks MIR statements and operands. It handles
   byte and bool constants, copies, strict arithmetic, unsigned `==`, `<` and `>` (`cmp`, `cset`),
   scoped loads and stores, blocks, conditions (`cbz`), loops (`b` back to a label), exits and
   returns. Inside a loop no slot has a known value, so arithmetic there checks its result at run time
   (`b.hi`/`b.lo` to a `brk #1` trap) instead of at compile time. Both branches of a
   condition repeat the code after it, so every path ends in one shared epilogue. It reserves one byte per MIR local in a 16-byte-aligned stack frame (at most
   4,080 bytes). A storage pointer can only refer directly to its scoped byte; its slot
   holds that byte, not a machine pointer. The return value goes in `w0`.
   If lowering fails, the build stops; there is no syntax-based fallback.
   [Direct MIR tests](tests/src/Lib.antt) exercise both control flow and unsupported operations
   that cannot be expressed through the restricted source language.
5. By default, Apple Clang assembles and links `_main` for `arm64`. `-S` stops at assembly.
   The driver replaces the requested output only on success. It never runs the result.

The upstream [reference front end](../../reference/README.md) can also be checked on its own:

```sh
antt/target/release/antt check --no-cache -j 2 rattle/reference/src
```

This checks AnTT definitions, **not** contracts on the input program. The native code path
does not use the borrow checker, the standard library, or the x86-64 Linux proof.
Calls, `loop`, `break` and `for` are not supported yet. A general port also needs a
Darwin ABI and runtime, a native bootstrap, and a correctness argument for the new target.
The existing [Linux path](../../README.md) is unchanged.
