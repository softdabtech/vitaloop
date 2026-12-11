import pytest
from app.services import wayforpay_service as w
from app.config import settings

def payload():
    return {
        "merchantAccount":"","orderReference":"vtl-00000000-0000-0000-0000-000000000000-1-aabbcc",
        "amount":"0","currency":"UAH","authCode":"","cardPan":"",
        "transactionStatus":"Approved","reasonCode":"1100",
    }

def sign(p,key):
    p["merchantSignature"]=w._hmac_md5([str(p.get(k,"")) for k in [
        "merchantAccount","orderReference","amount","currency",
        "authCode","cardPan","transactionStatus","reasonCode"
    ]],key)
    return p

def test_no_key_forbids_signed_webhook(monkeypatch):
    monkeypatch.setattr(settings,"wayforpay_secret_key","")
    monkeypatch.setattr(settings,"wayforpay_merchant_login","")
    assert not w.verify_webhook_signature(sign(payload(),""))

def test_no_merchant_forbids_webhook(monkeypatch):
    monkeypatch.setattr(settings,"wayforpay_secret_key","sample-test-key")
    monkeypatch.setattr(settings,"wayforpay_merchant_login","")
    assert not w.verify_webhook_signature(sign(payload(),"sample-test-key"))

def test_mismatched_merchant_forbids_webhook_even_if_signature_valid(monkeypatch):
    monkeypatch.setattr(settings,"wayforpay_secret_key","sample-test-key")
    monkeypatch.setattr(settings,"wayforpay_merchant_login","merchant-expected")
    assert not w.verify_webhook_signature(sign(payload(),"sample-test-key"))

def test_configured_merchant_accepts_genuine_signature(monkeypatch):
    monkeypatch.setattr(settings,"wayforpay_secret_key","sample-test-key")
    monkeypatch.setattr(settings,"wayforpay_merchant_login","merchant-expected")
    p=payload()
    p["merchantAccount"]="merchant-expected"
    assert w.verify_webhook_signature(sign(p,"sample-test-key"))

def test_no_credentials_blocks_checkout(monkeypatch):
    monkeypatch.setattr(settings,"wayforpay_secret_key","")
    monkeypatch.setattr(settings,"wayforpay_merchant_login","")
    with pytest.raises(ValueError,match="not configured"):
        w.build_purchase_payload(user_id="00000000-0000-0000-0000-000000000000",plan="monthly",client_email="test@example.invalid")
