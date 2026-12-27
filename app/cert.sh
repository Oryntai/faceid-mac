#!/bin/zsh
# Самоподписанный сертификат «FaceID Mac Dev» в связку login. Доверенным для системы не делается.
# Удалить: security delete-identity -c "FaceID Mac Dev"
set -euo pipefail
NAME="FaceID Mac Dev"
security find-certificate -c "$NAME" >/dev/null 2>&1 && { echo "уже есть"; exit 0; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
P=$(/usr/bin/openssl rand -hex 16)
printf '[req]\ndistinguished_name=d\nx509_extensions=e\nprompt=no\n[d]\nCN=%s\n[e]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' "$NAME" > "$T/c.cnf"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$T/c.cnf" -keyout "$T/k.pem" -out "$T/c.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$T/k.pem" -in "$T/c.pem" -out "$T/i.p12" -passout "pass:$P"
security import "$T/i.p12" -k ~/Library/Keychains/login.keychain-db -P "$P" -T /usr/bin/codesign
echo "создан"
