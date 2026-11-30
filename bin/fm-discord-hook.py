#!/usr/bin/env python3
"""Optional mapped-route parent lane guard, no Discord/SSH/model access.

Usage: fm-discord-hook.py send <raw-target> <resolved-target> <meta-or-empty> <backend>
       fm-discord-hook.py spawn <task-id> <canonical-project-directory>
       fm-discord-hook.py ready
       fm-discord-hook.py outcome <note-id>
       fm-discord-hook.py confirm-send local|remote <receipt>
The spawn operation refuses mapped projects.
Exact pre-marker message (send) arrives on stdin.
FM_HOME selects the invoking parent home, as in the owning lifecycle script.
With FM_DISCORD_DOMAIN unset, absent config/discord-integration.json preserves
legacy behavior.
Trusted local FM_DISCORD_DOMAIN (1-48 characters, initial a-z followed by
lowercase a-z, digits or hyphens) instead binds
config/discord/<domain>/integration.json; missing/disabled bound config refuses,
never falls back. Never derive this environment variable from Discord input.
Bound configs carry domain and instance_root, matching the runner's Instance
layout: <base>/<domain>/parent, writable paths beneath its state/ directory,
code/current runtime. Bound configs require mapping, ingress and egress;
each mapping's bridge_id must equal the selected domain, and request origins
must match exactly one mapping across bridge, owner, guild, parent channel,
mapping revision and project key.
Mapped mate identities (including fm- aliases) must be distinct across enabled
configs, including the global config; malformed sibling routing refuses.
Deployment prerequisites: docs/discord-owner-reply-install.md#trusted-local-domain-binding.
This hook neither provisions credentials nor grants model-context isolation.
Bound lifecycle calls refuse global/sibling mapped targets (including backend
aliases) and foreign-only project roots before local or permit authorization.
Shared projects still require the bound domain's own permit.
The runner-only capabilities and peer_capabilities fields are accepted and ignored
in bound documents, like legacy hashes; they grant no lifecycle authority.
Inbox notes captured under a trusted binding retain it in their header; replies
use that stored binding, not ambient reply-session selection or message text.
A bound outcome missing its captured request refuses for reconciliation;
unmarked ordinary notes retain global-only outcome behavior.
Unmapped sends and ordinary local supervisory sends resolve routing configuration
only, never the configured parent interpreter or package.
An enabled config binds schema=2, canonical home, private package root,
parent journal, routes [{target,project}], projects {canonical key:absolute root}.
For a captured request, routes[].target names the owning secondmate registry ID;
routes[].project binds that owner to the captured origin's project key.
A typed Discord permit never permits a primary-home spawn.
package_root is absolute and may be a symlink such as <code>/current, which the
private self-updater switches between releases; every hop must stay inside the
enrolled code tree (its canonical parent) and end at a canonical release
directory, which alone is imported. The hashes field is optional and ignored.
Optional source_commit and source_digest are status information only, never
identity claims; source is descriptive and is not compared with this installation.
FM_DISCORD_AUTH names a parent-issued one-use permit, never a transport claim.
Its presence selects Discord-lane authority even when empty or malformed.
Only send to a local mapped task with FM_DISCORD_AUTH absent may use ordinary
supervisory inbox text without opening the journal or consuming a permit.
Configuration, endpoint identity, generation fences, payload bounds and native
invocation restrictions still apply; remote mapped sends require permits.
Permit-free sends emit no route information and need no confirm-send call;
confirm-send without FM_DISCORD_AUTH is refused before journal access.
No success is returned after consuming a permit until its transaction commits.
Consumed permits are deliberately not retryable without lifecycle reconciliation.
The local parent issues permits through the enrolled integration release's admin API.
"""
import hashlib
import importlib
import json
import os
import re
import sqlite3
import subprocess
from pathlib import Path
import sys


def unique(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise HookCheck('Duplicate configuration field')
        result[key] = value
    return result


class HookCheck(ValueError):
    """A concrete local check failure containing no payload, paths or tokens."""


def failure_check(error):
    checks = {ValueError: 'configuration or authority validation', KeyError: 'required field',
              TypeError: 'field type', ImportError: 'integration module availability',
              OSError: 'local resource access', RuntimeError: 'parent authority state',
              sqlite3.Error: 'journal integrity', subprocess.SubprocessError: 'lifecycle subprocess'}
    return next(label for kind, label in checks.items() if isinstance(error, kind))


def checked_record(journal, family, ident):
    try:
        return journal.record(family, ident)
    except (ValueError, KeyError, TypeError, RuntimeError, sqlite3.Error) as error:
        check = 'Route permit lookup failed' if family == 'route-permit' else 'Captured request lookup failed'
        raise HookCheck(check) from error


def configuration_path(home):
    if 'FM_DISCORD_DOMAIN' not in os.environ:
        return home / 'config/discord-integration.json'
    domain = os.environ['FM_DISCORD_DOMAIN']
    if not re.fullmatch(r'[a-z][a-z0-9-]{0,47}', domain):
        raise HookCheck('Invalid trusted domain binding')
    path = home / 'config/discord' / domain / 'integration.json'
    if not path.is_file() or path.resolve() != path:
        raise HookCheck('Bound domain configuration required')
    return path


def bound_configuration(config):
    """Validate runner-compatible custody before any package or journal access."""
    domain = os.environ['FM_DISCORD_DOMAIN']
    root = Path(config['instance_root'])
    if (config['domain'] != domain or not root.is_absolute() or root.resolve() != root
            or root.name != 'parent' or root.parent.name != domain):
        raise HookCheck('Integration domain/root mismatch')
    mappings = config['mapping'] if isinstance(config['mapping'], list) else [config['mapping']]
    fields = {'bridge_id', 'owner_id', 'guild_id', 'parent_channel_id', 'mapping_revision', 'project_key'}
    if not mappings or any(not isinstance(mapping, dict) or not fields <= mapping.keys()
                           or any(not isinstance(mapping[key], str) or not mapping[key] for key in fields)
                           for mapping in mappings):
        raise HookCheck('Malformed bound integration mapping')
    if any(mapping['bridge_id'] != domain for mapping in mappings):
        raise HookCheck('Integration mapping belongs to another domain')
    for key in ('journal', 'ingress', 'egress', 'assets'):
        if key in config:
            path = Path(config[key])
            if not path.is_absolute() or not path.resolve().is_relative_to(root / 'state'):
                raise HookCheck('Integration writable path belongs to another domain')
    if (Path(config['package_root']) != root / 'code/current'
            or Path(config['python_executable']) != root / 'code/current/venv/bin/python'):
        raise HookCheck('Integration runtime belongs to another domain')


def enabled_siblings(home, path):
    """Read trusted routing declarations only, never sibling packages or journals."""
    others = [home / 'config/discord-integration.json', *sorted((home / 'config/discord').glob('*/integration.json'))]
    for other in others:
        if other == path or not other.exists():
            continue
        if other.resolve() != other or not other.is_file() or other.stat().st_size > 65536:
            raise HookCheck('Regular sibling integration configuration required')
        sibling = json.loads(other.read_text(), object_pairs_hook=unique)
        if not isinstance(sibling, dict) or type(sibling.get('enabled')) is not bool:
            raise HookCheck('Malformed sibling integration configuration')
        if not sibling['enabled']:
            continue
        if (sibling.get('home') != str(home) or not isinstance(sibling.get('routes'), list)
                or not isinstance(sibling.get('projects'), dict)
                or any(not isinstance(root, str) or not Path(root).is_absolute() for root in sibling['projects'].values())
                or any(not isinstance(route, dict) or set(route) != {'target', 'project'}
                       or not isinstance(route['target'], str) or not route['target']
                       or route['project'] not in sibling['projects'] for route in sibling['routes'])):
            raise HookCheck('Malformed sibling integration configuration')
        yield sibling


def distinct_routes(home, path, config):
    """Do not let two bound contexts share an endpoint/return inbox."""
    targets = {alias for route in config['routes'] for alias in (route['target'], 'fm-' + route['target'])}
    for sibling in enabled_siblings(home, path):
        if any(targets.intersection((route['target'], 'fm-' + route['target'])) for route in sibling['routes']):
            raise HookCheck('Bound domains require separate mapped mates')


def checked_origin(config, request):
    # Legacy requests keep their existing private-release checks unchanged.
    # For bound commands, reject the entire foreign origin before correlation,
    # return lookup, approval or any egress journal access, even if project keys match.
    if 'FM_DISCORD_DOMAIN' not in os.environ:
        return
    mappings = config['mapping'] if isinstance(config['mapping'], list) else [config['mapping']]
    fields = ('bridge_id', 'owner_id', 'guild_id', 'parent_channel_id', 'mapping_revision', 'project_key')
    origin = request['origin']
    if not isinstance(origin, dict) or sum(
            all(origin.get(key) == mapping[key] for key in fields) for mapping in mappings) != 1:
        raise HookCheck('Request origin belongs to another bound domain')


def checked_permit(config, journal, body):
    if 'FM_DISCORD_DOMAIN' not in os.environ:
        return
    if not any(route['target'] == body['target'] and route['project'] == body['project']
               for route in config['routes']):
        raise HookCheck('Permit belongs to another bound route')
    if body.get('request'):
        checked_origin(config, checked_record(journal, 'request', body['request']))


def load(home, *, routing_only=False):
    path = configuration_path(home)
    if not path.exists():
        return None
    if path.is_symlink() or path.stat().st_size > 65536:
        raise HookCheck('Invalid integration configuration file')
    config = json.loads(path.read_text(), object_pairs_hook=unique)
    if not isinstance(config, dict) or type(config.get('enabled')) is not bool:
        raise HookCheck('Malformed integration enablement')
    if not config['enabled']:
        if 'FM_DISCORD_DOMAIN' in os.environ:
            raise HookCheck('Bound domain configuration must be enabled')
        return None
    fields = {'schema', 'enabled', 'home', 'package_root', 'journal', 'routes', 'projects',
              'python_executable', 'source'}
    # hashes is a retired per-module pin that enrolled configs may still carry; it is ignored.
    optional = {'mapping', 'ingress', 'egress', 'assets', 'source_commit', 'source_digest', 'hashes'}
    if 'FM_DISCORD_DOMAIN' in os.environ:
        fields |= {'domain', 'instance_root', 'mapping', 'ingress', 'egress'}
        # Enrollment retains these advertisements for the runner, not this guard.
        optional |= {'capabilities', 'peer_capabilities'}
    if not fields <= set(config) or set(config) - fields - optional or config['schema'] != 2 or config['home'] != str(home):
        raise HookCheck('Integration schema/home mismatch')
    if (not Path(config['journal']).is_absolute() or not config['routes'] or not config['projects']
            or any(not isinstance(root, str) or not Path(root).is_absolute() for root in config['projects'].values())):
        raise HookCheck('Integration journal/routes/projects missing')
    if (any(not isinstance(route, dict) for route in config['routes'])
            or len({route.get('target') for route in config['routes']}) != len(config['routes'])):
        raise HookCheck('Ambiguous mapped route identity')
    for route in config['routes']:
        if set(route) != {'target', 'project'} or route['project'] not in config['projects']:
            raise HookCheck('Invalid explicit integration mapping')
        if not route['target'] or any(c not in 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-' for c in route['target']):
            raise HookCheck('Invalid mapped route identity')
    if 'FM_DISCORD_DOMAIN' in os.environ:
        bound_configuration(config)
        distinct_routes(home, path, config)
    # Imported callers (dispatch/reply) retain full verification by default.
    if not routing_only:
        verify_parent(config)
    return config


def verify_parent(config):
    interpreter = Path(config['python_executable'])
    if not interpreter.is_absolute() or not interpreter.is_file():
        raise HookCheck('Pinned existing parent interpreter required')
    if Path(sys.executable).resolve() != interpreter.resolve():
        os.execv(str(interpreter), [str(interpreter), '-I', str(Path(__file__).resolve()), *sys.argv[1:]])
    if sys.version_info[:2] != (3, 14):
        raise HookCheck('Reviewed parent CPython 3.14 runtime required')
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(enrolled_release(config['package_root'])))


def enrolled_release(package_root):
    """Resolve package_root to one canonical release directory inside its code tree.

    The enrolled code tree is package_root's parent, which must be canonical.
    package_root may be a symlink (the self-updater switches <code>/current between
    releases). The walk follows the chain one path component at a time, so every
    component it visits, through any symlink hop or symlinked intermediate
    directory, must stay inside that tree, and the chain must end at an existing
    directory. Callers import from the returned directory, so a later switch
    cannot mix releases.
    """
    refusal = 'Integration package root must resolve to a canonical release inside the enrolled code tree'
    if not isinstance(package_root, str) or not Path(package_root).is_absolute():
        raise HookCheck(refusal)
    root = Path(package_root)
    tree = root.parent
    if root.name in ('', '..') or tree.resolve() != tree:
        raise HookCheck(refusal)
    node, pending, hops = tree, [root.name], 0
    while pending:
        # Even '..' requires an existing directory before it: do not turn a
        # dangling target or file/../release into a different valid release.
        if not node.is_dir():
            raise HookCheck(refusal)
        part = pending.pop(0)
        # node is always tree plus non-symlink components, so a lexical parent is real.
        node = node.parent if part == '..' else node / part
        if not node.is_relative_to(tree):
            raise HookCheck(refusal)
        if node.is_symlink():
            hops += 1
            target = Path(os.readlink(node))
            if hops > 40 or target.is_absolute() and not target.is_relative_to(tree):
                raise HookCheck(refusal)
            node, rest = (tree, target.relative_to(tree).parts) if target.is_absolute() else (node.parent, target.parts)
            pending[:0] = rest
    if node == tree or node.is_symlink() or not node.is_dir() or node.resolve() != node:
        raise HookCheck(refusal)
    return node


def meta_value(path, key):
    values = [line.split('=', 1)[1] for line in path.read_text().splitlines()
              if line.startswith(key + '=')]
    if len(values) > 1:
        raise HookCheck('Conflicting runtime identity')
    return values[0] if values else ''


class EndpointFenceRefusal(HookCheck):
    pass


def fence_refusal_marker(permit):
    return 'discord-endpoint-fence-refused:' + hashlib.sha256(permit.encode()).hexdigest()


def remote_generation(binding):
    return 'remote-' + hashlib.sha256(binding.encode('ascii')).hexdigest()


def remote_parent_binding(path):
    registry = Path(__file__).resolve().with_name('fm-secondmate-registry-lib.sh')
    result = subprocess.run(['/bin/bash', '-c', '. "$1"; secondmate_registry_parent_binding "$2"',
                             '_', str(registry), str(path)], text=True, capture_output=True, timeout=5)
    if result.returncode != 0 or not result.stdout:
        raise EndpointFenceRefusal('Enabled mapped remote endpoint requires a recorded parent binding')
    return result.stdout


def send_matches(home, route_id, raw, resolved, candidate_backend):
    if raw in (route_id, 'fm-' + route_id):
        return True
    path = home / f'state/{route_id}.meta'
    if not path.exists():
        return False
    backend = Path(__file__).resolve().parent / 'fm-backend.sh'
    result = subprocess.run(['/bin/bash', '-c', '. "$1"; fm_backend_target_matches_meta "$2" "$3" "$4"',
                             '_', str(backend), candidate_backend, resolved, str(path)],
                            text=True, capture_output=True, timeout=5)
    if result.returncode not in (0, 1):
        raise HookCheck('Mapped backend target could not be resolved')
    return result.returncode == 0


def project_key(config, project_path):
    def common(path):
        result = subprocess.run(['/usr/bin/git', '-C', str(path), 'rev-parse', '--path-format=absolute', '--git-common-dir'],
                                capture_output=True, text=True, timeout=5,
                                env={'PATH': '/usr/bin:/bin', 'GIT_CONFIG_GLOBAL': '/dev/null', 'GIT_CONFIG_SYSTEM': '/dev/null'})
        return result.stdout.strip() if result.returncode == 0 else None
    candidate_common = common(project_path)
    for key, root in config['projects'].items():
        root_common = common(root)
        if (Path(project_path).resolve() == Path(root).resolve()
                or candidate_common and root_common and candidate_common == root_common):
            return key
    return None


def refuse_foreign_route(home, config, args):
    if 'FM_DISCORD_DOMAIN' not in os.environ:
        return
    # A project may legitimately serve more than one domain. Its bound mapping
    # owns authorization here; only foreign-only project roots are refused.
    if args[0] == 'spawn' and len(args) == 3 and project_key(config, args[2]) is not None:
        return
    for sibling in enabled_siblings(home, configuration_path(home)):
        if args[0] == 'send' and len(args) == 5:
            foreign = any(send_matches(home, route['target'], args[1], args[2], args[4])
                          for route in sibling['routes'])
        elif args[0] == 'spawn' and len(args) == 3:
            foreign = project_key(sibling, args[2]) is not None
        else:
            continue
        if foreign:
            raise HookCheck('Route belongs to another domain; invoke under its own binding')


def guard(args):
    home = Path(os.environ['FM_HOME']).resolve(strict=True)
    if args and args[0] == 'spawn' and 'FM_DISCORD_AUTH' in os.environ:
        raise HookCheck('Discord requests must route through the owning second mate via fm-discord-dispatch.py, not spawn here')
    config = load(home, routing_only=bool(args and args[0] in ('send', 'spawn')))
    if config is None:
        return
    if not args or args[0] not in ('send', 'spawn', 'outcome', 'ready', 'confirm-send'):
        raise HookCheck('Unknown hook operation')
    # Lane origin is explicit: a present FM_DISCORD_AUTH selects Discord permit
    # authority (even if empty/invalid); absence selects local supervisory text.
    # Never infer origin from a mapped target, route, or caller identity.
    discord_lane = 'FM_DISCORD_AUTH' in os.environ
    if args[0] == 'confirm-send':
        if len(args) != 3 or args[1] not in ('local', 'remote'):
            raise HookCheck('Exact owning delivery receipt required')
        if not discord_lane:
            raise HookCheck('Mapped routing requires a typed parent-issued lane permit')
        journal_type = importlib.import_module('personal_discord.journal').Journal
        routing_type = importlib.import_module('personal_discord.routing').Routing
        journal = journal_type(config['journal'])
        try:
            permit = os.environ.get('FM_DISCORD_AUTH', '')
            body = checked_record(journal, 'route-permit', permit)
            checked_permit(config, journal, body)
            if args[1] == 'local':
                receipt = Path(args[2])
                expected = home / 'state' / (body['target'] + '.inbox')
                if receipt.parent.resolve() != expected.resolve() or not receipt.name.endswith('.msg') or not receipt.stem.isdigit():
                    raise HookCheck('Receipt is not in the exact mapped task inbox')
                actual = receipt if receipt.is_file() else expected / 'handled' / receipt.name
                if not actual.is_file() or actual.is_symlink():
                    raise HookCheck('Durable owning inbox receipt absent')
                evidence = {'local_inbox_record': receipt.name}
            else:
                if not args[2] or len(args[2]) > 96:
                    raise HookCheck('Exact remote correlation/delivery identity required')
                evidence = {'remote_enqueue_confirmed': True, 'delivery_identity': args[2]}
            routing_type(journal).confirm(permit, evidence=evidence)
        finally:
            journal.close()
        return
    if args[0] == 'ready':
        if len(args) != 1 or 'mapping' not in config:
            raise HookCheck('Pinned parent mapping required to renew readiness')
        journal_type = importlib.import_module('personal_discord.journal').Journal
        parent_type = importlib.import_module('personal_discord.parent').Parent
        journal = journal_type(config['journal'])
        try:
            parent_type(journal, config['mapping']).renew_readiness(primary_identity=parent_type.primary_identity(home))
        finally:
            journal.close()
        return
    if args[0] == 'outcome':
        if len(args) != 2:
            raise HookCheck('Exact inbox note identity required')
        journal_type = importlib.import_module('personal_discord.journal').Journal
        journal = journal_type(config['journal'])
        try:
            reply_digest = sys.stdin.read(65)
            if len(reply_digest) != 64 or any(c not in '0123456789abcdef' for c in reply_digest):
                raise HookCheck('Exact terminal reply digest required')
            matched = False
            for row in journal.db.execute("SELECT id FROM records WHERE family='request'"):
                _, state = journal.state('request', row['id'])
                if state.get('note_id') == args[1]:
                    matched = True
                    with journal.transaction():
                        journal.put('pending-final', row['id'],
                                    {'note_id': args[1], 'reply_digest': reply_digest,
                                     'generation': state.get('note_generation', state.get('generation', 'preacceptance'))})
            if not matched and 'FM_DISCORD_DOMAIN' in os.environ:
                raise HookCheck('Reply outcome requires domain reconciliation')
        finally:
            journal.close()
        return
    refuse_foreign_route(home, config, args)
    project = None
    target = None
    if args[0] == 'send' and len(args) == 5:
        _, raw, resolved, metadata, candidate_backend = args
        for route in config['routes']:
            route_id = route['target']
            path = home / f'state/{route_id}.meta'
            direct = raw in (route_id, 'fm-' + route_id)
            if send_matches(home, route_id, raw, resolved, candidate_backend):
                if not direct or not metadata or Path(metadata).resolve() != path.resolve():
                    raise HookCheck('Explicit-terminal text cannot bypass the mapped parent route')
                project, target = route['project'], route_id
                break
    elif args[0] == 'spawn' and len(args) == 3:
        if project_key(config, args[2]) is not None:
            raise HookCheck('Mapped work must route through the owning second mate via fm-discord-dispatch.py, not spawn here')
        return
    else:
        raise HookCheck('Invalid hook arguments')
    if project is None:
        if discord_lane and 'FM_DISCORD_DOMAIN' in os.environ:
            raise HookCheck('Discord permit cannot authorize an unmapped route')
        return
    remote = candidate_backend == 'remote'
    local_send = not remote and not discord_lane
    if not local_send:
        verify_parent(config)
    metadata = Path(metadata)
    if remote:
        endpoint_identity = remote_parent_binding(metadata)
        expected = os.environ.get('FM_REMOTE_EXPECTED_PARENT_BINDING', '')
        if os.environ.get('FM_SEND_EXPECTED_SPAWN_GEN') or expected and expected != endpoint_identity:
            raise EndpointFenceRefusal('Sampled remote binding changed; refusing delivery')
        generation = remote_generation(endpoint_identity)
    else:
        if os.environ.get('FM_REMOTE_EXPECTED_PARENT_BINDING'):
            raise EndpointFenceRefusal('Sampled remote binding changed; refusing delivery')
        expected = os.environ.get('FM_SEND_EXPECTED_SPAWN_GEN', '')
        generation = meta_value(metadata, 'spawn_gen')
        if expected and expected != generation:
            raise EndpointFenceRefusal('Existing caller generation fence conflicts with the typed permit')
        if not generation:
            raise HookCheck('Enabled mapped endpoint requires a recorded lifecycle generation')
        if '|' in generation or len(generation) > 96:
            raise HookCheck('Malformed endpoint generation')
    permit = os.environ.get('FM_DISCORD_AUTH', '')
    if not local_send and (len(permit) != 32 or any(c not in '0123456789abcdef' for c in permit)):
        raise HookCheck('Mapped routing requires a typed parent-issued lane permit')
    if remote and not expected:
        raise HookCheck('Mapped remote delivery requires a sampled parent binding')
    text = sys.stdin.buffer.read(24577)
    if len(text) > 24576:
        raise HookCheck('Mapped route payload exceeds bounded authority envelope')
    if text.startswith(b'/') or text.startswith(b'$') and meta_value(metadata, 'harness') == 'codex':
        raise HookCheck('Mapped work must use ordinary inbox text, not a parser-native invocation')
    if local_send:
        return
    journal_type = importlib.import_module('personal_discord.journal').Journal
    routing_type = importlib.import_module('personal_discord.routing').Routing
    journal = journal_type(config['journal'])
    try:
        body = checked_record(journal, 'route-permit', permit)
        checked_permit(config, journal, body)
        # A parent can explicitly identify unrelated work on a shared route;
        # the non-exclusive runtime projects list is never consulted.
        declared = body['project']
        correlation = ''
        if body['operation'] == 'new':
            if meta_value(metadata, 'kind') != 'secondmate':
                raise HookCheck('New mapped work must route to the owning second mate')
            binding = journal.work_binding(body['request'])
            correlation = binding['correlation']
            if len(correlation) != 16 or any(c not in '0123456789abcdef' for c in correlation):
                raise HookCheck('Existing parent correlation required before new-work route')
            record = home / 'state/pending-replies' / correlation
            if (not record.is_file() or meta_value(record, 'task_id') != target
                    or meta_value(record, 'parent_home') != str(home)):
                raise HookCheck('Correlation is not owned by this exact parent route')
        routing_type(journal).consume(permit, project=declared, target=target,
                                     text=text.decode('utf-8'), endpoint_generation=generation,
                                     mapped=declared == project)
        print(correlation + '|' + ('' if remote else generation), end='')
    finally:
        journal.close()


if __name__ == '__main__':
    if sys.argv[1:] == ['--help']:
        print(__doc__)
        sys.exit(0)
    try:
        guard(sys.argv[1:])
    except HookCheck as error:
        print('error: ' + str(error), file=sys.stderr)
        permit = os.environ.get('FM_DISCORD_AUTH', '')
        if isinstance(error, EndpointFenceRefusal) and re.fullmatch('[0-9a-f]{32}', permit):
            print(fence_refusal_marker(permit), file=sys.stderr)
        sys.exit(1)
    except (ValueError, KeyError, TypeError, ImportError, OSError, RuntimeError, sqlite3.Error, subprocess.SubprocessError) as error:
        # Fixed categories only: never echo message, private paths or tokens.
        operation = sys.argv[1] if len(sys.argv) > 1 and sys.argv[1] in (
            'send', 'spawn', 'outcome', 'ready', 'confirm-send') else 'operation'
        check = failure_check(error)
        print('error: Discord ' + operation + ' ' + check + ' check failed', file=sys.stderr)
        sys.exit(1)
