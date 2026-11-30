#!/usr/bin/env python3
"""Route a captured Discord request to its owning second mate and send exact words.

Usage: FM_HOME=/absolute/parent-home python3 -I bin/fm-discord-dispatch.py [--coding] REQUEST ROUTE 'Approved request'

Trusted local domain binding follows fm-discord-hook.py --help, never message input.
Only the trusted parent invokes this after reviewing the captured request and
its exact scope. The default is read-only; use --coding only for separately
approved coding work that the mate will manage in its own home. This does not
approve coding, continuation, maintenance or public follow-up by itself.
Dispatch attempts a fixed no-work final for the captured origin only if the
validated parent registry has no entry for the owner or the Discord hook
refuses the local generation or remote parent binding before consuming the
permit. In the hook-refusal case it retires the undelivered correlation before
publication. Even successful no-work publication returns nonzero; publication to
local egress is not Discord delivery. Unverifiable registration or identity and
all other send failures stay private for reconciliation.
The private release owns lane admission, readiness and scope checks. The real
pending-reply owner creates the correlation; the command derives the remaining
binding and mints a one-use, payload-bound permit before invoking fm-send once.
No availability probe, readiness renewal or launch is done here.
Successful dispatch is silent and requires the owning send's confirmed receipt.
Every repeat refuses: after any error reconcile the existing intent, permit and
correlation privately, never rerun blindly or mint replacement authority.
Leading parser/option prefixes, control markers and oversized words are refused
rather than reinterpreted. Payload bytes, including trailing newlines, are kept.
The configured private release and CPython 3.14 runtime must pass the existing
parent guard before journal access. No new source pin scheme is introduced.
Installation and retained domain protections: docs/discord-owner-reply-install.md
"""
import importlib
import json
import os
from pathlib import Path
import re
import runpy
import secrets
import sqlite3
import subprocess
import sys


HOOK = runpy.run_path(str(Path(__file__).resolve().with_name('fm-discord-hook.py')))


class Refusal(ValueError):
    """Public-safe local diagnostic, never private exception text."""


def require(condition, message):
    if not condition:
        raise Refusal(message)


def configuration(home):
    path = HOOK['configuration_path'](home)
    require(path.is_file() and not path.is_symlink() and path.stat().st_size <= 65536,
            'enabled regular parent configuration required')
    config = json.loads(path.read_text(), object_pairs_hook=HOOK['unique'])
    require(isinstance(config, dict) and config.get('enabled') is True,
            'enabled parent configuration required')
    if 'FM_DISCORD_DOMAIN' in os.environ:
        config = HOOK['load'](home, routing_only=True)
    interpreter = Path(config['python_executable'])
    require(interpreter.is_absolute() and interpreter.is_file(), 'pinned parent interpreter required')
    if Path(sys.executable).resolve() != interpreter.resolve():
        os.execv(str(interpreter), [str(interpreter), '-I', str(Path(__file__).resolve()), *sys.argv[1:]])
    config = HOOK['load'](home)
    require(config is not None and 'mapping' in config, 'pinned parent mapping required')
    return config


def owner_identity(source, home, environment, target):
    metadata = home / 'state' / (target + '.meta')
    # The registry owns placement; metadata alone can outlive a stopped mate.
    result = subprocess.run(['/bin/bash', '-c', '''
        . "$1/fm-secondmate-registry-lib.sh" || exit 1
        if ! secondmate_registry_validate_bindings "$FM_HOME/data/secondmates.md" secondmate_registry_path_key "$2"; then
            [ "$SECONDMATE_REGISTRY_ERROR" != "no registry binding for secondmate $2" ] || exit 2
            exit 1
        fi
        [ -f "$3" ] && [ ! -L "$3" ] || exit 1
        snapshot=$(mktemp "$TMPDIR/fm-discord-owner.XXXXXX") || exit 1
        trap 'rm -f -- "$snapshot"' EXIT
        head -c 65537 "$3" > "$snapshot" || exit 1
        [ "$(wc -c < "$snapshot")" -le 65536 ] || exit 1
        [ "$(secondmate_registry_meta_field "$snapshot" kind)" = secondmate ] || exit 1
        if [ "$SECONDMATE_REGISTRY_MATCH_REMOTE" = 1 ]; then
            secondmate_registry_parent_matches "$snapshot" "$2" "$SECONDMATE_REGISTRY_MATCH_HOST" \\
                "$SECONDMATE_REGISTRY_MATCH_ROOT" "$SECONDMATE_REGISTRY_MATCH_HOME" "$SECONDMATE_REGISTRY_MATCH_SESSION" || exit 1
            binding=$(secondmate_registry_parent_binding "$snapshot") || exit 1
            printf 'remote:%s' "$binding"
            exit 0
        fi
        ! grep -q '^remote_host=.' "$snapshot" || exit 1
        if ! metadata_home=$(secondmate_registry_meta_field "$snapshot" home); then
            ! grep -q '^home=' "$snapshot" || exit 1
            metadata_home=$(secondmate_registry_meta_field "$snapshot" worktree) || exit 1
        fi
        metadata_home=$(secondmate_registry_path_key "$metadata_home") || exit 1
        [ "$metadata_home" != "$FM_HOME" ] && [ "local:$metadata_home" = "$SECONDMATE_REGISTRY_MATCH_HOME_KEY" ] || exit 1
        generation=$(secondmate_registry_meta_field "$snapshot" spawn_gen) || generation=
        printf 'local:%s' "$generation"
    ''', '_', str(source / 'bin'), target, str(metadata)], env=environment, cwd=home,
                            capture_output=True, text=True, timeout=20)
    if result.returncode == 2:
        return None
    require(result.returncode == 0, 'owner registration or identity could not be verified; reconcile privately')
    placement, _, identity = result.stdout.partition(':')
    if placement == 'remote':
        return HOOK['remote_generation'](identity), {'FM_REMOTE_EXPECTED_PARENT_BINDING': identity}
    require(placement == 'local' and re.fullmatch('[A-Za-z0-9._-]{1,96}', identity),
            'registered owner generation could not be verified; reconcile privately')
    return identity, {'FM_SEND_EXPECTED_SPAWN_GEN': identity}


def publish_unavailable(config, parent, request, ident, revision, home, environment, *, binding=None):
    integration_type = importlib.import_module('personal_discord.integration').Integration
    digest = importlib.import_module('personal_discord.journal').digest
    require('ingress' in config and 'egress' in config, 'parent publication mapping required for unavailable owner')
    egress = type(parent.j)(config['egress'])
    try:
        integration = integration_type(parent, config['ingress'], egress,
                                       source=config['source'], home=home, environment=environment)
        words = 'I could not reach the team for this project, so no work was started.'
        if binding is None:
            result = integration.approve_request_only(
                ident, request_digest=digest(request), origin=request['origin'], scope_digest=request['scope_digest'],
                revision=revision, safe_text=words, approved=True)
        else:
            generation, correlation = binding['generation'], binding['correlation']
            event_id = 'final.' + digest({'request': ident, 'generation': generation, 'correlation': correlation})
            result = integration.approve_update(ident, event_id=event_id, generation=generation,
                                                correlation=correlation, revision=revision,
                                                safe_text=words, kind='final', terminal=True, approved=True)
        require(result.get('published') is True, 'unavailable-owner reply not yet published; reconcile before retry')
    finally:
        egress.close()
    raise Refusal('owning second mate unavailable; no-work answer published to Discord egress')


def dispatch(args):
    kind = 'read-only'
    if args[:1] == ['--coding']:
        kind, args = 'coding', args[1:]
    require(len(args) == 3, 'supply only the request, mapped route and exact words')
    ident, target, words = args
    require(all(re.fullmatch('[A-Za-z0-9._-]{1,96}', value) and not value.startswith('-')
                for value in (ident, target)), 'invalid request or mapped route identifier')
    require(words.strip() and len(words.encode('utf-8')) <= 24576 and '\x00' not in words,
            'nonempty words within the 24576-byte envelope required')
    require(not words.startswith(('/', '$', '-')) and '[fm-from-firstmate]' not in words
            and '\u2063' not in words and not re.search(r'corr=[A-Fa-f0-9]{16}', words),
            'ordinary words without parser prefixes or correlation markers required')
    require('FM_HOME' in os.environ and Path(os.environ['FM_HOME']).is_absolute(),
            'explicit absolute parent home required')
    home = Path(os.environ['FM_HOME']).resolve(strict=True)
    source = Path(__file__).resolve().parent.parent
    # Keep the owning gate-context guard, including its original environment,
    # before stripping ambient overrides for the lifecycle calls below.
    guard = subprocess.run(['/bin/bash', '-c', '. "$1"; fm_refuse_if_gate_agent', '_',
                            str(source / 'bin/fm-gate-refuse-lib.sh')],
                           capture_output=True, timeout=10)
    require(guard.returncode == 0, 'parent lifecycle authority required')
    config = configuration(home)
    routes = [route for route in config['routes'] if route['target'] == target]
    require(len(routes) == 1, 'exact mapped route required')
    project = routes[0]['project']
    environment = {'PATH': '/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin',
                   'HOME': str(home), 'FM_HOME': str(home), 'FM_ROOT_OVERRIDE': str(source),
                   'FM_STATE_OVERRIDE': str(home / 'state'), 'FM_DATA_OVERRIDE': str(home / 'data'),
                   'FM_CONFIG_OVERRIDE': str(home / 'config'), 'FM_PROJECTS_OVERRIDE': str(home / 'projects'),
                   'TMPDIR': str(home / 'state'), 'GIT_TERMINAL_PROMPT': '0',
                   'PYTHONDONTWRITEBYTECODE': '1', 'LC_ALL': 'C'}
    # Keep gate and supervision authority signals, not routing/path overrides.
    # In particular a supervision branch must not become main after sanitation.
    for key in ('NO_MISTAKES_GATE', 'FM_SUPERVISION_ACTOR', 'PI_CODING_AGENT'):
        if key in os.environ:
            environment[key] = os.environ[key]
    if 'FM_DISCORD_DOMAIN' in os.environ:
        environment['FM_DISCORD_DOMAIN'] = os.environ['FM_DISCORD_DOMAIN']
    journal_type = importlib.import_module('personal_discord.journal').Journal
    parent_type = importlib.import_module('personal_discord.parent').Parent
    routing_type = importlib.import_module('personal_discord.routing').Routing
    timestamp = importlib.import_module('personal_discord.protocol').timestamp
    journal = journal_type(config['journal'])
    try:
        require(not journal.fenced and not journal.delivery_fenced, 'parent intake or delivery remains fenced')
        parent = parent_type(journal, config['mapping'])
        request = HOOK['checked_record'](journal, 'request', ident)
        HOOK['checked_origin'](config, request)
        revision, state = journal.state('request', ident)
        require(request['origin']['project_key'] == project, 'request belongs to another mapped project')
        require(not journal.db.execute('SELECT 1 FROM intents WHERE request=?', (ident,)).fetchone(),
                'existing dispatch intent requires reconciliation')
        lane = journal.db.execute('SELECT project,phase FROM lanes WHERE request=?', (ident,)).fetchone()
        require(lane and lane['project'] == project and lane['phase'] == 'queued',
                'captured request must have its queued lane before admission')
        require(timestamp(parent.readiness()['expires']) > journal.clock(), 'parent readiness expired')
        require(not request.get('assets_required'), 'visual work requires its existing supported input procedure')
        owner = owner_identity(source, home, environment, target)
        if owner is None:
            publish_unavailable(config, parent, request, ident, revision, home, environment)
        endpoint_generation, send_fence = owner
        # This is the lifecycle owner's API, not a fabricated custody file.
        pending_lib = str(source / 'bin/fm-pending-reply-lib.sh')
        pending_state = str(home / 'state')
        result = subprocess.run(['/bin/bash', '-c', '. "$1"; fm_pending_reply_create "$2" "$3" "$4" "$5"',
                                 '_', pending_lib, str(home), pending_state, target, words], env=environment, cwd=home,
                                capture_output=True, text=True, timeout=15)
        correlation = result.stdout
        require(result.returncode == 0 and re.fullmatch('[0-9a-f]{16}', correlation),
                'owning correlation creation failed; reconcile before retry')
        binding = {'generation': secrets.token_hex(16), 'work_id': target, 'correlation': correlation,
                   'scope_digest': state.get('current_scope_digest', request['scope_digest']), 'kind': kind}
        intent = parent.prepare_dispatch(ident, binding=binding)
        permit = routing_type(journal).issue(project=project, target=target, operation='new', text=words,
                                             request=ident, generation=binding['generation'],
                                             endpoint_generation=endpoint_generation)
        send_environment = dict(environment, **send_fence, FM_DISCORD_AUTH=permit,
                                FM_PENDING_REPLY_EXISTING_CORR=correlation)
        for key in ('HOME', 'SSH_AUTH_SOCK', 'REX_BIN_DIR'):
            if key in os.environ:
                send_environment[key] = os.environ[key]
        result = subprocess.run(['/bin/bash', str(source / 'bin/fm-send.sh'), target, words],
                                env=send_environment, cwd=home, capture_output=True, timeout=60)
        receipt = journal.state('route-permit', permit)[1]
        if (result.returncode != 0 and receipt.get('phase') == 'issued'
                and HOOK['fence_refusal_marker'](permit).encode('ascii') in result.stderr.splitlines()):
            discarded = subprocess.run(['/bin/bash', '-c', '. "$1" && fm_pending_reply_discard_undelivered "$2" "$3"',
                                        '_', pending_lib, pending_state, correlation], env=environment, cwd=home,
                                       capture_output=True, timeout=15)
            require(discarded.returncode == 0, 'owning correlation retirement failed; reconcile before retry')
            revision, _ = journal.state('request', ident)
            publish_unavailable(config, parent, request, ident, revision, home, environment, binding=binding)
        require(result.returncode == 0, 'owning send did not confirm delivery; reconcile before retry')
        require(receipt.get('phase') == 'confirmed' and receipt.get('evidence'),
                'owning delivery receipt absent; reconcile before retry')
        parent.reconcile_intent(intent, phase='confirmed',
                                evidence={'route_receipt': receipt['evidence'], 'correlation': correlation})
    finally:
        journal.close()


if __name__ == '__main__':
    sys.dont_write_bytecode = True
    if sys.argv[1:] == ['--help']:
        print(__doc__)
        sys.exit(0)
    try:
        dispatch(sys.argv[1:])
    except (Refusal, HOOK['HookCheck']) as error:
        print('error: Discord dispatch refused: ' + str(error), file=sys.stderr)
        sys.exit(1)
    except (ValueError, KeyError, TypeError, ImportError, OSError, RuntimeError, sqlite3.Error,
            subprocess.SubprocessError) as error:
        print('error: Discord dispatch refused: ' + HOOK['failure_check'](error) + ' check failed; '
              'verify pinned configuration, readiness and exact scope; '
              'reconcile existing intent and correlation before retry', file=sys.stderr)
        sys.exit(1)
