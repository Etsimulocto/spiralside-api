"""Disposable isolated Round Table stage. No legacy chat, billing, vault or payment endpoints."""
import os
from pathlib import Path
from contextlib import asynccontextmanager
from fastapi import FastAPI, HTTPException
from fastapi.staticfiles import StaticFiles
from fastapi.responses import RedirectResponse, JSONResponse
from supabase import create_client
from roundtable import install_roundtable

STAGE_URL = "https://ccpqpvgqlarluebvgopb.supabase.co"
if os.environ.get("SUPABASE_URL") != STAGE_URL:
    raise RuntimeError("Refusing to start outside the isolated staging database")
if not os.environ.get("SUPABASE_SERVICE_KEY", "").startswith("sb_secret_"):
    raise RuntimeError("Stage service key required")
if not os.environ.get("SUPABASE_PUBLISHABLE_KEY", "").startswith("sb_publishable_"):
    raise RuntimeError("Stage publishable key required")

# Reuse the established content filter and public character descriptions,
# but never mount the original app or any of its legacy endpoints.
from main import check_rate_limit, _is_clean, character_cache, load_characters

@asynccontextmanager
async def lifespan(app):
    await load_characters()
    yield

app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)

@app.middleware("http")
async def no_cache(request, call_next):
    response = await call_next(request)
    response.headers["Cache-Control"] = "no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    response.headers["Referrer-Policy"] = "no-referrer"
    response.headers["Content-Security-Policy"] = "default-src 'self'; connect-src 'self' "+STAGE_URL+"; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
    return response

async def verify_user(authorization):
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(401,"Not authenticated")
    try:
        sb = create_client(STAGE_URL, os.environ["SUPABASE_SERVICE_KEY"])
        user = sb.auth.get_user(authorization[7:]).user
        if not user or not user.email_confirmed_at:
            raise ValueError("unverified")
        return user.id, sb
    except Exception:
        raise HTTPException(401,"Invalid or unverified staging session") from None

@app.get("/health")
def health():
    return {"status":"ok", "stage": True, "provider_configured":bool(os.environ.get("OPENAI_API_KEY"))}

@app.get("/stage-config")
def config():
    return JSONResponse({"url": STAGE_URL, "key":os.environ["SUPABASE_PUBLISHABLE_KEY"]})

@app.get("/")
def index():
    return RedirectResponse("/stage/")

install_roundtable(app,verify_user,check_rate_limit,character_cache,_is_clean,os.environ.get("OPENAI_API_KEY"))
app.mount("/stage", StaticFiles(directory=Path(__file__).parent/"stage_ui", html=True), name="stage")
