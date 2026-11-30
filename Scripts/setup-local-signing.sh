#!/bin/bash
set -euo pipefail
umask 077

signing_dir="$HOME/Library/Application Support/SelectionTranslate/Signing"
keychain="$signing_dir/SelectionTranslate.keychain-db"
if [[ -s "$signing_dir/identity" && -f "$keychain" && -s "$signing_dir/password" ]]; then
    printf 'SelectionTranslate local signing identity is already configured.\n'
    exit 0
fi

mkdir -p "$(dirname "$signing_dir")"
mkdir "$signing_dir"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/selection-translate-signing.XXXXXXXX")
configured=false
cleanup() {
    rm -rf "$scratch"
    if ! $configured; then
        if [[ -f "$keychain" ]]; then /usr/bin/security delete-keychain "$keychain" || true; fi
        rm -f "$signing_dir/password" "$signing_dir/identity"
        rmdir "$signing_dir" || true
    fi
}
trap cleanup EXIT

cat > "$scratch/certificate.conf" <<'EOF'
[req]
prompt = no
distinguished_name = name
x509_extensions = signing
[name]
CN = SelectionTranslate Local Signing
[signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = codeSigning
subjectKeyIdentifier = hash
EOF

/usr/bin/openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 3650 -config "$scratch/certificate.conf" \
    -keyout "$scratch/key.pem" -out "$scratch/certificate.pem" 2> "$scratch/openssl.log" || {
    cat "$scratch/openssl.log" >&2
    exit 1
}
/usr/bin/openssl rand -hex 32 > "$signing_dir/password"
password=$(cat "$signing_dir/password")
/usr/bin/openssl pkcs12 -export -inkey "$scratch/key.pem" -in "$scratch/certificate.pem" \
    -out "$scratch/identity.p12" -passout "file:$signing_dir/password"
/usr/bin/security create-keychain -p "$password" "$keychain"
/usr/bin/security unlock-keychain -p "$password" "$keychain"
/usr/bin/security import "$scratch/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign
/usr/bin/openssl x509 -in "$scratch/certificate.pem" -noout -fingerprint -sha1 | awk -F= '{gsub(":", "", $2); print $2}' > "$signing_dir/identity"
configured=true
printf 'SelectionTranslate local signing identity configured.\n'
