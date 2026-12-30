#!/usr/bin/env bash
# #37 black-box type guards and explicit family repair. No live platform writes.
set -euo pipefail
unset PYTHONOPTIMIZE  # The URL checks and require() below use Python assertions.
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
python3 - "$ROOT" <<'PY'
import os,sys,tempfile,pathlib,subprocess,json,shutil
root=pathlib.Path(sys.argv[1]); ops=root/'scripts/git-ops.sh'
script_text=ops.read_text()
target_fn=script_text.index('require_issue_target()')
glab_start=script_text.index('    glab)', target_fn)
glab_end=script_text.index('    tea)', glab_start)
glab_block=script_text[glab_start:glab_end]
glab_code='\n'.join(line for line in glab_block.splitlines() if not line.lstrip().startswith('#'))
assert '/-/issues/' in glab_code, 'glab target matcher must keep Issues URLs'
assert '/-/work_items/' in glab_code, 'glab target matcher must accept Work Items URLs'
assert '/-/merge_requests/' in glab_code, 'glab target matcher must still detect MR URLs'
print('PASS glab target matcher covers Issues + Work Items + Merge Requests URLs')
with tempfile.TemporaryDirectory() as td:
 w=pathlib.Path(td); bins=w/'bin';bins.mkdir()
 stub=root/'test/fixtures/issue_target_cli.py'
 for name in ['gh','glab','tea']:
  p=bins/name
  shutil.copyfile(stub,p)
  p.chmod(0o755)
 repos={}
 for name,url in [('gh','https://github.com/o/r.git'),('glab','https://gitlab.com/o/r.git'),('tea','https://gitea.example.com/o/r.git')]:
  r=w/name;r.mkdir();subprocess.run(['git','init','-q',str(r)],check=True);subprocess.run(['git','-C',str(r),'remote','add','origin',url],check=True);repos[name]=r
 count=0
 def probe(tool,args,labels=(),role='planner',target='issue',mode='ok',event=False):
  for name,value in [('state',''.join(s+'\n' for s in labels)),('calls',''),('changes',''),('reads','0')]: (w/name).write_text(value)
  env=dict(os.environ,PATH=str(bins)+os.pathsep+os.environ['PATH'],ILOOP_FIXTURE_DIR=str(w),TARGET=target,MODE=mode)
  env.pop('GIT_OPS_ROLE',None);env.pop('ILOOP_EVENTS_FD',None)
  cmd=['/bin/bash',str(ops)]+(['--role',role] if role is not None else [])+args
  if event:
   env['ILOOP_EVENTS_FD']='3'
   # Caller-opened fd3, event log is fixture-only temporary output.
   wrapped=['/bin/bash','-c','exec 3>"$1"; shift; exec "$@"','fixture',str(w/'events'),*cmd]
  else:wrapped=cmd
  cp=subprocess.run(wrapped,cwd=repos[tool],env=env,text=True,capture_output=True)
  writes=[json.loads(x) for x in (w/'changes').read_text().splitlines()]
  calls=[json.loads(x) for x in (w/'calls').read_text().splitlines()]
  return cp,set((w/'state').read_text().splitlines()),writes,calls
 def require(ok,msg,cp=None):
  global count
  assert ok,(msg,cp.stdout if cp else '',cp.stderr if cp else '')
  count+=1
 # A crashed or misrouted stub would also prevent writes. Check its actual
 # responses before relying on the rejection cases below.
 def tea_rows(mode):
  cmd=[sys.executable,str(stub),'tea','issues','42','--output','json','--fields','index,url']
  env=dict(os.environ,TARGET='issue',MODE=mode)
  out=subprocess.check_output(cmd,cwd=w,env=env,text=True)
  return [json.loads(line) for line in out.splitlines()]

 normal, = tea_rows('ok')
 require(normal.get('index') == '42' and normal['url'].endswith('/issues/42'), f'tea Issue metadata: {normal}')
 wrong, = tea_rows('wrong-number')
 require(wrong['index'] != '42' and wrong['url'].endswith('/issues/'+wrong['index']), 'tea wrong-number')
 missing, = tea_rows('wrong-kind')
 require('index' not in missing and missing['url'] == normal['url'], 'tea wrong-kind must omit index')
 first, second = tea_rows('extra-row')
 require(first['index'] == 42 and second['index'] != 42, 'tea extra-row must include the requested issue')

 keep=['riper-retry-2','riper-claimed','business','pinned']
 for tool in repos:
  for args in [['issue','priority','1','p2'],['issue','status','1','riper-plan'],['issue','retry','1','incr'],['issue','retry','1','reset','--confirm-reset','1'],['issue','priority','1','none'],['issue','status','1','none']]:
   role='reviewer' if args[-1]=='incr' else 'planner'
   for target in ['pr','pr-fallback','unknown','unavailable']:
    cp,l,wr,ca=probe(tool,args,role=role,target=target)
    require(cp.returncode!=0 and not wr,f'{tool} rejects {target} before writes {args}',cp)
    if target in ['pr','pr-fallback']:require('Pull Request' in cp.stderr,f'{tool} PR diagnosis',cp)
  # #120. Exercise the target gate above with a valid confirmation, then
  # check missing authorization and missing roles independently.
  for role,opts in [(None,['incr']),(None,['reset','--confirm-reset','1']),
                    ('bad',['reset','--confirm-reset','1']),('planner',['incr']),
                    ('developer',['incr']),('reviewer',['reset']),('reviewer',['reset','--confirm-reset']),
                    ('reviewer',['reset','--confirm-reset','2'])]:
   cp,l,wr,ca=probe(tool,['issue','retry','1',*opts],keep,role=role)
   require(cp.returncode!=0 and l==set(keep) and not wr and not ca,
           f'{tool} refuses {role} {opts} before remote call',cp)
   if role=='reviewer':
    require('reset --confirm-reset 1' in cp.stderr, f'{tool} reset migration hint',cp)
  for role in (None,'developer'):
   cp,l,wr,ca=probe(tool,['issue','label','1','remove','RIPER-RETRY-2'],keep,role=role)
   require(cp.returncode!=0 and not wr, f'{tool} direct retry removal denied {role}',cp)
  for args in [['issue','priority','1','p2'],['issue','status','1','riper-plan']]:
   cp,l,wr,ca=probe(tool,args)
   require(cp.returncode==0 and wr[-1][0]=='add',f'{tool} positive Issue permits normal set',cp)
  cp,l,wr,ca=probe(tool,['issue','priority','1','none'],['P0','p1','P3',*keep])
  require(cp.returncode==0 and l==set(keep),f'{tool} priority clear preserves other families',cp)
  for role,states in [('planner',['RIPER-RESEARCH','riper-innovation','riper-plan']),('developer',['riper-execute','RIPER-REVIEW','riper-blocked']),('reviewer',['riper-plan','RIPER-VERIFIED','riper-blocked'])]:
   cp,l,wr,ca=probe(tool,['issue','status','1','none'],[*states,'p1',*keep],role=role)
   require(cp.returncode==0 and l==set(['p1',*keep]),f'{tool} status clear {role}',cp)
  for role in ['developer','reviewer',None,'bad']:
   cp,l,wr,ca=probe(tool,['issue','priority','1','none'],['p1'],role=role)
   require(cp.returncode!=0 and not wr,f'{tool} priority clear denies {role}',cp)
  for role in [None,'bad','planner','developer','reviewer']:
   cp,l,wr,ca=probe(tool,['issue','status','1','none'],['riper-research','riper-review','riper-verified'],role=role)
   require(cp.returncode!=0 and not wr,f'{tool} mixed unauthorized states atomic precheck {role}',cp)
  cp,l,wr,ca=probe(tool,['issue','priority','1','none'],keep)
  require(cp.returncode==0 and not wr and l==set(keep),f'{tool} empty clear idempotent',cp)
  for mode in ['read-fail','readback-fail','delete-fail','retained']:
   cp,l,wr,ca=probe(tool,['issue','priority','1','none'],['p1',*keep],mode=mode)
   require(cp.returncode!=0 and '已清空' not in cp.stdout,f'{tool} clear {mode} no false success',cp)
   if mode=='read-fail':require(not wr,f'{tool} initial read failure no writes',cp)
   if mode=='delete-fail':require(len(wr)==1,f'{tool} no removal replay',cp)
  cp,l,wr,ca=probe(tool,['issue','retry','1','get'],['riper-retry-2'],target='unavailable')
  views=[c for c in ca if c[1] in ('issue','pr','issues')]
  require(cp.returncode==0 and cp.stdout.strip()=='2' and not wr and views
          and all('labels' in c or any('__ILOOP_LABELS_OK__' in arg for arg in c) for c in views),
          f'{tool} retry get must only read labels: {views}',cp)
  for value in ['0','00','-1','1x','https://example.com/issues/1']:
   cp,l,wr,ca=probe(tool,['issue','priority',value,'p1'])
   require(cp.returncode!=0 and not wr and not ca,f'{tool} rejects malformed target {value}',cp)
  cp,l,wr,ca=probe(tool,['issue','label','1','remove','p1'])
  require(cp.returncode!=0 and 'none' in cp.stderr and not wr,f'{tool} direct remove points to explicit clear',cp)
  cp,l,wr,ca=probe(tool,['issue','priority','1','none'],['p1'],event=True)
  evt=json.loads((w/'events').read_text());require(cp.returncode==0 and evt['result']=='success',f'{tool} clear event success compatible',cp)
  cp,l,wr,ca=probe(tool,['issue','status','1','riper-plan'],target='pr',event=True)
  evt=json.loads((w/'events').read_text());require(cp.returncode!=0 and evt['result']=='failed' and evt['rule']=='unknown' and evt['side_effects']=='none' and evt['checkpoint']=='requested',f'{tool} type refusal event does not invent role blame',cp)
 cp,l,wr,ca=probe('gh',['issue','priority','1','none'],['p1'],mode='delete-fail',event=True)
 evt=json.loads((w/'events').read_text());require(cp.returncode!=0 and evt['result']=='failed' and evt['side_effects']=='unknown','first failed removal must not assert known partial completion',cp)
 cp,l,wr,ca=probe('gh',['issue','priority','1','none'],['p0','p1'],mode='delete-second',event=True)
 evt=json.loads((w/'events').read_text());require(cp.returncode!=0 and evt['result']=='partial' and evt['side_effects']=='unknown' and len(wr)==2 and l=={'p1'},'confirmed earlier removal then failure reports partial without replay',cp)
 for mode in ['wrong-number','wrong-kind','extra-row']:
  cp,l,wr,ca=probe('tea',['issue','priority','1','p1'],mode=mode)
  require(cp.returncode!=0 and not wr and '无法确认 #1 是 Issue' in cp.stderr,
          f'tea {mode} malformed typed metadata fails closed',cp)
 print(f'PASS {count} assertions: Issue type, scoped clearing, failure safety, events; gh/glab/tea fixtures')
PY
