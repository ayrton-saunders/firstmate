#!/usr/bin/env bash
# Parent dispatch CLI with pinned inert package and a fake lifecycle owner.
set -eu
# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
TMP_ROOT=$(fm_test_tmproot fm-discord-dispatch)
PY314=$(command -v python3.14 || true)
if [ -z "$PY314" ]; then
  printf 'SKIP: enabled Discord dispatch fixture requires CPython 3.14\n'
  exit 0
fi
fm_git_init_commit "$TMP_ROOT/source"
mkdir -p "$TMP_ROOT/source/bin"
cp "$ROOT/bin/fm-discord-dispatch.py" "$ROOT/bin/fm-discord-hook.py" \
  "$ROOT/bin/fm-gate-refuse-lib.sh" "$ROOT/bin/fm-secondmate-registry-lib.sh" \
  "$ROOT/bin/fm-herdr-session-lib.sh" "$TMP_ROOT/source/bin/"
"$PY314" -I - "$TMP_ROOT" "$ROOT/bin" <<'PY'
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import shutil
import shlex
import sqlite3
import subprocess
import sys
import unittest

root = Path(sys.argv[1]).resolve()
production_bin = Path(sys.argv[2])


@contextmanager
def database(path):
    db = sqlite3.connect(path)
    try:
        with db:
            yield db
    finally:
        db.close()


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(',', ':'), ensure_ascii=False).encode()).hexdigest()


JOURNAL = '''import hashlib, json, sqlite3, time
from pathlib import Path

def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True,separators=(',',':')).encode()).hexdigest()

class Journal:
    def __init__(self,path):
        Path(path).with_suffix('.opened').touch()
        self.db=sqlite3.connect(path)
        self.db.row_factory=sqlite3.Row
    def fixture(self):
        return json.loads(self.db.execute('SELECT body FROM fixture').fetchone()[0])
    def clock(self):
        return time.time()
    @property
    def fenced(self):
        return self.fixture().get('fenced',False)
    @property
    def delivery_fenced(self):
        return self.fixture().get('delivery_fenced',False)
    def record(self,family,ident):
        f=self.fixture()
        if family=='request' and ident==f['id']:
            return f['request']
        if family=='route-permit':
            row=self.db.execute('SELECT body FROM permits WHERE id=?',(ident,)).fetchone()
            if row:
                return json.loads(row[0])
        raise KeyError('unknown')
    def state(self,family,ident):
        if family=='route-permit':
            body,phase=self.db.execute('SELECT body,phase FROM permits WHERE id=?',(ident,)).fetchone()
            evidence=None
            if phase=='confirmed':
                evidence=json.loads(body).get('evidence',{'local_inbox_record':'001.msg'})
            return 1,dict(phase=phase,evidence=evidence)
        self.record(family,ident)
        state = self.fixture()['state']
        row = self.db.execute('SELECT body FROM bindings WHERE id=?',(ident,)).fetchone()
        if row:
            state['generation'] = json.loads(row[0])['generation']
        return 1,state
    def work_binding(self,ident):
        row=self.db.execute('SELECT body FROM bindings WHERE id=?',(ident,)).fetchone()
        return json.loads(row[0])
    def close(self):
        self.db.close()
'''

PARENT = '''import json
class Parent:
    def __init__(self,j,mapping):
        self.j=j
        assert mapping==self.j.fixture().get('mapping',{'fixture':True})
    def readiness(self):
        return {'expires':self.j.fixture()['expires']}
    def prepare_dispatch(self,ident,*,binding):
        f=self.j.fixture()
        if f.get('reject_scope'):
            raise ValueError('fresh scope/order reconfirmation required')
        assert set(binding)=={'generation','work_id','correlation','scope_digest','kind'}
        assert binding['kind']==f.get('kind','read-only')
        assert binding['scope_digest']==f['state'].get('current_scope_digest',f['request']['scope_digest'])
        assert len(binding['generation'])==32 and len(binding['correlation'])==16
        assert binding['work_id']==f.get('target','domain')
        assert self.j.db.execute('SELECT phase FROM lanes WHERE request=?',(ident,)).fetchone()[0]=='queued'
        self.j.db.execute('INSERT INTO bindings VALUES(?,?)',(ident,json.dumps(binding)))
        self.j.db.execute("INSERT INTO intents VALUES(?,?)",(ident,'prepared'))
        self.j.db.execute("UPDATE lanes SET phase='active' WHERE request=?",(ident,))
        self.j.db.commit()
        return ident
    def reconcile_intent(self,intent,*,phase,evidence):
        assert phase=='confirmed'
        corr=self.j.work_binding(intent)['correlation']
        expected=({'remote_enqueue_confirmed':True,'delivery_identity':corr} if self.j.fixture().get('remote')
                  else {'local_inbox_record':'001.msg'})
        assert evidence=={'route_receipt':expected,'correlation':corr}
        self.j.db.execute('UPDATE intents SET phase=? WHERE request=?',(phase,intent))
        self.j.db.commit()
'''

ROUTING = '''import json, secrets
class Routing:
    def __init__(self,j):
        self.j=j
    def issue(self,**body):
        assert body['project']==self.j.fixture()['request']['origin']['project_key']
        assert body['target']==self.j.fixture().get('target','domain')
        assert body['operation']=='new'
        if not (self.j.fixture().get('remote') or self.j.fixture().get('reregistered')):
            assert body['endpoint_generation']=='endpoint-gen'
        assert self.j.db.execute('SELECT phase FROM lanes WHERE request=?',(body['request'],)).fetchone()[0]=='active'
        assert self.j.work_binding(body['request'])['generation']==body['generation']
        assert self.j.db.execute('SELECT phase FROM intents WHERE request=?',(body['request'],)).fetchone()[0]=='prepared'
        permit=secrets.token_hex(16)
        self.j.db.execute('INSERT INTO permits VALUES(?,?,?)',(permit,json.dumps(body),'issued'))
        self.j.db.commit()
        return permit
    def consume(self,permit,*,mapped,**kwargs):
        body=self.j.record('route-permit',permit)
        assert mapped and kwargs=={key:body[key] for key in ('project','target','text','endpoint_generation')}
        assert self.j.state('route-permit',permit)[1]['phase']=='issued'
        self.j.db.execute("UPDATE permits SET phase='consumed' WHERE id=?",(permit,))
        self.j.db.commit()
    def confirm(self,permit,*,evidence):
        body=self.j.record('route-permit',permit)
        assert self.j.state('route-permit',permit)[1]['phase']=='consumed'
        body['evidence']=evidence
        self.j.db.execute("UPDATE permits SET body=?,phase='confirmed' WHERE id=?",(json.dumps(body),permit))
        self.j.db.commit()
'''

INTEGRATION = '''import hashlib, json, subprocess
from pathlib import Path
from .journal import digest
class Integration:
    def __init__(self,parent,ingress,egress,**kwargs):
        self.j=parent.j
        self.out=Path(egress.db.execute('PRAGMA database_list').fetchone()[2]).with_suffix('.published')
    def approve_request_only(self,ident,*,request_digest,origin,scope_digest,revision,safe_text,approved):
        request=self.j.record('request',ident)
        assert (request_digest,origin,scope_digest,revision,approved)==(digest(request),request['origin'],request['scope_digest'],1,True)
        assert not self.j.db.execute('SELECT * FROM intents').fetchone()
        self.out.write_text(json.dumps({'origin':origin,'text':safe_text}))
        return {'published':True}
    def approve_update(self,ident,*,event_id,generation,correlation,revision,safe_text,kind,terminal,approved):
        binding=self.j.work_binding(ident)
        current_revision,_=self.j.state('request',ident)
        assert (generation,correlation)==(binding['generation'],binding['correlation'])
        assert event_id=='final.'+digest(dict(request=ident,generation=generation,correlation=correlation))
        assert (revision,kind,terminal,approved)==(current_revision,'final',True,True)
        assert self.j.db.execute('SELECT phase FROM lanes WHERE request=?',(ident,)).fetchone()[0]=='active'
        self.out.write_text(json.dumps({'origin':self.j.record('request',ident)['origin'],'text':safe_text}))
        return {'published':True}
    @staticmethod
    def identify_source(source):
        files={name:hashlib.sha256((source/name).read_bytes()).hexdigest() for name in
               ('bin/fm-inbox.sh','bin/fm-send.sh','bin/fm-spawn.sh','bin/fm-discord-hook.py')}
        encoded=json.dumps(files,sort_keys=True,separators=(',', ':'),ensure_ascii=False).encode()
        return dict(source_commit=subprocess.check_output(['git','-C',str(source),'rev-parse','HEAD'],text=True).strip(),
                    source_digest=hashlib.sha256(encoded).hexdigest())
'''

CORRELATION = '''fm_pending_reply_create() {
  python3.14 -I - "$1" "$2" "$3" "$4" <<'OWNER'
import os, pathlib, secrets, sys
home,state,target,words=sys.argv[1:]
assert os.environ['FM_HOME']==os.environ['HOME']==home
assert os.environ['FM_STATE_OVERRIDE']==state
assert 'FM_PENDING_REPLY_EXISTING_CORR' not in os.environ
corr=secrets.token_hex(8)
p=pathlib.Path(state)/'pending-replies'/corr
p.parent.mkdir(exist_ok=True)
p.write_text('corr_id='+corr+'\\ntask_id='+target+'\\nparent_home='+home+'\\nphase=awaiting_report\\ndelivered_epoch=\\n')
prefix=target+'-' if 'FM_DISCORD_DOMAIN' in os.environ else ''
(pathlib.Path(state)/(prefix+'created-words')).write_bytes(words.encode())
print(corr,end='')
OWNER
}
'''

SEND = '''#!/bin/bash
set -eu
exec python3.14 -I - "$@" <<'OWNER'
import json, os, pathlib, sqlite3, subprocess, sys
home=pathlib.Path(os.environ['FM_HOME'])
for key,child in [('FM_STATE_OVERRIDE','state'),('FM_DATA_OVERRIDE','data'),('FM_CONFIG_OVERRIDE','config'),('FM_PROJECTS_OVERRIDE','projects')]:
    assert os.environ[key]==str(home/child)
path=home/'config/discord'/os.environ['FM_DISCORD_DOMAIN']/'integration.json' if 'FM_DISCORD_DOMAIN' in os.environ else home/'config/discord-integration.json'
config=json.loads(path.read_text())
db=sqlite3.connect(config['journal'])
f=json.loads(db.execute('SELECT body FROM fixture').fetchone()[0])
if f.get('check_actor'):
    assert os.environ['FM_SUPERVISION_ACTOR']=='branch'
    assert os.environ['PI_CODING_AGENT']=='1'
permit=os.environ['FM_DISCORD_AUTH']
body,phase=db.execute('SELECT body,phase FROM permits WHERE id=?',(permit,)).fetchone()
body=json.loads(body)
assert phase=='issued'
assert sys.argv[1:]==[body['target'],body['text']]
if not f.get('remote'):
    assert os.environ['FM_SEND_EXPECTED_SPAWN_GEN']==body['endpoint_generation']
binding=json.loads(db.execute('SELECT body FROM bindings WHERE id=?',(body['request'],)).fetchone()[0])
assert os.environ['FM_PENDING_REPLY_EXISTING_CORR']==binding['correlation']
assert (home/'state/pending-replies'/binding['correlation']).is_file()
prefix=body['target']+'-' if 'FM_DISCORD_DOMAIN' in os.environ else ''
assert (home/'state'/(prefix+'created-words')).read_bytes()==body['text'].encode()
assert os.environ['FM_ROOT_OVERRIDE']==config['source']
if f.get('changed_identity') or f.get('reregistered'):
    target=body['target']
    metadata=home/'state'/(target+'.meta')
    if f.get('changed_identity'):
        key='remote_target' if f.get('remote') else 'spawn_gen'
        lines=[line for line in metadata.read_text().splitlines() if not line.startswith(key+'=')]
        metadata.write_text('\\n'.join([*lines,key+'=replacement','']))
    result=subprocess.run([sys.executable,'-I',str(pathlib.Path(config['source'])/'bin/fm-discord-hook.py'),
                           'send',target,target,str(metadata),'remote' if f.get('remote') else 'tmux'],
                          input=body['text'].encode(),stdout=subprocess.PIPE)
    if result.returncode:
        sys.exit(result.returncode)
if f.get('rejected_before_hook'):
    sys.exit(76)
# The owning send alone consumes the intent and confirms its delivery.
db.execute("UPDATE permits SET phase='external-outcome-unknown' WHERE id=?",(permit,))
db.execute("UPDATE intents SET phase='unknown'")
db.commit()
if f.get('send_failed'):
    sys.exit(1)
if not f.get('missing_receipt'):
    db.execute("UPDATE permits SET phase='confirmed' WHERE id=?",(permit,))
    db.commit()
(home/'state'/(prefix+'delivered-words')).write_bytes(sys.argv[2].encode())
(home/'state'/(prefix+'send-target')).write_text(sys.argv[1])
OWNER
'''


class Dispatch(unittest.TestCase):
    def setUp(self):
        self.world=root/'world'
        shutil.rmtree(self.world,ignore_errors=True)
        self.source=self.world/'source'
        shutil.copytree(root/'source',self.source)
        (self.source/'bin/fm-inbox.sh').write_text('inert fixture\n')
        (self.source/'bin/fm-spawn.sh').write_text('#!/bin/bash\ntouch "$FM_HOME/spawn-called"\n')
        (self.source/'bin/fm-spawn.sh').chmod(0o755)
        # Production deliberately sanitizes PATH; fixture owners use the discovered
        # interpreter, including installations outside the production PATH.
        (self.source/'bin/fm-send.sh').write_text(SEND.replace('python3.14', shlex.quote(sys.executable)))
        pending_lib = shlex.quote(str(production_bin/'fm-pending-reply-lib.sh'))
        (self.source/'bin/fm-pending-reply-lib.sh').write_text(
            f'. {pending_lib}\n' + CORRELATION.replace('python3.14', shlex.quote(sys.executable)))
        (self.source/'bin/fm-backend.sh').write_text('''
fm_backend_target_matches_meta() { return 1; }
''')
        self.home=self.world/'home'
        (self.home/'config').mkdir(parents=True)
        (self.home/'state').mkdir()
        (self.home/'data').mkdir()
        self.mate = self.register_mate('domain')
        self.package=self.world/'package'
        package=self.package/'personal_discord'
        package.mkdir(parents=True)
        for name,body in {'__init__':'','journal':JOURNAL,'parent':PARENT,'routing':ROUTING,
                          'integration':INTEGRATION,'protocol':'def timestamp(value):\n    return value\n'}.items():
            (package/(name+'.py')).write_text(body)
        files={name:hashlib.sha256((self.source/name).read_bytes()).hexdigest() for name in
               ('bin/fm-inbox.sh','bin/fm-send.sh','bin/fm-spawn.sh','bin/fm-discord-hook.py')}
        self.config=dict(schema=2,enabled=True,home=str(self.home),source=str(self.source),
                         source_commit=subprocess.check_output(['git','-C',str(self.source),'rev-parse','HEAD'],text=True).strip(),
                         source_digest=digest(files),python_executable=str(Path(sys.executable).resolve()),
                         package_root=str(self.package),
                         journal=str(self.world/'parent.sqlite'),mapping={'fixture':True},
                         ingress=str(self.world/'ingress.sqlite'),egress=str(self.world/'egress.sqlite'),
                         projects={'project':str(self.source)},routes=[dict(target='domain',project='project')])
        self.config_path=self.home/'config/discord-integration.json'
        self.save_config()
        self.ident='captured-request'
        import time
        self.fixture=dict(id=self.ident,request=dict(origin=dict(project_key='project', parent_channel_id='1234'),scope_digest='a'*64),
                          state=dict(phase='captured'),expires=int(time.time())+300)
        with database(self.config['journal']) as db:
            db.executescript('CREATE TABLE fixture(body); CREATE TABLE lanes(project,request,phase); '
                             'CREATE TABLE intents(request PRIMARY KEY,phase); CREATE TABLE bindings(id PRIMARY KEY,body); '
                             'CREATE TABLE permits(id PRIMARY KEY,body,phase);')
            db.execute('INSERT INTO fixture VALUES(?)',(json.dumps(self.fixture),))
            db.execute('INSERT INTO lanes VALUES(?,?,?)',('project',self.ident,'queued'))

    def register_mate(self, target):
        mate = self.world/('mate-home-'+target)
        mate.mkdir()
        with (self.home/'data/secondmates.md').open('a') as registry:
            registry.write(f'- {target} - Domain work (home: {mate}; scope: domain; projects: project; added 2026-01-01)\n')
        (self.home/'state'/(target+'.meta')).write_text(f'kind=secondmate\nspawn_gen=endpoint-gen\nhome={mate}\n')
        return mate

    def test_missing_bound_domain_never_falls_back_to_legacy(self):
        self.invoke('Bound domain configuration required', env={'FM_DISCORD_DOMAIN':'pristine-valets'})
        self.assertEqual(self.rows('intents'), [])

    def domain_configs(self):
        import copy
        configs = {}
        for index, domain in enumerate(('pristine-valets', 'galagoa-new')):
            instance = self.world/'domains'/domain/'parent'
            (instance/'code/current/venv/bin').mkdir(parents=True)
            (instance/'code/current/venv/bin/python').symlink_to(Path(sys.executable).resolve())
            shutil.copytree(self.package/'personal_discord', instance/'code/current/personal_discord')
            (instance/'state').mkdir()
            config = dict(self.config, domain=domain, instance_root=str(instance),
                          package_root=str(instance/'code/current'),
                          python_executable=str(instance/'code/current/venv/bin/python'),
                          **{key:str(instance/'state'/(key+'.sqlite')) for key in ('journal','ingress','egress')})
            config['mapping'] = dict(bridge_id=domain, owner_id='owner', guild_id=str(index+1),
                                     parent_channel_id=str(index+10), mapping_revision='pilot-v1', project_key='project')
            target = domain+'-mate'
            config['routes'] = [dict(target=target, project='project')]
            path = self.home/'config/discord'/domain/'integration.json'
            path.parent.mkdir(parents=True)
            path.write_text(json.dumps(config))
            self.register_mate(target)
            shutil.copyfile(self.config['journal'], config['journal'])
            fixture = copy.deepcopy(self.fixture)
            fixture.update(mapping=config['mapping'], target=target)
            fixture['request']['origin'] = dict(config['mapping'], thread_id=str(index+10), source_message_id='100')
            with database(config['journal']) as db:
                db.execute('UPDATE fixture SET body=?', (json.dumps(fixture),))
            configs[domain] = config
        return configs

    def domain_call(self, domain, config, words):
        return subprocess.run([sys.executable, '-I', str(self.source/'bin/fm-discord-dispatch.py'),
                               self.ident, config['routes'][0]['target'], words],
                              env={**os.environ, 'FM_HOME':str(self.home), 'FM_DISCORD_DOMAIN':domain},
                              capture_output=True, text=True, timeout=15)

    def test_two_bound_domains_concurrent_and_legacy_route_unchanged(self):
        from concurrent.futures import ThreadPoolExecutor
        configs = self.domain_configs()
        before = self.config_path.read_bytes()
        with ThreadPoolExecutor() as executor:
            jobs = [executor.submit(self.domain_call, domain, config, 'Only '+domain+' reviewed question')
                    for domain, config in configs.items()]
            for job in jobs:
                result = job.result()
                self.assertEqual(result.returncode, 0, result.stderr)
        correlations = set()
        for domain, config in configs.items():
            with database(config['journal']) as db:
                body = json.loads(db.execute('SELECT body FROM permits').fetchone()[0])
                binding = json.loads(db.execute('SELECT body FROM bindings').fetchone()[0])
                self.assertEqual(body['text'], 'Only '+domain+' reviewed question')
                self.assertEqual(body['target'], domain+'-mate')
                delivered = (self.home/'state'/(domain+'-mate-delivered-words')).read_text()
                self.assertEqual(delivered, 'Only '+domain+' reviewed question')
                created = (self.home/'state'/(domain+'-mate-created-words')).read_text()
                self.assertEqual(created, delivered)
                record = self.home/'state/pending-replies'/binding['correlation']
                self.assertIn('task_id='+domain+'-mate', record.read_text())
                correlations.add(binding['correlation'])
        self.assertEqual(len(correlations), 2)
        self.assertEqual(self.rows('intents'), [])
        self.assertEqual(self.config_path.read_bytes(), before)
        self.invoke()  # The still-global personal/Galagoa route is unchanged.

    def test_domain_dispatch_writes_leave_sibling_state_untouched(self):
        configs = self.domain_configs()
        for domain, config in configs.items():
            sibling = next(value for key, value in configs.items() if key != domain)
            state = Path(sibling['instance_root'])/'state'
            before = {p.relative_to(state):p.read_bytes() for p in state.rglob('*') if p.is_file()}
            result = self.domain_call(domain, config, 'Reviewed context exclusively for '+domain)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual({p.relative_to(state):p.read_bytes() for p in state.rglob('*') if p.is_file()}, before)
            with database(config['journal']) as db:
                body = json.loads(db.execute('SELECT body FROM permits').fetchone()[0])
                self.assertEqual(body['text'], 'Reviewed context exclusively for '+domain)

    def test_existing_personal_galagoa_mapping_remains_global_without_selector(self):
        configs = self.domain_configs()
        mapping = dict(bridge_id='personal-discord-galagoa', project_key='galagoa', mapping_revision='pilot-v1',
                       owner_id='owner', guild_id='existing-guild', parent_channel_id='existing-channel')
        self.config.update(mapping=mapping, projects={'galagoa':str(self.source)},
                           routes=[dict(target='domain', project='galagoa')])
        self.fixture['mapping'] = mapping
        self.fixture['request']['origin'] = mapping
        self.save_config()
        self.update()
        with database(self.config['journal']) as db:
            db.execute("UPDATE lanes SET project='galagoa'")
        before = self.config_path.read_bytes()
        self.invoke()
        self.assertEqual(self.config_path.read_bytes(), before)
        permit = json.loads(self.rows('permits')[0][1])
        self.assertEqual((permit['project'], permit['target']), ('galagoa', 'domain'))
        for config in configs.values():
            self.assertFalse(Path(config['journal']).with_suffix('.opened').exists())

    def test_bound_dispatch_refuses_foreign_origins_in_both_directions(self):
        configs = self.domain_configs()
        for domain, config in configs.items():
            other = next(value for key, value in configs.items() if key != domain)
            with database(config['journal']) as db:
                fixture = json.loads(db.execute('SELECT body FROM fixture').fetchone()[0])
                fixture['request']['origin'] = other['mapping']
                db.execute('UPDATE fixture SET body=?', (json.dumps(fixture),))
            result = self.domain_call(domain, config, 'Not authorized')
            self.assertEqual(result.returncode, 1)
            self.assertIn('Request origin belongs to another bound domain', result.stderr)
            with database(config['journal']) as db:
                self.assertEqual(db.execute('SELECT * FROM intents').fetchall(), [])
        self.assertFalse((self.home/'state/pending-replies').exists())

    def test_bound_domain_refuses_shared_mate_and_foreign_state(self):
        configs = self.domain_configs()
        domain, config = next(iter(configs.items()))
        path = self.home/'config/discord'/domain/'integration.json'
        original = json.loads(path.read_text())
        for key, value, message in (
                ('routes', self.config['routes'], 'separate mapped mates'),
                ('egress', self.config['journal'], 'writable path belongs to another domain'),
                ('domain', 'foreign', 'domain/root mismatch')):
            path.write_text(json.dumps(dict(original, **{key:value})))
            result = self.domain_call(domain, config, 'Not authorized')
            self.assertEqual(result.returncode, 1)
            self.assertIn(message, result.stderr)
            self.assertFalse(Path(config['journal']).with_suffix('.opened').exists())
        path.write_text(json.dumps(original))

    def test_hook_cannot_consume_or_confirm_another_domains_permit(self):
        configs = self.domain_configs()
        permits = {}
        for domain, config in configs.items():
            result = self.domain_call(domain, config, 'Only '+domain+' question')
            self.assertEqual(result.returncode, 0, result.stderr)
            with database(config['journal']) as db:
                permits[domain] = db.execute('SELECT id,body,phase FROM permits').fetchone()
        for domain, config in configs.items():
            foreign = next(value for key, value in permits.items() if key != domain)
            target = config['routes'][0]['target']
            for copied in (False, True):
                if copied:
                    with database(config['journal']) as db:
                        db.execute('INSERT INTO permits VALUES(?,?,?)', foreign)
                for operation in (['send', target, target, str(self.home/'state'/(target+'.meta')), 'tmux'],
                                  ['confirm-send', 'local', '001.msg']):
                    result = subprocess.run([sys.executable, '-I', str(self.source/'bin/fm-discord-hook.py'), *operation],
                                            input='Only reviewed words', text=True, capture_output=True,
                                            env={**os.environ, 'FM_HOME':str(self.home), 'FM_DISCORD_DOMAIN':domain,
                                                 'FM_DISCORD_AUTH':foreign[0]})
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertIn('another bound route' if copied else 'Route permit lookup failed', result.stderr)
            with database(config['journal']) as db:
                self.assertEqual(db.execute('SELECT id,body,phase FROM permits WHERE id=?',
                                            (permits[domain][0],)).fetchone(), permits[domain])

    def test_domain_hook_refuses_cross_route_and_invalid_local_bindings(self):
        configs = self.domain_configs()
        (self.source/'bin/fm-backend.sh').write_text('fm_backend_target_matches_meta() { return 1; }\n')
        for domain, config in configs.items():
            other = next(value for key, value in configs.items() if key != domain)
            target = config['routes'][0]['target']
            foreign = other['routes'][0]['target']
            for route, authority, message in ((target, {}, None),
                    (foreign, {'FM_DISCORD_AUTH':'a'*32}, 'Route belongs to another domain')):
                result = subprocess.run([sys.executable, '-I', str(self.source/'bin/fm-discord-hook.py'),
                                         'send', route, route, str(self.home/'state'/(route+'.meta')), 'tmux'],
                                        input='Only reviewed local words', text=True, capture_output=True,
                                        env={**os.environ, 'FM_HOME':str(self.home), 'FM_DISCORD_DOMAIN':domain, **authority})
                self.assertEqual(result.returncode, int(message is not None), result.stderr)
                if message:
                    self.assertIn(message, result.stderr)
            self.assertFalse(Path(config['journal']).with_suffix('.opened').exists())
        for domain in ('', '../galagoa-new', '/galagoa-new', 'Galagoa', 'x'*49):
            self.invoke('Invalid trusted domain binding', env={'FM_DISCORD_DOMAIN':domain})
        domain, config = next(iter(configs.items()))
        path = self.home/'config/discord'/domain/'integration.json'
        path.write_text(json.dumps(dict(config, enabled=False)))
        self.invoke('enabled parent configuration required', env={'FM_DISCORD_DOMAIN':domain})
        path.unlink()
        path.symlink_to(self.config_path)
        self.invoke('Bound domain configuration required', env={'FM_DISCORD_DOMAIN':domain})

    def test_bound_hook_refuses_foreign_lifecycle_calls_without_permits(self):
        configs = self.domain_configs()
        (self.source/'bin/fm-backend.sh').write_text('fm_backend_target_matches_meta() { return 1; }\n')
        domain, bound = next(iter(configs.items()))
        sibling = next(value for key, value in configs.items() if key != domain)
        # Distinct roots are necessary to probe a foreign-only project, rather
        # than matching the bound fixture's deliberately shared source root.
        for index, config in enumerate((self.config, sibling)):
            project = self.world/('foreign-project-'+str(index))
            project.mkdir()
            config['projects'] = {'project':str(project)}
            path = self.config_path if config is self.config else self.home/'config/discord'/config['domain']/'integration.json'
            path.write_text(json.dumps(config))
            target = config['routes'][0]['target']
            metadata = str(self.home/'state'/(target+'.meta'))
            for operation, text in ((['send', target, target, metadata, 'remote'], 'Foreign question'),
                                    (['send', 'fm-'+target, target, metadata, 'tmux'], '/native-command'),
                                    (['spawn', 'new-task', str(project)], 'a'*64)):
                with self.subTest(domain=config.get('domain','global'), operation=operation):
                    result = subprocess.run([sys.executable, '-I', str(self.source/'bin/fm-discord-hook.py'), *operation],
                                            input=text, text=True, capture_output=True,
                                            env={**os.environ, 'FM_HOME':str(self.home), 'FM_DISCORD_DOMAIN':domain})
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertIn('Route belongs to another domain', result.stderr)
        self.assertFalse(Path(bound['journal']).with_suffix('.opened').exists())

    def test_discord_spawn_cannot_use_the_primary_project(self):
        config = self.config
        with database(config['journal']) as db:
            body = dict(project='project', target='worker', operation='new')
            db.execute('INSERT INTO permits VALUES(?,?,?)', ('a'*32, json.dumps(body), 'issued'))
        result = subprocess.run([sys.executable, '-I', str(self.source/'bin/fm-discord-hook.py'),
                                 'spawn', 'worker', str(self.source)], input='b'*64,
                                text=True, capture_output=True,
                                env={**os.environ, 'FM_HOME':str(self.home), 'FM_DISCORD_AUTH':'a'*32})
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn('route through the owning second mate', result.stderr)
        self.assertFalse(Path(config['journal']).with_suffix('.opened').exists())
        self.assertEqual(self.rows('permits')[0][2], 'issued')

    def test_bound_spawn_shared_project_refuses_with_or_without_authority(self):
        configs = self.domain_configs()  # Both domains and global map this source root.
        domain, config = next(iter(configs.items()))
        for authority in ({}, {'FM_DISCORD_AUTH':'0'*32}):
            result = subprocess.run([sys.executable, '-I', str(self.source/'bin/fm-discord-hook.py'),
                                     'spawn', config['routes'][0]['target'], str(self.source)],
                                    text=True, capture_output=True,
                                    env={**os.environ, 'FM_HOME':str(self.home), 'FM_DISCORD_DOMAIN':domain, **authority})
            self.assertEqual(result.returncode, 1)
            self.assertIn('route through the owning second mate via fm-discord-dispatch.py, not spawn here', result.stderr)
            self.assertNotIn('typed parent-issued lane permit', result.stderr)
            self.assertNotIn('Route belongs to another domain', result.stderr)

    def test_runner_cutover_document_shape_is_accepted(self):
        configs = self.domain_configs()
        for domain, config in configs.items():
            # cutover.py's parent document keeps these runner-only capability
            # advertisements in the same per-domain integration.json.
            config.update(capabilities={'reaction_associations':True},
                          peer_capabilities={'reaction_associations':True})
            for key in ('source_commit','source_digest'):
                config.pop(key, None)
            path = self.home/'config/discord'/domain/'integration.json'
            path.write_text(json.dumps(config))
            result = self.domain_call(domain, config, 'Only '+domain+' question')
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_malformed_bound_mapping_has_specific_refusal(self):
        configs = self.domain_configs()
        domain, config = next(iter(configs.items()))
        path = self.home/'config/discord'/domain/'integration.json'
        for mapping in ({'bridge_id':domain}, [], ['invalid'], None):
            path.write_text(json.dumps(dict(config, mapping=mapping)))
            result = self.domain_call(domain, config, 'No dispatch')
            self.assertEqual(result.returncode, 1)
            self.assertIn('Malformed bound integration mapping', result.stderr)
            self.assertFalse(Path(config['journal']).with_suffix('.opened').exists())

    def save_config(self):
        self.config_path.write_text(json.dumps(self.config))

    def update(self):
        with database(self.config['journal']) as db:
            db.execute('UPDATE fixture SET body=?',(json.dumps(self.fixture),))

    def rows(self,table):
        with database(self.config['journal']) as db:
            return db.execute('SELECT * FROM '+table).fetchall()

    def invoke(self,reason=None,words='Which option is available?',route='domain',ident=None,env=None,command=None,coding=False):
        result=subprocess.run([str(command or sys.executable),'-I',str(self.source/'bin/fm-discord-dispatch.py'),
                               *(['--coding'] if coding else []),ident or self.ident,route,words],
                              capture_output=True,text=True,timeout=25,
                              env={**os.environ,'FM_HOME':str(self.home),**(env or {})})
        self.assertEqual(result.stdout,'')
        if reason is None:
            send_stderr=self.home/'send-stderr'
            self.assertEqual(result.returncode,0,result.stderr+(send_stderr.read_text() if send_stderr.exists() else ''))
            self.assertEqual(result.stderr,'')
        else:
            self.assertEqual(result.returncode,1,result.stderr)
            self.assertIn(reason,result.stderr)
            self.assertNotIn(str(self.world),result.stderr)
            if words.strip() and len(words)>5:
                self.assertNotIn(words,result.stderr)
        self.assertFalse(list(self.package.rglob('__pycache__')))
        return result

    def refuse(self,reason,**kwargs):
        self.invoke(reason,**kwargs)
        self.assertEqual(self.rows('bindings'),[])
        self.assertEqual(self.rows('permits'),[])
        self.assertFalse((self.home/'state/delivered-words').exists())

    def test_exact_payload_and_automatic_bindings(self):
        words='Question with accents: caf\u00e9\nPreserve this trailing blank line.\n\n'
        self.invoke(words=words)
        self.assertEqual((self.home/'state/delivered-words').read_bytes(),words.encode())
        self.assertEqual(len(self.rows('bindings')),1)
        binding=json.loads(self.rows('bindings')[0][1])
        self.assertEqual(binding['scope_digest'],'a'*64)
        self.assertEqual(self.rows('lanes')[0][2],'active')
        self.assertEqual(self.rows('permits')[0][2],'confirmed')
        self.assertEqual(self.rows('intents')[0][1],'confirmed')
        self.assertEqual(len(list((self.home/'state/pending-replies').iterdir())),1)

    def test_coding_dispatch_binds_exact_words_to_mapped_owner(self):
        self.fixture['kind']='coding'
        self.update()
        words='Please make the approved change.\n'
        self.invoke(words=words,coding=True)
        self.assertEqual((self.home/'state/send-target').read_text(),'domain')
        self.assertEqual((self.home/'state/delivered-words').read_bytes(),words.encode())
        binding=json.loads(self.rows('bindings')[0][1])
        self.assertEqual((binding['work_id'],binding['kind'],binding['scope_digest']),('domain','coding','a'*64))
        self.assertFalse((self.home/'spawn-called').exists())
        self.assertFalse((self.world/'egress.published').exists())

    def test_local_owner_registered_through_path_alias_receives_request(self):
        alias=self.world/'mate-alias'
        alias.symlink_to(self.mate, target_is_directory=True)
        registry=self.home/'data/secondmates.md'
        registry.write_text(registry.read_text().replace(str(self.mate),str(alias)))
        words='Question for the local owner.'
        self.invoke(words=words)
        self.assertEqual((self.home/'state/send-target').read_text(),'domain')
        self.assertEqual((self.home/'state/delivered-words').read_text(),words)
        self.assertEqual(self.rows('intents')[0][1],'confirmed')
        self.assertFalse((self.world/'egress.published').exists())

    def test_legacy_local_owner_without_home_field_receives_request(self):
        meta=self.home/'state/domain.meta'
        meta.write_text(f'kind=secondmate\nworktree={self.mate}\nspawn_gen=endpoint-gen\n')
        self.invoke()
        self.assertEqual((self.home/'state/send-target').read_text(),'domain')
        self.assertEqual(self.rows('intents')[0][1],'confirmed')

    def test_unregistered_owner_gets_no_work_reply_in_original_channel(self):
        (self.home/'data/secondmates.md').write_text('# Registered second mates\n')
        self.assert_unavailable()

    def test_registry_lookup_failure_stays_private(self):
        registry=self.home/'data/secondmates.md'
        original=registry.read_text()
        for entries in (original*2, '- domain - malformed\n', '- other - malformed\n'):
            with self.subTest(entries=entries):
                registry.write_text(entries)
                self.refuse('owner registration or identity could not be verified; reconcile privately')
                self.assertFalse((self.world/'egress.published').exists())
        registry.unlink()
        self.refuse('owner registration or identity could not be verified; reconcile privately')
        self.assertFalse((self.world/'egress.published').exists())

    def register_remote_owner(self):
        self.fixture['remote']=True
        self.update()
        registry = self.home/'data/secondmates.md'
        registry.write_text(f'- domain - Domain work (host: remote; root: /remote/root; home: {self.home}; '
                            'scope: domain; projects: project; added 2026-01-01)\n')
        (self.home/'state/domain.meta').write_text(
            f'window=remote:domain\nkind=secondmate\nendpoint_task_id=domain\nremote_host=remote\nremote_root=/remote/root\n'
            'harness=pi\nremote_backend=rex\nremote_rex_session_id=session:01234567-89ab-cdef-0123-456789abcdef\n'
            'remote_rex_server=unix:///remote/rex.sock\n'
            'remote_target=01234567-89ab-cdef-0123-456789abcdef:fedcba98-7654-3210-fedc-ba9876543210\n'
            f'home={self.home}\nworktree={self.home}\n')

    def test_same_path_remote_owner_without_spawn_generation_receives_marked_request(self):
        self.register_remote_owner()
        fixture_bin = self.source/'bin'
        for name in ('fm-pending-reply-lib.sh','fm-backend.sh','fm-remote-secondmate-control.sh'):
            shutil.copy2(production_bin/name,fixture_bin/name)
        subprocess.run(['git','-C',str(self.source),'add','bin/fm-remote-secondmate-control.sh'],check=True)
        for path in production_bin.glob('fm-*.sh'):
            if not (fixture_bin/path.name).exists():
                (fixture_bin/path.name).symlink_to(path)
        (fixture_bin/'fm-send-real.sh').symlink_to(production_bin/'fm-send.sh')
        (fixture_bin/'fm-send.sh').write_text('''#!/bin/bash
set -eu
FM_GATE_REFUSE_BYPASS=1 FM_SSH_BIN="${0%/*}/fake-ssh" \\
  exec /bin/bash "${0%/*}/fm-send-real.sh" "$@" 2>"$FM_HOME/send-stderr"
''')
        transport = fixture_bin/'fake-ssh'
        transport.write_text(f'#!{sys.executable}\n'+'''import base64, os, sys
from pathlib import Path
args = sys.argv[1:]
i = args.index('--')
assert args[i+1:i+4] == ['remote', 'fm-remote-entrypoint.sh', '1']
assert 'ForwardAgent=no' in args[:i] and 'SendEnv=-*' in args[:i]
home = Path(os.environ['FM_HOME'])
assert os.environ['HOME'] == str(home.parent/'operator')
assert os.environ['SSH_AUTH_SOCK'] == str(home.parent/'agent.sock')
root, remote_home, payload = (base64.b64decode(arg) for arg in args[i+4:])
assert (root, remote_home) == (b'/remote/root', os.fsencode(home))
assert payload == b'fm-remote-secondmate-control.sh\\0send-stdin\\0domain\\0'
with (home/'ssh-attempts').open('a') as log:
    log.write('send\\n')
(home/'remote-send').write_bytes(sys.stdin.buffer.read())
''')
        transport.chmod(0o755)
        env={'HOME':str(self.world/'operator'),'SSH_AUTH_SOCK':str(self.world/'agent.sock')}
        words='Approved remote question.\n\n'
        self.invoke(words=words,env=env)
        binding=json.loads(self.rows('bindings')[0][1])
        expected=f"[fm-from-firstmate]\u2063corr={binding['correlation']} {words}"
        self.assertEqual((self.home/'remote-send').read_bytes(),expected.encode())
        self.assertEqual((self.home/'ssh-attempts').read_text(),'send\n')
        self.assertEqual(self.rows('intents')[0][1],'confirmed')
        self.assertFalse((self.world/'egress.published').exists())

    def test_remote_hook_binding_refusal_gets_channel_reply(self):
        self.register_remote_owner()
        self.assert_hook_fence_reply()

    def assert_unavailable(self):
        self.refuse('no-work answer published')
        self.assertFalse((self.home/'state/pending-replies').exists())
        self.assert_unavailable_reply()

    def assert_unavailable_reply(self):
        self.assertFalse((self.home/'spawn-called').exists())
        receipt=json.loads((self.world/'egress.published').read_text())
        self.assertEqual(receipt['origin'],self.fixture['request']['origin'])
        self.assertIn('no work was started',receipt['text'])

    def test_repeat_does_not_mint_replacement_authority(self):
        self.invoke()
        before={table:self.rows(table) for table in ('bindings','permits','intents')}
        correlations=list((self.home/'state/pending-replies').iterdir())
        self.invoke('existing dispatch intent')
        self.assertEqual({table:self.rows(table) for table in before},before)
        self.assertEqual(list((self.home/'state/pending-replies').iterdir()),correlations)

    def test_expired_readiness_refuses_before_correlation_creation(self):
        self.fixture['expires']=0
        self.update()
        self.refuse('readiness expired')
        self.assertFalse((self.home/'state/pending-replies').exists())

    def test_non_dispatchable_lane_refuses(self):
        for phase in ('active','finished','deferred','withdrawn'):
            with self.subTest(phase=phase),database(self.config['journal']) as db:
                db.execute('UPDATE lanes SET phase=?',(phase,))
                db.commit()
                self.refuse('queued lane before admission')
        self.assertFalse((self.home/'state/pending-replies').exists())

    def test_existing_intent_in_any_phase_refuses(self):
        for phase in ('prepared','unknown','confirmed'):
            with self.subTest(phase=phase),database(self.config['journal']) as db:
                db.execute('INSERT OR REPLACE INTO intents VALUES(?,?)',(self.ident,phase))
                db.commit()
                self.refuse('existing dispatch intent')
        self.assertFalse((self.home/'state/pending-replies').exists())

    def test_source_status_fields_are_optional_and_do_not_fence(self):
        self.config['source_commit']='old'
        self.config.pop('source_digest')
        self.save_config()
        self.invoke()

    def test_escaping_package_root_refuses_before_import_or_journal(self):
        (self.package/'personal_discord/routing.py').write_text('raise AssertionError("must not import")')
        (self.world/'code').mkdir()
        (self.world/'code/current').symlink_to(self.package)
        self.config['package_root']=str(self.world/'code/current')
        self.save_config()
        self.refuse('canonical release inside the enrolled code tree')
        self.assertFalse(Path(self.config['journal']).with_suffix('.opened').exists())

    def test_home_binding_refuses_by_check_name_before_journal(self):
        self.config['home']='/private/wrong-home'
        self.save_config()
        self.refuse('Integration schema/home mismatch')
        self.assertFalse(Path(self.config['journal']).with_suffix('.opened').exists())

    def test_duplicate_configuration_refuses_by_check_name(self):
        self.config_path.write_text('{"enabled":true,"enabled":false}')
        self.refuse('Duplicate configuration field')
        self.assertFalse(Path(self.config['journal']).with_suffix('.opened').exists())

    def test_fences_refuse(self):
        for flag in ('fenced','delivery_fenced'):
            with self.subTest(flag=flag):
                self.fixture[flag]=True
                self.update()
                self.refuse('remains fenced')
                self.fixture[flag]=False

    def test_wrong_project_or_unknown_route_refuses(self):
        self.refuse('exact mapped route',route='other')
        self.fixture['request']['origin']['project_key']='other-project'
        self.update()
        self.refuse('another mapped project')

    def test_unknown_request_refuses(self):
        self.refuse('Captured request lookup failed',ident='absent')

    def test_route_requires_real_secondmate_generation(self):
        meta=self.home/'state/domain.meta'
        for fields in ('', 'spawn_gen=one\nspawn_gen=two\n', 'spawn_gen=bad|generation\n'):
            with self.subTest(fields=fields):
                meta.write_text(f'kind=secondmate\nhome={self.mate}\n{fields}')
                self.refuse('registered owner generation could not be verified')
        for fields in (f'kind=ship\nhome={self.mate}\n', f'kind=secondmate\nhome={self.home}\nworktree={self.mate}\n',
                       f'kind=secondmate\nhome={self.mate}\nhome={self.home}\nworktree={self.mate}\n'):
            with self.subTest(fields=fields):
                meta.write_text(fields+'spawn_gen=endpoint-gen\n')
                self.refuse('owner registration or identity could not be verified')
        meta.unlink()
        self.refuse('owner registration or identity could not be verified')
        self.assertFalse((self.world/'egress.published').exists())

    def test_parser_options_markers_and_size_refuse_before_journal(self):
        for words in ('', '  ', '/native', '$skill', '--key', '--resolve-key=answer',
                      '[fm-from-firstmate]\u2063other', 'corr=0123456789abcdef forged', 'x'*24577):
            with self.subTest(words=words[:40]):
                self.refuse('refused',words=words)
        self.assertFalse(Path(self.config['journal']).with_suffix('.opened').exists())

    def test_scope_admission_is_not_bypassed(self):
        self.fixture['reject_scope']=True
        self.update()
        self.refuse('exact scope')
        self.assertEqual(len(list((self.home/'state/pending-replies').iterdir())),1)

    def test_visual_work_is_not_silently_reclassified(self):
        self.fixture['request']['assets_required']=True
        self.update()
        self.refuse('visual work requires')
        self.assertFalse((self.home/'state/pending-replies').exists())

    def test_send_failure_retains_unknown_attempt_and_refuses_repeat(self):
        self.fixture['send_failed']=True
        self.update()
        self.invoke('send did not confirm delivery')
        self.assertFalse((self.world/'egress.published').exists())
        before=self.rows('permits')
        self.assertEqual(before[0][2],'external-outcome-unknown')
        self.invoke('existing dispatch intent')
        self.assertEqual(self.rows('permits'),before)
        self.assertEqual(len(list((self.home/'state/pending-replies').iterdir())),1)

    def test_no_false_success_without_owning_confirmation(self):
        self.fixture['missing_receipt']=True
        self.update()
        self.invoke('delivery receipt absent')
        self.assertEqual(self.rows('permits')[0][2],'external-outcome-unknown')

    def test_reregistration_during_owner_lookup_does_not_adopt_replacement(self):
        self.fixture['reregistered']=True
        self.update()
        replacement=self.world/'replacement-mate'
        replacement.mkdir()
        registry=self.home/'data/secondmates.md'
        registry.with_suffix('.next').write_text(registry.read_text().replace(str(self.mate),str(replacement)))
        (self.home/'state/domain.next').write_text(f'kind=secondmate\nhome={replacement}\nspawn_gen=replacement-gen\n')
        with (self.source/'bin/fm-secondmate-registry-lib.sh').open('a') as lib:
            lib.write('''
owner_meta_field=$(declare -f secondmate_registry_meta_field)
eval "${owner_meta_field/#secondmate_registry_meta_field/fixture_meta_field}"
secondmate_registry_meta_field() {
    fixture_meta_field "$@" || return
    if [ "$2" = home ] && [ -f "$FM_HOME/state/domain.next" ]; then
        mv "$FM_HOME/data/secondmates.next" "$FM_HOME/data/secondmates.md" &&
        mv "$FM_HOME/state/domain.next" "$FM_HOME/state/domain.meta"
    fi
}
''')
        self.invoke('no-work answer published')
        self.assertIn(str(replacement),registry.read_text())
        self.assertEqual(json.loads(self.rows('permits')[0][1])['endpoint_generation'],'endpoint-gen')
        self.assertEqual(self.rows('permits')[0][2],'issued')
        self.assertFalse((self.home/'state/delivered-words').exists())
        self.assert_unavailable_reply()

    def test_local_hook_generation_refusal_gets_channel_reply(self):
        self.assert_hook_fence_reply()

    def assert_hook_fence_reply(self):
        self.fixture['changed_identity']=True
        self.update()
        self.invoke('no-work answer published')
        self.assertEqual(self.rows('permits')[0][2],'issued')
        correlation=json.loads(self.rows('bindings')[0][1])['correlation']
        self.assertFalse((self.home/'state/pending-replies'/correlation).exists())
        self.assertFalse((self.home/'state/delivered-words').exists())
        self.assert_unavailable_reply()

    def test_unrelated_send_rejection_stays_private(self):
        self.fixture['rejected_before_hook']=True
        self.update()
        self.invoke('send did not confirm delivery; reconcile before retry')
        self.assertEqual(self.rows('permits')[0][2],'issued')
        self.assertFalse((self.world/'egress.published').exists())
        self.assertFalse((self.home/'spawn-called').exists())

    def test_exact_owner_route_is_valid_with_another_route_for_same_project(self):
        self.config['routes'].insert(0,dict(target='coordination',project='project'))
        self.save_config()
        self.invoke()
        self.assertEqual((self.home/'state/send-target').read_text(),'domain')

    def test_ambient_overrides_are_not_child_authority(self):
        self.invoke(env={'FM_STATE_OVERRIDE':'/wrong-state','FM_ROOT_OVERRIDE':'/wrong-source',
                         'FM_DISCORD_AUTH':'untrusted','FM_PENDING_REPLY_EXISTING_CORR':'untrusted',
                         'FM_SEND_EXPECTED_SPAWN_GEN':'wrong-generation'})
        self.assertEqual(self.rows('permits')[0][2],'confirmed')

    def test_supervision_authority_survives_child_environment_sanitation(self):
        self.fixture['check_actor']=True
        self.update()
        self.invoke(env={'FM_SUPERVISION_ACTOR':'branch','PI_CODING_AGENT':'1'})

    def test_gate_agent_cannot_dispatch(self):
        self.refuse('parent lifecycle authority',env={'NO_MISTAKES_GATE':'1','FM_GATE_REFUSE_BYPASS':''})
        self.assertFalse(Path(self.config['journal']).with_suffix('.opened').exists())

    def test_disabled_absent_and_symlink_config_refuse_before_journal(self):
        self.config['enabled']=False
        self.save_config()
        self.refuse('enabled parent configuration')
        self.config_path.unlink()
        self.refuse('regular parent configuration')
        other=self.world/'other-config'
        other.write_text(json.dumps(self.config))
        self.config_path.symlink_to(other)
        self.refuse('regular parent configuration')
        self.assertFalse(Path(self.config['journal']).with_suffix('.opened').exists())

    def test_pinned_interpreter_reexec_keeps_dispatch_entrypoint(self):
        python=next((path for path in (shutil.which('python3.12'),'/usr/bin/python3',shutil.which('python3'))
                     if path and Path(path).is_file() and Path(path).resolve()!=Path(sys.executable).resolve()),None)
        if python is None:
            self.skipTest('no alternate Python interpreter installed')
        self.invoke(command=python)
        self.assertEqual(self.rows('permits')[0][2],'confirmed')


unittest.main(argv=['discord-dispatch'],verbosity=2)
PY
pass 'Discord dispatch: exact payload, automatic binding, isolation, receipt and refusal paths'
