---
name: mutation-proof
description: Use when the covenant's "every new guard is proved by an exact production mutation" has to be discharged, when a review asks whether a test can fail, or when a mutation surprisingly survives. Covers when a proof is owed and when it is not, hand mutations in Lua, TypeScript and Rust with a byte-identical restore, and scoped cargo-mutants sweeps of the Rust crates.
---

# Proving a mutation

A guard is worth having only if it crosses the production boundary that owns the behaviour. Prove it in four steps:
1. apply an exact production mutation;
2. read the RED it produces;
3. restore the code byte for byte;
4. rerun the same selection GREEN.

**An exit code is not evidence: read the failure message.** A test that goes red on a missing import or name has not shown its reason.

## When a proof is owed

- **Owed.**
  - A new or changed test that pins new or corrected behaviour.
  - The regression test of a bug fix.
  - A guard a reviewer doubts.
  - A test whose oracle is computed rather than written as a literal.
- **Not owed.**
  - A refactor whose behaviour existing tests already pin: run them before and after instead.
  - Documentation, generated files and moved tests.
  - A guard whose RED was already shown for the same reason in the same change.

  Say which applies in the report rather than skipping silently.
- **A red-first run is the cheap form of the same proof.** Write the test, watch it fail on the unchanged code for the reason it names, then change the code. A mutation is owed on top when the test was written after the code, or when the red-first failure was for another reason.

## Hand mutation (Lua, TypeScript, Rust)

1. **Commit the change being proved first.** A restore must never be able to destroy uncommitted work.
2. **Run copy, mutate, test and restore in one shell invocation, with a trap.** Never restore with `git checkout` or `git restore`: they discard every uncommitted edit in the file. Agent shells alias `cp` and `mv` to interactive `-i`, so an overwrite prompt gets no answer and the mutation stays. Call `command cp -f` and `command mv -f`.

   ```bash
   f=plugin/LightroomAgent.lrplugin/<folder>/<File>.lua
   sum=$(shasum -a 256 "$f" | cut -d' ' -f1)
   command cp -f "$f" "$f.orig"; trap 'command mv -f "$f.orig" "$f"' EXIT
   # the exact edit; its anchor must match once
   python3 - "$f" <<'EOF'
   import sys; p=sys.argv[1]; s=open(p).read(); a="<before>"; assert s.count(a)==1; open(p,'w').write(s.replace(a,"<after>"))
   EOF
   <the one test command> > /tmp/mutation.log 2>&1; echo "exit $?"; grep -n -E '<the assertion text>' /tmp/mutation.log
   command mv -f "$f.orig" "$f"; trap - EXIT
   test "$(shasum -a 256 "$f" | cut -d' ' -f1)" = "$sum" && echo restored
   ```

3. **Record the evidence:**
   - the file and the exact before/after;
   - the command;
   - the failing assertion's text;
   - the restored hash;
   - the GREEN rerun of the same selection.
4. **Read the verdict, not the pipe's.** `cmd | tail` returns `tail`'s status. Write to a file and read `$?` and the message.

**Per language:**
- **Lua.** Run `busted` on the spec file. A Lua edit changes `Contract.lua`'s `BUILD`, so do not run the build or Vitest while the mutation is in place. After the restore, `npm run build` must leave no diff.
- **TypeScript.** Run Vitest on the one test file from `server/`. Mutate `server/src`, never `dist`.
- **Rust.** Run `cargo test` in the crate's folder. In `measure-image`, the offset checks that only overflow at 32-bit width are seen only by the `wasm32-wasip1` run (`mise run measure:test` runs both), so a host-only RED does not prove them.

## Scoped cargo-mutants sweep (Rust)

A sweep complements named mutations; it does not replace them. Run it for changed production semantics in a crate, after the change's checks pass and its commit exists.

1. From the crate's folder, check that `git status --porcelain -- .` prints nothing.
2. From the repository root on macOS, run the matching task. It takes the shared test lock itself. Do not wrap it in another `lockf`.

   ```sh
   mise run orientation:mutants -- --file src/lib.rs
   mise run measure:mutants -- --file src/grid.rs
   mise run focus:mutants -- --file src/metric.rs
   ```

   Paths are relative to the crate. Narrow the scope with `--re <regex>` or `--in-diff <patch>`. The task checks the pinned version, refuses an empty `--list` and runs the same scope with a test timeout of twice the clean baseline (at least one second). Read the results in the temporary directory it prints.

   Keep `--in-place` because `measure-image` and `focus-worker` reach `../image-orientation` by a path dependency, which a copied crate cannot resolve. Keep one job because a non-terminating mutant that allocates can exhaust memory.
3. Afterwards, also after an interruption, check that `git status --porcelain -- .` in the crate prints nothing again. If a mutant remains, inspect the diff and reverse only that mutant.

Classify every outcome as caught, unviable, timeout or missed. Kill each meaningful survivor, or record a reviewed reason that it is equivalent or unreachable; no blanket exclusion and no `#[mutants::skip]` without a named reason.

cargo-mutants observes only what `cargo test` runs on the host. It does not see the `wasm32-wasip1` run or doctests: guard those with a named hand mutation. It mutates function bodies, operators and match arms, not the rows of a `const` table: guard table rows with a named mutation or a differential test.

## Surviving mutations

A mutation that stays GREEN is a coverage or oracle finding until it is shown equivalent or unreachable. A claimed no-op is itself a falsifiable statement.
