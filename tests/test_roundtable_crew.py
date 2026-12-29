import os, sys, unittest
from pathlib import Path
from unittest.mock import patch
from types import SimpleNamespace
from fastapi import FastAPI, HTTPException
from fastapi.testclient import TestClient
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import roundtable as rt
A="00000000-0000-4000-8000-000000000001";ROOM="00000000-0000-4000-8000-000000000002";REQ="00000000-0000-4000-8000-000000000003"
class Fake:
    def __init__(self):self.calls=[];self.dup=False
    def rpc(self,name,params):
        self.calls.append((name,params));op=params["p_op"];data=params["p_data"]
        if name=="rt_ai_command":
            if op=="reserve":
                val={"duplicate":True} if self.dup else {"reserved":True,"target":data["target"],"mode":"hangout","history":[{"summon":"previous explicit call","response":"reply"}],"latest":data["body"],"ai_remaining":9}
            elif op=="status":val={"ai_remaining":9,"pending":False}
            elif op=="finish":val={"accepted":True,"ai":data["ok"],"reply_failed":not data["ok"]}
            else:raise AssertionError(op)
        elif op=="snapshot":val={"messages":[{"body":"DO NOT SEND HUMAN HISTORY"}],"room_note":"DO NOT SEND NOTE"}
        else:val={"accepted":True,"ai":False}
        return SimpleNamespace(execute=lambda:SimpleNamespace(data=val))
class Provider:
    calls=[]; fail=False
    async def __aenter__(self):return self
    async def __aexit__(self,*_):pass
    async def post(self,url,**kw):
        self.calls.append(kw["json"])
        if self.fail:raise RuntimeError("offline")
        return SimpleNamespace(raise_for_status=lambda:None,json=lambda:{"choices":[{"message":{"content":"Monday says hello!"}}]})
class CrewTests(unittest.TestCase):
    def setUp(self):
        self.sb=Fake();Provider.calls=[];Provider.fail=False
        async def auth(bearer):
            if bearer!="Bearer good":raise HTTPException(401,"bad")
            return A,self.sb
        app=FastAPI();rt.install_roundtable(app,auth,lambda _:None,lambda b:"blocked" not in b,{"monday":"public persona"},"test-only")
        self.client=TestClient(app);self.h={"Authorization":"Bearer good"};self.room="/roundtable/rooms/"+ROOM
        self.env=patch.dict(os.environ,{"ROUNDTABLE_CREATOR_IDS":A,"ROUNDTABLE_AI_ENABLED":"1"});self.env.start();self.addCleanup(self.env.stop)
    def send(self,target="monday",body="hello crew",consent=True):
        return self.client.post(self.room+"/send",headers=self.h,json={"body":body,"target":target,"request_id":REQ,"consent":consent})
    def test_config_and_status(self):
        self.assertEqual(self.client.get("/roundtable/config").status_code,401)
        self.assertEqual(self.client.get("/roundtable/config",headers=self.h).json(),{"can_host":True,"ai_enabled":True})
        self.assertEqual(self.client.get(self.room,headers=self.h).json()["ai_remaining"],9)
    def test_disabled_or_human_or_no_consent_never_calls_provider(self):
        with patch.object(rt.httpx,"AsyncClient",side_effect=AssertionError("No provider")):
            self.assertEqual(self.send(consent=False).status_code,400)
            self.assertEqual(self.send(body="blocked").status_code,400)
            with patch.dict(os.environ,{"ROUNDTABLE_AI_ENABLED":"0"}): self.assertEqual(self.send().status_code,403)
            self.assertTrue(self.send(target="none",consent=False).json()["accepted"])
        self.assertEqual([x[0] for x in self.sb.calls],["rt_command"])
    def test_explicit_crew_call_and_privacy(self):
        with patch.object(rt.httpx,"AsyncClient",side_effect=lambda **_:Provider()):
            result=self.send().json()
        self.assertTrue(result["ai"]);self.assertEqual(len(Provider.calls),1)
        prompt=str(Provider.calls[0])
        self.assertIn("hello crew",prompt);self.assertIn("public persona",prompt)
        self.assertNotIn("DO NOT SEND",prompt);self.assertNotIn("user_usage",prompt)
        self.assertEqual(Provider.calls[0]["max_completion_tokens"],500)
        self.assertEqual([x[1]["p_op"] for x in self.sb.calls],["reserve","finish"])
    def test_duplicate_reservation_never_calls_provider(self):
        self.sb.dup=True
        with patch.object(rt.httpx,"AsyncClient",side_effect=AssertionError("No retry")):
            self.assertTrue(self.send().json()["duplicate"])
    def test_provider_failure_counts_once(self):
        Provider.fail=True
        with patch.object(rt.httpx,"AsyncClient",side_effect=lambda **_:Provider()):
            result=self.send().json()
        self.assertTrue(result["reply_failed"]);self.assertEqual(len(Provider.calls),1)
        self.assertFalse(self.sb.calls[-1][1]["p_data"]["ok"])
    def test_all_mentors_defined(self):
        self.assertEqual(len(rt.VOICE),17)
        with patch.object(rt.httpx,"AsyncClient",side_effect=lambda **_:Provider()):
            self.assertTrue(self.send(target="eidol").json()["ai"])
        self.assertIn("Eidol Maris",Provider.calls[0]["messages"][0]["content"])
if __name__=="__main__":unittest.main(verbosity=2)
