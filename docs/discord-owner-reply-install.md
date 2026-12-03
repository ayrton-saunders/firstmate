# Discord owner-reply install and test

This sheet is for the existing private Discord domain on the parent Mac and Harbour, not the shared Relay or a new bot installation.
Every numbered installation step below needs owner action or explicit owner approval for the existing trusted parent to act.
The local development run must not execute those installation steps: no live journal, service, credential, launchd job or running parent may be changed by that run.
The installed private release owns privileged installation, journal recovery and credential procedures; its reviewed deployment handoff must accompany this sheet.
Never substitute an old frozen helper with hardcoded historical pins or epochs.

## 1. Owner action: approve and freeze the domain

Confirm the exact bot, controlling owner, channel, mapped project, existing second mate and canonical parent home.
Do not infer another domain's authority from matching source revisions.
The [hook's configuration contract](../bin/fm-discord-hook.py) owns the source status fields.
Install the complete approved source, including the parent commands and the lifecycle hook and owners.
Keep the already approved private package and architecture-matching CPython 3.14 runtime unless a separate immutable-release upgrade is explicitly approved.
No new token, key, user, mapping, ACL, project charter or launchd job is needed for these parent commands.
Any such change needs a separate owner decision, not an installation repair.

On the parent Mac, set these to reviewed canonical absolute paths, without printing configuration contents or credentials:

```sh
SOURCE=/absolute/installed/firstmate-source
PARENT_HOME=/absolute/existing/parent-home
REVIEW=/absolute/private/owner-review-directory
PY_PARENT=/absolute/approved/private-runtime/venv/bin/python
ADMIN=/absolute/approved/private-release/bin/personal-discord-admin
```

Read the command interfaces without opening journals:

```sh
python3 -I "$SOURCE/bin/fm-discord-dispatch.py" --help
python3 -I "$SOURCE/bin/fm-discord-reply.py" --help
```

## Trusted local domain binding

The [hook configuration contract](../bin/fm-discord-hook.py) owns trusted local `FM_DISCORD_DOMAIN` selection, global compatibility, runner-compatible paths, captured-note outcome binding and cross-domain routing refusals.
Never derive that binding or `FM_HOME` from Discord input, and never replace the existing global configuration to enroll another domain.
Fresh enrollment and runner environment propagation belong to the separate firstmate-discord installation work, not these commands.

Each enabled domain needs separately reviewed bot/endpoint credential principals and reviewed model context for its distinct mapped mate.
Verify the approved mapping under the [hook's configuration contract](../bin/fm-discord-hook.py): for example, `{"target":"galagoa","project":"galagoa"}` if `galagoa` is both the registered mate ID and the captured project key.
The owner may be local or [remote](remote-secondmates.md#provision-a-route), but its endpoint must match the parent registry.
The configured `projects` path identifies a project to the parent guard; it is not a launch directory for Discord requests.
The owning mate handles the work and any worker launches in its own home and reports back through the parent correlation.
If a captured domain note cannot reach its own journal, the existing durable-reply reconciliation warning preserves the reply without resending it.
The local parent publishes only into the selected domain's egress; the separately enrolled transport must consume only that egress using its own bot principal.
Dispatch forwards the exact reviewed request; it does not select or sanitize the trusted parent's model context.
Lifecycle correlations retain the existing home-local store with distinct mate ownership rather than gaining OS isolation from domain-local journal paths.
The separate firstmate-discord fresh-enrollment work must provision and qualify per-bot credential principals (separate tokens and OS accounts) and OS/model isolation before any client exposure.
Never feed another domain's conversation, reports or memory into a mate's reviewed context; these command fixtures do not prove deployment isolation or live bot delivery.

## 2. Owner action: pause and preserve

Pause only this domain's Discord parent CLI/hook invocations, not the parent reasoning session or unrelated work.
Use the private release's reviewed procedure to fence intake and delivery and quiesce endpoint writers before the cutover.
Preserve custody, pending sends, unknown delivery attempts, owed finals and coherent owner-created backups.
Do not delete SQLite sidecars, recreate journals, relaunch accepted work or fabricate a restore epoch.

On Harbour, stop only the existing transport job, in the owner Terminal:

```sh
LABEL=uk.personal.firstmate.discord.transport
PLIST="/Library/LaunchDaemons/$LABEL.plist"
/usr/bin/sudo -k /bin/launchctl bootout "system/$LABEL"
```

Confirm the label and plist against the existing approved installation before running this command.
Stop on failure or an unexpectedly absent job; do not substitute another service label or kill unrelated processes.
The endpoint remains governed by its separately reviewed pause and resume procedure; stopping transport alone does not prove all journal writers are quiescent.

## 3. Owner action: preserve the domain protections

Keep the domain's canonical home binding, mapping revision and its digest, restore epoch and mention-only admission unchanged.
The hook enforces the configuration schema and home match; the private release owns mapping revision/digest, epoch and mention admission enforcement.
Do not change that release, its transport manifest or its journals through this repository's development work.
Keep the journal paths and interpreter requirements unchanged unless separately approved.
The [hook's configuration contract](../bin/fm-discord-hook.py) owns the enrolled package root rule and treatment of legacy release hashes.
No paired Firstmate commit/digest replacement or source-pin verifier is required.
If installation fails, leave the domain paused with backups intact and follow the private owner handoff.

## 4. Owner action: reconcile, then explicitly unfence

Using the private release's reviewed recovery procedure under the actual owning principals, reconcile Harbour's remembered `remote-epoch/parent` identity and epoch against the authoritative parent.
Read the actual current parent restore epoch; never copy an epoch from this sheet, reset it to remove a warning or overwrite unknown delivery history.
Review all outstanding obligations and unknown sends before explicitly clearing intake and delivery fences on the relevant parent and transport journals.
Do not blindly clear other role journals or enable another domain.
Have each owner create coherent standalone offline backups through the reviewed journal backup procedure after reconciliation and unfencing.
A raw SQLite main-file copy is not a coherent backup when sidecars contain committed state.
Use the private release's reviewed diagnostics to establish epoch agreement and cleared intake/delivery fences.
Stop on any remaining fence or observation mismatch instead of weakening a check.

## 5. Owner action: resume the endpoint and restart only transport

Resume the existing endpoint and parent Discord invocations through the private release's approved sequence, preserving the existing identity and mappings.
On Harbour, use the same reviewed label and plist from step 2:

```sh
/usr/bin/plutil -lint "$PLIST"
/usr/bin/sudo -k /bin/launchctl enable "system/$LABEL"
/usr/bin/sudo -k /bin/launchctl bootstrap system "$PLIST"
/usr/bin/sudo -k /bin/launchctl kickstart "system/$LABEL"
```

Run each line separately and stop on the first failure.
This reloads the installed manifest in the existing transport service; do not install another plist or restart SSH, the parent session or another service.
Confirm the existing service account, reviewed executable and successful startup through owner-reviewed nonsecret diagnostics.
A running process is not proof of Discord authentication or reply delivery.
Do not retry startup blindly after an identity, restore or fence warning.

## 6. Owner action: prove one message and one final reply

1. From the configured controlling owner's Discord account, send one fresh mention to this domain's bot in the approved mapped channel, asking a harmless read-only question.
2. Let the existing trusted parent capture the request through its normal `parent-cycle` and inbox flow; use the actual captured request identifier, never a fabricated record.
3. Have the parent inspect the captured request, confirm its scope and choose the configured second mate for that same project.
4. Have the parent run the dispatch command once with that identifier, route and exact approved question, then confirm the owning mate received it without a worker launch in the parent home.
5. Wait for the actual authoritative correlated return, then have the parent review it and explicitly approve one short plain-English answer.
6. Have the parent run the reply command with the same identifier and route and only that approved answer.
7. Confirm exactly one final reply in the original Discord thread, authored by this bot, with exactly the approved words, and the transport's corresponding delivered read-back acknowledgement.

On the parent Mac, replace the example domain and quoted inputs with the trusted binding and reviewed values:

```sh
FM_DISCORD_DOMAIN=galagoa-new FM_HOME="$PARENT_HOME" python3 -I "$SOURCE/bin/fm-discord-dispatch.py" 'captured-request-id' 'mapped-secondmate' 'The exact approved read-only question'
FM_DISCORD_DOMAIN=galagoa-new FM_HOME="$PARENT_HOME" python3 -I "$SOURCE/bin/fm-discord-reply.py" 'captured-request-id' 'mapped-secondmate' 'The approved one-line answer.'
```

Do not paste the two lines together: the real return and explicit approval must occur between them.
Use the trusted domain shown by `fm-inbox list` in both commands.
For legacy global notes, omit the assignment and ensure `FM_DISCORD_DOMAIN` is unset.
Both commands are silent on success and select the configured pinned runtime themselves.
No lane, work binding, generation, correlation, scope digest or permit is supplied by a human.
The reply must be one nonempty line of at most 400 UTF-8 bytes, without internal identifiers, status labels, private material or progress chatter.
Local publication alone is not Discord delivery; preserve an ambiguous post for reviewed recovery rather than resending it.
If dispatch refuses, do not substitute another mate, launch in the parent home, or retry blindly.
See the [dispatch command's help](../bin/fm-discord-dispatch.py) to distinguish a no-work answer published to the domain's egress from a failure that stays private.
An identical approved reply can repair the same final event; changed words cannot overwrite its existing approval.
Expired intake readiness blocks dispatch, but does not erase an already-owed final.
For separately approved coding, use `--coding` on the dispatch command and let the mate manage its own workers; the reply path is the same.
Visual input preparation, continuation and public follow-up authority are outside this dispatch path.

## Optional contextual acknowledgement (inactive by default)

`bin/fm-discord-acknowledge.py --help` owns the opt-in configuration, cheap reasoning command contract and invocation syntax.
Do not enable its separate `config/discord-acknowledgement.json` switch until both Discord hosts run the release containing [the acknowledgement transport API](https://github.com/ayrton-saunders/firstmate-discord/pull/27).
Installing the parent adapter neither activates the switch nor upgrades either host.

After the dispatch's delivery is confirmed (`fm-send` succeeded), the trusted parent judges whether the real answer is well over about 30 seconds away, based on the actual request and remaining work, not elapsed time alone.
The [command help](../bin/fm-discord-acknowledge.py) owns the authoritative delivery-evidence check before wording.
For imminent answers, skip the optional line entirely.
Only for a clearly slow answer, invoke the adapter once with `well-over-30s` and one line of verified, public-safe facts about what is actually being checked.
Select the command's cheap reasoning model explicitly in the local configuration when enabling the feature; the adapter is model/runtime-neutral and never chooses a more expensive fallback.
Follow the [command help's isolation contract](../bin/fm-discord-acknowledge.py) for the wrapper, sanitized environment and process-group timeout.
For a reviewed Claude CLI installation, this is the wrapper shape (replace the executable path with the approved local one; do not run this example during fixture validation):

```sh
#!/bin/sh
exec /absolute/path/to/claude --print --model claude-haiku-4-5 --effort low \
  --setting-sources '' --tools '' --strict-mcp-config --no-session-persistence \
  --disable-slash-commands --system-prompt 'Follow the acknowledgement instruction in the JSON input; output only its sentence.'
```

The API-capability check runs before wording and reports one plain diagnostic if the enrolled parent release is too old; keep the switch off rather than retrying.
A useful sentence names the concrete subject being checked, without invented progress, promises or time estimates.
Use one sentence of plain customer words, not repository/commit/pull-request terminology, internal identifiers, status labels, bracketed text, fractions, hexadecimal strings, private paths, links or mentions.
These constraints guide context and model wording; the transport remains the authoritative public-caption validator.
The live approval API validates public-caption safety without approval side effects on refusal; offline `validate-reply` does not support acknowledgement copy.

A closed window (`published:false`) or a changed revision/generation (`Conflict`) means no line, carry on with the real answer, without retry, alert or a new decision.
The transport owns the one-line-per-request guarantee; the adapter adds no suppression machinery.
A rare acknowledgement followed seconds later by the final is accepted.
Publication is not delivery proof.
The installed release's [contextual acknowledgement contract](https://github.com/ayrton-saunders/firstmate-discord/blob/main/deploy/PARENT-CONNECTION.md#contextual-acknowledgement) owns typing, delivery ordering and unresolved-post recovery.

## Optional Discord health watch (inactive by default)

Activation is a separate owner decision, not part of installing or testing the parent commands.
Before enabling it, confirm the selected domain, installed parent health executable and manifest, and the existing allowed read-only operations route for transport with the deployment owner.
Check the fixed transport adapter against the [health helper's `--help` contract](../bin/fm-discord-health.py), including noninteractive authentication.
If that contract cannot be confirmed, leave the watch off; do not substitute a general shell route, add privileges or change credentials.

On the owning Firstmate home only, install the reviewed binding atomically in its resolved config directory, following the helper's binding schema.
Do not copy the binding to other homes or reuse the dispatch or acknowledgement switches.
An invalid or wrong-home binding produces a configuration check instead of running either probe.
Health reads happen only while that home's Firstmate watcher is running; an idle fleet whose watcher is parked or stopped is not monitored.
The running watch samples parent and transport on a best-effort one-minute cadence, with a separate time limit for each read and startup safety wakes taking precedence over the first tick.
Rearming preserves the next due time without replaying missed samples.
A healthy read requires both a successful exit and a structured verdict matching the role.
Notices distinguish an explicit refusal from an unreadable answer without including raw probe output.
For each role in the active binding, two consecutive failed reads open an outage and two consecutive healthy reads close it.

Sampling continues if the durable check queue cannot accept a notice, with one pending slot per role.
If no queue append was attempted, an outage and its recovery cancel out, and a recovery followed by renewed failure leaves the original outage open without a second notice.
A new transition can supersede a notice whose append was attempted but did not reach the queue, so a recovery can appear without a preceding outage notice.
Repeated queue-lock contention can leave no notice queued even while a role is still down: if an outage never reached the queue and renewed failures cancel its unattempted recovery, the watcher has no pending notice to send when the lock clears.
Do not treat silence as a healthy verdict; check the role manually or wait for the next confirmed health transition.
Notices for the two roles are queued separately, so a wake can surface just one of them if only one append succeeds.
An interruption around append can duplicate a notice; use the stable episode and transition key to recognize replays.
A watcher stop during a state write may drop that minute's reading.
A read failure is not evidence that the bot crashed, and a healthy answer is not proof of message delivery.
Relay actionable outages and recoveries through the existing non-Discord supervision channel, not through the bot under watch.

To roll back, remove the binding or atomically replace it with the disabled form while leaving both Discord services unchanged.
Once the watch sees the disable, it resets the incident baseline without a recovery notice; previously queued notices still go through normal handling.
For a clean reset, leave the binding disabled until the running watcher has had a cycle to observe it before separately re-enabling it.

The [offline health-watch fixture](../tests/fm-discord-health.test.sh) exercises the helper and watcher without contacting either Discord service.

## Local qualification and the excluded test

These are development checks, not owner authorization to run the installation steps.
Use disposable homes and short temporary paths, with live model guards disabled; inspect optional real-backend tests before running them on an operational machine.
Preserve the intended development Bash and the suite's Python, Node and npm prerequisites when restricting `PATH` to exclude operational tools.
The enabled Discord command and hook fixtures require `python3.14` by that name on `PATH`; an uppercase `SKIP:` line can accompany a zero exit and is not proof that those fixtures ran.
Check the individual output as well as the runner summary and require the enabled dispatch and reply cases to execute, accounting for any capability skip.
The scoped executable tests are:

```sh
FM_LIVE=0 bash bin/fm-test-run.sh --jobs 1 tests/fm-discord-dispatch.test.sh tests/fm-discord-reply.test.sh tests/fm-discord-hook.test.sh
```

The dispatch suite covers exact payloads and mapped-owner bindings at the send interface, unavailable-owner replies to the captured origin, and authority, isolation and receipt checks.
The reply suite covers authoritative returns, generation/scope/route mismatches, non-active lanes, fences, escaping package root refusal, incomplete publication and duplicate-safe approval.
It also exercises the optional acknowledgement command with a fake cheap wording command and integration: slow versus imminent answers, inactive configuration, complete original origin/current bindings, silent closed-window and Conflict outcomes, and unsafe or oversized wording refusal.
The hook suite covers source status fields present, stale or absent, optional legacy hashes, enrolled release switching, invalid package root refusal, retained home/schema protections, and domain-only lifecycle activation, including permit consumption/confirmation and missing/disabled binding checks.
The dispatch and reply suites also exercise simultaneous domain bindings, unchanged global routing, same-project foreign origins in both directions, separate mate returns and egress, and missing or invalid local bindings through the executable commands and hook.
Successful fixture verification is not a claim that the live installation is aligned or unfenced.

Exclude exactly `tests/fm-supervision-host.test.sh` from the broad suite for this environment.
This environment's existing live fleet lock and watcher make that supervision test unsafe to run locally; keep baseline evidence in the private qualification report.
Do not rerun, modify or try to repair that test or stop the live fleet.
This exclusion does not waive another failing script or imply that unrun tests passed.

To select every other shell test through the existing runner, in a disposable validation environment:

```bash
scripts=()
while IFS= read -r script; do
  [ "$script" = tests/fm-supervision-host.test.sh ] || scripts+=("$script")
done < <(bash bin/fm-test-run.sh --list --all)
FM_LIVE=0 bash bin/fm-test-run.sh --jobs 1 --per-script-timeout-secs 1500 --json "$REVIEW/suite.json" "${scripts[@]}"
```

Keep the exact `FM_TEST_SUMMARY` line, individual failures and capability-skip reasons with the private qualification evidence.
A timeout on another script is a bounded incomplete result, not an automatic new exclusion.
Do not declare broad qualification complete until every other completable script passes and all skips are accounted for.
The scoped checks can pass independently of that still-required broad qualification and the separately owner-run live round trip.
