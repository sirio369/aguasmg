#!/usr/bin/env bash
# Piloto de rastreamento — instala e liga o app próprio "AcquaHub Suporte" (ex-"AcquaHub Rastreio") num celular ligado no cabo.
# Nada se configura no celular: este script deixa tudo pronto e o tempo entre pulsos vem do AcquaHub
# (Piloto › Gerenciar aparelhos). Roteiro: docs/rastreio_roteiro_celular.md.
#
# Uso (Git Bash, na raiz do repositório; antes: android/rastreio/build.sh):
#   scripts/rastreio/instalar_app.sh                      # todos os celulares conectados
#   scripts/rastreio/instalar_app.sh ZF525NQQBD           # só um (número de série do "adb devices")
#   scripts/rastreio/instalar_app.sh --remover-antigos    # e desinstala apps de rastreio antigos e o AutoStart+
#
# O que fica liberado (o Android não deixa um app se dar isso sozinho; pelo cabo dá):
#   localização precisa e "o tempo todo", segundo plano sem restrição, fora da otimização de bateria e da
#   revogação automática de permissões. A permissão de NOTIFICAÇÃO fica negada de propósito: é o que faz o
#   rastreio rodar sem aviso fixo na barra (o serviço continua, só não aparece).
# O usuário ainda consegue parar o app em Configurações; o mapa mostra o aparelho como sem sinal.

set -u
P=br.com.aguasmg.rastreio
APK="$(cd "$(dirname "$0")/../.." && pwd)/android/rastreio/out/acquahub-rastreio.apk"

ADB="$(command -v adb 2>/dev/null || true)"
for c in "${LOCALAPPDATA:-}/acquahub-adb/platform-tools/adb.exe" "${LOCALAPPDATA:-}/Android/Sdk/platform-tools/adb.exe"; do
  [ -z "$ADB" ] && [ -f "$c" ] && ADB="$c"
done
[ -z "$ADB" ] && { echo "adb não encontrado (ver docs/rastreio_roteiro_celular.md)."; exit 2; }
[ -f "$APK" ] || { echo "APK não encontrado: rode android/rastreio/build.sh antes."; exit 2; }

REMOVER=0; SER=""
for a in "$@"; do case "$a" in --remover-antigos) REMOVER=1 ;; -h|--help) sed -n '2,16p' "$0"; exit 0 ;; *) SER="$a" ;; esac; done

"$ADB" start-server >/dev/null 2>&1
SERIAIS="$("$ADB" devices | tail -n +2 | awk '$2=="device"{print $1}')"
[ -n "$SER" ] && SERIAIS="$(echo "$SERIAIS" | grep -x "$SER" || true)"
[ -z "$SERIAIS" ] && { echo "Nenhum celular autorizado. Ligue a Depuração USB, conecte o cabo e toque em Permitir."; exit 1; }

for S in $SERIAIS; do
  sh_() { "$ADB" -s "$S" shell "$@" 2>/dev/null | tr -d '\r'; }
  echo "=== $S · $(sh_ getprop ro.product.manufacturer) $(sh_ getprop ro.product.model) · Android $(sh_ getprop ro.build.version.release)"
  if ! "$ADB" -s "$S" install -r "$APK" >/dev/null; then echo "  [FALHA] instalação"; continue; fi
  echo "  [ ok ] app instalado"
  for p in ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION ACCESS_BACKGROUND_LOCATION; do sh_ pm grant $P android.permission.$p; done
  sh_ pm revoke $P android.permission.POST_NOTIFICATIONS
  sh_ cmd appops set $P RUN_ANY_IN_BACKGROUND allow
  sh_ cmd appops set $P RUN_IN_BACKGROUND allow
  sh_ cmd appops set $P AUTO_REVOKE_PERMISSIONS_IF_UNUSED ignore
  sh_ cmd appops write-settings
  sh_ dumpsys deviceidle whitelist +$P >/dev/null
  echo "  [ ok ] localização o tempo todo, segundo plano e bateria liberados; notificação negada (sem aviso fixo)"
  [ "$(sh_ settings get secure location_mode)" = 0 ] && echo "  [aviso] a LOCALIZAÇÃO do celular está desligada — ligue nas Configurações"
  [ "$(sh_ settings get global low_power)" = 1 ] && echo "  [aviso] economia de energia LIGADA no celular"
  if [ "$REMOVER" = 1 ]; then
    # pacotes dos apps usados no começo do piloto
    for q in org.traccar.client com.codedac.autostart; do
      sh_ pm list packages | grep -qx "package:$q" && "$ADB" -s "$S" uninstall $q >/dev/null && echo "  [ ok ] $q desinstalado"
    done
  fi
  # ID do aparelho = número de série (Configurações › Sobre o telefone › Detalhes do dispositivo › toque em Modelo)
  NS="$(sh_ getprop ro.serialno)"; [ -z "$NS" ] && NS="$S"
  "$ADB" -s "$S" logcat -c
  sh_ am start -n $P/.IniciarActivity --es id "$NS" >/dev/null
  echo "  … aguardando o 1º envio (até 40 s)"
  ID=""; OK=""
  for i in $(seq 1 20); do
    L="$("$ADB" -s "$S" logcat -d -s AcquaHubRastreio 2>/dev/null | tr -d '\r')"
    ID="$(echo "$L" | grep -o 'id=[A-Za-z0-9_-]*' | tail -1 | cut -d= -f2)"
    echo "$L" | grep -q 'enviadas' && { OK=1; break; }
    sleep 2
  done
  if [ -n "$OK" ]; then echo "  [ ok ] enviando · ID do aparelho: $ID"
  else echo "  [FALHA] não enviou ainda (ID: ${ID:-?}). Últimas linhas:"; echo "$L" | tail -5 | sed 's/^/        /'; fi
  echo "  → No AcquaHub: Piloto › Gerenciar aparelhos › vincule \"$ID\" à pessoa."
done
