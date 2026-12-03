---
name: updatefirstmate
description: >-
  Update Firstmate when the captain invokes /updatefirstmate or asks to update Firstmate.
  On the personal fork, prepare and land checked canonical integrations separately from verified origin consumption; preserve independent secondmate origins and ask for a human-owned primary handover only when needed.
user-invocable: true
metadata:
  internal: true
---

# updatefirstmate

Keep preparation, checked publication, consumption and loaded activation distinct.
`bin/fm-update.sh --help` and its header own exact interfaces and task-record mechanics.
No-argument callers consume origin or the optional [self-update source](../../../docs/configuration.md#self-update-source-configself-update-source); they never integrate or publish upstream changes.
Explicit pinned origin consumption remains independent of that optional source.
Consumption needs no contributor role, but any integration publication loads `firstmate-self-repo` and uses normal task consent and delivery ownership.

## 1. Choose the bounded target

On personal fork `github.com/ayrton-saunders/firstmate`, read the advertised default branches and exact fork O and original-upstream U (`github.com/kunchenguid/firstmate`).
Confirm configured identities rather than trusting remote names.
Canonical is read/fetch only; publication, push and evidence destinations must all be the personal fork.
The selected setup uses canonical's read remote named `canonical`, with fork `origin` unchanged and no higher-precedence publication remote selecting the parent.
If role resolution or the actual publication destination disagrees, stop with the concrete mismatch; do not reinitialize, change shared routing/settings, broaden consent or migrate origins.
Other installations retain their existing origin-only operation unless their operator separately authorized integration.

If O contains U, skip integration and consume the freshly verified intended fork revision.
If it does not, dispatch an isolated upstream integration task at exact O and U under the accepted intent, with direct-PR delivery, landing pre-authorised on full green for this integration only and fork-only consent.
This standing authority covers genuine canonical-to-personal-fork uptake and necessary in-scope conflict/interoperability repairs only; personal features, including changes to this updater, retain normal no-mistakes validation and explicit merge approval.
Use that already-dispatched copy; the updater never allocates a copy or manages pool slots.
A new upstream target after this bounded attempt is a later update, not a reason for an endless catch-up loop.

## 2. Prepare and test the merge

In the dispatched copy, confirm the two repository identities and exact heads before running `--prepare-upstream` with a new private record directory.
It fetches read-only and stages a true merge of U into O without committing; preserve its conflicted-path list and the index on a conflict or interruption.
Inspect the deliberate fork delta from `merge-base(O,U)` to O and resolve conflicts to preserve fork behaviour, taking upstream's version where it is equivalent.
Escalate real choices between behaviours and anything destructive or security-sensitive; an ordinary conflict or in-scope compatibility repair needs no approval.
Run lint on changed files and the tests covering the conflicted files in the foreground, then commit the two-parent merge.
If `.github/workflows/ci.yml` conflicts, verify the resolved workflow still schedules the fork's tests and produces every required context under the same name.
Otherwise let the hosted `Test coverage guard` and required checks enforce those guarantees.

## 3. Publish and watch

Recheck fork-only destinations, push the integration branch and open a fork-only PR listing each conflict and why it was resolved that way.
Let the public fork run the full hosted suite, including Mac checks; hosted Herdr tests do not require a Herdr-lab brief.
Watch hosted runs for the published head in the foreground (for example `gh-axi run watch <run-id>`) with a bounded timeout.
Give any declared wait an `until <YYYY-MM-DDTHH:MMZ>` deadline; when a watch times out, read the current result and reattach if still pending.

On a red run, immediately rerun its failed jobs once and read their logs while the rerun is in flight.
Record each job that passes on rerun in the PR text with a link.
Investigate repeat failures and push ordinary single-parent integration repairs to the same branch, recording the repairs in the same PR and watching the fresh checks at the new head.
Keep the published history intact: no rebase, squash or force-push.
If the compliance check refuses the integration, report the concrete blocker without fabricating attestation or changing exemptions or rules.

## 4. Land and verify ancestry

When every required check is green at the current head H, confirm the check producers and read the diff from the integration merge to H.
Proceed under the dispatch's merge authority only if that diff contains solely in-scope integration repairs; stop for anything else, or for a red or missing check that cannot be resolved in scope.
If the base has moved, revalidate the new merge result before landing; head matching does not freeze a non-strict base.
Only the supervising firstmate lands, with `bin/fm-pr-merge.sh <task> <pr-url> --expected-head <H> -- --merge` to preserve ancestry and pin the inspected head.
Confirm the actual landed commit M from the forge and check that U is an ancestor of freshly fetched fork main (`git merge-base --is-ancestor`).
If landing or ancestry cannot be confirmed, stop before consumption and preserve history.
Report M, resolved conflicts, repairs, intermittent job failures and which fork changes upstream now duplicates.
Keep ideas for reducing recurring conflicts as observations in the report, not proposals or extra integration work.

## 5. Consume only the verified origin

Run `--consume-origin M` in the intended primary source with the active explicit `FM_HOME` after all publication proof is complete.
Verify the physical source/home and clear stale task/root/path overrides or set their intended values explicitly; current directory alone does not override inherited paths.
For the contained case, pin the independently verified intended landed origin instead.
The primary must safely advance to that exact advertised origin commit; movement, dirty/wrong-branch/active-operation/shallow/divergent conditions refuse before any secondmate action.
Never silently substitute a newer origin revision; reconcile it first.
No-argument origin-only callers retain their older best-effort skip behavior and are not a substitute for this pinned path.
After confirmed consumption, reread the current `AGENTS.md` and its `CLAUDE.md` import pointer before further decisions unless the updater explicitly reports `reread-firstmate: no` with a recognized primary verdict.
A missing result or unknown changes require the reread, which does not reload skills or extensions.
If consumption was interrupted after the checkout advanced, a same-pin retry requests a reread, but a newer-pin retry classifies only the range from the current checkout to the new pin.
After an interrupted advance, reread the current `AGENTS.md` and `CLAUDE.md` regardless of the retry verdict, and verify primary activation separately in step 6.

Read actual per-home results and only the emitted action sets.
Linked and standalone local homes retain their own origin semantics; remote routes update their configured code root from its own origin, then sync the persistent home.
Parent-targeted startup convergence is different from origin consumption and does not migrate an origin.
Dirty, unique-divergent, unsafe and unreachable homes stay preserved; retain their durable reconciliation records.
No successful primary update implies every home reached the same revision.
Enumerate each remote home, not unique SSH hosts: a shared code root does not replace per-home update and restart verification.
Keep each route's recorded session binding through the pass; the [remote identity and upgrade rules](../../../docs/remote-secondmates.md#refused-and-unsupported-launches) refuse contradictory records and preserve unknown completion.

For the entire emitted restart list, use `fm-secondmate-restart.sh` with the active `FM_HOME`; skip an empty list.
Its existing persistence replies, ownership checks and current-incarnation reconciliation remain authoritative, including concurrent automatic relaunch and interrupted operations.
Timeout never authorizes killing a mate; reconcile the current incarnation before retrying an old list.
Already-current live mates can still need restart because a file diff cannot prove loaded wiring.
Read actual `restarted`, `nudged` and `unreached` results; only the first proves replacement.
Use `fm-send.sh` only for emitted nudge targets; a reread is not a reload.
Do not restart skipped homes or reconstruct an unreachable remote locally.

## 6. Finish activation truthfully

For both origin paths, use only `$FM_HOME/state/update-handover` to look up, persist and complete the primary handover.
The updater does not check changes to always-loaded skill descriptions as a separate launch input. If the update adds, changes, or removes a description in the trigger index, treat that as a launch-resource change even when the updater reports `primary-restart: no`.
After confirmed consumption and any required reread, report the update live without a restart only when the updater reports `primary-restart: no`, no handover is outstanding, and no trigger-index change is known.
If recovering from an interrupted advance, also require independent proof that the running primary has the intended launch resources loaded; the retry verdict and checkout revision alone do not prove it.
A pending handover stays open across later advances or same-SHA retries until fresh activation is verified.
If launch resources changed or activation remains unproved (including a missing or unrecognized result after confirmed consumption), ask for a fresh process unless the recorded handover has already been carried out and verified for the intended revision.

Before asking, persist open work and atomically write or update the handover with first line `primary-restart: pending`, intended source/head/home, the restart reason and remaining per-home actions.
Preserve any existing outstanding reason and reconcile its identity before updating the intended head.
The human quits the old primary normally, proves it exited, then launches a fresh ordinary process from the intended source with the same explicit home and no stale source/task overrides.
Do not self-restart the primary or launch a concurrent replacement.

After that fresh launch, verify the saved source/head/home, new process ownership, intended loaded resource paths and source/turnend/watch hashes before marking the same record `primary-restart: complete` on its first line.
Retain the remaining per-home actions in that record until reconciled.
A branch marker is PID evidence only; child capability probes or arbitrary marker writes cannot establish primary activation.
Keep the original home and its current private work/journals rather than rolling back operational records.

Report published revision, source-on-disk result, loaded activation and per-home skips/unknowns separately.
A PR alone means review/checks/publication remain pending, not that the fleet updated.
Repeated/interrupted operations resume from exact recorded identities and actual outcomes, never duplicate an unproved merge/restart or erase partial success to look atomic.
