import hashlib
import json
import os
import shutil
import time
import uuid
from pathlib import Path
from typing import Dict, Optional, List, Tuple

import requests
import docker
from fastapi import FastAPI, HTTPException, UploadFile, File, Header
from fastapi.responses import JSONResponse
from pydantic import BaseModel, Field
from starlette.requests import Request

app = FastAPI(title="BCoC Evidence Uploader", version="1.0")


@app.exception_handler(Exception)
async def unhandled_exception_handler(request: Request, exc: Exception):
    # Always return JSON, not empty 500 replies
    return JSONResponse(status_code=500, content={"error": str(exc)})


STAGING_DIR = Path(os.environ.get("STAGING_DIR", "/staging")).resolve()
DB_DIR = STAGING_DIR / "_db"
DB_DIR.mkdir(parents=True, exist_ok=True)

# Containers you already have
IPFS_CONTAINER = os.environ.get("IPFS_CONTAINER", "ipfs-lab")
IPFS_API_URL = os.environ.get("IPFS_API_URL", "http://ipfs-lab:5001")

# Cluster gateway (mTLS)
CLUSTER_GATEWAY_URL = os.environ.get("CLUSTER_GATEWAY_URL", "https://cluster-gateway:9443")

# Inside uploader container, mount these certs as read-only volumes
MTLS_CA = os.environ.get("MTLS_CA", "/certs/storage-root-ca.crt")
MTLS_CERT = os.environ.get("MTLS_CERT", "/certs/jumpserver-client.crt")
MTLS_KEY = os.environ.get("MTLS_KEY", "/certs/jumpserver-client.key")

# Chunk defaults
DEFAULT_CHUNK_SIZE = int(os.environ.get("CHUNK_SIZE_BYTES", str(480 * 1024 * 1024)))

# disk safety: require extra headroom (temp, metadata, overhead)
DISK_HEADROOM_RATIO = float(os.environ.get("DISK_HEADROOM_RATIO", "1.20"))

# Optional: shared secret between JumpServer GUI and uploader service
API_TOKEN = os.environ.get("API_TOKEN", "")  # if empty => no auth


def require_token(x_token: Optional[str]) -> None:
    if API_TOKEN:
        if not x_token or x_token != API_TOKEN:
            raise HTTPException(status_code=401, detail="Unauthorized")


def now_ts() -> float:
    return time.time()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def free_bytes(path: Path) -> int:
    usage = shutil.disk_usage(str(path))
    return usage.free


def session_dir(upload_id: str) -> Path:
    return STAGING_DIR / upload_id


def meta_path(upload_id: str) -> Path:
    return session_dir(upload_id) / "meta.json"


def chunks_dir(upload_id: str) -> Path:
    return session_dir(upload_id) / "chunks"


def assembled_path(upload_id: str) -> Path:
    return session_dir(upload_id) / "assembled.bin"


def read_meta(upload_id: str) -> Dict:
    p = meta_path(upload_id)
    if not p.exists():
        raise HTTPException(status_code=404, detail="upload_id not found")
    return json.loads(p.read_text())


def write_meta(upload_id: str, meta: Dict) -> None:
    meta_path(upload_id).write_text(json.dumps(meta, indent=2))


def docker_client() -> docker.DockerClient:
    # Works because you mount /var/run/docker.sock into uploader
    return docker.DockerClient(base_url="unix:///var/run/docker.sock")


def exec_in_container(container_name: str, cmd: List[str], timeout_s: int = 3600) -> Tuple[int, str]:
    """
    Run a command inside a container using Docker SDK.
    Returns: (exit_code, combined_output)
    """
    try:
        client = docker_client()
        c = client.containers.get(container_name)
        res = c.exec_run(cmd, stdout=True, stderr=True, demux=False)
        out = res.output.decode("utf-8", errors="replace") if isinstance(res.output, (bytes, bytearray)) else str(res.output)
        return int(res.exit_code), out
    except docker.errors.NotFound:
        return 127, f"container not found: {container_name}"
    except Exception as e:
        return 127, f"docker exec exception: {type(e).__name__}: {e}"


def ipfs_add_via_container(ipfs_container: str, file_path_inside_container: str) -> str:
    """
    Add a file to IPFS by executing `ipfs add` inside the IPFS node container.
    This avoids sending large content over HTTP (prevents OOM / RemoteDisconnected).
    """
    # Sanity: ensure file exists *inside* the ipfs container
    code, out = exec_in_container(ipfs_container, ["/bin/sh", "-lc", f'test -f "{file_path_inside_container}" && echo OK || echo MISSING'])
    if code != 0 or "OK" not in out:
        raise HTTPException(status_code=500, detail=f"ipfs container cannot see file: {file_path_inside_container} ({out.strip()[:300]})")

    # Run ipfs add
    cmd = ["ipfs", "add", "--pin=false", "--quieter", file_path_inside_container]
    code, out = exec_in_container(ipfs_container, cmd)
    if code != 0:
        raise HTTPException(status_code=500, detail=f"ipfs add failed (exit={code}): {out.strip()[:300]}")

    cid = out.strip().splitlines()[0].strip() if out.strip() else ""
    if not cid:
        raise HTTPException(status_code=500, detail="ipfs add returned empty cid")
    return cid


class StartReq(BaseModel):
    filename: str
    total_size: int = Field(..., ge=1)
    chunk_size: int = Field(default=DEFAULT_CHUNK_SIZE, ge=1)
    total_chunks: int = Field(..., ge=1)
    file_sha256: Optional[str] = None  # optional full-file hash if client already has it


class StartResp(BaseModel):
    upload_id: str
    chunk_size: int
    total_chunks: int
    status_url: str


class StatusResp(BaseModel):
    upload_id: str
    filename: str
    total_size: int
    chunk_size: int
    total_chunks: int
    received_chunks: List[int]
    missing_chunks: List[int]
    failed_chunks: Dict[int, str]
    bytes_received: int
    state: str
    message: str


class FinalizeResp(BaseModel):
    upload_id: str
    state: str
    cid: str
    pinned: bool
    allocations: Optional[List[str]] = None


@app.get("/health")
def health():
    return {"ok": True}


@app.post("/uploads/start", response_model=StartResp)
def start_upload(req: StartReq, x_token: Optional[str] = Header(default=None)):
    require_token(x_token)

    needed = int(req.total_size * DISK_HEADROOM_RATIO)
    free = free_bytes(STAGING_DIR)
    if free < needed:
        raise HTTPException(
            status_code=507,
            detail=f"Insufficient disk. Need ~{needed} bytes, available {free} bytes",
        )

    upload_id = str(uuid.uuid4())
    sdir = session_dir(upload_id)
    (sdir / "chunks").mkdir(parents=True, exist_ok=True)

    meta = {
        "upload_id": upload_id,
        "filename": req.filename,
        "total_size": req.total_size,
        "chunk_size": req.chunk_size,
        "total_chunks": req.total_chunks,
        "file_sha256": req.file_sha256,
        "received": {},          # idx -> {"sha256":..., "size":..., "ts":...}
        "failed": {},            # idx -> "error string"
        "state": "UPLOADING",    # UPLOADING|ASSEMBLING|ADDED|PINNED|FAILED
        "created_ts": now_ts(),
        "updated_ts": now_ts(),
        "cid": None,
    }
    write_meta(upload_id, meta)

    return StartResp(
        upload_id=upload_id,
        chunk_size=req.chunk_size,
        total_chunks=req.total_chunks,
        status_url=f"/uploads/{upload_id}/status",
    )


@app.put("/uploads/{upload_id}/chunk/{idx}")
async def put_chunk(
    upload_id: str,
    idx: int,
    chunk: UploadFile = File(...),
    x_token: Optional[str] = Header(default=None),
):
    require_token(x_token)

    meta = read_meta(upload_id)
    total_chunks = int(meta["total_chunks"])
    if idx < 0 or idx >= total_chunks:
        raise HTTPException(status_code=400, detail="chunk index out of range")

    cdir = chunks_dir(upload_id)
    cpath = cdir / f"{idx:08d}.part"

    try:
        hobj = hashlib.sha256()
        size_written = 0

        with cpath.open("wb") as out:
            while True:
                buf = await chunk.read(1024 * 1024)  # 1 MiB
                if not buf:
                    break
                out.write(buf)
                hobj.update(buf)
                size_written += len(buf)

        h = hobj.hexdigest()

        meta["received"][str(idx)] = {"sha256": h, "size": size_written, "ts": now_ts()}
        meta["failed"].pop(str(idx), None)
        meta["updated_ts"] = now_ts()
        write_meta(upload_id, meta)

        return {"ok": True, "idx": idx, "sha256": h, "size": size_written}
    except Exception as e:
        meta["failed"][str(idx)] = str(e)
        meta["updated_ts"] = now_ts()
        write_meta(upload_id, meta)
        raise HTTPException(status_code=500, detail=f"chunk write failed: {e}")


@app.get("/uploads/{upload_id}/status", response_model=StatusResp)
def status(upload_id: str, x_token: Optional[str] = Header(default=None)):
    require_token(x_token)

    meta = read_meta(upload_id)
    total_chunks = int(meta["total_chunks"])

    received_idxs = sorted(int(k) for k in meta["received"].keys())
    received_set = set(received_idxs)
    missing = [i for i in range(total_chunks) if i not in received_set]

    failed_map = {int(k): v for k, v in meta.get("failed", {}).items()}
    bytes_received = sum(int(v["size"]) for v in meta["received"].values())

    msg = "upload in progress"
    if not missing and meta["state"] == "UPLOADING":
        msg = "all chunks received; ready to finalize"

    return StatusResp(
        upload_id=upload_id,
        filename=meta["filename"],
        total_size=int(meta["total_size"]),
        chunk_size=int(meta["chunk_size"]),
        total_chunks=total_chunks,
        received_chunks=received_idxs,
        missing_chunks=missing,
        failed_chunks=failed_map,
        bytes_received=bytes_received,
        state=meta["state"],
        message=msg,
    )


@app.post("/uploads/{upload_id}/finalize", response_model=FinalizeResp)
def finalize(upload_id: str, x_token: Optional[str] = Header(default=None)):
    require_token(x_token)

    meta = read_meta(upload_id)
    total_chunks = int(meta["total_chunks"])

    received_set = set(int(k) for k in meta["received"].keys())
    missing = [i for i in range(total_chunks) if i not in received_set]
    if missing:
        raise HTTPException(
            status_code=409,
            detail=f"Cannot finalize. Missing chunks: {missing[:20]}{'...' if len(missing)>20 else ''}",
        )

    # Assemble
    meta["state"] = "ASSEMBLING"
    meta["updated_ts"] = now_ts()
    write_meta(upload_id, meta)

    out_path = assembled_path(upload_id)
    cdir = chunks_dir(upload_id)

    try:
        with out_path.open("wb") as out:
            for i in range(total_chunks):
                part = cdir / f"{i:08d}.part"
                if not part.exists():
                    raise RuntimeError(f"missing part at assemble time: {i}")
                with part.open("rb") as inp:
                    shutil.copyfileobj(inp, out, length=1024 * 1024)  # 1 MiB buffer
    except Exception as e:
        meta["state"] = "FAILED"
        meta["updated_ts"] = now_ts()
        write_meta(upload_id, meta)
        raise HTTPException(status_code=500, detail=f"assemble failed: {e}")

    # Optional full file hash check (if client provided it)
    if meta.get("file_sha256"):
        actual = sha256_file(out_path)
        if actual.lower() != str(meta["file_sha256"]).lower():
            meta["state"] = "FAILED"
            meta["updated_ts"] = now_ts()
            write_meta(upload_id, meta)
            raise HTTPException(status_code=422, detail="full-file sha256 mismatch")

    # Add to IPFS via ipfs-lab container exec (NO HTTP upload => avoids OOM)
    try:
        ipfs_path = str(out_path)  # same mount path exists inside ipfs-lab (/staging/...)
        cid = ipfs_add_via_container(IPFS_CONTAINER, ipfs_path)
    except HTTPException:
        meta["state"] = "FAILED"
        meta["updated_ts"] = now_ts()
        write_meta(upload_id, meta)
        raise

    meta["cid"] = cid
    meta["state"] = "ADDED"
    meta["updated_ts"] = now_ts()
    write_meta(upload_id, meta)

    # Pin via cluster-gateway using mTLS
    try:
        r = requests.post(
            f"{CLUSTER_GATEWAY_URL}/pins/{cid}",
            verify=MTLS_CA,
            cert=(MTLS_CERT, MTLS_KEY),
            timeout=15,
        )
        if r.status_code >= 400:
            raise RuntimeError(f"cluster pin failed {r.status_code}: {r.text[:300]}")
        j = r.json()

        meta["state"] = "PINNED"
        meta["updated_ts"] = now_ts()
        write_meta(upload_id, meta)

        return FinalizeResp(
            upload_id=upload_id,
            state="PINNED",
            cid=cid,
            pinned=True,
            allocations=j.get("allocations"),
        )
    except Exception as e:
        meta["state"] = "FAILED"
        meta["updated_ts"] = now_ts()
        write_meta(upload_id, meta)
        raise HTTPException(status_code=500, detail=str(e))


@app.post("/uploads/{upload_id}/resume")
def resume(upload_id: str, x_token: Optional[str] = Header(default=None)):
    require_token(x_token)
    meta = read_meta(upload_id)
    total_chunks = int(meta["total_chunks"])
    received_set = set(int(k) for k in meta["received"].keys())
    missing = [i for i in range(total_chunks) if i not in received_set]
    return {"upload_id": upload_id, "missing_chunks": missing, "failed_chunks": meta.get("failed", {})}

