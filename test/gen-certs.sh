#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -lt 2 ]; then
  echo "usage: $0 <out-dir> <san>..." >&2
  exit 2
fi

out_dir=$1
shift

mkdir -p "$out_dir"
work_dir=$(mktemp -d "$out_dir/work.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT

subject_alt_names=""
for san in "$@"; do
  if [[ "$san" =~ ^[0-9.]+$ || "$san" == *:* ]]; then
    subject_alt_names+="IP:$san,"
  else
    subject_alt_names+="DNS:$san,"
  fi
done
subject_alt_names=${subject_alt_names%,}

# Python 3.13 verifies with VERIFY_X509_STRICT. It rejects a CA without a critical
# basicConstraints and any cert without SKI and AKI.
make_ca() {
  local name=$1 common_name=$2
  cat >"$work_dir/$name.cnf" <<EOF
[req]
distinguished_name = dn
prompt = no
x509_extensions = v3_ca

[dn]
CN = $common_name

[v3_ca]
basicConstraints = critical,CA:TRUE
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF
  openssl req -x509 -newkey rsa:2048 -nodes -days 30 \
    -config "$work_dir/$name.cnf" \
    -keyout "$work_dir/$name.key" -out "$work_dir/$name.crt" 2>/dev/null
}

# make_leaf <ca> <out-name> <common-name> [extension-line]...
make_leaf() {
  local ca=$1 name=$2 common_name=$3
  shift 3
  {
    echo "basicConstraints = critical,CA:FALSE"
    echo "keyUsage = critical,digitalSignature,keyEncipherment"
    echo "subjectKeyIdentifier = hash"
    echo "authorityKeyIdentifier = keyid:always"
    printf '%s\n' "$@"
  } >"$work_dir/$name.ext"
  openssl req -new -newkey rsa:2048 -nodes -subj "/CN=$common_name" \
    -keyout "$out_dir/$name.key" -out "$work_dir/$name.csr" 2>/dev/null
  openssl x509 -req -days 30 \
    -in "$work_dir/$name.csr" \
    -CA "$work_dir/$ca.crt" -CAkey "$work_dir/$ca.key" \
    -CAserial "$work_dir/$ca.srl" -CAcreateserial \
    -extfile "$work_dir/$name.ext" \
    -out "$out_dir/$name.crt" 2>/dev/null
}

make_ca ca "pykmip test CA"
make_ca foreign-ca "pykmip foreign test CA"

make_leaf ca tls pykmip-server "extendedKeyUsage = serverAuth" "subjectAltName = $subject_alt_names"
make_leaf ca client pykmip-client "extendedKeyUsage = clientAuth"
make_leaf foreign-ca foreign-client pykmip-foreign-client "extendedKeyUsage = clientAuth"
# No EKU at all, so the TLS handshake passes and the server's own EKU check must refuse it.
make_leaf ca noeku-client pykmip-noeku-client

cp "$work_dir/ca.crt" "$out_dir/ca.crt"
# The kind test gives the CA key pair to a cert-manager CA issuer.
cp "$work_dir/ca.key" "$out_dir/ca.key"
# A test uses it to prove that the foreign client cert is valid under its own CA.
cp "$work_dir/foreign-ca.crt" "$out_dir/foreign-ca.crt"
