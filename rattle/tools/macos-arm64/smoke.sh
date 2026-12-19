#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
source_file="$work/test input.rt"
program="$work/native program"

# Exercise the typed emitter directly, including cases the source gate rejects.
/usr/bin/arch -arm64 ../../../antt/target/release/antt check --no-cache tests/src

check_exit() {
    file -b "$program" | grep -E '^Mach-O 64-bit executable arm64$'
    local status=0
    /usr/bin/arch -arm64 "$program" || status=$?
    if [[ $status != "$2" ]]; then
        echo "expected exit $2, got $status for $(cat "$1")" >&2
        exit 1
    fi
    echo "native exit: $status"
}

run_case() {
    /usr/bin/python3 compile.py "$1" -o "$program"
    check_exit "$1" "$2"
}

reject() {
    printf '%s\n' "$1" > "$source_file"
    if /usr/bin/python3 compile.py "$source_file" "${@:2}" -o "$program" > "$work/log" 2>&1; then
        echo "unexpectedly compiled: $1" >&2
        exit 1
    fi
    # An unrelated compiler failure is not a successful rejection.
    grep '^Rattle: error:' "$work/log" || { cat "$work/log" >&2; exit 1; }
    cmp "$program" "$work/previous"
}

run_case example.rt 42
printf '%s\n' 'fn main() -> u8 { 255u8 - 5 * 7 }' > "$source_file"
run_case "$source_file" 220
printf '%s\n' 'fn main() -> u8 { 17 - (9 + 8) }' > "$source_file"
run_case "$source_file" 0
printf '%s\n' 'fn main() -> u8 { 255u8 }' > "$source_file"
run_case "$source_file" 255
printf '%s\n' 'fn main() -> u8 { let a: u8 = 17; let b: u8 = a * 5; b - (a - 8) }' > "$source_file"
run_case "$source_file" 76
printf '%s\n' 'fn main() -> u8 { let a: u8 = 11; let b: u8 = a * 2; (b - a) * (a + a) }' > "$source_file"
run_case "$source_file" 242

# Conditions: each case takes one path, so a wrong jump or flag gives a wrong exit status.
run_case branch.rt 42
run_rt() { printf '%s\n' "$1" > "$source_file"; run_case "$source_file" "$2"; }
run_rt 'fn main() -> u8 { let a: u8 = 3; if a < 5 { 10 } else { 20 } }' 10
run_rt 'fn main() -> u8 { let a: u8 = 7; if a < 5 { 10 } else { 20 } }' 20
run_rt 'fn main() -> u8 { let a: u8 = 5; if a < 5 { 10 } else { 20 } }' 20
run_rt 'fn main() -> u8 { let a: u8 = 7; if a == 7 { a + 1 } else { 20 } }' 8
run_rt 'fn main() -> u8 { let a: u8 = 7; if a == 6 { 1 } else { 2 } }' 2
run_rt 'fn main() -> u8 { let a: u8 = 7; if a > 6 { 1 } else { 2 } }' 1
run_rt 'fn main() -> u8 { let a: u8 = 6; if a > 6 { 1 } else { 2 } }' 2
run_rt 'fn main() -> u8 { let a: u8 = 7; if a > 3 { if a == 7 { 1 } else { 2 } } else { 3 } }' 1
run_rt 'fn main() -> u8 { let a: u8 = 7; if a > 9 { 1 } else { if a == 7 { 5 } else { 6 } } }' 5
run_rt 'fn main() -> u8 { let a: u8 = 7; (if a > 3 { 4 } else { 5 }) * 2 + (if a < 3 { 1 } else { 100 }) }' 108
run_rt 'fn main() -> u8 { let a: u8 = 1; 255u8 - (if a < 2 { 5 } else { 6 }) }' 250
asm="$work/branch.s"
/usr/bin/python3 compile.py -S branch.rt -o "$asm"
grep -Eq '^[[:space:]]*cmp[[:space:]]+w' "$asm"
grep -Eq '^[[:space:]]*cset[[:space:]]+w' "$asm"
grep -Eq '^[[:space:]]*cbz[[:space:]]+w' "$asm"
/usr/bin/clang -arch arm64 "$asm" -o "$program"
check_exit branch.rt 42

# Loops: the source check runs the program, the backend loops at run time.
run_case loop.rt 36
run_rt 'fn main() -> u8 { let mut x: u8 = 2; x }' 2
run_rt 'fn main() -> u8 { let mut i: u8 = 0; while i < 5 { i = i + 1; } i }' 5
run_rt 'fn main() -> u8 { let mut i: u8 = 9; while i < 5 { i = i + 1; } i }' 9
run_rt 'fn main() -> u8 { let mut n: u8 = 200; let mut c: u8 = 0; while n > 0 { n = n - 8; c = c + 1; } c }' 25
run_rt 'fn main() -> u8 { let mut a: u8 = 0; let mut b: u8 = 1; let mut n: u8 = 0; while n < 10 { b = a + b; a = b - a; n = n + 1; } a }' 55
run_rt 'fn main() -> u8 { let mut i: u8 = 0; let mut s: u8 = 0; while i < 6 { s = s + (if i > 2 { 10 } else { 1 }); i = i + 1; } s }' 33
asm="$work/loop.s"
/usr/bin/python3 compile.py -S loop.rt -o "$asm"
grep -Eq '^Lh[a-z]*:' "$asm"
grep -Eq '^[[:space:]]*b[[:space:]]+Lh[a-z]*$' "$asm"
grep -Eq '^[[:space:]]*b\.hi[[:space:]]+Ltrap' "$asm"
/usr/bin/clang -arch arm64 "$asm" -o "$program"
check_exit loop.rt 36

# Check both output modes with the same program. A literal return alone is not enough.
run_case rgb332.rt 171
asm="$work/color packing.s"
/usr/bin/python3 compile.py -S rgb332.rt -o "$asm"
grep -Eq '^[[:space:]]*strb[[:space:]]' "$asm"
grep -Eq '^[[:space:]]*ldrb[[:space:]]' "$asm"
grep -Eq '^[[:space:]]*mul[[:space:]]' "$asm"
grep -Eq '^[[:space:]]*add[[:space:]]+w' "$asm"
/usr/bin/clang -arch arm64 "$asm" -o "$program"
check_exit rgb332.rt 171

# Inspect the typed entry point consumed by code generation on the same bytes.
mir="$work/color packing.mir"
/usr/bin/python3 compile.py --emit-mir rgb332.rt -o "$mir"
grep -Fq 'result = RattleLanguage.Syntax.int RattleLanguage.Syntax.u8' "$mir"
grep -Fq 'RattleLanguage.Syntax.mul ' "$mir"
grep -Fq 'RattleLanguage.Syntax.add ' "$mir"
grep -Fq 'RattleLanguage.Syntax.return ' "$mir"
if grep -Fq 'out of reach' "$mir"; then
    echo 'unresolved name in reference MIR' >&2
    exit 1
fi
echo 'reference MIR: u8 multiply, add, return'

# All eight locals remain usable, including inside a nested right operand.
cat > "$source_file" <<'RT'
fn main() -> u8 {
    let a: u8 = 2;
    let b: u8 = a * 3;
    let c: u8 = a + b;
    let d: u8 = b + c;
    let e: u8 = c + d;
    let f: u8 = d + e;
    let g: u8 = e + f;
    let h: u8 = f + g;
    h - (g - (a + b))
}
RT
run_case "$source_file" 44
ninth=$(sed 's/    h -/    let i: u8 = h; i -/' "$source_file")
ln "$source_file" "$work/alias.rt"
if /usr/bin/python3 compile.py "$source_file" -o "$work/alias.rt" 2> "$work/log"; then
    echo 'overwrote a source alias' >&2
    exit 1
fi
grep 'source and output must be different files' "$work/log"
cp "$program" "$work/previous"
reject 'fn main() -> u8 { 256 }'
reject 'fn main() -> u8 { 255 + 1 - 1 }'
reject 'fn main() -> u8 { 2 - 3 }'
reject 'fn main() -> u8 { 16 * 16 }'
reject 'fn main() -> u8 { 2 + }'
reject 'fn main() -> u8 { 8 / 2 }'
reject 'fn main() -> u8 { 7u16 }'
reject 'fn main() -> u8 { 7; }'
reject 'fn other() -> u8 { 7 }'
reject 'fn main() -> u8 ensures { result ≡ 0 } { 1 }'
reject 'fn main() -> u8 { 1 } fn extra() -> u8 { 2 }'
reject 'fn main() -> u16 { 7 }'
reject 'fn main() -> u8 { missing }'
reject 'fn main() -> u8 { let x: u8 = x + 1; x }'
reject 'fn main() -> u8 { let x: u8 = y; let y: u8 = 1; x }'
reject 'fn main() -> u8 { let x: u8 = 2; let x: u8 = 3; x }'
reject 'fn main() -> u8 { let x: u16 = 2; x }'
reject 'fn main() -> u8 { let x = 2; x }'
reject 'fn main() -> u8 { let x: u8 = 256; 0 }'
reject 'fn main() -> u8 { let x: u8 = 250; x + 6 }' -S
reject 'fn main() -> u8 { let a: u8 = 1; a - 2 }' --emit-mir
reject 'fn main() -> u8 { let a: u8 = 1; #[allow(unused)] let b: u8 = 2; a }'
# Two bare literals compare as i32, which the backend does not lower.
reject 'fn main() -> u8 { if 1 < 2 { 1 } else { 2 } }'
reject 'fn main() -> u8 { if 1 < 2 { 1 } }'
reject 'fn main() -> u8 { if 1 { 1 } else { 2 } }'
reject 'fn main() -> u8 { if 1 != 2 { 1 } else { 2 } }'
reject 'fn main() -> u8 { if 1 < 2 { 250 + 10 } else { 1 } }'
reject 'fn main() -> u8 { if 1 < 2 { 1 } else { 2 - 3 } }'
reject 'fn main() -> u8 { if 1 < 2 { let x: u8 = 1; x } else { 2 } }'
reject 'fn main() -> u8 { if 1 < 2 { 1 } else if 2 < 3 { 2 } else { 3 } }'
reject 'fn main() -> u8 { if 1 < 2 { 1; 2 } else { 3 } }'
reject 'fn main() -> u8 { let a: u8 = 250; if a < 5 { 1 } else { a + 10 } }' -S
reject "$ninth"
echo 'macOS arm64 smoke tests passed'
