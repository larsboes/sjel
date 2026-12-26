"""Download and verify the time split, then report source parquet row counts."""

import argparse
import concurrent.futures
import hashlib
import http.client
import json
import shutil
import tempfile
import time
import urllib.request
from pathlib import Path

import duckdb

HERE = Path(__file__).resolve().parent
CACHE = Path.home() / ".cache" / "sjel-rail"


def valid_file(path, source):
    if not path.is_file() or path.stat().st_size != source["bytes"]:
        return False
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest() == source["sha256"]


def fetch(cache, dataset, revision, source):
    name = f"data-{source['month']}.parquet"
    path = cache / name
    if not valid_file(path, source):
        url = f"{dataset}/resolve/{revision}/monthly_processed_data/{name}"
        for attempt in range(3):
            try:
                with tempfile.NamedTemporaryFile(
                    dir=cache, suffix=".part", delete=False
                ) as output:
                    partial = Path(output.name)
                    try:
                        with urllib.request.urlopen(url, timeout=90) as response:
                            shutil.copyfileobj(response, output, length=1024 * 1024)
                        output.flush()
                        if not valid_file(partial, source):
                            raise OSError(f"Size or SHA-256 mismatch for {name}")
                        partial.replace(path)
                    finally:
                        partial.unlink(missing_ok=True)
                break
            except (OSError, http.client.IncompleteRead):
                if attempt == 2:
                    raise
                time.sleep(2**attempt)
    with duckdb.connect() as db:
        (rows,) = db.execute(
            "SELECT count(*) FROM read_parquet(?)", [str(path)]
        ).fetchone()
    if rows != source["rows"]:
        raise ValueError(f"{name} has {rows:,} rows, expected {source['rows']:,}")
    return source


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", type=Path, default=CACHE)
    args = parser.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    manifest = json.loads((HERE / "sources.json").read_text())
    with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
        verified = pool.map(
            lambda source: fetch(
                args.cache, manifest["dataset"], manifest["revision"], source
            ),
            manifest["files"],
        )
        print(json.dumps({**manifest, "files": list(verified)}, indent=2))


if __name__ == "__main__":
    main()
