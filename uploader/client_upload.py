import argparse, math, sys, time, hashlib
from pathlib import Path
import requests

def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024*1024), b""):
            h.update(chunk)
    return h.hexdigest()

def read_chunk(path: Path, offset: int, size: int) -> bytes:
    with path.open("rb") as f:
        f.seek(offset)
        return f.read(size)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--url", default="http://127.0.0.1:18000")
    ap.add_argument("--token", required=True)
    ap.add_argument("--file", required=True)
    ap.add_argument("--chunk-bytes", type=int, default=480*1024*1024)
    ap.add_argument("--retries", type=int, default=2)
    ap.add_argument("--sleep", type=float, default=0.2)
    ap.add_argument("--finalize-timeout", type=int, default=3600)
    args = ap.parse_args()

    base = args.url.rstrip("/")
    token = args.token
    fpath = Path(args.file).resolve()
    size = fpath.stat().st_size
    chunk = args.chunk_bytes
    total = math.ceil(size / chunk)
    sha = sha256_file(fpath)

    r = requests.post(
        f"{base}/uploads/start",
        headers={"Content-Type":"application/json","X-Token":token},
        json={"filename": fpath.name, "total_size": size, "chunk_size": chunk, "total_chunks": total, "file_sha256": sha},
        timeout=30,
    )
    r.raise_for_status()
    upload_id = r.json()["upload_id"]
    print(f"[+] upload_id={upload_id} total_chunks={total} chunk_size={chunk}")

    failed = {}

    # upload all chunks (continues even if some fail)
    for idx in range(total):
        off = idx * chunk
        clen = min(chunk, size - off)

        ok = False
        for attempt in range(args.retries + 1):
            try:
                data = read_chunk(fpath, off, clen)
                rr = requests.put(
                    f"{base}/uploads/{upload_id}/chunk/{idx}",
                    headers={"X-Token": token},
                    files={"chunk": (f"chunk{idx}.bin", data, "application/octet-stream")},
                    timeout=(30, 900),
                )
                if rr.status_code >= 400:
                    raise RuntimeError(f"HTTP {rr.status_code}: {rr.text[:200]}")
                ok = True
                failed.pop(idx, None)
                print(f"[OK] chunk {idx}/{total-1} ({clen} bytes)")
                break
            except Exception as e:
                failed[idx] = str(e)
                print(f"[FAIL] chunk {idx} attempt {attempt+1}/{args.retries+1}: {e}", file=sys.stderr)
                time.sleep(1.0)

        time.sleep(args.sleep)

    # retry missing/failed chunks in rounds
    for round_no in range(1, 4):
        st = requests.get(f"{base}/uploads/{upload_id}/status", headers={"X-Token": token}, timeout=30).json()
        missing = st["missing_chunks"]
        failed_map = st["failed_chunks"]
        todo = sorted(set(missing) | set(map(int, failed_map.keys())) | set(failed.keys()))
        if not todo:
            print("[+] all chunks present; finalizing...")
            break

        print(f"[!] round {round_no}: retry chunks: {todo}")
        for idx in todo:
            off = idx * chunk
            clen = min(chunk, size - off)
            try:
                data = read_chunk(fpath, off, clen)
                rr = requests.put(
                    f"{base}/uploads/{upload_id}/chunk/{idx}",
                    headers={"X-Token": token},
                    files={"chunk": (f"chunk{idx}.bin", data, "application/octet-stream")},
                    timeout=(30, 900),
                )
                if rr.status_code >= 400:
                    raise RuntimeError(f"HTTP {rr.status_code}: {rr.text[:200]}")
                print(f"[RETRY-OK] chunk {idx}")
            except Exception as e:
                print(f"[RETRY-FAIL] chunk {idx}: {e}", file=sys.stderr)

    # finalize (long timeout)
    fin = requests.post(
        f"{base}/uploads/{upload_id}/finalize",
        headers={"X-Token": token},
        timeout=args.finalize_timeout,
    )
    fin.raise_for_status()
    print("[+] FINALIZED:", fin.json())
    return 0

if __name__ == "__main__":
    raise SystemExit(main())
