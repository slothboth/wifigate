import subprocess,json,time,os
env={k:v for k,v in os.environ.items() if 'proxy' not in k.lower()}
def sh(ns,*a): return subprocess.run(['ip','netns','exec',ns,*a],capture_output=True,text=True,env=env)
def web(ns,url='http://9.9.9.9/',f='%{http_code} %{redirect_url}'):
    return sh(ns,'curl','-s','-m','4','-o','/dev/null','-w',f,url).stdout.strip()
def api(ns,ck=None,**q):
    a=['curl','-s','-m','20','-i','-H','Content-Type: application/json','-d',json.dumps(q)]
    if ck:a+=['-b','wgs='+ck]
    o=sh(ns,*a,'http://10.11.12.1/cgi-bin/api').stdout.replace('\r','')
    h,_,b=o.partition('\n\n')
    if 'HTTP/1.1 100' in h:h,_,b=b.partition('\n\n')
    try:r=json.loads(b)
    except Exception:r={'RAW':o}
    for l in h.split('\n'):
        if l.startswith('Set-Cookie: wgs='):r['ck']=l[16:80]
    return r
bad=0
def ok(n,c,x=''):
    global bad
    print('ok  ' if c else 'FAIL',n,'' if c else x)
    bad+=not c
def online(ns):return web(ns,'http://9.9.9.9/generate_204').startswith('200')
def nft(*a):return sh('R','nft',*a).stdout
A,B,C=['02:00:00:00:00:0%d'%i for i in(1,2,3)]
P='pass'
r=sh('A','curl','-s','http://9.9.9.9/').stdout;ok('new device: web page shows sign-in','INTERNET' not in r and 'app.js' in r,r)
r=web('A','http://9.9.9.9/generate_204');ok('phone captive check gets redirected',r.startswith('302'),r)
r=web('A','http://9.9.9.9:443/');ok('new device: other ports blocked',r.startswith('000'),r)
r=web('A','http://10.11.12.1/',"%{http_code}");ok('sign-in page opens',r=='200',r)
r=web('A','http://10.11.12.1/?ok=1',"%{http_code}");ok('Android recheck page opens',r=='200',r)
r=web('A','http://10.11.12.1/admin/',"%{http_code}");ok('admin page opens',r=='200',r)
r=web('A','http://10.11.12.1/admin');ok('admin without slash works',r[:3] in('200','301') or r.endswith('/admin/'),r)
r=api('A',action='me');ok('me=new',r.get('state')=='new',r)
ok('admin list needs login',api('A',action='list').get('error')=='signin')
ok('wrong admin password',api('A',action='adminlogin',user='admin',**{P:'x'}).get('error')=='wrong')
r=api('A',action='adminlogin',user='Admin',**{P:'ownerpass1'});O=r.get('ck');ok('owner login',bool(O),r)
r=api('A',O,action='list');ok('owner list',r.get('owner') is True and len(r['waiting'])==3,r)
api('A',O,action='board',days=1,tz=180)
r=api('A',O,action='create',name='علي',limit=2);ok('create',len(r.get('created',{}).get('code',''))==8,r);code=r['created']['code'];cid=r['codes'][0]['id']
ok('duplicate code refused',api('A',O,action='create',name='x',limit=1,code=code).get('error')=='codeused')
ar=''.join(chr(0x660+int(d)) for d in code)
r=api('A',action='login',code=' '+ar[:4]+' '+ar[4:]);ok('login with Arabic digits',r.get('state')=='online' and r['name']=='علي' and r['devices'][0]['name']=='iPhone',r)
ok('A has internet',online('A'));ok('A other ports work',web('A','http://9.9.9.9:443/').startswith('200'));ok('B still blocked',not online('B'))
api('B',action='login',code=code);ok('B has internet',online('B'))
r=api('C',action='login',code=code);ok('C refused: full',r.get('state')=='full',r);ok('C no internet',not online('C'))
time.sleep(6);ok('C still out after background check',not online('C'))
r=api('C',action='signout',mac=A);ok('C signs out A and gets in',r.get('state')=='online',r);ok('C online',online('C'));ok('A cut off',not online('A'));ok('A must enter code again',api('A',action='me')['state']=='new')
ok('A cannot touch others',api('A',action='signout',mac=B).get('error')=='signin')
nft('delete','element','inet','wifigate','seen','{ '+B+' }')
r=api('A',action='login',code=code);ok('A takes the idle place of B',r.get('state')=='online',r);ok('B out',not online('B'))
api('A',action='signout',mac=A)
online('B');time.sleep(6);ok('B back without typing when a place is free',online('B'))
r=api('B',action='rename',mac=B,name='<b>لابتوب</b>');ok('rename',any(d['name']=='<b>لابتوب</b>' for d in r['devices']),r)
r=api('B',action='changecode');new=r.get('newcode');ok('change code',new and new!=code,r);ok('C kicked by change',not online('C'));ok('old code dead',api('C',action='login',code=code).get('error')=='wrong')
sh('R','wifigate','start','br-lan');online('B');time.sleep(6);ok('B back after router restart',online('B'))
r=api('A',O,action='addadmin',user='sara',max=2,**{P:'firstpass'});ok('add sub-admin',r.get('admins',[{}])[0].get('user')=='sara',r)
S=api('D',action='adminlogin',user='sara',**{P:'firstpass'}).get('ck');ok('sub must change password',api('D',S,action='create',name='z',limit=1).get('error')=='mustchange')
ok('sub changes password',api('D',S,action='chpass',old='firstpass',**{P:'sarasecret'}).get('ok'))
r=api('D',S,action='list');ok('sub sees people added by others',[(c['id'],c['mine'],c['by']) for c in r.get('codes',[])]==[(cid,False,None)] and 'admins' not in r and 'waiting' not in r,r)
r=api('D',S,action='usage');ok('sub sees usage of people only',B in [x['mac'] for x in r.get('usage',[])] and all(x['kind']=='code' for x in r['usage']),r)
ok('sub limit capped',api('D',S,action='create',name='z',limit=3).get('error')=='limit')
r=api('D',S,action='create',name='Zed',limit=2);ok('sub creates',r.get('created'),r)
ok('sub cannot delete others',api('D',S,action='delete',id=cid).get('error')=='notyours' and online('B'))
r=api('A',O,action='create',name='Owner made',limit=1);xc=r['created']['code'];xid=[c['id'] for c in r['codes'] if c['name']=='Owner made'][0]
X=lambda r:[c for c in r.get('codes',[]) if c['id']==xid][0]
r=api('D',S,action='update',id=xid,name='New name',limit=2);ok('sub renames and sets limit of others',X(r)['name']=='New name' and X(r)['limit']==2,r)
ok('sub limit cap holds for others',api('D',S,action='update',id=xid,limit=3).get('error')=='limit')
ok('sub pauses others',X(api('D',S,action='update',id=xid,paused=True))['paused'] is True);api('D',S,action='update',id=xid,paused=False)
r=api('D',S,action='newcode',id=xid);ok('sub replaces code of others',r.get('created',{}).get('code') not in(None,xc),r)
r=api('C',action='login',code=r['created']['code']);ok('new code works',r.get('state')=='online',r)
r=api('D',S,action='kick',mac=C);ok('sub signs out device of others',X(r)['devices']==[] and not online('C'),r)
ok('still counted as added by owner',X(api('A',O,action='list'))['by']=='admin');api('A',O,action='delete',id=xid)
ok('unknown person refused',api('D',S,action='update',id='nope',limit=1).get('error')=='bad')
for q in({'action':'addadmin','user':'evil','max':9,P:'12345678'},dict(action='addalways',mac=A,name='a'),dict(action='deladmin',user='sara')):ok('sub cannot '+q['action'],api('D',S,**q).get('error')=='denied')
r=api('A',O,action='list');ok('owner sees who made it',any(c['by']=='sara' for c in r['codes']),r)
api('A',O,action='setadmin',user='sara',paused=True);ok('paused sub is out',api('D',S,action='list').get('error')=='signin' and api('D',action='adminlogin',user='sara',**{P:'sarasecret'}).get('error')=='wrong')
api('A',O,action='update',id=cid,paused=True);ok('pausing cuts B',not online('B'));ok('B told paused',api('B',action='me')['state']=='paused')
api('A',O,action='update',id=cid,paused=False);online('B');time.sleep(6);ok('resume',online('B'))
u0={x['mac']:x for x in api('A',O,action='usage').get('usage',[])}
sh('B','curl','-s','-o','/dev/null','http://9.9.9.9/big');r=api('A',O,action='usage');u1={x['mac']:x for x in r.get('usage',[])}
ok('usage counts the download',5000000<=u1.get(B,{}).get('down',0)-u0.get(B,{}).get('down',0)<6000000 and u1[B]['who']=='علي' and u1[B]['up']<1000000,r)
BO=lambda ck=O,**k:{x['id']:x for x in api('A',ck,action='board',**{**dict(days=1,tz=180),**k}).get('board',[])}
b0=BO();sh('B','curl','-s','-o','/dev/null','http://9.9.9.9/big');b1=BO();dl=lambda a,b:b[cid]['down']-a[cid]['down'];ok('board adds the download to the person',5000000<=dl(b0,b1)<6000000 and b1[cid]['name']=='علي',b1)
ok('board does not count twice',dl(b1,BO())==0);ok('board all periods agree',BO(days=0)[cid]['down']==BO(days=7)[cid]['down']==b1[cid]['down'])
sh('R','wifigate','start','br-lan');online('B');time.sleep(6);sh('B','curl','-s','-o','/dev/null','http://9.9.9.9/big');b2=BO();ok('board survives a restart of the service',5000000<=dl(b1,b2)<6000000,b2)
sh('R','ucode','-e','import * as g from "/usr/share/wifigate/lib.uc"; g.init(); g.keeptotals(); g.done();');os.remove('/tmp/wifigate/use.json');sh('R','sh','-c','echo; nft flush set inet wifigate down; nft flush set inet wifigate up')
b3=BO();ok('board survives a power cut',b3[cid]['down']==b2[cid]['down'],b3);ok('board needs login',api('D',action='board').get('error')=='signin')
u=json.load(open('/tmp/wifigate/use.json'));d0=max(u['days'],key=int);u['days'][str(int(d0)-3)]={cid:[1000,10]};u['days'][str(int(d0)-60)]={cid:[1,1]};u['all']['gone']=[1,1];json.dump(u,open('/tmp/wifigate/use.json','w'))
ok('board periods',BO(days=7)[cid]['down']-BO()[cid]['down']==1000);sh('R','ucode','-e','import * as g from "/usr/share/wifigate/lib.uc"; g.init(); g.keeptotals(); g.done();');u=json.load(open('/etc/wifigate/usage.json'));ok('old days and deleted people are cleaned',len(u['days'])==2 and 'gone' not in u['all'],u)
api('C',action='login',code=new);ok('two on',online('B') and online('C'));api('A',O,action='update',id=cid,limit=1);ok('lower limit cuts one',online('B')!=online('C'))
api('A',O,action='addalways',mac='02-00-00-00-00-04',name='TV');ok('always allowed',online('D'));api('A',O,action='delalways',mac='02:00:00:00:00:04');ok('always removed',not online('D'))
api('A',O,action='update',id=cid,limit=3);r=api('A',O,action='assign',mac='02:00:00:00:00:04',id=cid);ok('give device to person',online('D') and any(d['mac'].endswith('04') for c in r['codes'] for d in c['devices']),r)
r=api('A',O,action='kick',mac='02:00:00:00:00:04');ok('taken away again',not online('D') and any(w['mac'].endswith('04') for w in r['waiting']),r)
r=api('A',O,action='hide',mac='02:00:00:00:00:04');ok('hide',not any(w['mac'].endswith('04') for w in r['waiting']) and r['hidden']==1,r);r=api('A',O,action='unhide');ok('show hidden',r['hidden']==0 and any(w['mac'].endswith('04') for w in r['waiting']),r)
w=lambda:[x['mac'][-2:] for x in api('A',O,action='requests').get('requests',[])]
api('D',action='me');r=api('D',action='ask',name='Omar');ok('ask for a code',r.get('ask')=='waiting' and w()==['04'],r);ok('asking gives no internet',not online('D'))
ok('ask needs no login but approve does',api('D',action='approve',mac='02:00:00:00:00:04',name='x',limit=1).get('error')=='signin')
r=api('A',O,action='approve',mac='02:00:00:00:00:04',name='Omar K',limit=1);ok('approve',any(c['name']=='Omar K' for c in r.get('codes',[])) and r['requests']==[],r)
r=api('D',action='me');ok('person sees code and is online',len(r.get('fresh') or '')==8 and r['state']=='online' and online('D'),r);oc=r['fresh']
ok('answered twice refused',api('A',O,action='approve',mac='02:00:00:00:00:04',name='x',limit=1).get('error')=='gone')
r=api('D',action='saved');ok('code hidden after saving',not r.get('fresh') and r['state']=='online',r)
oid=[c['id'] for c in api('A',O,action='list')['codes'] if c['name']=='Omar K'][0];api('A',O,action='delete',id=oid);ok('omar removed',not online('D'))
api('D',action='ask',name='Omar');r=api('A',O,action='refuse',mac='02:00:00:00:00:04');ok('refuse',r.get('requests')==[] and api('D',action='me').get('ask')=='refused',r);ok('refused cannot ask again',api('D',action='ask',name='z').get('ask')=='refused' and w()==[])
ok('refused person can still use a real code',api('D',action='login',code=new).get('state') in('online','full'));api('D',action='signout',mac='02:00:00:00:00:04')
G=lambda **k:api('A',O,action='guestset',**{**dict(on=True,minutes=30,wait=24,max=1),**k})
r=api('D',action='me');ok('refused person gets no guest offer',not r.get('guest'),r)
sh('R','sh','-c','echo {} > /tmp/wifigate/requests.json');r=G();ok('guest settings',r['guestset']['max']==1,r);ok('bad guest settings refused',G(minutes=1).get('error')=='gnum')
r=api('D',action='me');ok('guest offered',r.get('guest')=='yes' and r['minutes']==30,r);ok('offer alone gives nothing',not online('D'))
r=api('D',action='guest');ok('guest starts',r['state']=='guest' and 1790<r['left']<=1800 and online('D'),r)
api('B',action='signout',mac=B);r=api('B',action='me');ok('guest places limit',r.get('guest')=='full' and api('B',action='guest')['state']=='new' and not online('B'),r)
r=api('A',O,action='list');ok('admin sees guest',[x['mac'][-2:] for x in r['guests']]==['04'] and not any(w['mac'].endswith('04') for w in r['waiting']),r)
sh('R','wifigate','start','br-lan');ok('guest survives restart',online('D'))
r=api('A',O,action='endguest',mac='02:00:00:00:00:04');ok('end guest',not online('D') and r['guests']==[],r)
r=api('D',action='guest');ok('no second visit',r['state']=='new' and r['guest']=='used' and not online('D'),r)
sh('R','sh','-c','''sed -i 's/"guests": {[^}]*{[^}]*} }/"guests": { }/' /etc/wifigate/data.json''');r=api('D',action='guest');ok('new visit',r['state']=='guest',r)
sh('R','sh','-c','nft delete element inet wifigate guests "{ 02:00:00:00:00:04 }"; nft add element inet wifigate guests "{ 02:00:00:00:00:04 timeout 2s }"');a1=online('D');time.sleep(3.5);ok('time runs out by itself',a1 and not online('D'))
r=api('A',O,action='approve',mac='02:00:00:00:00:04',name='Was guest',limit=1);ok('guest becomes person',any(c['name']=='Was guest' for c in r.get('codes',[])) and r['guests']==[] and online('D'),r);ok('their page shows the code',api('D',action='me').get('fresh'))
gid=[c['id'] for c in r['codes'] if c['name']=='Was guest'][0];api('A',O,action='delete',id=gid);G(on=False);ok('guests off',not api('D',action='me').get('guest') and not api('C',action='me').get('guest') and api('C',action='guest').get('state')!='guest')
D4='02:00:00:00:00:04';W=lambda r,m:([w for w in r.get('waiting',[]) if w['mac']==m] or [{}])[0].get('lost') or {}
r=api('A',O,action='assign',mac=D4,id=cid);api('D',action='rename',mac=D4,name='Tablet');r=api('A',O,action='kick',mac=D4);l=W(r,D4)
ok('reason kept',l.get('why')=='admin' and l['by']=='admin' and l['who']=='علي' and l['back'] and l['name']=='Tablet',l)
r=api('A',O,action='assign',mac=D4,id=l['id']);ok('put back with its name',online('D') and any(d['name']=='Tablet' for c in r['codes'] for d in c['devices']),r)
api('D',action='signout',mac=D4);ok('own sign-out reason',W(api('A',O,action='list'),D4).get('why')=='self')
F='/etc/wifigate/data.json';load=lambda:json.load(open(F))
def put(d):json.dump(d,open(F,'w'))
api('A',O,action='assign',mac=D4,id=cid);d=load();now=int(time.time())
for i in range(40):d['devices']['02:00:00:00:01:%02x'%i]={'code':cid,'name':'x','added':now,'last':now-86400*40}
d['devices'][D4]['last']=now-86400*200;put(d)
api('C',action='login',code=new);d=load();ok('many devices are all remembered',D4 in d['devices'] and sum('02:00:00:00:01' in m for m in d['devices'])==40,len(d['devices']))
sh('R','wifigate','start','br-lan');online('D');time.sleep(6);d=load();ok('use after a restart is stored',online('D') and d['devices'][D4]['last']>now-60,d['devices'][D4])
d['devices']['02:00:00:00:01:00']['last']=now-86400*200;put(d)
sh('R','ucode','-e','import * as g from "/usr/share/wifigate/lib.uc"; g.init(); g.forget(); g.save(); g.done();')
d=load();ok('only the long unused is forgotten',D4 in d['devices'] and '02:00:00:00:01:00' not in d['devices'] and '02:00:00:00:01:01' in d['devices'] and d['lost']['02:00:00:00:01:00']['why']=='unused',d.get('lost'))
for i in range(40,60):d['devices']['02:00:00:00:01:%02x'%i]={'code':cid,'name':'x','added':now,'last':now-86400}
put(d);api('C',action='signout',mac=C);api('C',action='login',code=new);d=load();n=sum(x['code']==cid for x in d['devices'].values());ok('list is capped, online kept',n==50 and D4 in d['devices'],n)
api('A',O,action='delete',id=cid);ok('delete reason, nothing to put back',W(api('A',O,action='list'),D4).get('why')=='deleted' and W(api('A',O,action='list'),D4)['back'] is False);ok('delete cuts all',not online('B') and not online('C'))
for i in range(10):api('C',action='login',code='nope%d'%i)
ok('guessing locked',api('C',action='login',code='nope').get('error')=='wait');ok('others not locked',api('B',action='login',code='nope').get('error')=='wrong')
for i in range(5):api('C',action='adminlogin',user='admin',**{P:'bad%d'%i})
ok('admin login locked',api('D',action='adminlogin',user='admin',**{P:'ownerpass1'}).get('error')=='wait')
ok('open owner session survives lock',api('A',O,action='list').get('owner') is True)
for b in('','[]','{"action":["x"]}','{"action":"login","code":{"a":1}}','{"action":"login"','{"action":"create","name":[1],"limit":"abc"}'):
    o=sh('A','curl','-s','-m','9','-H','Content-Type: application/json','-b','wgs='+O,'-d',b,'http://10.11.12.1/cgi-bin/api').stdout
    ok('bad input '+b,'"error"' in o,o)
r=api('A',O,action='create',name='race',limit=1);rc=r['created']['code']
ps=[subprocess.Popen(['ip','netns','exec',n,'curl','-s','-H','Content-Type: application/json','-d',json.dumps(dict(action='login',code=rc)),'http://10.11.12.1/cgi-bin/api'],env=env,stdout=subprocess.DEVNULL) for n in 'ABD']
[p.wait() for p in ps];n=sum(map(online,'ABD'));ok('race keeps limit',n==1,n)
FL='''import socket,time
n=0;ss=[]
for i in range(1500):
    s=socket.socket();s.setblocking(0);s.connect_ex(("9.9.9.9",81));ss.append(s)
time.sleep(.6)
import errno
print(sum(s.getsockopt(socket.SOL_SOCKET,socket.SO_ERROR)==errno.ECONNREFUSED for s in ss))'''
api('A',O,action='addalways',mac=D4,name='Server')
pg=[sh('A','curl','-s','-m','3','-o','/dev/null','-w','%{http_code}','http://9.9.9.9/').stdout for i in range(80)];ok('a normal burst of 80 pages is not slowed',pg.count('200')==80 and not api('A',O,action='usage').get('held'),pg)
n=int(sh('D','python3','-c',FL).stdout or -1);ok('flood is held back, always allowed devices too',250<=n<=420,n)
r=api('A',O,action='usage');ok('admin page names the device',[x['name'] for x in r.get('held',[])]==['Server'],r.get('held'));ok('others keep working',online('A'))
time.sleep(3);ok('held back device recovers',online('D'));api('A',O,action='delalways',mac=D4)
r=api('A',O,action='create',name='Mover',limit=1);mv=[c['id'] for c in r['codes'] if c['name']=='Mover'][0]
G=lambda r:[c for c in r['codes'] if c['id']==mv][0]['devices'];AL=lambda r:{x['mac']:x['name'] for x in r['always']}
r=api('A',O,action='addalways',mac=D4,name='Big TV');ok('starts as always allowed',AL(r).get(D4)=='Big TV' and online('D'))
r=api('A',O,action='assign',mac=D4,id=mv);ok('always allowed to person keeps name and internet',D4 not in AL(r) and [d['name'] for d in G(r)]==['Big TV'] and r['moved']=={'who':'Mover','limit':1,'online':True} and online('D'),(r.get('moved'),G(r),AL(r)))
api('A',O,action='update',id=mv,paused=True);ok('it now follows the person',not online('D'));api('A',O,action='update',id=mv,paused=False)
r=api('A',O,action='addalways',mac=D4,name='');ok('person to always allowed keeps name and internet',AL(r).get(D4)=='Big TV' and G(r)==[] and online('D'),(AL(r),G(r)))
api('A',O,action='update',id=mv,paused=True);ok('no longer follows the person',online('D'));ok('paused person refused, device unchanged',api('A',O,action='assign',mac=D4,id=mv).get('error')=='paused' and online('D'))
api('A',O,action='update',id=mv,paused=False);api('A',O,action='assign',mac=B,id=mv);online('B');r=api('A',O,action='assign',mac=D4,id=mv);ok('full person is reported',r['moved']['online'] is False and not online('D'),r.get('moved'))
if S:ok('sub-admin cannot move devices',api('D',S,action='assign',mac=B,id=mv).get('error') in('denied','signin'))
api('A',O,action='delete',id=mv)
RS=lambda r:{x['ip']:x for x in r.get('reserved',[])};cfg=lambda:open('/etc/config/dhcp').read()
def rl():
    try:return len(open('/tmp/dnsmasq.reloads').readlines())
    except OSError:return 0
r=api('A',O,action='list');ok('existing reservation is shown',RS(r).get('192.168.11.11',{}).get('macs')==['02:00:00:00:0a:01','02:00:00:00:0a:02'] and r['lan']=={'ip':'192.168.11.1','first':'192.168.11.2','last':'192.168.11.254'},(r.get('reserved'),r.get('lan')))
rv=lambda m,ip,ck=O,**k:api('A',ck,action='reserve',mac=m,ip=ip,**k)
r=rv('02-00-00-00-00-02','192.168.11.102',name="My Lap'top; reboot");ok('reserve current address',RS(r)['192.168.11.102']['now']=='192.168.11.102' and "'My-Lap-top-reboot'" in cfg() and rl()==1,(r,cfg()))
r=rv(B,'192.168.11.20');ok('change it',RS(r).get('192.168.11.20',{}).get('now')=='192.168.11.102' and '192.168.11.102' not in RS(r) and rl()==2,r)
rv(B,'192.168.11.20');ok('no change, no restart',rl()==2)
r=rv('02:00:00:00:0b:01','192.168.11.30',name='تلفاز');ok('Arabic name left out of router settings','192.168.11.30' in RS(r) and 'تلفاز' not in cfg(),r)
for ip in('192.168.11.1','192.168.11.0','192.168.11.255','192.168.12.5','8.8.8.8','192.168.11.300','192.168.11.05','x',"1.1.1.1'; reboot",''):ok('refused address '+ip,rv('02:00:00:00:0b:02',ip).get('error')=='ipbad')
ok('reserved twice refused',rv('02:00:00:00:0b:02','192.168.11.11').get('error')=='iptaken');ok('address in use refused',rv('02:00:00:00:0b:02','192.168.11.101').get('error')=='ipused')
ok('bad mac refused',rv("02:00';reboot",'192.168.11.40').get('error')=='mac');ok('nothing written by refused ones',cfg().count('config host')==3 and rl()==3,cfg())
r=rv('02:00:00:00:0a:02','192.168.11.12');ok('editing keeps both MACs',len(RS(r)['192.168.11.12']['macs'])==2,r)
r=api('A',O,action='unreserve',mac=B);ok('remove',set(RS(r))=={'192.168.11.12','192.168.11.30'} and "config dhcp 'lan'" in cfg(),r);ok('remove unknown',api('A',O,action='unreserve',mac=B).get('error')=='bad')
ok('reserving needs login',api('D',action='reserve',mac=B,ip='192.168.11.50').get('error')=='signin')
if S:ok('sub-admin cannot reserve',rv(B,'192.168.11.50',S).get('error') in('denied','signin') and 'reserved' not in api('D',S,action='list'))
sh('R','wifigate','stop');ok('turning it off opens the internet',online('C') and online('A'))
print('failures:',bad)
