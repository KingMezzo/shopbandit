#!/usr/bin/env python3
"""Runs INSIDE a disposable PB network; SMTP messages/tokens stay only in RAM."""
import concurrent.futures
import email
import email.policy
import html
import json
import os
import re
import socketserver
import threading
import time
import urllib.error
import urllib.request
import uuid

BASE='http://127.0.0.1:8090'
DOCKER=os.environ.get('SHOPBANDIT_DOCKER_CADDY')=='1'
PUBLIC='http://caddy:80' if DOCKER else 'http://127.0.0.1:8080'
messages=[]
secrets=[]
lock=threading.Lock()

class SMTP(socketserver.StreamRequestHandler):
    def handle(self):
        self.wfile.write(b'220 localhost test SMTP\r\n')
        while line := self.rfile.readline():
            command=line.decode('ascii',errors='replace').strip().upper()
            if command.startswith(('EHLO','HELO')):
                self.wfile.write(b'250-localhost\r\n250 SIZE 1000000\r\n')
            elif command.startswith(('MAIL FROM','RCPT TO','RSET','NOOP')):
                self.wfile.write(b'250 OK\r\n')
            elif command=='DATA':
                self.wfile.write(b'354 End with dot\r\n')
                data=[]
                while (part:=self.rfile.readline()) not in (b'.\r\n',b''):
                    data.append(part[1:] if part.startswith(b'..') else part)
                with lock:messages.append(email.message_from_bytes(b''.join(data),policy=email.policy.default))
                self.wfile.write(b'250 Stored in RAM\r\n')
            elif command=='QUIT':
                self.wfile.write(b'221 Bye\r\n');return
            else:self.wfile.write(b'502 Unsupported\r\n')

class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address=True
    daemon_threads=True


def request(path,body=None,token='',base=BASE,method=None,expected=None,headers=None):
    h=dict(headers or {})
    if body is not None:h['Content-Type']='application/json'
    if token:h['Authorization']=token
    req=urllib.request.Request(base+path,None if body is None else json.dumps(body).encode(),h,method=method)
    try:
        with urllib.request.urlopen(req,timeout=12) as res:status,data,hs=res.status,res.read(),res.headers
    except urllib.error.HTTPError as error:status,data,hs=error.code,error.read(),error.headers
    if expected is not None:
        detail={}
        if status != expected and data and 'application/json' in hs.get('content-type',''):
            fields=json.loads(data).get('data',{})
            detail={key:fields[key].get('code','') for key in ('token','password','passwordConfirm','household','name','fixture') if isinstance(fields.get(key),dict)}
        assert status==expected,(path,status,'expected',expected,'validation codes',detail)
    return status,(json.loads(data) if data and 'application/json' in hs.get('content-type','') else data),hs


def api(action,body=None,token='',**kwargs):
    if DOCKER:kwargs.setdefault('base',PUBLIC)
    return request('/api/collections/users/'+action,body,token,**kwargs)


def mail_token(recipient,kind):
    for _ in range(100):
        with lock:
            for i,msg in enumerate(messages):
                if recipient not in str(msg['To']):continue
                content=msg.get_body(preferencelist=('html',))
                if content is None:continue
                body=content.get_content()
                match=re.search(r'/account/'+kind+r'/#token=([A-Za-z0-9_.-]+)',html.unescape(body))
                if match:
                    messages.pop(i)
                    token=match.group(1);secrets.append(token)
                    assert '/_/' not in body and '?token=' not in body
                    return token
        time.sleep(.05)
    raise AssertionError('Expected test mail was not delivered to local RAM sink')


def app_routes(auth,user):
    # Real authenticated writes and an SSE event across the public proxy.
    _,categories,_=request('/api/collections/categories/records',token=auth,base=PUBLIC,expected=200)
    assert categories['items'], 'Household categories unavailable through proxy'
    with urllib.request.urlopen(PUBLIC+'/api/realtime',timeout=10) as stream:
        client=None
        while client is None:
            line=stream.readline().decode()
            assert line, 'Realtime stream ended before handshake'
            if line.startswith('data:'):client=json.loads(line[5:])['clientId']
        request('/api/realtime',{'clientId':client,'subscriptions':['list_entries/*']},auth,base=PUBLIC,expected=204)
        item=uuid.uuid4().hex[:15]
        request('/api/collections/catalog_items/records',{'id':item,'household':user['household'],'name':'Proxy test','name_normalized':'proxy test','category':categories['items'][0]['id']},auth,base=PUBLIC,expected=200)
        _,entry,_=request('/api/collections/list_entries/records',{'household':user['household'],'catalog_item':item,'added_by':user['id'],'quantity':'2'},auth,base=PUBLIC,expected=200)
        delivered=False
        while not delivered:
            line=stream.readline().decode()
            assert line, 'Realtime stream ended before list event'
            if line.startswith('data:'):
                event=json.loads(line[5:]);delivered=event.get('record',{}).get('id')==entry['id']
        assert delivered
    request('/api/collections/list_entries/records/'+entry['id'],{'quantity':'3'},auth,base=PUBLIC,method='PATCH',expected=200)
    _,listing,_=request('/api/collections/list_entries/records',token=auth,base=PUBLIC,expected=200)
    assert any(row['id']==entry['id'] and row['quantity']=='3' for row in listing['items'])
    print('ok public login/registration, category/catalog/list writes and real SSE event',flush=True)


def main():
    smtp=Server(('0.0.0.0',1025),SMTP)
    threading.Thread(target=smtp.serve_forever,daemon=True).start()
    for _ in range(100):
        try:
            if request('/api/health')[0]==200:break
        except OSError:time.sleep(.1)
    else:raise AssertionError('Disposable PB unavailable')
    for _ in range(100):
        try:
            if request('/api/health',base=PUBLIC)[0]==200:break
        except OSError:pass
        time.sleep(.1)
    else:raise AssertionError('Caddy unavailable')
    _,admin,_=request('/api/collections/_superusers/auth-with-password',{'identity':'account-test@example.com','password':'LocalAccountTest123!x'},expected=200)
    admin=admin['token'];secrets.append(admin)
    def collection(patch):
        status,body,_=request('/api/collections/users',patch,admin,method='PATCH')
        assert status==200,('collection fixture update',status,body.get('data',{}))
    def signup(email_address):
        _,record,_=api('records',{'email':email_address,'name':'Account Test','password':'OriginalPass123!','passwordConfirm':'OriginalPass123!'},expected=200)
        return record
    a=signup('a@example.com')
    b=signup('b@example.com')
    _,b,_=request('/api/collections/users/records/'+b['id'],token=admin,expected=200)
    # The login action limit is shared by IP with the preceding admin login.
    time.sleep(3.1)
    _,auth,_=api('auth-with-password',{'identity':'a@example.com','password':'OriginalPass123!'},expected=200)
    old_auth=auth['token'];secrets.append(old_auth)
    app_routes(old_auth,auth['record'])
    api('request-verification',{'email':'a@example.com'},base=PUBLIC,expected=204)
    verification=mail_token('a@example.com','verify-email')
    api('confirm-verification',{'token':verification},base=PUBLIC,expected=204)
    api('confirm-verification',{'token':verification},base=PUBLIC,expected=400)
    api('confirm-verification',{'token':'invalid-token'},base=PUBLIC,expected=400)
    _,me,_=api('auth-refresh',{},old_auth,expected=200)
    assert me['record']['verified'] is True
    print('ok verification: delivered template, valid, reused and malformed links',flush=True)

    collection({'verificationToken':{'duration':10},'passwordResetToken':{'duration':10}})
    api('request-verification',{'email':'b@example.com'},expected=204)
    expired_verify=mail_token('b@example.com','verify-email')
    api('request-password-reset',{'email':'b@example.com'},expected=204)
    expired_reset=mail_token('b@example.com','reset-password')
    time.sleep(11.1)
    api('confirm-verification',{'token':expired_verify},base=PUBLIC,expected=400)
    api('confirm-password-reset',{'token':expired_reset,'password':'NewExpired123!','passwordConfirm':'NewExpired123!'},base=PUBLIC,expected=400)
    collection({'verificationToken':{'duration':86400},'passwordResetToken':{'duration':1800}})
    print('ok expired verification/reset links rejected by real pinned PocketBase',flush=True)
    signup('c@example.com')
    api('request-verification',{'email':'c@example.com'},base=PUBLIC,expected=204)
    concurrent_verify=mail_token('c@example.com','verify-email')
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        statuses=list(pool.map(lambda _:api('confirm-verification',{'token':concurrent_verify},base=PUBLIC)[0],range(2)))
    assert sorted(statuses)==[204,400],('concurrent verification statuses',statuses)
    print('ok concurrent verification consumes token once',flush=True)

    api('request-password-reset',{'email':'a@example.com'},base=PUBLIC,expected=204)
    reset=mail_token('a@example.com','reset-password')
    new_password='UpdatedPassword123!';secrets.append(new_password)
    body={'token':reset,'password':new_password,'passwordConfirm':new_password}
    api('confirm-password-reset',body,base=PUBLIC,expected=204)
    _,preserved,_=request('/api/collections/users/records/'+a['id'],token=admin,expected=200)
    assert preserved['name']=='Concurrent profile edit' and preserved['household']==b['household'], 'Reset overwrote a concurrent profile/membership edit'
    print('ok reset preserves profile and membership committed after native token lookup',flush=True)
    api('confirm-password-reset',body,base=PUBLIC,expected=400)
    api('confirm-password-reset',{'token':'bad','password':new_password,'passwordConfirm':new_password},base=PUBLIC,expected=400)
    api('auth-refresh',{},old_auth,expected=401)
    time.sleep(3.1)
    api('auth-with-password',{'identity':'a@example.com','password':'OriginalPass123!'},expected=400)
    api('auth-with-password',{'identity':'a@example.com','password':new_password},expected=200)
    print('ok reset: new password works; old password/auth token/reset token rejected',flush=True)

    api('request-password-reset',{'email':'a@example.com'},base=PUBLIC,expected=204)
    parallel=mail_token('a@example.com','reset-password')
    parallel_body={'token':parallel,'password':'ParallelPassword123!','passwordConfirm':'ParallelPassword123!'}
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        statuses=list(pool.map(lambda _:api('confirm-password-reset',parallel_body,base=PUBLIC)[0],range(2)))
    assert sorted(statuses)==[204,400],('concurrent reset statuses',statuses)
    print('ok concurrent reset consumes token once',flush=True)

    unknown=api('request-password-reset',{'email':'unknown@example.com'},base=PUBLIC,expected=204)
    known=api('request-password-reset',{'email':'b@example.com'},base=PUBLIC,expected=204)
    assert unknown[1]==known[1]==b''
    # Sixth request is limited; request action aliases share the same bucket.
    api('request-password-reset',{'email':'another@example.com'},base=PUBLIC,expected=429)
    request('/api/collections/'+a['collectionId']+'/request-password-reset',{'email':'another@example.com'},base=PUBLIC if DOCKER else BASE,expected=404 if DOCKER else 429)
    api('request-password-reset',{'email':'another@example.com'},base=PUBLIC,headers={'X-Real-IP':'203.0.113.99','X-Forwarded-For':'203.0.113.99','Forwarded':'for=203.0.113.99'},expected=429)
    print('ok enumeration resistance, reset rate limit, alias and spoofed-IP protection',flush=True)
    # Three verification requests and six confirmations of each kind were used
    # above. Exercise the exact production windows, without disabling any limit.
    for _ in range(2):api('request-verification',{'email':'unknown@example.com'},base=PUBLIC,expected=204)
    api('request-verification',{'email':'unknown@example.com'},base=PUBLIC,expected=429)
    request('/api/collections/'+a['collectionId']+'/request-verification',{'email':'unknown@example.com'},base=PUBLIC if DOCKER else BASE,expected=404 if DOCKER else 429)
    for action in ('confirm-verification','confirm-password-reset'):
        body={'token':'invalid','password':'InvalidTokenPass123!','passwordConfirm':'InvalidTokenPass123!'}
        for _ in range(4):api(action,body,base=PUBLIC,expected=400)
        api(action,body,base=PUBLIC,expected=429)
        request('/api/collections/'+a['collectionId']+'/'+action,body,base=PUBLIC if DOCKER else BASE,expected=404 if DOCKER else 429)
    print('ok verification request and both confirmation limits also protect collection aliases',flush=True)

    for page in ['/account/verify-email/','/account/reset-password/','/account/account.js','/account/account.css']:
        status,body,headers=request(page,base=PUBLIC,expected=200)
        assert headers['Cache-Control']=='no-store'
        assert headers['Referrer-Policy']=='no-referrer'
        assert headers['X-Content-Type-Options']=='nosniff'
        assert headers['X-Frame-Options']=='DENY'
        assert headers['Strict-Transport-Security']=='max-age=31536000'
        assert "frame-ancestors 'none'" in headers['Content-Security-Policy']
        assert "script-src 'self'" in headers['Content-Security-Policy']
    # Positive allowlist: names only; collection aliases and all admin routes
    # are denied before upstream, even with a valid test-superuser credential.
    blocked=['/_/','/_','/_/index.html','/api/settings','/api/collections','/api/logs','/api/backups','/api/sql','/api/collections/_superusers/auth-with-password','/api/collections/pbc_3142635823/auth-with-password','/api/collections/_superusers/records','/api/collections/users/../_superusers/records','/api/collections/%5fsuperusers/auth-with-password','/api/collections/users/records/../../../settings','/account/../_/']
    for path in blocked:
        request(path,token=admin,base=PUBLIC,expected=404)
    for path in ['/api/collections/users/records','/api/collections/categories/records','/api/collections/catalog_items/records','/api/collections/list_entries/records','/api/collections/households/records','/api/collections/push_endpoints/records']:
        request(path,token=admin,base=PUBLIC,expected=200)
    print('ok Caddy public allowlist: account/app routes work; admin/aliases/traversal denied',flush=True)
    _,logs,_=request('/api/logs?perPage=100',token=admin,expected=200)
    serialized=json.dumps(logs)
    for secret in secrets:assert secret not in serialized,'Sensitive value found in PocketBase activity logs'
    assert 'OriginalPass123!' not in serialized
    print('ok activity logs contain no passwords or reset/verification/auth tokens',flush=True)
    smtp.shutdown()
    print('ALL ACCOUNT INTEGRATION AND CADDY TESTS PASSED',flush=True)

if __name__=='__main__':main()
