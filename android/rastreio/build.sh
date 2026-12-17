#!/usr/bin/env bash
# Compila e assina o APK do AcquaHub Rastreio, sem Gradle (aapt2 → javac → d8 → zipalign → apksigner).
#
# Uso (Git Bash):  android/rastreio/build.sh        → android/rastreio/out/acquahub-rastreio.apk
#
# Requer em %LOCALAPPDATA%\acquahub-android: JDK 17 (jdk-17*), sdk/platforms/android-35 e sdk/build-tools/35.0.0
# (sdkmanager "platforms;android-35" "build-tools;35.0.0").
#
# Chave de assinatura: %LOCALAPPDATA%\acquahub-android\chave\ (fora do repositório; criada na 1ª vez).
# ⚠️ Guarde uma cópia da pasta "chave": atualização do app por cima só funciona com a MESMA chave. Sem ela,
#    cada celular precisa desinstalar e instalar de novo (e o ID do aparelho não muda, porque vem do Android).
set -euo pipefail
cd "$(dirname "$0")"
BASE="$(cygpath "$LOCALAPPDATA")/acquahub-android"
JAVA_HOME="$(ls -d "$BASE"/jdk-17* | head -1)"; export JAVA_HOME
PATH="$JAVA_HOME/bin:$PATH"
BT="$BASE/sdk/build-tools/35.0.0"
JAR="$BASE/sdk/platforms/android-35/android.jar"
CH="$BASE/chave"; KS="$CH/acquahub-rastreio.keystore"; SENHA_ARQ="$CH/senha.txt"

# a versão que o app manda ao AcquaHub (BuildInfo.VERSAO) tem de ser a mesma do versionName do manifesto
VM="$(grep -o 'versionName="[^"]*"' AndroidManifest.xml | cut -d'"' -f2)"
VJ="$(grep -o 'VERSAO = "[^"]*"' src/br/com/aguasmg/rastreio/BuildInfo.java | cut -d'"' -f2)"
[ "$VM" = "$VJ" ] || { echo "Versões diferentes: AndroidManifest $VM × BuildInfo $VJ — iguale antes de compilar."; exit 2; }

rm -rf out && mkdir -p out/classes out/dex
"$BT/aapt2.exe" link -o out/base.apk -I "$JAR" --manifest AndroidManifest.xml
javac -nowarn --release 11 -classpath "$JAR" -d out/classes $(find src -name '*.java')
"$BT/d8.bat" --release --min-api 26 --lib "$JAR" --output out/dex $(find out/classes -name '*.class')
cp out/base.apk out/semassinatura.apk
(cd out/dex && "$JAVA_HOME/bin/jar" uf ../semassinatura.apk classes.dex)
"$BT/zipalign.exe" -f 4 out/semassinatura.apk out/alinhado.apk

if [ ! -f "$KS" ]; then
  mkdir -p "$CH"
  head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' > "$SENHA_ARQ"
  keytool -genkeypair -keystore "$KS" -storepass "$(cat "$SENHA_ARQ")" -keypass "$(cat "$SENHA_ARQ")" \
    -alias rastreio -keyalg RSA -keysize 3072 -validity 18250 -dname "CN=AcquaHub Rastreio" >/dev/null
  echo "Chave nova criada em $CH — guarde uma cópia dessa pasta."
fi
"$BT/apksigner.bat" sign --ks "$KS" --ks-pass "file:$(cygpath -w "$SENHA_ARQ")" --out out/acquahub-rastreio.apk out/alinhado.apk
rm -f out/base.apk out/semassinatura.apk out/alinhado.apk
echo "APK: $(pwd)/out/acquahub-rastreio.apk"
