"use strict";
const {test} = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');
const path = require('node:path');
const source = fs.readFileSync(path.join(__dirname, '../pb_public/account/account.js'), 'utf8');
function page({reset=false,language='de',token='header.payload.signature',status=204,error=false,data={}}={}) {
  const nodes = new Map();
  for(const id of ['eyebrow','title','explain','password-label','confirm-label','rules','footer','password-fields','account-form','submit','status','finish','password','confirm']) nodes.set(id,{textContent:'',value:'',hidden:false,dataset:{},listeners:{},addEventListener(n,f){this.listeners[n]=f;}});
  const buttons=['de','en'].map(language=>({dataset:{language},attrs:{},listeners:{},addEventListener(n,f){this.listeners[n]=f;},setAttribute(n,v){this.attrs[n]=v;}}));
  const location={hash:'#token='+token,pathname:'/account/'+(reset?'reset-password':'verify-email')+'/'};
  const document={documentElement:{},getElementById:id=>nodes.get(id),querySelectorAll:()=>buttons};
  const calls=[];const lifecycle={};let replaced;
  vm.runInNewContext(source,{URLSearchParams,location,navigator:{language},history:{replaceState(...args){replaced=args;location.hash='';}},document,AbortController,setTimeout,clearTimeout,addEventListener:(n,f)=>lifecycle[n]=f,fetch:async(url,options)=>{calls.push({url,options});if(error)throw new Error('never shown raw');return{status,json:async()=>({data})};}});
  return {nodes,buttons,calls,lifecycle,get replaced(){return replaced;},submit:()=>nodes.get('account-form').listeners.submit({preventDefault(){}})};
}
test('removes fragment before any request and never confirms on GET',()=>{const p=page();assert.deepEqual(p.replaced,[null,'','/account/verify-email/']);assert.equal(p.calls.length,0);assert.equal(p.nodes.get('account-form').hidden,false);});
test('verification succeeds, consumes local token and has no credential/referrer',async()=>{const p=page();await p.submit();assert.equal(p.calls.length,1);const c=p.calls[0];assert.equal(c.url,'/api/collections/users/confirm-verification');assert.equal(c.options.credentials,'omit');assert.equal(c.options.referrerPolicy,'no-referrer');assert.equal(c.options.redirect,'error');assert.equal(JSON.parse(c.options.body).token,'header.payload.signature');assert.equal(p.nodes.get('status').textContent,'Deine E-Mail-Adresse wurde bestätigt.');await p.submit();assert.equal(p.calls.length,1);});
test('reset requires matching strong passwords before contacting API',async()=>{const p=page({reset:true});p.nodes.get('password').value='weak';await p.submit();assert.equal(p.calls.length,0);p.nodes.get('confirm').value='weak';await p.submit();assert.match(p.nodes.get('status').textContent,/Regeln/);assert.equal(p.calls.length,0);p.nodes.get('password').value=p.nodes.get('confirm').value='NewPassword123!';await p.submit();assert.equal(p.calls.length,1);assert.equal(p.calls[0].url,'/api/collections/users/confirm-password-reset');assert.equal(p.nodes.get('password').value,'');assert.match(p.nodes.get('finish').textContent,/erneut an/);});
test('invalid, expired and used server tokens show safe translated error',async()=>{for(const language of ['de','en']){const p=page({language,status:400});await p.submit();assert.equal(p.nodes.get('account-form').hidden,true);assert.match(p.nodes.get('status').textContent,language==='de'?/ungültig, abgelaufen/:/invalid, expired/);assert.doesNotMatch(p.nodes.get('status').textContent,/header.payload/);}});
test('malformed token cannot trigger request or inject content',async()=>{const p=page({token:'<script>alert(1)</script>'});await p.submit();assert.equal(p.calls.length,0);assert.equal(p.nodes.get('account-form').hidden,true);assert.doesNotMatch(p.nodes.get('status').textContent,/<script>/);});
test('DE/EN switch keeps form state and uses textContent',()=>{const p=page();p.buttons[1].listeners.click();assert.equal(p.nodes.get('title').textContent,'Verify email');p.buttons[0].listeners.click();assert.equal(p.nodes.get('title').textContent,'E-Mail bestätigen');assert.equal(p.buttons[0].attrs['aria-pressed'],'true');});
test('offline and 429 messages expose no raw errors',async()=>{const p=page({error:true});await p.submit();assert.match(p.nodes.get('status').textContent,/Verbindung/);assert.doesNotMatch(p.nodes.get('status').textContent,/never shown/);const q=page({status:429});await q.submit();assert.match(q.nodes.get('status').textContent,/Zu viele/);});
test('pagehide clears token and passwords before a back/forward restore',async()=>{const p=page({reset:true});p.nodes.get('password').value='secret';p.lifecycle.pagehide();assert.equal(p.nodes.get('password').value,'');await p.submit();assert.equal(p.calls.length,0);assert.equal(p.nodes.get('account-form').hidden,true);});
test('assets contain no browser storage, dynamic HTML, analytics or remote resource URL',()=>{assert.doesNotMatch(source,/console\.|localStorage|sessionStorage|innerHTML|document\.write|https?:\/\//);});

test("German copy preserves Unicode characters",()=>{const german=source.slice(source.indexOf("de: {"),source.indexOf("en: {"));assert.doesNotMatch(german,/\?/);assert.match(german,/Pr\u00fcfe/);});

test('password field validation keeps a valid reset link usable and never displays server details',async()=>{
  const p=page({reset:true,status:400,data:{password:{message:'private policy diagnostic'}}});
  p.nodes.get('password').value=p.nodes.get('confirm').value='NewPassword123!';
  await p.submit();
  assert.equal(p.nodes.get('account-form').hidden,false);
  assert.match(p.nodes.get('status').textContent,/Regeln/);
  assert.doesNotMatch(p.nodes.get('status').textContent,/private policy/);
  await p.submit();assert.equal(p.calls.length,2);
});

test('256 character passwords are rejected before making a request',async()=>{
  const p=page({reset:true});p.nodes.get('password').value=p.nodes.get('confirm').value='Ab1!'+ 'x'.repeat(252);
  await p.submit();assert.equal(p.calls.length,0);
});

test('native service binds PocketBase only to loopback',()=>{
  const service=fs.readFileSync(path.join(__dirname,'../deploy/shopbandit-pocketbase.service'),'utf8');
  assert.match(service,/--http=127\.0\.0\.1:8090/);assert.doesNotMatch(service,/--http=0\.0\.0\.0/);
});

test('push transport failures cannot log endpoint capability URLs',()=>{
  const hook=fs.readFileSync(path.join(__dirname,'../pb_hooks/shopbandit.js'),'utf8');
  const entries=[...hook.matchAll(/logger\(\)\.warn\([^\n]+/g)].map(match=>match[0]);
  assert.ok(entries.length>0);
  for(const entry of entries) assert.doesNotMatch(entry,/String\(|endpoint_url|deliveryUrl\(|\berr\b|\burl\b/);
});

test('Docker Caddy preserves the reviewed allowlist and uses only the internal HTTP service',()=>{
  const native=fs.readFileSync(path.join(__dirname,'../deploy/Caddyfile'),'utf8');
  const docker=fs.readFileSync(path.join(__dirname,'../deploy/Caddyfile.docker'),'utf8');
  const api=source=>source.match(/@appApi path_regexp[^\n]+/)[0].trim();
  assert.equal(api(docker),api(native));
  assert.match(docker,/^:80 \{/m);
  assert.doesNotMatch(docker,/reverse_proxy (?!pocketbase:8090)/);
  assert.doesNotMatch(docker,/trusted_proxies\s|:443\s*\{/);
  assert.equal((docker.match(/header_up X-Real-IP \{remote_host\}/g)||[]).length,2);
  assert.equal((docker.match(/header_up -Forwarded/g)||[]).length,2);
  assert.match(docker,/respond "Not found" 404/);
});
