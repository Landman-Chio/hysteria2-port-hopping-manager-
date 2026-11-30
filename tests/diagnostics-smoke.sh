#!/usr/bin/env bash
ROOT="$(git rev-parse --show-toplevel)"
ROOT="$(cd "$(dirname "\${BASH_SOURCE[0]}")/.." && pwd)"
HY2_MANAGER_TEST=1 source "$ROOT/hysteria2_port_hopping_manager.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/acme.yaml" <<'YAML'
listen: ":23456-24567"
acme:
  domains:
    - "hy2.example.test"
  email: admin@example.test
auth:
  type: password
  password: never-print-this
YAML
[[ "$(diag_extract_range "$tmp/acme.yaml")" == "23456-24567" ]]
[[ "$(diag_extract_domain "$tmp/acme.yaml")" == "hy2.example.test" ]]

cat > "$tmp/tls.yaml" <<'YAML'
listen: ":34567-45678"
tls:
  cert: "/etc/ssl/example/fullchain.pem"
  key: "/etc/ssl/example/privkey.pem"
  sni: "tls.example.test"
outbounds:
  - name: default
    type: socks5
    socks5:
      addr: "127.0.0.1:1080"
      username: "secret-user"
      password: "secret-pass"
YAML
[[ "$(diag_extract_range "$tmp/tls.yaml")" == "34567-45678" ]]
[[ "$(diag_extract_domain "$tmp/tls.yaml")" == "tls.example.test" ]]

cat > "$tmp/quoted-listen.yaml" <<'YAML'
listen: :12345-23456
tls:
  sni: bare.example.test
YAML
[[ "$(diag_extract_range "$tmp/quoted-listen.yaml")" == "12345-23456" ]]
[[ "$(diag_extract_domain "$tmp/quoted-listen.yaml")" == "bare.example.test" ]]

echo "PASS: diagnostics parser smoke tests"

# Mock SOCKS5 server validates the UDP ASSOCIATE control handshake.
python3 - "$ROOT" <<'PY'
import socket, threading, subprocess, sys, struct
root=sys.argv[1]
listener=socket.socket(); listener.bind(("127.0.0.1",0)); listener.listen(1)
port=listener.getsockname()[1]
def serve():
 c,_=listener.accept()
 with c:
  assert c.recv(4)==bytes([5,2,0,2])
  c.sendall(bytes([5,0]))
  req=c.recv(10); assert req[:3]==bytes([5,3,0])
  c.sendall(bytes([5,0,0,1,127,0,0,1])+struct.pack("!H",54321))
 listener.close()
threading.Thread(target=serve,daemon=True).start()
p=subprocess.run(["bash","-c","HY2_MANAGER_TEST=1 source "+root+"/hysteria2_port_hopping_manager.sh; diag_socks5_probe 127.0.0.1 "+str(port)],capture_output=True,text=True)
assert p.returncode==0,(p.returncode,p.stdout,p.stderr)
assert "UDP ASSOCIATE 请求被接受" in p.stdout,p.stdout
print("PASS: SOCKS5 UDP ASSOCIATE protocol probe")
PY