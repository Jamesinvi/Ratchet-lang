<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="logo-light.svg">
    <source media="(prefers-color-scheme: light)" srcset="logo-dark.svg">
    <img src="logo-light.svg" alt="Ratchet logo" width="320">
  </picture>
</p>

**Ratchet** is a small, imperative, strongly typed language for tooling and scripting, with C-like syntax and explicit memory choices.

Experimental and under active development. Coroutines are planned.

See the [grammar](grammar.txt), [test programs](test/), and [compiler walkthrough](internal_docs/ratchet-compiler-walkthrough.html) for more detail and examples.

Identifiers start with an ASCII letter or `_`, followed by letters, digits, or `_`. Names such as `hello_world`, `_value`, and `int2` are valid; keywords remain reserved.

## A small program

```cpp
module main;
// Every source file starts with its module declaration.

// Example function
fn int clamp(int value, int low, int high) {
    if (value < low) {
        return low; 
    }
    if (value > high) {
        return high;
    }
    return value;
}

// null means the function returns no value
fn null printScore(int score) {
    if (score < 0) {
        echo("Score cannot be negative.");
        return; 
    }

    echo("Score:");
    echo(clamp(score, 0, 100)); 
}

fn bool program() {
    echo("Hello, Ratchet!");    // Print a value followed by a newline.

    int score = 120;
    int bounded = clamp(score, 0, 100); 
    echo(bounded);              // 100

    printScore(score); 
    printScore(-5);             // "Score cannot be negative."
    return false;
}
```

## Structs and methods

```cpp
module main;

struct Counter {
    int value;
    // Structs have methods with implicit "this"
    method null add(int amount) { 
        this.value = this.value + amount; 
    }
}

fn bool program() {
    Counter counter;        // A struct value, stack allocated
    counter.value = 10; 
    counter.value = counter.value + 5;
    counter.add(5); 
    echo(counter.value);    // 20
    return false;
}
```

## Borrow parameters

Use `in` for a read-only borrow and `inout` for a mutable borrow, at both the declaration and the call.

```cpp
module main;

struct Point {
    int x;
    int y;
}

// Borrow the caller's Point for mutation instead of copying it.
fn null move(inout Point point, int dx, int dy) {
    point.x = point.x + dx;
    point.y = point.y + dy;
}

// Read the caller's Point without copying it; writes through point are forbidden.
fn int sum(in Point point) {
    return point.x + point.y;
}

fn bool program() {
    Point point;
    point.x = 1;
    point.y = 2;
    move(inout point, 3, 4);    // Repeat inout at the call: point is now (4, 6).
    echo(sum(in point));        // Repeat in for a read-only borrow. Prints 10.
    return false;
}
```

## Values and managed references

```cpp
module main;

fn bool program() {
    int value = 5;                  // Values behave as you expect
    int copy = value;
    copy = 9; 
    echo(value);                    // 5

    int& shared = new int& { 5 };   // Allocate an integer managed by the GC.
    int& alias = shared;            // Copy the reference: both names refer to the same object.
    alias.value = 9;                // .value accesses the integer inside the managed object.
    echo(shared.value);             // 9
    return false;
}
```

## Arrays

The length passed to `new` creates that many zero-initialized elements. It is not a capacity reservation: `.add()` appends after those elements. Start with length zero when building an array entirely through `.add()`.

```cpp
module main;

fn bool program() {
    // Inline arrays have a fixed size and copy their elements.
    int[3] local;                   // Three integers stored inline; indices are 0..2.
    local[0] = 7;
    int[3] copy = local;            // Independent storage.
    copy[0] = 42;
    echo(local[0]);                 // 7
    echo(copy[0]);                  // 42

    // Managed arrays live on the heap and can grow.
    int count = 3;
    int[]& heap = new int[count]&;  // Initial length is chosen at runtime.
    heap[0] = 7;
    int[]& alias = heap;            // Share the array instead of copying its elements.
    alias[0] = 99;
    echo(heap[0]);                  // 99

    heap.add(10);                   // Append; grow the backing storage when needed.
    echo(alias.length);             // 4: both references see the appended element.
    echo(heap[3]);                  // 10: the new element is at the old length.
    
    // Accessing heap[4] would cause a runtime bounds error.
    return false;
}
```

## Pointers

The language design pairs runtime-managed `T&` with manually managed `T*`, including structs and arrays.

Pointer support is incomplete: named struct pointers and unmanaged arrays are parsed, but primitive pointer spellings such as `int*` are not currently recognized by the lexer, and **`free()` is still in development**. The table and example below illustrate the intended forms and cleanup; the example is not yet runnable:

| Type | Runtime-managed | Manually managed |
| --- | --- | --- |
| Integer | `int&` | `int*` |
| Struct | `Point&` | `Point*` |
| Array | `int[]&` | `int[]*` |

```cpp
module main;

fn bool program() {
    int& managed = new int& { 5 };      // The runtime manages this allocation's lifetime.
    int* manual = new int* { 5 };       // Your code must release this allocation.
    int* alias = manual;                // Copy the pointer, not the allocated integer.

    int[]& managedArray = new int[3]&;  // Three integers managed by the runtime.
    int[]* manualArray = new int[3]*;   // Three integers with a manual lifetime.
    managedArray[0] = 7;                // Both forms use the same indexing syntax.
    manualArray[0] = 7;

    free(manual);                       // Still in development: release each allocation once.
    free(manualArray);                  // Manual arrays also require explicit cleanup.

    // Both manual and alias now point to freed memory and must not be used.
    return false;
}
```

## Modules

Each file declares its module. `use` makes names from another module available in that file; qualified names work too.

Source files use the `.ratc` extension. Put the module declaration alone on the first line, with no leading whitespace or trailing comment. Module names are flat identifiers such as `std_string`; `/` and nested `::` module paths are not supported.

Passing a directory to Ratchet discovers its `.ratc` files recursively. Passing a single file loads that file plus the embedded standard library. `use` resolves an already discovered module; it does not search for additional files.

`example/numbers.ratc`:

```cpp
module numbers;
// Declarations in this file belong to "numbers".

fn int doubleValue(int value) {
    return value * 2;
}
```

`example/main.ratc`:

```cpp
module main;
use numbers; // Allow unqualified names from numbers in this file.

fn bool program() {
    echo(doubleValue(21));         // 42: found through the use statement.
    echo(numbers::doubleValue(5)); // 10: qualification also works without use.
    return false;
}
```

## Runes and the standard library

`rune` stores a Unicode value. Single-quoted literals contain one character, such as `'h'` or `'é'`; escape sequences are not currently supported in rune literals. `echo` prints a rune as a character. Rune arrays print their characters consecutively; other supported arrays print their elements in brackets. Array output currently does not append a newline.

The standard library sources are embedded in the interpreter and compiled with every program. Import a module with `use std_string;`, or qualify its types as `std_string::String`. String literals do not automatically become this `String` struct.

```cpp
module main;
use std_string;

fn bool program() {
    String greeting;
    greeting.characters = new rune[0]&;
    greeting.characters.add('h');
    greeting.characters.add('i');

    echo(greeting.length());  // 2
    echo(greeting.charAt(0)); // h
    return false;
}
```

## Loops

`while` and `for` support `break` and `continue`. A `for` initializer can declare a variable or be empty; its condition and update can also be omitted. An omitted condition is treated as true, and `continue` runs the update before checking the next iteration.

```cpp
module main;

fn bool program() {
    for (int i = 0; i < 3; i++) {
        echo(i); // 0, 1, 2
    }
    return false;
}
```

Postfix `++` and `--` update integer variables, fields, or array elements. Use them as standalone statements or `for` updates; using their result inside another expression is not currently supported. Prefix `++` and `--` are not supported.

## Build and run

The current project uses C3 0.8.6. From the repository root:

```sh
mkdir -p build
c3c build debug
c3c run debug -- test/t_workbench.ratc
c3c test debug
```

You can also run the built interpreter directly: `build/debug/ratchet path/to/main.ratc`, or pass a directory for a multi-file program. The debug target enables module/token dumps and the compilation trace feature.

| Target | Platform | Optimization | Executable |
| --- | --- | --- | --- |
| `debug` | Host platform | `O0` | `build/debug/ratchet` (`ratchet.exe` on Windows) |
| `release-macos` | macOS ARM64 | `O2` | `build/release-macos/ratchet` |
| `release-windows` | Windows x64 | `O2` | `build/release-windows/ratchet.exe` |

Build releases with `c3c build release-macos` or `c3c build release-windows`. Windows cross-compilation requires its SDK; C3 provides `c3c fetch-sdk windows` to fetch it. Linux has no dedicated release target at present. See [project.json](project.json) for the complete settings.

