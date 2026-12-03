import json
from pathlib import Path

SIDECAR = ".llmwiki.txn"


def txn_of(root):
    path = Path(root) / SIDECAR
    if not path.is_file():
        return None
    return json.loads(path.read_text(encoding="utf-8")).get("lock_token")
