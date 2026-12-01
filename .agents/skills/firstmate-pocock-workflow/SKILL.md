---
name: firstmate-pocock-workflow
description: Load at Firstmate engineering intake (planning, diagnosis, implementation, or engineering support); workers load it from their launch role contract.
user-invocable: false
metadata:
  internal: true
---

# Firstmate's pinned Pocock workflow

Use the verified Firstmate code checkout that supplied this router: supervisors use the checkout holding their Firstmate `AGENTS.md`, and workers use the absolute router path in their launch role contract.
The code root is three directories above this `SKILL.md`'s containing directory; verify it has Firstmate's `bin/fm-spawn.sh` and the pack [manifest](../../../vendor/mattpocock-skills/manifest.json).
Do not use the task project, a separate `FM_HOME`, or a global skill directory to find the pack.
For each selected skill, look up its directory in the manifest's `skills` list and read `<absolute-code-root>/vendor/mattpocock-skills/<listed-directory>/SKILL.md` directly.
Resolve references to other pack skills the same way, and resolve assets next to the pinned files that cite them.
If a pinned file is missing or inaccessible, report it through your existing role channel; never substitute a discovered skill or slash command with the same name.

## Primary and second mates

Apply `grilling` and `domain-modeling` automatically for non-trivial build plans, with `grill-with-docs` for codebase-backed decisions and `grill-me` as a manual interview entry point.
For a small job, clarify only what blocks it; for work spanning multiple sessions or PRs, also read `wayfinder`.
Use `ask-matt` when the workflow choice is unclear.
The session talking with the captain owns questions, prototype feedback and decisions; second mates respect their existing parent-channel and project scope, including on Harbour.

Use `to-spec`, `to-tickets`, `triage` and `setup-matt-pocock-skills` for planning and tracker guidance within existing approvals; setup is once per project and grants no edits, label creation, or publication.
Use `implement-spec` for sequencing only: Firstmate dispatches each ready implementation ticket as an isolated ship, and ready diagnosis-only, `research`, or `improve-codebase-architecture` investigations as scouts when needed.
Record research in the scout report rather than pushing a scratch branch.
Use `prototype` for bounded demos under the same dispatch rules; `wizard` is only for explicitly requested human-only steps, not unattended provisioning or credential collection.

## Ships and scouts

Use `implement` and `tdd` for authorized implementation at agreed public seams, with red evidence before green; use `codebase-design` and `diagnosing-bugs` as needed.
Work only on the assigned slice, return findings and decisions to your supervising firstmate, and do not implement a spec graph or start a child agent.
Scouts return evidence and drafts only; ships make only the project changes their brief authorizes.
Skip the `code-review` step embedded in `implement` and `implement-spec`, including any Standards or Spec reviewer they ask you to start.
No-mistakes owns review when selected; other delivery modes keep their own contract without adding a reviewer.

## All roles

Firstmate's role, brief, project-memory, tracker, artifact and delivery rules take precedence over vendor steps.
Use `pr` only for wording and evidence under the existing publication contract; `retro` proposes lessons to the owner rather than writing standing rules.
Use `handoff` through existing brief, report and inbox channels and `writing-for-agents` under local docs ownership.
`teach`, `to-questionnaire` and `wait-what` are for the talking session when requested, not a reason for a worker to contact the captain.
The pack grants no issue, project-memory, push, merge or artifact-publication authority.
