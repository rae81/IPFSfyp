import os
import json
import requests
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel

app = FastAPI(title="IPFS Adder", version="1.0")

IPFS_API_URL = os.environ.get("IPFS_API_URL", "http://ipfs-lab:5001")

class AddReq(BaseModel):
    path: str

@app.get("/health")
def health():
    return {"ok": True}

@app.post("/add")
def add(req: AddReq):
    p = req.path
    if not p or not isinstance(p, str):
        raise HTTPException(status_code=400, detail="missing path")

    try:
        with open(p, "rb") as f:
            r = requests.post(
                f"{IPFS_API_URL}/api/v0/add?pin=false&quieter=true&progress=false",
                files={"file": f},
                stream=True,
                timeout=(10, 3600),
            )

        if r.status_code >= 400:
            raise HTTPException(status_code=500, detail=f"ipfs add failed {r.status_code}: {r.text[:300]}")

        cid = ""
        for line in r.iter_lines(decode_unicode=True):
            if not line:
                continue
            j = json.loads(line)
            h = (j.get("Hash") or "").strip()
            if h:
                cid = h

        if not cid:
            raise HTTPException(status_code=500, detail="ipfs add returned no Hash")

        return {"cid": cid}

    except HTTPException:
        raise
    except Exception as e:
        raise HTTPException(status_code=500, detail=f"ipfs-adder exception: {type(e).__name__}: {e}")
