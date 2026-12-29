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
        op=params["p_op"]
        val=[] if op=="list" else {"id":ROOM} if op in ("create","join") else {"accepted":True,"ai":False}
        return SimpleNamespace(execute=lambda:SimpleNamespace(data=val))
class Tests(unittest.TestCase):
    def setUp(self):
        self.sb=Fake()
        async def auth(bearer):
            if bearer!="Bearer good": raise HTTPException(401,"bad")
            return A,self.sb
        app=FastAPI()
        rt.install_roundtable(app,auth,lambda _:None,lambda body:"blocked" not in body)
        self.client=TestClient(app);self.headers={"Authorization":"Bearer good"};self.room="/roundtable/rooms/"+ROOM
    def test_auth_and_host_gate(self):
        self.assertEqual(self.client.get("/roundtable/rooms").status_code,401)
        with patch.dict(os.environ,{"ROUNDTABLE_CREATOR_IDS":""}):
            self.assertEqual(self.client.post("/roundtable/rooms",headers=self.headers,json={}).status_code,403)
            self.assertEqual(self.client.get("/roundtable/config",headers=self.headers).json(),{"can_host":False,"ai_enabled":False})
        with patch.dict(os.environ,{"ROUNDTABLE_CREATOR_IDS":A}):
            self.assertEqual(self.client.post("/roundtable/rooms",headers=self.headers,json={}).json()["id"],ROOM)
            self.assertEqual(self.client.get("/roundtable/config",headers=self.headers).json(),{"can_host":True,"ai_enabled":False})
    def test_invitation_only_hash_persisted(self):
        res=self.client.post(self.room+"/invite",headers=self.headers,json={"email":"cat@example.test"}).json()
        db=self.sb.calls[-1]["p_data"]
        self.assertEqual(db["invite_hash"],rt.digest(res["code"]))
        self.assertNotIn(res["code"],str(db))
        self.client.post("/roundtable/join",headers=self.headers,json={"code":res["code"]})
        self.assertEqual(self.sb.calls[-1]["p_data"]["invite_hash"],db["invite_hash"])
    def test_human_only_no_billable_paths(self):
        for target in ("sky","cold","monday","grit","adytum","roundtable"):
            self.assertEqual(self.client.post(self.room+"/send",headers=self.headers,json={"body":"Hi","target":target,"request_id":REQ}).status_code,403)
        self.assertEqual(len(self.sb.calls),0)
        self.assertEqual(self.client.post(self.room+"/send",headers=self.headers,json={"body":"blocked","target":"none","request_id":REQ}).status_code,400)
        self.assertEqual(self.client.post(self.room+"/send",headers=self.headers,json={"body":"Hi","target":"unknown","request_id":REQ}).status_code,400)
        self.assertEqual(len(self.sb.calls),0)
        self.assertTrue(self.client.post(self.room+"/send",headers=self.headers,json={"body":"Hi Cat","target":"none","request_id":REQ}).json()["accepted"])
        self.assertEqual([x["p_op"] for x in self.sb.calls],["send"])
        self.assertNotIn("httpx",rt.__dict__)
if __name__=="__main__":unittest.main(verbosity=2)
