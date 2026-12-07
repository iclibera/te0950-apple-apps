"""Local durable relay for real TE0950 replies; Python standard library only."""
from __future__ import annotations
import argparse, hashlib, hmac, ipaddress, json, math, os, secrets, sqlite3, subprocess
import threading, time, uuid
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

def now(): return datetime.now(timezone.utc).isoformat(timespec='milliseconds').replace('+00:00','Z')
def encoded(value): return json.dumps(value,ensure_ascii=False,separators=(',',':')).encode('utf-8')
def identifier(): return str(uuid.uuid4())
class ApiError(Exception):
    def __init__(self,status,code,message,**extra): self.status,self.body=status,dict(error=dict(code=code,message=message),**extra)
def require(ok,code,message,status=400,**extra):
    if not ok: raise ApiError(status,code,message,**extra)
def text(value,name,maximum=4096,empty=False):
    require(isinstance(value,str) and (empty or value.strip()) and len(value.encode())<=maximum,'invalid_'+name,'Invalid '+name)
    return value
def request_ids(body):
    for key in ('client_id','client_request_id'):
        try: uuid.UUID(body[key])
        except (ValueError,KeyError,TypeError,AttributeError): raise ApiError(400,'invalid_id','UUID '+key+' required')

def private_directory(path):
    path.mkdir(parents=True,exist_ok=True)
    if os.name=='nt':
        user=os.environ['USERDOMAIN']+'\\'+os.environ['USERNAME']
        p=subprocess.run(['icacls',str(path),'/inheritance:r','/grant:r',user+':(OI)(CI)F','SYSTEM:(OI)(CI)F'],capture_output=True)
        if p.returncode: raise RuntimeError('Could not restrict relay state directory to its owner')
    else: path.chmod(0o700)

class Store:
    def __init__(self,path):
        self.lock=threading.RLock()
        self.db=sqlite3.connect(str(path),check_same_thread=False)
        self.db.row_factory=sqlite3.Row
        self.db.executescript('''
        PRAGMA journal_mode=WAL;
        PRAGMA foreign_keys=ON;
        CREATE TABLE IF NOT EXISTS conversations(id TEXT PRIMARY KEY,title TEXT,created_at TEXT,updated_at TEXT);
        CREATE TABLE IF NOT EXISTS messages(seq INTEGER PRIMARY KEY AUTOINCREMENT,id TEXT UNIQUE,conversation_id TEXT,role TEXT,content TEXT,status TEXT,job_id TEXT,error TEXT,created_at TEXT,updated_at TEXT);
        CREATE TABLE IF NOT EXISTS jobs(id TEXT PRIMARY KEY,conversation_id TEXT,user_message_id TEXT,assistant_message_id TEXT,status TEXT,attempt_id TEXT,revision INTEGER DEFAULT0,lease_until REAL DEFAULT0,cancel_requested INTEGER DEFAULT0,created_at TEXT);
        CREATE TABLE IF NOT EXISTS events(seq INTEGER PRIMARY KEY AUTOINCREMENT,type TEXT,payload TEXT,created_at TEXT);
        CREATE TABLE IF NOT EXISTS requests(id TEXT PRIMARY KEY,fingerprint TEXT,response TEXT);
        CREATE TABLE IF NOT EXISTS metadata(key TEXT PRIMARY KEY,value TEXT);
        '''.replace('DEFAULT0','DEFAULT 0'))
        if 'revision' not in {r[1] for r in self.db.execute('PRAGMA table_info(messages)')}:
            self.db.execute('ALTER TABLE messages ADD COLUMN revision INTEGER NOT NULL DEFAULT 0')
        with self.db:
            self.db.execute("INSERT OR IGNORE INTO metadata VALUES('view',?)",(json.dumps(dict(selected_conversation_id=None,revision=0)),))
        self.device=None
        self.last_seen=0.0

    def cursor(self): return self.db.execute('SELECT COALESCE(MAX(seq),0) FROM events').fetchone()[0]
    def event(self,kind,payload):
        self.db.execute('INSERT INTO events(type,payload,created_at) VALUES(?,?,?)',(kind,json.dumps(payload,ensure_ascii=False),now()))
    def message(self,key):
        row=self.db.execute('SELECT * FROM messages WHERE id=?',(key,)).fetchone()
        require(row is not None,'message_missing','Message absent',404)
        obj=dict(row);obj['sequence']=obj.pop('seq');return obj
    def view(self): return json.loads(self.db.execute("SELECT value FROM metadata WHERE key='view'").fetchone()[0])
    def conversation(self,key):
        row=self.db.execute('SELECT * FROM conversations WHERE id=?',(key,)).fetchone()
        require(row is not None,'conversation_missing','Conversation absent',404);return dict(row)
    def device_object(self):
        if self.device is None:
            return dict(id='te0950',online=False,last_seen=None,model=None,runtime=None,boot_id=None,telemetry={})
        obj=json.loads(json.dumps(self.device));obj['online']=time.time()-self.last_seen<=15
        if not obj['online']: obj['telemetry'].update(chat_allowed=False,reason='Device heartbeat stale')
        return obj
    def snapshot(self):
        with self.lock,self.db:
            self.expire()
            return dict(api_version=1,event_cursor=self.cursor(),conversations=[dict(r) for r in self.db.execute('SELECT * FROM conversations ORDER BY updated_at DESC,id')],view=self.view(),device=self.device_object())
    def once(self,path,body,operation):
        request_ids(body);key=body['client_id']+':'+body['client_request_id']
        digest=hashlib.sha256(encoded(dict(path=path,body=body))).hexdigest()
        with self.lock,self.db:
            row=self.db.execute('SELECT * FROM requests WHERE id=?',(key,)).fetchone()
            if row:
                require(hmac.compare_digest(row['fingerprint'],digest),'request_conflict','Request ID used with different content',409)
                return json.loads(row['response'])
            response=operation()
            self.db.execute('INSERT INTO requests VALUES(?,?,?)',(key,digest,json.dumps(response,ensure_ascii=False)))
            return response
    def new_conversation(self,path,body):
        title=text(body.get('title','New conversation'),'title',120)
        def op():
            obj=dict(id=identifier(),title=title,created_at=now(),updated_at=now())
            self.db.execute('INSERT INTO conversations VALUES(:id,:title,:created_at,:updated_at)',obj)
            self.event('conversation.created',obj)
            return dict(conversation=obj,event_cursor=self.cursor())
        return self.once(path,body,op)
    def new_message(self,path,key,body):
        content=text(body.get('content'),'content')
        def op():
            self.conversation(key);stamp=now();job=identifier();user=identifier();assistant=identifier()
            for mid,role,value,status in [(user,'user',content,'completed'),(assistant,'assistant','','queued')]:
                self.db.execute('INSERT INTO messages(id,conversation_id,role,content,status,job_id,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?)',
                                (mid,key,role,value,status,job,stamp,stamp))
                self.event('message.created',self.message(mid))
            self.db.execute('INSERT INTO jobs(id,conversation_id,user_message_id,assistant_message_id,status,created_at) VALUES(?,?,?,?,?,?)',(job,key,user,assistant,'queued',stamp))
            self.db.execute('UPDATE conversations SET updated_at=? WHERE id=?',(stamp,key))
            return dict(user_message=self.message(user),assistant_message=self.message(assistant),job_id=job,event_cursor=self.cursor())
        return self.once(path,body,op)
    def messages(self,key,query):
        with self.lock:
            self.conversation(key)
            try: limit=int(query.get('limit',['200'])[0]);before=int(query.get('before',[str(2**63-1)])[0])
            except ValueError: raise ApiError(400,'pagination','Invalid pagination cursor')
            require(1<=limit<=200 and before>0,'pagination','Invalid pagination')
            rows=list(self.db.execute('SELECT * FROM messages WHERE conversation_id=? AND seq<? ORDER BY seq DESC LIMIT ?',(key,before,limit+1)))
            more=len(rows)>limit;rows=rows[:limit];cursor=str(rows[-1]['seq']) if more else None
            objects=[]
            for row in reversed(rows): obj=dict(row);obj['sequence']=obj.pop('seq');objects.append(obj)
            return dict(messages=objects,event_cursor=self.cursor(),has_more=more,before=cursor)
    def select(self,body):
        key=body.get('selected_conversation_id');revision=body.get('if_revision')
        require(isinstance(revision,int) and not isinstance(revision,bool),'revision','Integer revision required')
        with self.lock,self.db:
            view=self.view()
            require(revision==view['revision'],'view_conflict','Shared view changed',409,view=view)
            if key is not None:self.conversation(key)
            view=dict(selected_conversation_id=key,revision=revision+1)
            self.db.execute("UPDATE metadata SET value=? WHERE key='view'",(json.dumps(view),));self.event('view.updated',view)
            return dict(view=view,event_cursor=self.cursor())
    def cancel(self,path,key,body):
        def op():
            job=self.db.execute('SELECT * FROM jobs WHERE id=?',(key,)).fetchone();require(job is not None,'job_missing','Job absent',404)
            if job['status']=='queued':self.terminal(job,'cancelled','Cancelled before execution')
            elif job['status']=='running':
                self.db.execute('UPDATE jobs SET cancel_requested=1 WHERE id=?',(key,));self.event('job.cancel_requested',dict(job_id=key))
            return dict(job_id=key,cancel_requested=True)
        return self.once(path,body,op)
    def terminal(self,job,status,error=None):
        self.db.execute('UPDATE jobs SET status=? WHERE id=?',(status,job['id']))
        self.db.execute('UPDATE messages SET status=?,error=?,updated_at=?,revision=revision+1 WHERE id=?',(status,error,now(),job['assistant_message_id']))
        self.event('message.updated',self.message(job['assistant_message_id']))
    def expire(self):
        for job in list(self.db.execute("SELECT * FROM jobs WHERE status='running' AND lease_until<?",(time.time(),))):
            self.terminal(job,'interrupted','Device lease expired; generation was not automatically repeated')
    @staticmethod
    def telemetry(raw):
        require(isinstance(raw,dict),'telemetry','Telemetry object required')
        result={k:raw.get(k) for k in ['yolo_hz','yolo_window_seconds','yolo_window_complete','yolo_sample_age_ms','camera_fps','temperature_c','gt_faults']}
        for k in ['yolo_hz','yolo_window_seconds','yolo_sample_age_ms','camera_fps','temperature_c','gt_faults']:
            v=result[k]
            require(v is None or isinstance(v,(int,float)) and not isinstance(v,bool) and math.isfinite(v),'telemetry','Invalid metric '+k)
        healthy=(result['yolo_window_complete'] is True and result['yolo_window_seconds']==10 and
                 result['yolo_hz'] is not None and result['yolo_hz']>=10 and
                 result['yolo_sample_age_ms'] is not None and 0<=result['yolo_sample_age_ms']<=15000 and
                 result['temperature_c'] is not None and result['temperature_c']<80 and result['gt_faults']==0)
        result.update(chat_allowed=bool(healthy),reason=None if healthy else 'Waiting for fresh >=10Hz YOLO window and healthy board')
        return result
    def poll(self,body,peer_address=None):
        device_id=text(body.get('device_id'),'device_id',120);boot=text(body.get('boot_id'),'boot_id',120)
        model=text(body.get('model'),'model',160);require(body.get('runtime')=='ARM_CPU_LOCAL','runtime','Real board runtime must be ARM_CPU_LOCAL')
        telemetry=self.telemetry(body.get('telemetry'))
        transport=body.get('transport','DA16600_WIFI_UART2')
        require(transport in ('DA16600_WIFI_UART2','USB_UART_TEST'),'transport','Unknown board transport')
        with self.lock,self.db:
            self.expire()
            if self.device and self.device['boot_id']!=boot:
                for job in list(self.db.execute("SELECT * FROM jobs WHERE status='running'")):self.terminal(job,'interrupted','Device rebooted')
            self.last_seen=time.time()
            self.device=dict(id=device_id,online=True,last_seen=now(),model=model,runtime='ARM_CPU_LOCAL',boot_id=boot,telemetry=telemetry,transport=transport)
            self.device['network_ingress']=('LOOPBACK' if ipaddress.ip_address(peer_address).is_loopback else 'NETWORK_PEER') if peer_address else 'UNOBSERVED'
            self.event('device.updated',self.device)
            active=self.db.execute("SELECT * FROM jobs WHERE status='running' ORDER BY created_at,id LIMIT1".replace('LIMIT1','LIMIT 1')).fetchone()
            response=dict(server_time=now(),job=None,cancel_job_ids=[])
            if active:
                if body.get('active_job_id')==active['id']:
                    self.db.execute('UPDATE jobs SET lease_until=? WHERE id=?',(time.time()+90,active['id']))
                    if active['cancel_requested']:response['cancel_job_ids'].append(active['id'])
                return response
            if body.get('active_job_id'):
                # An agent still executing an expired/finished attempt must stop
                # it before this server leases any different queued request.
                response['cancel_job_ids'].append(body['active_job_id']);return response
            if not telemetry['chat_allowed']:return response
            job=self.db.execute("SELECT * FROM jobs WHERE status='queued' ORDER BY created_at,rowid LIMIT1".replace('LIMIT1','LIMIT 1')).fetchone()
            if not job:return response
            attempt=identifier()
            self.db.execute("UPDATE jobs SET status='running',attempt_id=?,lease_until=? WHERE id=?",(attempt,time.time()+90,job['id']))
            last=self.db.execute('SELECT seq FROM messages WHERE id=?',(job['user_message_id'],)).fetchone()[0]
            rows=list(self.db.execute("SELECT role,content FROM messages WHERE conversation_id=? AND seq<=? AND status='completed' ORDER BY seq DESC LIMIT6".replace('LIMIT6','LIMIT 6'),(job['conversation_id'],last)))
            response['job']=dict(id=job['id'],attempt_id=attempt,conversation_id=job['conversation_id'],messages=[dict(x) for x in reversed(rows)],max_new_tokens=64,context_tokens=512)
            return response
    def update(self,key,body):
        revision=body.get('revision');status=body.get('status');content=text(body.get('content'),'content',32768,empty=True)
        require(isinstance(revision,int) and not isinstance(revision,bool) and revision>=1,'revision','Positive revision required')
        require(status in ['streaming','completed','failed','cancelled'],'status','Invalid generation status')
        error=body.get('error')
        if error is not None:text(error,'error',1000)
        with self.lock,self.db:
            self.expire();job=self.db.execute('SELECT * FROM jobs WHERE id=?',(key,)).fetchone();require(job is not None,'job_missing','Job absent',404)
            require(hmac.compare_digest(str(body.get('attempt_id','')),str(job['attempt_id'])),'attempt_conflict','Generation attempt differs',409)
            message=self.message(job['assistant_message_id'])
            if revision==job['revision']:
                require(content==message['content'] and status==message['status'] and error==message.get('error'),'revision_conflict','Different result at the same revision',409)
                return dict(message=message,event_cursor=self.cursor())
            require(job['status']=='running' and revision==job['revision']+1,'revision_conflict','Job inactive or revision out of order',409)
            require(content.startswith(message['content']),'content_conflict','Streamed content must extend prior content',409)
            self.db.execute('UPDATE jobs SET revision=?,lease_until=?,status=? WHERE id=?',(revision,time.time()+90,'running' if status=='streaming' else status,key))
            self.db.execute('UPDATE messages SET content=?,status=?,error=?,updated_at=?,revision=revision+1 WHERE id=?',(content,status,error,now(),job['assistant_message_id']))
            message=self.message(job['assistant_message_id']);self.event('message.updated',message)
            self.db.execute('UPDATE conversations SET updated_at=? WHERE id=?',(now(),job['conversation_id']))
            return dict(message=message,event_cursor=self.cursor())
    def events(self,after):
        with self.lock:
            return [dict(seq=r['seq'],type=r['type'],payload=json.loads(r['payload']),created_at=r['created_at']) for r in self.db.execute('SELECT * FROM events WHERE seq>? ORDER BY seq LIMIT256'.replace('LIMIT256','LIMIT 256'),(after,))]

class Relay(ThreadingHTTPServer):
    daemon_threads=True
    def __init__(self,address,store,client_token,device_token,static_root=None,provisioning_receipt=None,remote_only=False):
        self.store,self.client_token,self.device_token=store,client_token,device_token
        self.static_root=Path(static_root).resolve() if static_root else None
        self.provisioning_receipt=provisioning_receipt;self.provision_lock=threading.Lock();self.provision_unresolved=False
        self.remote_only=remote_only
        self.device_poll_cache={}
        self.stopping=threading.Event();super().__init__(address,Handler)
    def server_close(self):self.stopping.set();super().server_close()

class Handler(BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(self,*args):pass  # no prompts, secrets, query strings or HTTP headers in logs
    def send_json(self,value,status=200):
        data=encoded(value);self.send_response(status);self.send_header('Content-Type','application/json; charset=utf-8')
        self.send_header('X-Versal-Body-SHA256',hashlib.sha256(data).hexdigest())
        request_id=self.headers.get('X-Versal-Request-Id','')
        if len(request_id)==32 and all(c in '0123456789abcdef' for c in request_id):self.send_header('X-Versal-Request-Id',request_id)
        self.send_header('Content-Length',str(len(data)));self.send_header('Cache-Control','no-store')
        if status>=400:
            # Authorization/route/body-size rejection can precede body reads.
            # RFC9112 9.3: unread bytes cannot become the next request on a
            # persistent proxy socket. Close errors; retain successful reuse.
            self.close_connection=True;self.send_header('Connection','close')
        self.send_header('X-Content-Type-Options','nosniff');self.end_headers();self.wfile.write(data)
    def body(self):
        require(self.headers.get('Transfer-Encoding') is None,'encoding','Chunked request bodies are not supported')
        try:size=int(self.headers.get('Content-Length','0'))
        except ValueError:raise ApiError(400,'length','Invalid body length')
        require(0<size<=65536,'body_size','Body must be1..65536 bytes',413)
        raw=self.rfile.read(size)
        if self.path.startswith('/api/v1/device/') and (not ipaddress.ip_address(self.client_address[0]).is_loopback or self.headers.get('X-Versal-Body-SHA256') is not None):
            require(hmac.compare_digest(self.headers.get('X-Versal-Body-SHA256',''),hashlib.sha256(raw).hexdigest()),'body_integrity','Device body integrity check failed')
            request_id=self.headers.get('X-Versal-Request-Id','')
            if request_id or not ipaddress.ip_address(self.client_address[0]).is_loopback:
                envelope=b'POST\n'+self.path.encode()+b'\n'+request_id.encode()+b'\n'+raw
                expected=hmac.new(self.server.device_token.encode(),envelope,hashlib.sha256).hexdigest()
                require(hmac.compare_digest(self.headers.get('X-Versal-Envelope-SHA256',''),expected),'body_integrity','Device request envelope integrity check failed')
        try:obj=json.loads(raw)
        except (ValueError,UnicodeDecodeError):raise ApiError(400,'json','Invalid JSON body')
        require(isinstance(obj,dict),'json','JSON object required');return obj
    def auth(self,device=False):
        actual=self.headers.get('Authorization','');expected='Bearer '+(self.server.device_token if device else self.server.client_token)
        if not hmac.compare_digest(actual.encode(),expected.encode()):
            audit=getattr(self.server,'audit_hook',None)
            if audit:audit(dict(kind='AUTH_REJECTED',device_route=device,actual_length=len(actual),expected_length=len(expected),other_role=hmac.compare_digest(actual.encode(),('Bearer '+(self.server.client_token if device else self.server.device_token)).encode()),network_peer=not ipaddress.ip_address(self.client_address[0]).is_loopback))
        require(hmac.compare_digest(actual.encode(),expected.encode()),'unauthorized','Valid role token required',401)
    def send_error(self,code,message=None,explain=None):
        audit=getattr(self.server,'audit_hook',None)
        if audit:audit(dict(kind='HTTP_SYNTAX_REJECTED',status=code))
        return super().send_error(code,message,explain)
    def run_route(self,method):
        try:
            uri=urlsplit(self.path);path=uri.path;parts=path.strip('/').split('/');query=parse_qs(uri.query)
            # The remote proxy terminates on its own listener. Never infer a
            # local operator from a proxy's loopback source or identity headers.
            if self.server.remote_only:
                require(not path.startswith(('/api/v1/local/','/api/v1/device/')),'remote_route_forbidden','This entry point exposes desktop chat only',403)
            if method=='GET' and path=='/health':return self.send_json(dict(service='versal-chat',api_version=1))
            if not path.startswith('/api/'):
                if method=='GET':return self.static(path)
                raise ApiError(404,'route','Route absent')
            device=path.startswith('/api/v1/device/');self.auth(device)
            store=self.server.store
            if method=='GET' and path=='/api/v1/state':return self.send_json(store.snapshot())
            if method=='GET' and path=='/api/v1/events':return self.stream(query)
            if method=='GET' and len(parts)==5 and parts[:3]==['api','v1','conversations'] and parts[4]=='messages':return self.send_json(store.messages(parts[3],query))
            body=self.body() if method in ['POST','PUT'] else {}
            if method=='POST' and path=='/api/v1/conversations':return self.send_json(store.new_conversation(path,body),201)
            if method=='POST' and len(parts)==5 and parts[:3]==['api','v1','conversations'] and parts[4]=='messages':return self.send_json(store.new_message(path,parts[3],body),201)
            if method=='PUT' and path=='/api/v1/view':return self.send_json(store.select(body))
            if method=='POST' and len(parts)==5 and parts[:3]==['api','v1','jobs'] and parts[4]=='cancel':return self.send_json(store.cancel(path,parts[3],body))
            if method=='POST' and path=='/api/v1/device/poll':
                request_id=self.headers.get('X-Versal-Request-Id')
                if request_id:require(len(request_id)==32 and all(c in '0123456789abcdef' for c in request_id),'request_id','Invalid device request ID')
                with store.lock:
                    fingerprint=hashlib.sha256(encoded(body)).hexdigest()
                    cached=self.server.device_poll_cache.get(request_id) if request_id else None
                    if cached:
                        require(cached[0]==fingerprint,'poll_conflict','Device request ID reused with different data',409)
                        response=cached[1]
                    else:
                        response=store.poll(body,peer_address=self.client_address[0])
                        if request_id:
                            self.server.device_poll_cache[request_id]=(fingerprint,response)
                            if len(self.server.device_poll_cache)>256:del self.server.device_poll_cache[next(iter(self.server.device_poll_cache))]
                return self.send_json(response)
            if method=='POST' and len(parts)==6 and parts[:4]==['api','v1','device','jobs'] and parts[5]=='update':return self.send_json(store.update(parts[4],body))
            if method=='POST' and path=='/api/v1/local/wifi':
                require(self.client_address[0] in ['127.0.0.1','::1'],'local_only','Provisioning is controller-local',403)
                receipt=self.server.provisioning_receipt
                require(receipt is not None and receipt.is_file(),'hardware_not_qualified','UART hardware/provisioning is not qualified yet',503)
                require(not self.server.provision_unresolved,'provision_unresolved','Previous provisioning requires board inspection before retry',503)
                require(self.server.provision_lock.acquire(blocking=False),'provision_busy','Provisioning already in progress',409)
                try:
                    from provision import provision,ProvisionError
                    try:value=provision(body.get('ssid'),body.get('password'),self.server.device_token,receipt)
                    except ProvisionError as error:
                        if 'remote state requires inspection' in str(error):self.server.provision_unresolved=True
                        raise ApiError(503,'provision_failed',str(error))
                    return self.send_json(value)
                finally:self.server.provision_lock.release()
            raise ApiError(404,'route','Route absent')
        except ApiError as error:
            audit=getattr(self.server,'audit_hook',None)
            if audit:audit(dict(kind='API_REJECTED',status=error.status,code=error.body['error']['code']))
            self.send_json(error.body,error.status)
        except ConnectionError:pass
        except Exception:
            self.send_json(dict(error=dict(code='internal',message='Relay operation failed')),500)
    def do_GET(self):self.run_route('GET')
    def do_POST(self):self.run_route('POST')
    def do_PUT(self):self.run_route('PUT')
    def stream(self,query):
        try:cursor=int(query.get('after',['0'])[0])
        except ValueError:raise ApiError(400,'cursor','Invalid event cursor')
        require(cursor>=0,'cursor','Cursor must be nonnegative')
        self.send_response(200);self.send_header('Content-Type','text/event-stream; charset=utf-8');self.send_header('Cache-Control','no-store');self.send_header('X-Accel-Buffering','no');self.end_headers()
        last_ping=time.monotonic()
        try:
            while not self.server.stopping.is_set():
                events=self.server.store.events(cursor)
                for event in events:
                    self.wfile.write(('id: '+str(event['seq'])+'\nevent: change\ndata: ').encode()+encoded(event)+b'\n\n');cursor=event['seq']
                if events or time.monotonic()-last_ping>=10:
                    if not events:self.wfile.write(b': heartbeat\n\n')
                    self.wfile.flush();last_ping=time.monotonic()
                self.server.stopping.wait(.15)
        except ConnectionError:pass
        self.close_connection=True
    def static(self,path):
        root=self.server.static_root
        require(root is not None,'route','UI build unavailable',404)
        relative='index.html' if path=='/' else path.lstrip('/')
        target=(root/relative).resolve()
        require(target.is_relative_to(root) and target.is_file(),'route','Static file absent',404)
        types={'.html':'text/html; charset=utf-8','.js':'text/javascript; charset=utf-8','.css':'text/css; charset=utf-8','.svg':'image/svg+xml','.png':'image/png'}
        data=target.read_bytes();self.send_response(200);self.send_header('Content-Type',types.get(target.suffix,'application/octet-stream'));self.send_header('Content-Length',str(len(data)))
        self.send_header('Content-Security-Policy',"default-src 'self'; connect-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; frame-ancestors 'none'")
        self.send_header('X-Content-Type-Options','nosniff');self.end_headers();self.wfile.write(data)

def main():
    p=argparse.ArgumentParser();p.add_argument('--state-dir',type=Path,required=True);p.add_argument('--host',default='127.0.0.1');p.add_argument('--port',type=int,default=8765);p.add_argument('--static-root',type=Path);p.add_argument('--provisioning-receipt',type=Path);p.add_argument('--remote-port',type=int)
    args=p.parse_args();private_directory(args.state_dir)
    auth=args.state_dir/'auth.json'
    if not auth.exists():
        auth.write_text(json.dumps(dict(client_token=secrets.token_urlsafe(32),device_token=secrets.token_urlsafe(32)),indent=2)+'\n')
        if os.name!='nt':auth.chmod(0o600)
    credentials=json.loads(auth.read_text());store=Store(args.state_dir/'chats.sqlite3')
    server=Relay((args.host,args.port),store,**credentials,static_root=args.static_root,provisioning_receipt=args.provisioning_receipt)
    remote=remote_thread=None
    if args.remote_port is not None:
        if not 1<=args.remote_port<=65535 or args.remote_port==args.port:raise ValueError('Invalid separate remote listener')
        remote=Relay(('127.0.0.1',args.remote_port),store,**credentials,static_root=args.static_root,remote_only=True)
        remote_thread=threading.Thread(target=remote.serve_forever,daemon=True);remote_thread.start()
    print('VERSAL_CHAT_RELAY_READY',args.host,args.port,'api=1',flush=True)
    if remote:print('VERSAL_CHAT_REMOTE_INGRESS_READY loopback_port='+str(args.remote_port),flush=True)
    try:server.serve_forever()
    except KeyboardInterrupt:pass
    finally:
        if remote:remote.shutdown();remote.server_close();remote_thread.join(timeout=3)
        server.server_close()
        with store.lock:store.db.close()
if __name__=='__main__':main()
