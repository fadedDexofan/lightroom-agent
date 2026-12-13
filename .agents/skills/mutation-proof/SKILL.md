---
name: mutation-proof
description: Use when the covenant's "every new guard is proved by an exact production mutation" has to be discharged, when a review asks whether a test can fail, or when a mutation surprisingly survives. Covers when a proof is owed and when it is not, hand mutations in Lua, TypeScript and Rust with a byte-identical restore, and scoped cargo-mutants sweeps of the Rust crates.
---

# Mutation proof

1. Read `../../../.claude/skills/mutation-proof/SKILL.md` completely: it is the one source of this procedure for every agent.
2. Read `.claude/rules/00-covenant.md` §Evidence, which states what the proof owes.
3. Do not compress the sequence: a mutation reported without its restore proof is not evidence.
