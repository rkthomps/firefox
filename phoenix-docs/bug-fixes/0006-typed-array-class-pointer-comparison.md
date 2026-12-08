# 0006: `IsTypedArrayClass` compares pointers to unrelated objects

- **Where:** SpiderMonkey, `js/src/vm/TypedArrayObject.h`: `IsTypedArrayClass`,
  `IsFixedLengthTypedArrayClass`, `IsResizableTypedArrayClass` and `IsImmutableTypedArrayClass`,
  which `JSObject::is<TypedArrayObject>()` and its three variants call.
- **Since:** the pattern is at least as old as `vm/TypedArrayObject.h` (bug 889146, July 2013,
  which moved it from `jstypedarray.h`). The four functions' present form is from bug 1842773
  (January 2024, fixed-length and resizable classes) and bug 1966355 (May 2025, immutable ones).
- **Upstream:** still on `main` at `a06cb28d1f46` (2026-12-07). Not filed.
- **Fixed on `phoenix`** by the commit `[BUG FIX] Compare addresses, not pointers, in
  IsTypedArrayClass`.

## What's wrong

Typed arrays' classes are one array, `TypedArrayObject::anyClasses[3][Scalar::MaxTypedArrayViewType]`,
whose three rows are `fixedLengthClasses`, `immutableClasses` and `resizableClasses`. Whether a
class is a typed array's is decided by comparing the class pointer with the bounds of that array,
or of one row:

```cpp
inline bool IsTypedArrayClass(const JSClass* clasp) {
  MOZ_ASSERT(/* the three rows are contiguous */);
  return std::begin(TypedArrayObject::fixedLengthClasses) <= clasp &&
         clasp < std::end(TypedArrayObject::resizableClasses);
}
```

`IsFixedLengthTypedArrayClass`, `IsResizableTypedArrayClass` and `IsImmutableTypedArrayClass` do
the same against one row each. C++ orders two pointers only when they point into the same array
or object (`[expr.rel]` 7.6.9/4–5, in N4860, C++20):

> (4.3) Otherwise, neither pointer is required to compare greater than the other.
>
> 5 If two operands p and q compare equal, [...]. If two operands p and q compare greater, [...].
> Otherwise, the result of each of the operators is unspecified.

So whenever `clasp` is **not** a typed array's class, the case these functions exist to answer,
both comparisons are unspecified: each may be true or false. For example `&PlainObject::class_`
is a separate object (`js/src/builtin/Object.cpp`). It isn't undefined behaviour, but the standard
gives the result no value.

When `clasp` *is* in `anyClasses`, the comparisons are specified, past-the-end bound included:
for comparison, a pointer past the end of an array of *n* elements "is considered to be equivalent
to a pointer to a hypothetical array element *n*" (`[basic.compound]` 6.8.2/3, and footnote 77 of
`[expr.rel]`), so `std::end(resizableClasses)` is element *n* of the row `anyClasses[2]`, and
(4.1) orders it after every element of `anyClasses[0..2]`, by its row's subscript.

The same reading covers `GetTypedArrayClassType`, which compares `clasp` with the ends of
`fixedLengthClasses` and `immutableClasses` after asserting `IsTypedArrayClass(clasp)`. Given its
precondition, its pointers are all into `anyClasses`, and its comparisons are specified. It isn't
changed. The contiguity assertion in `IsTypedArrayClass` uses `==`, which is specified for these
pointers (`[expr.eq]` 7.6.10/3.2: they represent the same address; 3.1's unspecified case needs
complete objects, and rows are subobjects), and isn't changed either.

## What it affects

Every build. `JSObject::is<TypedArrayObject>()` is `IsTypedArrayClass(getClass())`. It's called
68 times in 16 files of `js/src`, and the three variants 55 times in 12 files. Among them:

- `NativeLookupOwnPropertyInline` (`vm/NativeObject-inl.h`), on every own-property lookup of a
  native object: so the interpreter's `o.x` on an ordinary object (`JSOp::GetProp` →
  `GetProperty` → `NativeGetProperty`) takes a branch whose condition is unspecified, and so do
  defining, setting and `in`;
- `ClassCanHaveExtraProperties` (`jit/CacheIR.cpp`), which the `GetProp` IC generator calls on
  the receiver's class;
- the portable baseline interpreter (`vm/PortableBaselineInterpret.cpp`), and
  `ClassCanHaveFixedData` (`vm/JSObject-inl.h`, debug builds only).

It isn't observable in practice: Clang compiles the comparisons as unsigned comparisons of the
addresses, which is what the fix writes. Nothing is known to misbehave. The JIT's own inline
version, `MacroAssembler::branchIfClassIsNotTypedArray`, already compares the addresses, unsigned
(`Assembler::Below` and `Above`). It matters to tools that give C++ its standard meaning: the
Phoenix effort's Lean translation of the property lookup can't give the branch a value while the
comparison is there, so it can't say what `o.x` does.

**Similar code, not fixed here:** `ErrorObject::isErrorClass` (`js/src/vm/ErrorObject.h`) has the
same pattern, `&classes[0] <= clasp && clasp < &classes[0] + std::size(classes)`, unspecified
for every class that isn't an error's. Still on `main` at `a06cb28d1f46`. No other range check of
a class pointer in `js/src` was found (`rg '<= clasp|clasp <'`).

## Reproducing it

With a release shell without Phoenix, the C++ interpreter (`--no-blinterp`), and a property read
of an object literal:

```
# mozconfig-js-x64-release
ac_add_options --enable-project=js
ac_add_options --disable-debug
ac_add_options --enable-optimize
ac_add_options --as-milestone=release
mk_add_options MOZ_OBJDIR=@TOPSRCDIR@/obj-js-x64-release
```

```js
// phoenix-tools/repro/getprop-plain-object.js
function getX(o) {
  return o.x;
}
let o = { x: 1, y: 2 };
let n = 0;
for (let i = 0; i < 100; i++) {
  n += getX(o);
}
print(n);
```

The check is inlined into `NativeGetProperty`, where gdb doesn't place a breakpoint on
`IsTypedArrayClass`'s inlined copy. So the gdb script, `phoenix-tools/repro/typedarrayclass.gdb`,
stops at `NativeGetProperty`'s first call from the interpreter, reads the object's class as
`getClass()` does (the object's header word is its `Shape`, whose header word is its `BaseShape`,
whose header word is its `JSClass`), and prints it with the two bounds `IsTypedArrayClass`
compares it with:

```
set pagination off
set breakpoint pending on
break js::NativeGetProperty if $_any_caller_matches(".*js::Interpret", 4)
commands
  silent
  set $shape = *(void**)*obj.ptr
  set $base = *(void**)$shape
  set $clasp = *(void**)$base
  printf "clasp = %p\n", $clasp
  printf "begin = %p\n", &js::TypedArrayObject::anyClasses[0][0]
  printf "end   = %p\n", (char*)&js::TypedArrayObject::anyClasses + sizeof(js::TypedArrayObject::anyClasses)
  info symbol $clasp
  info symbol &js::TypedArrayObject::anyClasses[0][0]
  info symbol (char*)&js::TypedArrayObject::anyClasses + sizeof(js::TypedArrayObject::anyClasses)
  backtrace 3
  disable 1
  continue
end
run
```

```
gdb -q -batch -x typedarrayclass.gdb --args $OBJDIR/dist/bin/js --no-blinterp getprop-plain-object.js
```

**Without the fix** (observed): `clasp` is `PlainObject::class_`, and the bounds are the start
of `anyClasses` and the end of it, which is the address of the next object, `protoClasses`:

```
clasp = 0x5555579da830
begin = 0x555557a18820
end   = 0x555557a18ee0
js::PlainObject::class_ in section .data.rel.ro of …/obj-js-x64-release/dist/bin/js
js::TypedArrayObject::anyClasses in section .data.rel.ro of …/obj-js-x64-release/dist/bin/js
js::TypedArrayObject::protoClasses in section .data.rel.ro of …/obj-js-x64-release/dist/bin/js
#0  js::NativeGetProperty (cx=0x7ffff6446100, obj=..., receiver=..., id=..., vp=...) at ./../../../../js/src/vm/NativeObject.cpp:2383
#1  0x0000555557278301 in js::GetProperty (obj=..., receiver=..., id=..., vp=..., cx=<optimized out>) at …/js/src/vm/ObjectOperations-inl.h:111
#2  js::GetProperty (obj=..., receiver=..., name=<optimized out>, vp=..., cx=<optimized out>) at …/js/src/vm/ObjectOperations-inl.h:118
100
```

The comparison, as compiled into `NativeGetProperty` (`gdb -batch -ex 'disassemble /s
js::NativeGetProperty'`), with `clasp` in `%rax` and `anyClasses` in `%rbx`:

```
TypedArrayObject.h:
230	  return std::begin(TypedArrayObject::fixedLengthClasses) <= clasp &&
   cmp    %rbx,%rax
   setae  %cl
   lea    0x5d58ea(%rip),%rdx        # 0x24c4ee0 <_ZN2js16TypedArrayObject12protoClassesE>
   cmp    %rdx,%rax
   setb   %al
NativeObject-inl.h:
753	  if (obj->template is<TypedArrayObject>()) {
   test   %al,%cl
```

`setae` and `setb` are unsigned comparisons of the addresses. **With the fix** the script prints
the same, with that build's addresses, `PlainObject::class_` outside `anyClasses`, and `100`.

## The fix

```diff
 inline bool IsFixedLengthTypedArrayClass(const JSClass* clasp) {
-  return std::begin(TypedArrayObject::fixedLengthClasses) <= clasp &&
-         clasp < std::end(TypedArrayObject::fixedLengthClasses);
+  return uintptr_t(std::begin(TypedArrayObject::fixedLengthClasses)) <=
+             uintptr_t(clasp) &&
+         uintptr_t(clasp) <
+             uintptr_t(std::end(TypedArrayObject::fixedLengthClasses));
 }
```

and the same in `IsResizableTypedArrayClass`, `IsImmutableTypedArrayClass` and
`IsTypedArrayClass`, whose contiguity assertion stays. Each pointer is converted to `uintptr_t`,
which is implementation-defined (`[expr.reinterpret.cast]` 7.6.1.9/4) and gives the address on
every platform SpiderMonkey builds for, and comparing the integers is defined. Since the rows are
contiguous (asserted), the addresses in `[begin, end)` are exactly those of the classes in the
array or row, so the result is what the pointer comparison was meant to give, for every `clasp`.

**The generated code doesn't change.** In a release build (the mozconfig above, Mozilla's clang
22.1.8), all 50,011 functions in the shell are the same size with and without the fix, and every
instruction of `.text` is the same, once the addresses are masked (the two binaries' sections are
laid out 0x100 bytes apart).

## How it was verified

On 2026-12-07: without the fix, on `phoenix` at `2dbd448571be` (the pin `f35f2f1f3ae8` plus fixes
0001 to 0005), in `../firefox-phoenix`; with it, on `phoenix-dev` built without Phoenix (the same
plus this fix). Both with the release mozconfig above, and the gdb run on both.
