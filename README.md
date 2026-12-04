<p align="center">
  <img src="assets/litmus.svg" width="128" alt="">
</p>

<h1 align="center">Litmus</h1>

<p align="center">Mutation testing and flaky test detection for Swift.</p>

<p align="center">
  <a href="https://github.com/debugholic/litmus/actions/workflows/litmus.yml"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fraw.githubusercontent.com%2Fdebugholic%2Flitmus%2Fbadges%2Flitmus.json" alt="Litmus score"></a>
  <a href="https://github.com/debugholic/litmus/actions/workflows/test.yml"><img src="https://github.com/debugholic/litmus/actions/workflows/test.yml/badge.svg" alt="test"></a>
  <a href="https://github.com/debugholic/litmus/releases/latest"><img src="https://img.shields.io/github/v/release/debugholic/litmus" alt="release"></a>
  <a href="https://github.com/debugholic/homebrew-tap"><img src="https://img.shields.io/badge/homebrew-debugholic%2Ftap-FBB040?logo=homebrew&logoColor=white" alt="Homebrew"></a>
  <img src="https://img.shields.io/badge/Swift-6.0%2B-F05138?logo=swift&logoColor=white" alt="Swift 6.0+">
  <img src="https://img.shields.io/badge/macOS-13%2B-000000?logo=apple&logoColor=white" alt="macOS 13+">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/debugholic/litmus" alt="MIT license"></a>
</p>

Line coverage tells you which lines ran. It does not tell you whether anything
would have noticed if those lines were wrong. Litmus answers the second
question: it changes your code on purpose and checks whether your tests fail.

```
$ litmus

  ✔ killed   [1/2] TestSuiteOutcome.swift:14  swapped the branches of a ternary  0.4s
  ✘ survived [2/2] CartViewModel.swift:479  removed the call to track(_:)  0.3s

Litmus score 50% — caught of the mutants the tests reach
killed 1 / survived 1 / error 0

what to test — 1 untested, 0 partly tested:

CartViewModel — passed by: placesTheOrder()
  UNTESTED placeOrder()  0 of 1 caught
    CartViewModel.swift:479  side-effect  removed the call to track(_:)
```

A surviving mutant is a hole. Something in your code can be wrong and every
test still passes.

## Installing

```
brew install debugholic/tap/litmus
```

A universal binary for Apple silicon and Intel, from the latest release.
`litmus --version` says which one you have.

## Using it

```
$ litmus
```

In a project directory, that is the whole command. Litmus works out the rest:
whether the tests need a simulator, which tests there are, and which simulator
to use. It mutates the whole tree; `--since <ref>` keeps only the lines changed
since that ref, which is what fits inside a review, and `--changed` only what
is not committed yet:

```
$ litmus --since origin/develop
  changes since origin/develop
  every unit test in the project, through a scheme of litmus's own
  measuring coverage — building and running the suite once…

16 mutants across 2 file(s), skipping 1391 outside the change and 85 unreachable
  baseline passed in 1m 2s

  ✔ killed   [1/16] CartViewModel+Coupon.swift:26  removed the call to apply(_:)  0.5s
  ✘ survived [2/16] CartViewModel.swift:479  removed the call to track(_:)  0.3s
  …

Litmus score 88% — caught of the mutants the tests reach
killed 14 / survived 2 / error 0
```

Where a guess would be wrong, pass it: `--scheme <name>`, `--destination`.

### Every test, not a scheme's

An Xcode project runs every unit test it has. A project's schemes are for
building its apps, and the tests they run are whatever someone remembered to
tick: on one Tuist project the shared schemes ran 15 of 70 test targets, and
the other 55 were in none. So Litmus reads each project in
the workspace for its unit test targets and writes a scheme naming all of
them — into its working copy, never into your project. UI tests are left out;
they drive the app from outside and cannot see a mutant's module.

A target whose own tests do not build, or fail with no mutant on, is left out
and the rest run: one broken target in seventy should not stop the other
sixty-nine. Litmus says which it left out.

`--scheme <name>` runs only that scheme's tests instead.

`--workers N` runs N mutants at once, each on its own simulator, or for a Swift
package, each in a copy of its own. It defaults to one: a simulator is not
cheap, and past a point they contend for the machine rather than share it.

`--format plain|json|html|xcode` and `--output <path>` control the report;
`xcode` emits `warning:` lines Xcode shows beside the mutated line. Whatever the
format, the run also keeps the report as a page in its working copy and prints
its address. With more than one file, the plain report scores each, weakest
first:

```
Litmus score 80% — caught of the mutants the tests reach
killed 3 / survived 1 / timeout 1 / unviable 1 / error 0

by file, weakest first:
    0%  More/Zero.swift  killed 0 / survived 1 / error 0
  100%  Ver.swift        killed 3 / survived 0 / timeout 1 / unviable 1 / error 0
```

### The score

```
score = (killed + timeout) / (killed + timeout + survived)
```

| | | in the score |
|---|---|---|
| `killed` | a test failed, or the process crashed | caught |
| `timeout` | the suite ran ten times longer than the baseline, at least a minute, and was stopped | caught |
| `survived` | every test passed | missed |
| `unviable` | the compiler rejected the change | left out |
| `error` | the suite could not run | left out |

A change the compiler rejects is not evidence that your tests would have
caught it, and counting it as a kill is how a broken tool reports a flattering
score. The build is not abandoned for it either: Litmus takes out the switches
on the line the compiler named, writes that file again from the original, and
builds the rest.

Mutants filtered out before the run — outside the change, unreached by any
test, or in code the tests are not aimed at — are not in the score at all, and
neither is one the run finds no test reaches. Those are counted in one line,
`120 mutant(s) in 4 file(s) no test reaches, left out of the score`, and not
listed: a view no unit test hosts is not a test someone forgot, and listed by
file they buried the ones that were. The score measures the tests against the
code they run, not the project.

### What it mutates, by default

The whole tree, less the mutants its tests could never catch and the code a
tool wrote.

**What the tests are aimed at.** Each test target names the modules it tests
— by name, `CheckoutTests` for `Checkout`, and by `@testable
import`. An interface that goes with one of those, `CheckoutInterface`, counts
too when the tests import it: that is where the types they check are
declared. A mutant runs only against the test targets aimed at its module. On
one Tuist project a feature's seven tests reached over 1,200 files through
the app that hosts them; they are run against that feature's two, because the
rest would survive whatever they said. A mutant several targets test goes to
the next one only if the last did not catch it. This one is not a switch; it
is what the tests mean.

**What no test reaches.** A mutant on a line no test runs cannot be killed. It
will survive whatever the code says, and the only thing running it buys is the
minute it took. Litmus runs the suite once with coverage on and filters before
writing, so a skipped mutant costs neither a run nor the file growth. On a
simulator, when every test is Swift Testing, that run is skipped: each test is
run alone in the mutation run itself to see which mutants it reaches, and a
mutant none reaches is compiled in but never run.

**What a tool wrote.** Generated code is fixed by running its generator, not by
a test, so a mutant that survives in it says nothing anyone can act on. A file
git ignores or marks `linguist-generated` is left out, and so is one whose
opening comment says a tool wrote it: `Generated using`, `DO NOT EDIT`,
`@generated`. On one Tuist app that was 36 mutants in its `Derived/` folder,
11 of them in values Swift computes once, which take a launch each when a
test reads them.

**What a change touched, with `--since`.** The whole tree is the right scope
for a nightly job; for a review it is thousands of mutants on code nobody
touched, and their verdicts were settled on the last run. `--since
origin/develop` keeps the lines changed since that ref, taken line by line
against the merge base, and reaches the working tree so uncommitted work
counts. `--changed` keeps what is not committed yet, new files whole: the edit
in front of you. A pipeline's checkout has nothing uncommitted, so there it is
`--since` with the branch's base.

```
litmus                 # the whole tree
litmus --since main    # only what changed since main
litmus --changed       # only what is not committed yet
litmus --only Checkout # only paths containing this
```

On one iOS project — 1,492 mutants across 105 files:

| | mutants | one launch per mutant, on one simulator |
|---|---|---|
| nothing filtered | 1,492 | a day |
| the default | 203 | hours |
| `--since`, on one branch | 16 | minutes |

Those times are one launch per mutant; running many mutants in one process,
below, takes most of them away. The last row is a run that fits inside a pull
request. Litmus says what it left out before it starts, because a narrow run
that scores well is not a clean bill of health for the project.

Coverage is measured on the project as written: injecting moves every line
below the first mutant, and a plan's positions are positions in the original.
The `swiftpm` harness filters line by line, through `llvm-cov export -format=lcov`.
The `xcode` harness filters whole files, through `xccov view --report`, which
gives line detail only one file per invocation.

### Looking at the mutants

`litmus` injects into a copy and runs it. To keep the copy and read it:

```
$ litmus inject --output /tmp/mutated
$ litmus run --project /tmp/mutated --plan /tmp/mutated/litmus-plan.json
```

The original is never modified, by either command.

### Two ways to run the tests

An Xcode project, or a package that uses UIKit or is for iOS alone, builds a
scheme and runs it on a simulator.

Any other package runs its own tests on this machine with `swift test`. A package
that never reaches for UIKit does not need a simulator, and the simulator is
what a mutation run actually costs — on one project, narrowing the suite with
`-only-testing` cut test time from 24.6s to 0.236s without moving the wall
clock at all. The minute per mutant was the round trip, not the tests. Litmus
runs against itself this way.

Litmus picks between them by looking for an `.xcodeproj` or `.xcworkspace`, and
failing that, for an `import UIKit`: a project that reaches for UIKit cannot
build for this machine whatever else is true of it.

## Flaky tests

`litmus flaky` reruns the tests and names the ones whose result changes. It
runs Xcode projects for now; a package that runs with `swift test` is refused.

```
litmus flaky               # every test
litmus flaky --since main  # only the tests changed since main
litmus flaky --changed     # only the tests not committed yet
```

With `--since` or `--changed`, before building, it follows what each changed
test calls through the project's sources, and keeps the tests that reach
something that can vary: a task, a timer, the clock, chance, `UserDefaults`, a
shared instance. When none does, it stops there, without a build. The tests it
keeps run on one simulator, in one process:

1. each alone, last first, before anything else — one that needs another
   test to run first fails here
2. together, 10 times (100 with `--since` or `--changed`) — one that fails
   at random
3. each alone again — one that depends on state the others left behind

```
1 test(s) not stable:
  refreshesOnResume()  fails 3 of 100 runs together  (FeedViewModelTests.swift)

took 2m 3s — build 19s, launch 1m 29s, alone 0.1s, together 100 × 0.1s (0.0s–1.9s)
```

Whatever it prints, it keeps the report as a page, `litmus-flaky-report.html`,
with what to look for beside each test that is not stable, and the same in
JSON. When the project has a mutation report too, each page has a button to
the other.

A stub answers at once and in order, every run, so a test that only passes
when the network does too never shows it. In the copy it builds, `litmus
flaky` holds every `URLSession` answer back a random while, up to 300 ms —
awaited, as the value of an `async let`, through a completion handler or
through a `dataTaskPublisher`: the call still goes wherever it went — a stub,
a mock, a server — and only its answer is late, by a different amount each
time. No request is added. `--jitter <ms>` sets the most it waits, and
`--jitter 0` turns it off. A task with no handler answers its delegate, which
is left alone.

On a search that shows whichever answer comes last, typing "a" then "ab",
the test that expects "ab" failed 5 of 30 runs with a stub that answers at
once, and 13 of 30 held back. With the stale answer ignored, it passed all 30
held back. The same search through a completion handler failed 2 of 20 runs
and 11 held back, and through Combine 2 and 9; fixed, with a check for the
latest query and with `switchToLatest`, both passed all 30 held back.

A test that reaches a server runs alone once and not again: each rerun
would be another request to it, and a server that is slow, down or limiting
says nothing about the test. A request counts as reaching a server when no
`URLProtocol` of the project's takes it — one in the session's configuration,
or one registered for the shared session. Such tests are listed apart, and
`--allow-server` reruns them anyway.

```
1 test(s) reached a server, so ran alone once and not again: refreshesFeed()
```

It exits with 2 when a test is not stable. Swift Testing only: XCTest cases
are not rerun.


## How it works

Every mutant is compiled into the binary at once, each behind an environment
flag, and the suite is then run repeatedly with a different flag set.

```
1. inject      every mutant is written into a copy of the source, switched off
2. build       one build, every mutant inside it
3. per mutant  switch that mutant on, run the tests again
4. score       (killed + timeout) / (killed + timeout + survived)
```

The switch goes where the change happens rather than around the block holding
it:

```swift
let canCheckout = (__litmus_and(__litmus_Cart_ChangeLogicalConnector_4_37_165,
    !cart.isEmpty, user.isSignedIn))

private func __litmus_and(_ on: Bool, _ a: Bool, _ b: @autoclosure () throws -> Bool) rethrows -> Bool {
    on ? try (a || b()) : try (a && b())
}

private var __litmus_Cart_ChangeLogicalConnector_4_37_165: Bool {
    __litmus_on("Cart_ChangeLogicalConnector_4_37_165")
}
```

An operator becomes a call to a helper that takes the switch and both sides,
so each side is written once and the right one is still evaluated only when
it was before.

`__litmus_on` compares the id with `LITMUS_ACTIVE`, read with `getenv` every
time the flag is evaluated, so the active mutant can change inside a running
process.

Wrapping the enclosing block instead would copy it once per mutant, and the
cost multiplies through nesting: on one project that turned an 877-line file
into 9,378 lines, and the whole source tree into 2.76× its size. Switching the
expression keeps it additive — the same tree grows by 12%.

Mutations are applied through the syntax tree, never by editing text at an
offset. Offsets are UTF-8 byte counts and string indices are characters; the
two agree only for ASCII, so a file with a non-English comment in it silently
takes the edit in the wrong place.

On a simulator, step 3 uses `TEST_RUNNER_<VAR>`, which `man xcodebuild`
documents as the supported way to pass a variable into the test runner process.
The generated `.xctestrun` is read, never written, so mutants can run on
several simulators at once without stepping on each other.

### Many mutants in one process

On a simulator, launching is most of what a mutant costs: installing the app
and starting the runner took 85 of every 115 seconds. So for each test target
whose tests are all Swift Testing, Litmus adds a small driver to the working
copy's tests. It is launched once per target, and switches from one mutant to
the next, running the tests that reach each mutant again each time. On one
project 34 mutants took 99 seconds this way against 65 minutes one launch at a
time, and every verdict checked against a fresh process agreed. A Swift
package's tests run the same way, through `swift test`.

A mutant that crashes takes the process with it; Litmus records it as killed
and launches again from the next one. One that hangs is stopped and recorded
as a timeout.

Two kinds of mutant still get a process of their own:

- **XCTest cases.** The driver cannot rerun them, so a target that has any
  runs each of its mutants in a fresh process, narrowed to that target.
- **Values Swift computes once.** A global's or a static property's initial
  value is kept from the first time it is read, with whichever mutant was on
  then. Those mutants run after the batch, one launch each — except one no
  test reads, which needs no launch to survive.

## Operators

| | |
|---|---|
| `ChangeLogicalConnector` | `&&` ↔ `\|\|` |
| `RelationalOperatorReplacement` | `==` ↔ `!=`, `<` ↔ `>=`, `<=` ↔ `>` |
| `ChangeArithmeticOperator` | `+` ↔ `-`, `*` ↔ `/`, `%` → `*` |
| `SwapTernary` | `a ? b : c` → `a ? c : b` |
| `FlipBooleanLiteral` | `true` ↔ `false` |
| `NegateCondition` | `if x` → `if !x`, and the same for `guard` and `while` |
| `RemoveSideEffects` | drops a call whose result is unused |
| `ReplaceReturnValue` | `return x` → the declared type's empty value: `false`, `0`, `""`, `[]`, `[:]`, `nil` |

No operator touches a `#if` condition, which the compiler reads; the code a
`#if` keeps is mutated like any other. `ChangeArithmeticOperator` leaves `+`
alone beside a string, array or dictionary literal, where it joins rather than
adds. `FlipBooleanLiteral` leaves alone the other literals the compiler reads:
attributes, raw values, default arguments and patterns. `ReplaceReturnValue`
leaves alone a return whose type it cannot read, as in a closure, and one that
already returns the empty value.

`RemoveSideEffects` leaves alone anything that would stop the file compiling:
an initializer's `super.init`, a call that never returns, and a block whose
only statement is an expression, which is an implicit return.

## Status

Injection is solid: 1,492 mutants across 105 files of a real project compile
and run. Execution has been run end to end on both harnesses, and on a Tuist
project with several schemes, in one process and one per mutant.

Litmus is run against itself.

Not there yet: line-level coverage on the `xcode` harness.

## License

MIT. Includes code derived from [Muter](https://github.com/muter-mutation-testing/muter),
also MIT — see NOTICE.
