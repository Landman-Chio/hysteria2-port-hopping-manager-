#!/usr/bin/env python3
import sys, yaml, os
from pathlib import Path
def main():
    _, config, domain, start, end, cert, key, auth, outbound_file = sys.argv
    with open(outbound_file, encoding="utf-8") as f: outbound = yaml.safe_load(f)
    doc = {"listen": f":{start}-{end}", "tls": {"cert": cert, "key": key, "sniGuard": "strict"}, "auth": {"type": "password", "password": auth}, "outbounds": [outbound]}
    p = Path(config); p.parent.mkdir(parents=True, exist_ok=True)
    with p.open("w", encoding="utf-8") as f: yaml.safe_dump(doc, f, allow_unicode=True, sort_keys=False)
    os.chmod(p, 0o600)
if __name__ == "__main__":
    try: main()
    except Exception as exc:
        print(f"node builder: {exc}", file=sys.stderr); raise SystemExit(1)
