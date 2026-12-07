#!/usr/bin/env bash
# Piloto de rastreamento — diagnóstico (e correção) do Traccar Client num celular ligado no cabo.
# Roteiro completo: docs/rastreio_roteiro_celular.md
#
# Uso (Git Bash, na raiz do repositório):
#   scripts/rastreio/celular.sh                 # diagnostica todos os celulares conectados
#   scripts/rastreio/celular.sh --corrigir      # diagnostica, corrige o que estiver errado e confere de novo
#   scripts/rastreio/celular.sh ZF525NQQBD      # só um celular (número de série do "adb devices")
#
# O que "--corrigir" faz (tudo reversível pelo próprio usuário nas Configurações do Android):
#   - libera o segundo plano do Traccar (bateria "Irrestrito": appops RUN_ANY_IN_BACKGROUND/RUN_IN_BACKGROUND = allow)
#   - concede notificações, localização (precisa e "o tempo todo") e atividade física
#   - tira o Traccar da otimização de bateria (deviceidle whitelist)
#   - abre o Traccar para o serviço de rastreamento voltar a rodar
# Não muda nada fora do Traccar (economia de energia, localização do celular: só avisa).

set -u
P=org.traccar.client

ADB="$(command -v adb 2>/dev/null || true)"
for c in "${LOCALAPPDATA:-}/acquahub-adb/platform-tools/adb.exe" "${LOCALAPPDATA:-}/Android/Sdk/platform-tools/adb.exe"; do
  [ -z "$ADB" ] && [ -f "$c" ] && ADB="$c"
done
if [ -z "$ADB" ]; then
  echo "adb não encontrado. Baixe o Android SDK Platform-Tools oficial (https://dl.google.com/android/repository/platform-tools-latest-windows.zip)"
  echo "e extraia em %LOCALAPPDATA%\\acquahub-adb\\ (fica %LOCALAPPDATA%\\acquahub-adb\\platform-tools\\adb.exe)."
  exit 2
fi

CORRIGIR=0; SER=""
for a in "$@"; do case "$a" in --corrigir) CORRIGIR=1 ;; -h|--help) sed -n '2,17p' "$0"; exit 0 ;; *) SER="$a" ;; esac; done

"$ADB" start-server >/dev/null 2>&1
LISTA="$("$ADB" devices | tail -n +2 | awk 'NF')"
if [ -z "$LISTA" ]; then echo "Nenhum celular conectado. Ligue a Depuração USB, conecte o cabo e toque em Permitir no celular."; exit 1; fi
echo "$LISTA" | awk '$2=="unauthorized"{print "Celular "$1": falta tocar em PERMITIR no aviso de depuração USB (tela desbloqueada)."}'
SERIAIS="$(echo "$LISTA" | awk '$2=="device"{print $1}')"
[ -n "$SER" ] && SERIAIS="$(echo "$SERIAIS" | grep -x "$SER" || true)"
[ -z "$SERIAIS" ] && { echo "Nenhum celular autorizado para diagnosticar."; exit 1; }

sh_() { "$ADB" -s "$S" shell "$@" 2>/dev/null | tr -d '\r'; }
# permissões de runtime do usuário principal (0): o bloco "User 0:" do dumpsys (a Pasta Segura da Motorola é outro usuário)
perm() { sh_ dumpsys package "$P" | awk '/^ *User 0:/{u=1;next} /^ *User [0-9]+:/{u=0} u' | grep -o "$1: granted=[a-z]*" | head -1 | cut -d= -f2; }
ok()   { printf '  [ ok ] %s\n' "$1"; }
erro() { printf '  [FALHA] %s\n' "$1"; FALHAS=$((FALHAS+1)); }
aviso(){ printf '  [aviso] %s\n' "$1"; }

diagnostico() {
  FALHAS=0
  echo "=== $S · $(sh_ getprop ro.product.manufacturer) $(sh_ getprop ro.product.model) · Android $(sh_ getprop ro.build.version.release)"
  if ! sh_ pm list packages | grep -qx "package:$P"; then erro "Traccar Client NÃO instalado (instale pela Play Store)"; return; fi
  ok "Traccar Client instalado ($(sh_ dumpsys package $P | grep -m1 -o 'versionName=[^ ]*'))"
  [ "$(perm android.permission.ACCESS_FINE_LOCATION)" = true ]       && ok "Localização precisa" || erro "Localização precisa negada"
  [ "$(perm android.permission.ACCESS_BACKGROUND_LOCATION)" = true ] && ok "Localização o tempo todo" || erro "Localização só durante o uso (precisa ser o tempo todo)"
  [ "$(perm android.permission.POST_NOTIFICATIONS)" = true ]         && ok "Notificações" || erro "Notificações NEGADAS (causa nº 1 de parar de enviar)"
  [ "$(perm android.permission.ACTIVITY_RECOGNITION)" = true ]       && ok "Atividade física" || aviso "Atividade física negada"
  if sh_ cmd appops get $P RUN_ANY_IN_BACKGROUND | grep -q ': ignore'; then erro "Bateria em RESTRITO (segundo plano bloqueado)"; else ok "Segundo plano liberado"; fi
  if sh_ dumpsys deviceidle whitelist | grep -q ",$P,"; then ok "Fora da otimização de bateria"; else erro "Na otimização de bateria"; fi
  [ "$(sh_ settings get global low_power)" = 1 ] && aviso "Economia de energia LIGADA no celular" || ok "Economia de energia desligada"
  [ "$(sh_ settings get secure location_mode)" = 0 ] && erro "Localização do celular DESLIGADA" || ok "Localização do celular ligada"
  local srv; srv="$(sh_ dumpsys activity services $P | grep -A6 'TrackerService')"
  if [ -n "$(sh_ pidof $P)" ] && echo "$srv" | grep -q 'isForeground=true'; then ok "Serviço de rastreamento rodando"
  elif echo "$srv" | grep -q 'code:DENIED'; then erro "Serviço de rastreamento BLOQUEADO pelo Android (code:DENIED)"
  else erro "Serviço de rastreamento parado (rastreamento desligado no app ou app encerrado)"; fi
  echo "  bateria $(sh_ dumpsys battery | grep -m1 'level' | awk '{print $2}')% · última requisição de GPS: $(sh_ dumpsys location | grep -i traccar | tail -1 | awk '{print $1, $2}')"
}

corrigir() {
  echo "  -> corrigindo…"
  sh_ cmd appops set $P RUN_ANY_IN_BACKGROUND allow
  sh_ cmd appops set $P RUN_IN_BACKGROUND allow
  for pm_ in POST_NOTIFICATIONS ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION ACCESS_BACKGROUND_LOCATION ACTIVITY_RECOGNITION; do
    sh_ pm clear-permission-flags $P android.permission.$pm_ user-fixed user-set >/dev/null
    sh_ pm grant $P android.permission.$pm_ >/dev/null
  done
  sh_ dumpsys deviceidle whitelist +$P >/dev/null
  sh_ monkey -p $P -c android.intent.category.LAUNCHER 1 >/dev/null
  sleep 4
}

TOTAL=0
for S in $SERIAIS; do
  diagnostico
  if [ "$CORRIGIR" = 1 ] && [ "$FALHAS" -gt 0 ]; then corrigir; echo "  -> conferindo de novo:"; diagnostico; fi
  TOTAL=$((TOTAL+FALHAS))
  echo "  Identificador do aparelho = o que está em Traccar › Configurações › Identificador do dispositivo; confira o envio no banco por ele."
done
[ "$TOTAL" -gt 0 ] && exit 3 || exit 0
