import json,uuid,datetime,urllib.request,urllib.error
from bridge import jwt,USERS
BASE='http://127.0.0.1:59374/rest/v1/'
W='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
D=datetime.date.today().isoformat()
def request(path,body=None,account='one',method='POST',token=None,headers=None):
 h={'Authorization':'Bearer '+(token or jwt(account)),'Content-Type':'application/json','Accept':'application/json'}
 h.update(headers or {})
 req=urllib.request.Request(BASE+path,data=json.dumps(body).encode() if body is not None else None,headers=h,method=method)
 try:r=urllib.request.urlopen(req,timeout=15)
 except urllib.error.HTTPError as e:r=e
 b=r.read()
 return r.status,json.loads(b) if b else None
def read(day,account='one',w=W):
 status,x=request('rpc/read_field_service_day',{'p_day':day,'p_workspace':w},account)
 assert status==200,(status,x)
 return x
def write(day,rev,hours,note,studies=(),remove=False,rid=None,account='one'):
 status,x=request('rpc/write_field_service_day',{'p_day':day,'p_workspace':W,'p_revision':rev,'p_request_id':rid or str(uuid.uuid4()),'p_hours':hours,'p_studies':list(studies),'p_note':note,'p_remove':remove},account)
 return status,x
D2=(datetime.date.today()-datetime.timedelta(days=4)).isoformat()
base=read(D)
print('HTTP initial',base['revision'],base['record']['hours_exact'])
a=base['revision']
rid=str(uuid.uuid4())
st,win=write(D,a,'18.25','Synthetic original',rid=rid)
assert st==200 and win['outcome']=='saved'
st,lose=write(D,a,'17.25','Stale browser note')
assert st==200 and lose['outcome']=='conflict'
assert lose['record']['hours_exact']=='18.25'
st,review=write(D,win['revision'],'18.25','Reviewed browser note')
assert st==200 and review['outcome']=='saved'
st,again=write(D,a,'18.25','Synthetic original',rid=rid)
assert again==win and read(D)['record']['note']=='Reviewed browser note'
print('PASS native first, stale browser rejected, reviewed browser save, historical receipt exact/fresh state')
b=read(D2)
st,web=write(D2,b['revision'],'2.125','Browser first')
assert st==200 and web['outcome']=='saved'
st,native=write(D2,b['revision'],'5.125','Native stale')
assert st==200 and native['outcome']=='conflict'
st,native=write(D2,web['revision'],'5.125','Browser first')
assert st==200 and native['outcome']=='saved'
print('PASS browser first, stale native rejected, reviewed native save preserves note')
# Real legacy PostgREST rejects ordinary old table write. Note: old browser
# client ignores returned error; separate browser reproduction below.
st,err=request('daily_records?user_id=eq.'+USERS['one'][0]+'&date=eq.'+D,method='DELETE')
assert st in (401,403) and err['code']=='42501',(st,err)
st,err=request('daily_records?on_conflict=user_id,date',[{'user_id':USERS['one'][0],'date':D,'hours':0,'bible_studies':[],'note':'stale'}],headers={'Prefer':'resolution=merge-duplicates,return=representation'})
assert st in (401,403) and err['code']=='42501',(st,err)
st,err=request('rpc/add_bible_study_with_visit',{'p_visit_date':D,'p_householder_id':'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','p_establishment_id':None,'p_note':'Bible Study','p_visit_id':str(uuid.uuid4())})
assert st in (401,403) and err['code']=='42501',(st,err)
print('PASS original REST upsert, empty-day delete, and linked definer write rejected')
st,err=request('rpc/read_field_service_day',{'p_day':D,'p_workspace':'dddddddd-dddd-4ddd-8ddd-dddddddddddd'})
assert st in (401,403) and err['code']=='42501'
assert read(D,'two')['record'] is None
st,err=write(D,'0','1','other',account='two')
assert st in (401,403) and err['code']=='42501'
assert read(D,'two')['writes_enabled'] is False
print('PASS owner/workspace isolation and untouched legacy user')
# actual PostgREST linked transaction plus retry, no duplicates
base=read(D);visit=str(uuid.uuid4());contact=str(uuid.uuid4());r=str(uuid.uuid4())
body={'p_day':D,'p_workspace':W,'p_revision':base['revision'],'p_request_id':r,'p_visit_id':visit,'p_contact_id':contact,'p_establishment_id':None,'p_contact_name':'Synthetic linked study','p_remove':False}
st,link=request('rpc/write_field_service_visit',body)
assert st==200 and link['outcome']=='saved' and link['visit_id']==visit,(st,link)
st,retry=request('rpc/write_field_service_visit',body)
assert retry==link
st,rows=request('calls?id=eq.'+visit+'&select=id',method='GET')
assert st==200 and len(rows)==1,(st,rows)
st,rows=request('householders?id=eq.'+contact+'&select=id,statuses',method='GET')
assert st==200 and len(rows)==1 and rows[0]['statuses']==['bible_study'],(st,rows)
assert read(D)['record']['bible_studies'].count('visit:'+visit)==1
delete={**body,'p_revision':link['revision'],'p_request_id':str(uuid.uuid4()),'p_contact_id':None,'p_contact_name':None,'p_remove':True}
st,deleted=request('rpc/write_field_service_visit',delete)
assert st==200 and deleted['outcome']=='saved', (st,deleted)
assert deleted['record']['hours_exact']=='18.25' and deleted['record']['note']=='Reviewed browser note'
assert 'visit:'+visit not in deleted['record']['bible_studies']
print('PASS actual linked contact+call creation, exact retry one visit, delete preserves other fields')
