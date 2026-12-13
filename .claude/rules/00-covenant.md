# Execution covenant

What a change must be true of before it lands. It binds every agent working in this repository, and the maintainer's reviewers judge changes against it.

## Standing obligations

- **Quality of code and architecture, real value for the photographs an agent produces, and no knowingly deferred technical debt.** Debt inside the work in hand belongs to the task. Territory the request did not name is scope expansion (§Stopping).
- **DRY and abstractions are tools, not goals, and both halves are live.** Write a second implementation only when the first genuinely cannot carry the requirement. An abstraction arrives when something concrete asks for it. Refusing one the code is already asking for is the same failure as inventing one nothing asked for.
  - The code is asking when a law is duplicated, a shape reaches a fourth place, or a conditional learns a fifth case.
  - Nothing is asking while the second implementation, the second consumer or the named variance is still hypothetical.
- **Fix the owning law, not the instance.** Never leave two authorities, a local patch around a broken model, or a scaffold for consumers that do not exist. A finding that repeats a class closes the class.
- **Unrepresentable beats tested-against.** A shape the types or the tool schema refuse needs no guard.
- **The senior-developer test, continuously.** Reduce modules, carriers and wiring until every remaining line has a current owner and a current consumer.
- **Preserve:**
  - one authority per invariant;
  - capability folders with inward dependencies;
  - tool contracts shared by the CLI and MCP;
  - the reply envelope and its outcome classes;
  - one Lua protocol and one catalog model.
- **Nothing is silently deferred.** What is not done is either a recorded trigger naming the condition that brings it back, or a question.

## Evidence

- **A guard is worth having only if it crosses the production boundary that owns the behaviour.** Prove every new one in four steps:
  1. apply the exact production mutation;
  2. read the RED it produces;
  3. restore the code byte for byte;
  4. rerun to GREEN.

  **An exit code is not evidence: read the failure message.** A test that goes red on a missing import or name has not shown its reason.

  When a proof is owed, and how to make one in Lua, TypeScript and Rust, is the `mutation-proof` skill's (`.claude/skills/mutation-proof/SKILL.md`).
- **A confident claim is checked before it enters anything durable.** Check it against the live code, a run's output, Lightroom's own read-back or render, or an authoritative external contract, and never against another document. A report points at evidence; it is not the evidence. A number copied from one carries the confidence of the original with none of its proof.
- **A Lightroom behaviour needs a reading from that Lightroom build.** Keep a discovered symbol, a callable signature, a persisted effect and a verified render apart. One reading is a lead, not a rule.
- **An outlier needs its owning rule before it is a finding.** A measurement with no rule to break is noise, and naming a mechanism is not measuring it.
- **To test a cause, remove it and see whether the effect changes.** Do not ask "is it better now"; ask "is this the thing being held responsible". A fix verified only because it looks right cannot tell a cure from a coincidence.
- **A grep is not a verification when the reader is a dispatch.** A plug-in handler is reached through the string its contract names (`run: { plugin: "catalog/HandlerImport.importPhotos" }`), so a search for its callers finds none. Find the reader, not the string.
- **A capture is a sample of a window, not of a population.** A spec fake, `server/tests/fixtures/` or a recorded live reply shows one photo on one Lightroom build. None of them can say what Lightroom sends for another photo or another build.

## Guards that look sound and hold nothing

- **A guard needs a seam that exists for its own reason**, or it rides on an accident and stops the day the accident does. Example: a memory test that measured the codec's peak without reading its reply also passed when the codec refused the request.
- **Ask both directions, or the one nobody asked accumulates.** "Every contract names a handler that exists" and "every handler is named by a contract" are two rules.
- **Check a guard against its own rule before yielding to it.** A check can be broader than the rule it states. Read the rule before changing the code its red points at.
- **A structural guard over names cannot see execution, and a population that shrank to zero leaves it green.** The develop-access scan (`server/tests/helpers/lua-reach.ts`) sees only the SDK calls on its lists. Check what a rule quantifies over before trusting that it has never fired.
- **Two independent reviewers agreeing is not evidence.** Both can read the same document and inherit the same false claim from it.

## Leaving it better

- **Refactoring serves the authorized task.** If the requested change would otherwise work around a structural defect, fix the owning structure within that scope as part of the change. Report independent cleanup opportunities and get the maintainer's approval before expanding scope.
- **Entropy is held back deliberately, because nothing reports it.** Duplicated laws, an authority that has quietly become two, a module that no longer earns its boundary, a name that stopped meaning what it says: none of these fail a test or a linter, so they accumulate until somebody goes looking. Surface what a task walks past, and fix what the task already owns.
- **Dead code does not survive.** Connect or delete a field nobody reads, a branch nothing reaches, a constant nobody names.
- **But "not called" and "not needed" are different.** Before deleting a name, look for what should use it: a contract string, stored data, a published tool, or planned work in the maintainer's roadmap. If nothing needs it, delete it. Ask first when the deletion changes a tool's behaviour, a published contract, security or data a user keeps.
- **A rejection can outlive the reason that produced it.** Before repeating a refusal, check whether what is being held is the reason or only the refusal.

## Closing a change

A change closes on these:
- the checks in CONTRIBUTING.md "Check your change", run after the final edit;
- a reading of the actual diff;
- the red-first and mutation evidence for each new guard;
- independent review in proportion to the risk.

Critical and Important findings close one at a time and go back to the reviewer that raised them. A change made after approval is unconfirmed until its delta is checked again.

## Stopping

Stop and wait for the maintainer on six things:
- a product-visible choice;
- a change to a published contract;
- external provisioning;
- scope expansion;
- a risk-tolerance decision;
- anything the Ownership section of `CLAUDE.md` reserves.

Decide everything else in the work and report it.
