#!/usr/bin/env python3
# Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
#
#  contract-conformance.py -- validate the machine contracts against the
#  running binary.
#
#  Checks every `mad contract` document structurally, runs the offline
#  commands plus one SQLite report refresh, validates each success and failure
#  envelope against its command-specific schema, proves the validator rejects
#  mutated responses, and checks that the parser enforces the operands and
#  required options the input schema declares.
#
#  Usage:
#    python3 CLI/Tests/contract-conformance.py /path/to/mad

import json, subprocess, sys, os, tempfile, shutil, re

if len(sys.argv) != 2:
    print('usage: contract-conformance.py /path/to/mad', file=sys.stderr)
    sys.exit(2)

MAD = sys.argv[1]
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
WORK = tempfile.mkdtemp(prefix='mad-contract-')
failures=[]

def run(args, env=None, stdin=None):
    e=dict(os.environ); e.pop('MAD_CLI_MESSAGES', None)
    if env: e.update(env)
    p=subprocess.run([MAD]+args, capture_output=True, text=True, input=stdin, env=e, timeout=120)
    return p

def typename(x):
    if x is None: return 'null'
    if isinstance(x,bool): return 'boolean'
    if isinstance(x,int): return 'integer'
    if isinstance(x,float): return 'number'
    if isinstance(x,str): return 'string'
    if isinstance(x,list): return 'array'
    if isinstance(x,dict): return 'object'
    return type(x).__name__

def validate(inst, schema, path='$'):
    errs=[]
    if schema is True or schema is None: return errs
    if 'anyOf' in schema:
        branches=[validate(inst,b,path) for b in schema['anyOf']]
        if all(b for b in branches):
            errs.append(f'{path}: no anyOf branch matched: {[b[:2] for b in branches]}')
    if 'oneOf' in schema:
        ok=sum(1 for b in schema['oneOf'] if not validate(inst,b,path))
        if ok!=1: errs.append(f'{path}: oneOf matched {ok}')
    if 'const' in schema and inst != schema['const']:
        errs.append(f'{path}: expected const {schema["const"]!r}, got {inst!r}')
    if 'enum' in schema and inst not in schema['enum']:
        errs.append(f'{path}: {inst!r} not in enum {schema["enum"]}')
    t=schema.get('type')
    if t is not None:
        ts=t if isinstance(t,list) else [t]
        actual=typename(inst)
        ok=False
        for tt in ts:
            if tt==actual: ok=True
            elif tt=='number' and actual=='integer': ok=True
        if not ok: errs.append(f'{path}: type {actual} not {ts}')
    if isinstance(inst,dict) and t in (None,'object'):
        for req in schema.get('required',[]):
            if req not in inst: errs.append(f'{path}: missing required {req!r}')
        for k,v in inst.items():
            if k in schema.get('properties',{}):
                errs += validate(v, schema['properties'][k], f'{path}.{k}')
            elif schema.get('additionalProperties') is False:
                errs.append(f'{path}: unexpected property {k!r}')
    if isinstance(inst,list) and t in (None,'array'):
        item=schema.get('items')
        if item is not None:
            for i,v in enumerate(inst):
                errs += validate(v,item,f'{path}[{i}]')
    if isinstance(inst,str) and 'pattern' in schema:
        if re.search(schema['pattern'],inst) is None:
            errs.append(f'{path}: {inst!r} does not match {schema["pattern"]}')
    if isinstance(inst,(int,float)) and not isinstance(inst,bool):
        if 'minimum' in schema and inst < schema['minimum']:
            errs.append(f'{path}: {inst} < minimum {schema["minimum"]}')
    return errs

def load_contracts():
    p=run(['contract','--json'])
    assert p.returncode==0, p.stderr
    d=json.loads(p.stdout)
    return {c['path']:c for c in d['commands']}

def check_result(label,args,contracts,kind='success',stdin=None,fail_status=None):
    p=run(args,stdin=stdin)
    if kind=='success' and p.returncode!=0:
        failures.append(f'{label}: exit {p.returncode}; stderr={p.stderr[:200]}')
        return None
    if kind=='failure' and (p.returncode==0 or fail_status is not None and p.returncode!=fail_status):
        failures.append(f'{label}: expected failure exit {fail_status}, got {p.returncode}; stderr={p.stderr[:200]}')
    try:
        obj=json.loads(p.stdout)
    except Exception as ex:
        failures.append(f'{label}: stdout is not one JSON object: {ex}; {p.stdout[:200]!r}')
        return None
    cmd=args[0] if args[0] not in ('--json','--version') else 'version'
    if args[:2]==['formats','list']: cmd='formats list'
    if args[:2]==['formats','show']: cmd='formats show'
    if args[:2]==['locales','list']: cmd='locales list'
    if args[:2]==['sources','list']: cmd='sources list'
    if args[:2]==['sources','show']: cmd='sources show'
    if args[:2]==['sources','test']: cmd='sources test'
    if args[:2]==['sources','schema']: cmd='sources schema'
    if args[:2]==['credentials','status']: cmd='credentials status'
    if args[:2]==['credentials','list']: cmd='credentials list'
    if args[:2]==['credentials','check']: cmd='credentials check'
    c=contracts.get(cmd)
    if c is None:
        failures.append(f'{label}: no contract for {cmd}')
        return obj
    schema=c[kind]
    errs=validate(obj,schema)
    if errs: failures.append(f'{label}: {errs[:5]}')
    return obj

contracts=load_contracts()
# Structural checks for all contracts.
for path,c in contracts.items():
    if not isinstance(c.get('input'),dict): failures.append(f'contract {path}: input not object')
    if not isinstance(c.get('success'),dict): failures.append(f'contract {path}: success not object')
    if not isinstance(c.get('failure'),dict): failures.append(f'contract {path}: failure not object')
    for req in c['input'].get('required',[]):
        if req not in c['input'].get('properties',{}): failures.append(f'contract {path}: required {req} not a property')
    for req in c.get('requiredOptions',[]):
        if req not in c['input'].get('properties',{}): failures.append(f'contract {path}: required option {req} not a property')
        if req not in c['input'].get('required',[]): failures.append(f'contract {path}: required option {req} not required in input')
if 'store' not in contracts.get('credentials add',{}).get('input',{}).get('properties',{}):
    failures.append('contract credentials add: --store is missing')
def exclusive_group(path,pair):
    return any(set(pair) <= set(group) for group in contracts.get(path,{}).get('input',{}).get('x-mutually-exclusive',[]))
for path,pair in {'run':['bindings','against'],'query':['query','root'],
                  'export':['cached','store'],'export':['cached','prompt'],
                  'export':['generation','transport']}.items():
    if not exclusive_group(path,pair):
        failures.append(f'contract {path}: {pair} is enforced but not declared exclusive')
if any('store' in group and 'credentials-stdin' in group for group in
       contracts.get('credentials add',{}).get('input',{}).get('x-mutually-exclusive',[])):
    failures.append('contract credentials add: --store is declared an input mode')
for path,names in {'credentials link':['source','profile'],'credentials uses':['profile'],
                   'credentials rotate':['profile','if-revision'],
                   'credentials enable':['profile','if-revision'],
                   'credentials disable':['profile','if-revision'],
                   'credentials delete':['profile','if-revision'],
                   'export':['format'],'write':['out']}.items():
    if contracts.get(path,{}).get('requiredOptions') != names:
        failures.append(f'contract {path}: requiredOptions is {contracts.get(path,{}).get("requiredOptions")}, expected {names}')

demo=os.path.join(WORK,'demo')
check_result('demo',['demo','--out',demo,'--json'],contracts)
prog=os.path.join(demo,'balance.madql'); bind=os.path.join(demo,'sources.json')
check_result('version',['version','--json'],contracts)
check_result('capabilities',['capabilities','--json'],contracts)
check_result('contract',['contract','--json'],contracts)
check_result('doctor',['doctor','--json'],contracts)
check_result('formats list',['formats','list','--json'],contracts)
check_result('formats show',['formats','show','csv','--json'],contracts)
check_result('formats show row',['formats','show','table','--json'],contracts)
check_result('formats show ndjson',['formats','show','ndjson','--json'],contracts)
check_result('locales list',['locales','list','--json'],contracts)
check_result('sources list',['sources','list','--bindings',bind,'--json'],contracts)
check_result('sources show',['sources','show','billing','--bindings',bind,'--json'],contracts)
check_result('sources schema',['sources','schema','billing','--bindings',bind,'--json'],contracts)
check_result('sources test',['sources','test','billing','--bindings',bind,'--json'],contracts)
check_result('run',['run',prog,'--bindings',bind,'--json'],contracts)
check_result('run to file',['run',prog,'--bindings',bind,'--json','--out',os.path.join(WORK,'rows.json')],contracts)
check_result('check',['check',prog,'--bindings',bind,'--json'],contracts)
check_result('plan',['plan',prog,'--bindings',bind,'--json'],contracts)
check_result('credentials status',['credentials','status','--json'],contracts)
check_result('credentials list',['credentials','list','--bindings',bind,'--json'],contracts)
check_result('credentials check',['credentials','check','--bindings',bind,'--json'],contracts)
doc_dir=os.path.join(REPO_ROOT,'Samples','Reports')
std=os.path.join(doc_dir,'Chinook-Standard.mad')
if os.path.exists(std):
    copy=os.path.join(WORK,'chinook.mad'); shutil.copyfile(std,copy)
    db=os.path.join(doc_dir,'chinook.sqlite3')
    if os.path.exists(db): shutil.copyfile(db,os.path.join(WORK,'chinook.sqlite3'))
    check_result('inspect',['inspect',copy,'--json'],contracts)
    check_result('schema',['schema',copy,'--json'],contracts)
    check_result('describe',['describe',copy,'--json'],contracts)
    check_result('query',['query',copy,'--json'],contracts)
    check_result('plan document',['plan',copy,'--json'],contracts)
    check_result('validate',['validate',copy,'--json'],contracts)
    check_result('refresh',['refresh',copy,'--json'],contracts)
    check_result('result',['result',copy,'--limit','2','--json'],contracts)
    check_result('result summary',['result',copy,'--summary','--json'],contracts)
    check_result('result to file',['result',copy,'--json','--out',os.path.join(WORK,'result.json')],contracts)
    check_result('result summary to file',['result',copy,'--summary','--json','--out',os.path.join(WORK,'summary.json')],contracts)
    check_result('export',['export',copy,'--cached','--format','csv','--out',os.path.join(WORK,'x.csv'),'--json'],contracts)
    check_result('write',['write',copy,'--out',os.path.join(WORK,'copy.mad'),'--json'],contracts)
    # failures
    check_result('result bad generation',['result',copy,'--generation','NOPE','--json'],contracts,kind='failure')
    check_result('export bad format',['export',copy,'--cached','--format','nosuch','--out',os.path.join(WORK,'y'),'--json'],contracts,kind='failure')
    check_result('refresh bad host',['refresh',copy,'--host','x','--json'],contracts,kind='failure')
# negative harness proof: mutate a known-good run response
p=run(['run',prog,'--bindings',bind,'--json']); good=json.loads(p.stdout)
bad=dict(good); bad.pop('rows',None)
if not validate(bad,contracts['run']['success']): failures.append('negative test: missing rows was accepted')
bad=dict(good); bad['rows']={}
if not validate(bad,contracts['run']['success']): failures.append('negative test: wrong rows type was accepted')
bad=dict(good); bad['command']='evil'
if not validate(bad,contracts['run']['success']): failures.append('negative test: wrong command was accepted')
if os.path.exists(std):
    p=run(['export',copy,'--cached','--format','csv','--out',os.path.join(WORK,'neg.csv'),'--json'])
    if p.returncode==0:
        good_export=json.loads(p.stdout)
        for key in ('path','format','bytes'):
            bad=dict(good_export); bad.pop(key,None)
            if not validate(bad,contracts['export']['success']):
                failures.append(f'negative test: export without {key} was accepted')
# parser agreement: required operands and required options are rejected
def expect_usage(args,label):
    p=run(args)
    if p.returncode!=1: failures.append(f'parser {label}: expected exit 1, got {p.returncode}')
def expect_usage_json(args,label,expected_command,expected_reason=None):
    p=run(args+['--json'])
    if p.returncode!=1:
        failures.append(f'parser {label}: expected exit 1, got {p.returncode}')
        return
    try:
        obj=json.loads(p.stdout)
    except Exception:
        failures.append(f'parser {label}: --json usage failure wrote no JSON envelope')
        return
    if obj.get('ok') is not False or obj.get('command')!=expected_command or \
       not isinstance(obj.get('error'),dict) or obj['error'].get('code')!='E_USAGE':
        failures.append(f'parser {label}: wrong failure envelope {obj}')
    if expected_reason is not None and obj.get('error',{}).get('reason')!=expected_reason:
        failures.append(f'parser {label}: reason {obj.get("error",{}).get("reason")}, expected {expected_reason}')

some_doc=os.path.join(WORK,'required-option.mad')
expect_usage(['run'],'run operand')
expect_usage_json(['run'],'run operand json','run','missing_operand')
expect_usage(['sources','list'],'sources list bindings')
expect_usage_json(['sources','list'],'sources list bindings json','sources list','missing_option')
# Supply the operand and omit only the required option, so the parser's
# required-option gate, not a command's own later check, is what answers.
expect_usage(['write',some_doc],'write missing out')
expect_usage_json(['write',some_doc],'write missing out json envelope','write','missing_option')
expect_usage(['credentials','add'],'credentials add source')
expect_usage_json(['credentials','add'],'credentials add source json','credentials add','missing_option')
expect_usage_json(['credentials','uses'],'credentials uses profile json','credentials uses','missing_option')
expect_usage(['formats','show'],'formats show operand')
expect_usage_json(['formats','show'],'formats show operand json','formats show','missing_operand')
expect_usage_json(['run',prog,'--bindings',bind,'--quiet','--verbose'],'quiet verbose conflict json','run','conflicting_options')
expect_usage_json(['run',prog,'--bindings',bind,'--color','banana'],'bad color json','run','invalid_option')
expect_usage_json(['export',some_doc],'export missing format json','export','missing_option')
expect_usage_json(['--bogus'],'unknown option before command','help','unknown_option')
expect_usage_json(['--color','banana'],'bad color before command','help','invalid_option')
expect_usage_json(['-x'],'unknown short option before command','help','unknown_option')

shutil.rmtree(WORK,ignore_errors=True)
if failures:
    print('FAIL')
    for f in failures: print(' -',f)
    sys.exit(1)
print(f'ok {len(contracts)} contracts; positive and negative conformance')
