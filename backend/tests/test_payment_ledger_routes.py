from unittest.mock import AsyncMock, MagicMock
from types import SimpleNamespace
from uuid import uuid4
import pytest
from fastapi import HTTPException
from app.routers.billing import wayforpay as r
from app.services import wayforpay_service as w
from app.config import settings

USER_ID=str(uuid4())

@pytest.fixture(autouse=True)
def creds(monkeypatch):
    monkeypatch.setattr(settings,'wayforpay_merchant_login','test_merchant')
    monkeypatch.setattr(settings,'wayforpay_secret_key','test_secret')
    monkeypatch.setattr(settings,'wayforpay_merchant_domain','ua.vitaloop.today')

def fake_request(origin='https://ua.vitaloop.today'):
    req=MagicMock()
    req.headers={'origin':origin}
    return req

class FakeBuilder:
    def __init__(self,return_data='applied',err=None):
        self.calls=[]
        self.return_data=return_data;self.err=err
    def table(self,name):
        assert name=='wayforpay_checkout_orders'
        self.calls.append(('table',name))
        return self
    def insert(self,data):
        self.calls.append(('insert',data))
        return self
    def rpc(self,name,args):
        assert name=='finalize_wayforpay_initial_payment'
        self.calls.append(('rpc',args))
        return self
    def execute(self):
        if self.err:raise self.err
        return SimpleNamespace(data=self.return_data)

@pytest.mark.asyncio
async def test_checkout_persists_expected_fields_before_return(monkeypatch):
    f=FakeBuilder()
    monkeypatch.setattr(r.svc,'_get_supabase',lambda:f)
    async def run(fn):return fn()
    monkeypatch.setattr(r.svc,'_run',run)
    payload=await r.create_checkout(r.CheckoutRequest(plan='monthly'),fake_request(),{"sub":USER_ID,"email":"test@example.invalid"})
    inserted=dict(f.calls)[ "insert" ]
    assert inserted['user_id']==USER_ID
    assert inserted['amount']=='249.00'
    assert inserted['currency']=='UAH'
    assert inserted['plan']=='monthly'
    assert inserted['order_reference']==payload['orderReference']
    assert inserted['merchant_account']=='test_merchant'

@pytest.mark.asyncio
async def test_checkout_db_failure_never_returns_checkout(monkeypatch):
    f=FakeBuilder(err=RuntimeError('database down'))
    monkeypatch.setattr(r.svc,'_get_supabase',lambda:f)
    async def run(fn):return fn()
    monkeypatch.setattr(r.svc,'_run',run)
    with pytest.raises(HTTPException) as ex:
        await r.create_checkout(r.CheckoutRequest(plan='monthly'),fake_request(),{"sub":USER_ID,"email":"test@example.invalid"})
    assert ex.value.status_code==503

def fake_webhook(amount='249.00',order_reference='vtl-stored-order',status='Approved',valid=True):
    fields={
      'merchantAccount':'test_merchant','orderReference':order_reference,
      'amount':amount,'currency':'UAH','authCode':'abc','cardPan':'444***444',
      'transactionStatus':status,'reasonCode':'1100'
    }
    fields['merchantSignature']=w._hmac_md5([str(fields[k]) for k in
      ('merchantAccount','orderReference','amount','currency','authCode','cardPan','transactionStatus','reasonCode')], 'test_secret')
    if not valid:fields['merchantSignature']='wrong'
    request=MagicMock()
    request.headers={}
    async def body():return __import__('json').dumps(fields).encode()
    async def json_body():return fields
    request.body=body
    request.json=json_body
    return request

@pytest.mark.asyncio
async def test_approved_webhook_finalizes_by_stored_order_not_client_claims(monkeypatch):
    f=FakeBuilder('applied')
    monkeypatch.setattr(r.svc,'_get_supabase',lambda:f)
    async def run(fn):return fn()
    monkeypatch.setattr(r.svc,'_run',run)
    resp=await r.wayforpay_webhook(fake_webhook())
    assert resp['status']=='accept'
    args=dict(f.calls)['rpc']
    assert 'p_order_reference' in args
    assert 'user_id' not in args and 'plan' not in args and 'recToken' not in args

@pytest.mark.asyncio
async def test_unknown_order_declined_no_entitlement(monkeypatch):
    f=FakeBuilder('unknown_order')
    monkeypatch.setattr(r.svc,'_get_supabase',lambda:f)
    async def run(fn):return fn()
    monkeypatch.setattr(r.svc,'_run',run)
    with pytest.raises(HTTPException) as ex:
        await r.wayforpay_webhook(fake_webhook())
    assert ex.value.status_code==409

@pytest.mark.asyncio
async def test_duplicate_callback_no_second_write(monkeypatch):
    f=FakeBuilder('already_processed')
    monkeypatch.setattr(r.svc,'_get_supabase',lambda:f)
    async def run(fn):return fn()
    monkeypatch.setattr(r.svc,'_run',run)
    assert (await r.wayforpay_webhook(fake_webhook()))['status']=='accept'

@pytest.mark.asyncio
async def test_write_failure_not_acknowledged(monkeypatch):
    f=FakeBuilder(err=RuntimeError('db outage'))
    monkeypatch.setattr(r.svc,'_get_supabase',lambda:f)
    async def run(fn):return fn()
    monkeypatch.setattr(r.svc,'_run',run)
    with pytest.raises(HTTPException) as ex:
        await r.wayforpay_webhook(fake_webhook())
    assert ex.value.status_code==503

@pytest.mark.asyncio
async def test_wrong_signature_blocks_db_lookup(monkeypatch):
    def forbid():raise AssertionError('must not call DB')
    monkeypatch.setattr(r.svc,'_get_supabase',forbid)
    with pytest.raises(HTTPException) as ex:
        await r.wayforpay_webhook(fake_webhook(valid=False))
    assert ex.value.status_code==400

@pytest.mark.parametrize('value', [None,False,float('nan'),'NaN','Infinity','1.001','-1','0','not-amount'])
def test_amount_bad(value):
    with pytest.raises(ValueError):
        w.require_valid_amount(value)
