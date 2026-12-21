#!/bin/bash
# 创建稳定的自签名代码签名身份（只需运行一次）
# 作用：让每次重新编译的 QuickShot 拥有相同签名身份，
#       系统屏幕录制权限只授权一次，之后重编译不再失效。
set -euo pipefail

IDENTITY="QuickShot Dev"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
    echo "签名身份已存在：$IDENTITY"
    exit 0
fi

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/quickshot.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3_ext
prompt = no

[dn]
CN = QuickShot Dev
O = QuickShot

[v3_ext]
basicConstraints = critical, CA:TRUE
keyUsage = critical, digitalSignature, keyCertSign
extendedKeyUsage = codeSigning
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
    -days 3650 -config "$TMP/quickshot.cnf" >/dev/null 2>&1

# 私钥导入登录钥匙串并允许 codesign 免密使用；证书随后导入后自动配对成身份
security import "$TMP/key.pem" -k login.keychain -T /usr/bin/codesign
security import "$TMP/cert.pem" -k login.keychain

echo "签名身份已创建：$IDENTITY（有效期 10 年，私钥保存在登录钥匙串）"
