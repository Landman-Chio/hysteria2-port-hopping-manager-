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
