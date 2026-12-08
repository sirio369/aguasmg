#!/usr/bin/env bash
# Monta o kit de instalação do AcquaHub Suporte (.zip; o app se chamava AcquaHub Rastreio até a 1.3) para outras pessoas instalarem nos celulares sem o Claude.
# Conteúdo: Instalar.bat + Instalar.ps1 + LEIA-ME.txt (scripts/rastreio/kit/) + o APK compilado + versao.txt.
# O adb NÃO vai no kit (licença do Google): o Instalar.ps1 baixa o Platform-Tools oficial na 1ª vez, com o aceite de quem usa.
#
# Uso (Git Bash, na raiz do repositório; antes: android/rastreio/build.sh):
#   scripts/rastreio/montar_kit.sh [pasta de saída]      # padrão: ../Rastreio (fora do repositório)
set -euo pipefail
RAIZ="$(cd "$(dirname "$0")/../.." && pwd)"
APK="$RAIZ/android/rastreio/out/acquahub-rastreio.apk"
VER="$(grep -o 'versionName="[^"]*"' "$RAIZ/android/rastreio/AndroidManifest.xml" | cut -d'"' -f2)"
SAIDA="${1:-$RAIZ/../Rastreio}"
[ -f "$APK" ] || { echo "APK não encontrado: rode android/rastreio/build.sh antes."; exit 2; }

NOME="AcquaHub-Suporte-kit-v$VER"
TMP="$(mktemp -d)"; DIR="$TMP/$NOME"; mkdir -p "$DIR" "$SAIDA"
cp "$RAIZ/scripts/rastreio/kit/Instalar.ps1" "$DIR/"
# .bat e .txt com quebra de linha do Windows
sed 's/\r*$/\r/' "$RAIZ/scripts/rastreio/kit/Instalar.bat" > "$DIR/Instalar.bat"
sed 's/\r*$/\r/' "$RAIZ/scripts/rastreio/kit/LEIA-ME.txt" > "$DIR/LEIA-ME.txt"
cp "$APK" "$DIR/acquahub-suporte.apk"
echo "$VER" > "$DIR/versao.txt"

ZIP="$(cygpath -w "$SAIDA")\\$NOME.zip"
rm -f "$SAIDA/$NOME.zip"
# tar do Windows (bsdtar) grava o .zip com "/" nos caminhos; o Compress-Archive do PowerShell 5 grava "\"
(cd "$TMP" && /c/Windows/System32/tar.exe -a -cf "$ZIP" "$NOME")
rm -rf "$TMP"
echo "Kit: $ZIP"
