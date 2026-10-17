"""Exercise real HTTP services, migration records and dev login; no third-party packages."""
import json, os, time, urllib.request, urllib.error, subprocess
base=os.environ.get('BASE_URL','http://localhost:8080')
def call(path, payload=None, token=None):
 headers={'Content-Type':'application/json'}
 if token: headers['Authorization']='Bearer '+token
 req=urllib.request.Request(base+path,data=json.dumps(payload).encode() if payload is not None else None,headers=headers)
 with urllib.request.urlopen(req,timeout=8) as response: return json.load(response)
deadline=time.monotonic()+240
while True:
 try:
  for service in ['platform','m1','m2','m3']:
   assert call('/api/'+service+'/ping')['data']['service']==service+'-service'
  break
 except (urllib.error.URLError,TimeoutError,AssertionError):
  if time.monotonic()>deadline: raise
  time.sleep(3)
assert call('/api/m2/integration-check')['data']['data']['service']=='m1-service'
try:
 call('/api/platform/auth/login',{'username':'student','password':'wrong'})
 raise AssertionError('invalid password accepted')
except urllib.error.HTTPError as error: assert error.code==401
login=call('/api/platform/auth/login',{'username':'student','password':'student-dev'})
token=login['data']['token']
assert call('/api/platform/auth/me',token=token)['data']['roles']==['STUDENT']
call('/api/platform/auth/logout',{},token)
try:
 call('/api/platform/auth/me',token=token)
 raise AssertionError('revoked token accepted')
except urllib.error.HTTPError as error: assert error.code==401
for service in ['platform','m1','m2','m3']:
 result=subprocess.run(['docker','compose','exec','-T','mysql','mysql','-u'+service+'_app','-plocal-'+service+'-only','-N','campus_'+service,'-e','SELECT COUNT(*) FROM flyway_schema_history WHERE success=1;'],capture_output=True,text=True,check=True)
 assert int(result.stdout.strip())>=1
print('PASS: four services, real M2 -> M1 HTTP, login/revocation and four Flyway histories')
