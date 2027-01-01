import base64, hashlib, hmac, json, time, os, urllib.request, urllib.error
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from pathlib import Path
ROOT=Path(__file__).parent
SECRET=(ROOT/'jwt-secret').read_text().strip().encode()
USERS={'one':('11111111-1111-4111-8111-111111111111','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'),'two':('22222222-2222-4222-8222-222222222222','cccccccc-cccc-4ccc-8ccc-cccccccccccc')}
def b64(x):return base64.urlsafe_b64encode(x).rstrip(b'=').decode()
def jwt(account='one',aal='aal1'):
 u,s=USERS[account];p={'sub':u,'session_id':s,'role':'authenticated','aal':aal,'aud':'authenticated','is_anonymous':False,'exp':int(time.time())+3600,'iat':int(time.time()),'email':account+'@example.invalid'}
 text=b64(b'{"alg":"HS256","typ":"JWT"}')+'.'+b64(json.dumps(p,separators=(',',':')).encode())
 return text+'.'+b64(hmac.new(SECRET,text.encode(),hashlib.sha256).digest())
def claims(token):
 try:
  a,b,c=token.split('.');assert hmac.compare_digest(b64(hmac.new(SECRET,(a+'.'+b).encode(),hashlib.sha256).digest()),c)
  return json.loads(base64.urlsafe_b64decode(b+'='*((4-len(b)%4)%4)))
 except: return None
def user(account):
 u,s=USERS[account];return {'id':u,'aud':'authenticated','role':'authenticated','email':account+'@example.invalid','is_anonymous':False,'factors':[],'app_metadata':{},'user_metadata':{},'created_at':'2026-01-01T00:00:00Z'}
def login(account='one'):
 return {'access_token':jwt(account),'token_type':'bearer','refresh_token':'synthetic-'+account,'expires_in':3600,'expires_at':int(time.time())+3600,'user':user(account)}
class Handler(BaseHTTPRequestHandler):
 def send(self,code,body,ctype='application/json',extra=None):
  self.send_response(code);self.send_header('Content-Type',ctype);self.send_header('Content-Length',str(len(body)));self.send_header('Cache-Control','no-store')
  for k,v in (extra or {}).items():self.send_header(k,v)
  self.end_headers();self.wfile.write(body)
 def handle_req(self):
  body=self.rfile.read(int(self.headers.get('Content-Length',0)))
  path=self.path
  if path.startswith('/rest/v1/'):
   headers={k:v for k,v in self.headers.items() if k.lower() in ('authorization','content-type','accept','prefer','range','range-unit','accept-profile','content-profile')}
   req=urllib.request.Request('http://127.0.0.1:59373/'+path[len('/rest/v1/'):],data=body if self.command in ('POST','PATCH','PUT') else None,method=self.command,headers=headers)
   try:r=urllib.request.urlopen(req,timeout=15)
   except urllib.error.HTTPError as e:r=e
   data=r.read();extra={k:v for k,v in r.headers.items() if k.lower() in ('content-range','range-unit','preference-applied','location')}
   self.send(r.status,data,r.headers.get('Content-Type','application/json'),extra);return
  if path.startswith('/auth/v1/token'):
   try:
    x=json.loads(body or b'{}');account='two' if x.get('email')=='two@example.invalid' or x.get('refresh_token')=='synthetic-two' else 'one'
    assert x.get('password')=='synthetic-password' or x.get('refresh_token') in ('synthetic-one','synthetic-two')
    self.send(200,json.dumps(login(account)).encode())
   except:self.send(400,b'{"message":"Synthetic credentials required"}')
   return
  if path.startswith('/auth/v1/user'):
   c=claims(self.headers.get('Authorization','').removeprefix('Bearer '))
   account=next((a for a,(u,s) in USERS.items() if c and c.get('sub')==u),None)
   self.send(200 if account else 401,json.dumps(user(account) if account else {'message':'Synthetic token required'}).encode());return
  if path.startswith('/auth/v1/logout'):self.send(204,b'');return
  if path=='/ping':self.send(200,b'{"ok":true}');return
  f=ROOT/'browser'/('index.html' if path.split('?')[0]=='/' else path.split('?')[0].lstrip('/'))
  if f.is_file() and f.resolve().is_relative_to((ROOT/'browser').resolve()):
   self.send(200,f.read_bytes(),'application/javascript' if f.suffix=='.js' else 'text/css' if f.suffix=='.css' else 'text/html');return
  self.send(404,b'{"message":"not found"}')
 do_GET=do_POST=do_PATCH=do_DELETE=do_PUT=do_HEAD=handle_req
if __name__=='__main__':ThreadingHTTPServer(('127.0.0.1',59374),Handler).serve_forever()
