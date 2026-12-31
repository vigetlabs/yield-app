---
name: test
description: "Run the Yield app's XCTest suite. Use whenever the user wants to run tests, check that tests pass, or verify a change didn't break anything before committing. Reports test counts, failures (with file/line), and total runtime."
---

# Run Yield's tests

Run the full unit-test suite for the Yield macOS app.

## Process

Execute:

```bash
xcodegen generate >/dev/null && mkdir -p build/logs && xcodebuild test -project Yield.xcodeproj -scheme Yield -configuration Debug -destination 'platform=macOS' -derivedDataPath build/derived CODE_SIGNING_ALLOWED=NO > build/logs/test.log 2>&1; echo "exit $?"; grep -E "Executed [0-9]+ tests|\.swift:[0-9]+:[0-9]*:? ?error|: error: -\[" build/logs/test.log | sort -u | tail -30
```

This is the same invocation `scripts/release.sh` uses, so a pass here means the release's test step will pass:

- `xcodegen generate` first, so a test file added since the project was last generated is in the run.
- `CODE_SIGNING_ALLOWED=NO`: the tests are pure logic, and signing only adds a keychain dependency that fails intermittently.
- `-derivedDataPath build/derived`: stale global DerivedData has broken the test step before.

The full output goes to `build/logs/test.log`; the command prints the exit status, the test count and any errors.

Set the bash timeout to **300000ms (5 minutes)** — the build step plus full test run typically completes well under a minute, but the first build after a clean can take longer.

## Reading the output

A passing run ends with:

```
Test Suite 'All tests' passed at <timestamp>.
	 Executed N tests, with 0 failures (0 unexpected) in <duration> seconds
** TEST SUCCEEDED **
```

A failing run ends with `** TEST FAILED **`. Look for `failed (...)` lines or `error:` markers to find the failing assertion(s) — each one names the test method (e.g. `-[YieldTests.DoubleFormattersTests test_roundedHM_thirtyOneMinutes]`) and the file:line of the failed assertion.

## Reporting

Report:

- Whether tests passed or failed.
- The number of tests executed (from `Executed N tests` line).
- For failures: each failing test's name and the assertion error (file:line + reason). Tail the relevant section of the build output rather than dumping the full log.
- Total runtime.

If tests fail, **stop** — don't try to fix the failure unless the user asked you to. Just report the failure clearly and let the user decide what to do.
