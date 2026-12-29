import os, sys, unittest
from pathlib import Path
from unittest.mock import patch
from types import SimpleNamespace
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import roundtable as rt
A="00000000-0000-4000-8000-000000000001"
ROOM="00000000-0000-4000-8000-000000000002"
REQ="00000000-0000-4000-8000-000000000003"
class Fake:
    def __init__(self): self.calls=[]
    def rpc(self,name,params):
        assert name=="rt_command"
        self.calls.append(params)
        op=params["p_op"]; d=params["p_data"]
        def execute():
            if op=="list": value=[]
            elif op=="create" or op=="join": value={"id":ROOM}
            elif op=="invite": value={"ok":True}
            elif op=="send":
                value={"accepted":True,"ai":d["target"]!="none","turn_id":REQ,"target":d["target"],"mode":"hangout","history":[{"speaker":"Architect","body":d["body"],"kind":"human"}]}
            else: value={"accepted":True}
            return SimpleNamespace(data=value)
        return SimpleNamespace(execute=execute)
class Provider:
    calls=[]
    fail=False
    async def __aenter__(self): return self
    async def __aexit__(self,*_): pass
    async def post(self,url,**kwargs):
        self.calls.append(kwargs["json"])
        if self.fail: raise RuntimeError("provider offline")
        return SimpleNamespace(raise_for_status=lambda:None,json=lambda:{"choices":[{"message":{"content":"HELLO CAT!"}}]})
class Tests(unittest.TestCase):
    def setUp(self):
        self.sb=Fake(); Provider.calls=[];Provider.fail=False
        async def auth(bearer):
            if bearer!="Bearer good": raise HTTPException(401,"bad")
            return A,self.sb
        app=FastAPI()
        rt.install_roundtable(app,auth,lambda _:None,{"monday":"public persona"},lambda body:"blocked" not in body,"test-only",allow_ai=True)
        self.client=TestClient(app);self.headers={"Authorization":"Bearer good"};self.room="/roundtable/rooms/"+ROOM
    def test_auth_and_host_gate(self):
        self.assertEqual(self.client.get("/roundtable/rooms").status_code,401)
        with patch.dict(os.environ,{"ROUNDTABLE_CREATOR_IDS":""}):
            self.assertEqual(self.client.post("/roundtable/rooms",headers=self.headers,json={}).status_code,403)
        with patch.dict(os.environ,{"ROUNDTABLE_CREATOR_IDS":A}):
            self.assertEqual(self.client.post("/roundtable/rooms",headers=self.headers,json={}).json()["id"],ROOM)
    def test_invitation_only_hash_persisted(self):
        res=self.client.post(self.room+"/invite",headers=self.headers,json={"email":"cat@example.test"}).json()
        db=self.sb.calls[-1]["p_data"]
        self.assertEqual(db["invite_hash"],rt.digest(res["code"]))
        self.assertNotIn(res["code"],str(db))
        self.client.post("/roundtable/join",headers=self.headers,json={"code":res["code"]})
        self.assertEqual(self.sb.calls[-1]["p_data"]["invite_hash"],db["invite_hash"])
    def test_human_and_invalid_do_not_call_provider(self):
        with patch.object(rt.httpx,"AsyncClient",side_effect=AssertionError("No model call expected")):
            self.assertTrue(self.client.post(self.room+"/send",headers=self.headers,json={"body":"Hi Cat","target":"none","request_id":REQ}).json()["accepted"])
            self.assertEqual(self.client.post(self.room+"/send",headers=self.headers,json={"body":"blocked","target":"sky","request_id":REQ}).status_code,400)
            self.assertEqual(self.client.post(self.room+"/send",headers=self.headers,json={"body":"Hi","target":"unknown","request_id":REQ}).status_code,400)
    def test_production_human_only_gate(self):
        async def auth(bearer):
            if bearer!="Bearer good": raise HTTPException(401,"bad")
            return A,self.sb
        app=FastAPI()
        rt.install_roundtable(app,auth,lambda _:None,{},lambda _:True,"test-only")
        client=TestClient(app)
        with patch.dict(os.environ,{"ROUNDTABLE_CREATOR_IDS":A}):
            self.assertEqual(client.get("/roundtable/config",headers=self.headers).json(),{"can_host":True,"ai_enabled":False})
        self.assertEqual(client.get("/roundtable/config").status_code,401)
        with patch.object(rt.httpx,"AsyncClient",side_effect=AssertionError("AI must be gated")):
            self.assertEqual(client.post(self.room+"/send",headers=self.headers,json={"body":"hi","target":"monday","request_id":REQ}).status_code,403)
            self.assertEqual(len(self.sb.calls),0)
            self.assertTrue(client.post(self.room+"/send",headers=self.headers,json={"body":"hi","target":"none","request_id":REQ}).json()["accepted"])
    def test_one_model_call_private_context_excluded(self):
        with patch.object(rt.httpx,"AsyncClient",side_effect=lambda **_:Provider()):
            self.assertEqual(self.client.post(self.room+"/send",headers=self.headers,json={"body":"@Monday hi","target":"monday","request_id":REQ}).status_code,200)
        self.assertEqual(len(Provider.calls),1)
        messages=Provider.calls[0]["messages"]
        self.assertIn("public persona",messages[0]["content"])
        self.assertIn("@Monday hi",messages[1]["content"])
        self.assertNotIn("vault_context",str(messages))
        self.assertEqual(self.sb.calls[-1]["p_op"],"finish")
        self.assertTrue(self.sb.calls[-1]["p_data"]["ok"])
    def test_failure_reservation_refunded_by_finish(self):
        Provider.fail=True
        with patch.object(rt.httpx,"AsyncClient",side_effect=lambda **_:Provider()):
            result=self.client.post(self.room+"/send",headers=self.headers,json={"body":"@Sky hi","target":"sky","request_id":REQ}).json()
        self.assertTrue(result["reply_failed"])
        self.assertFalse(self.sb.calls[-1]["p_data"]["ok"])
if __name__=="__main__": unittest.main(verbosity=2)
