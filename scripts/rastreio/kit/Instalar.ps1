# Kit de instalação do AcquaHub Rastreio — roda no Windows, sem Claude e sem programas instalados.
# Quem usa: dois cliques em "Instalar.bat". Repositório: scripts/rastreio/kit/ (montado por montar_kit.sh).
# Faz o mesmo que scripts/rastreio/instalar_app.sh: instala/atualiza o app, libera localização "o tempo todo",
# segundo plano e bateria, nega a notificação (rastreio sem aviso fixo), remove apps de rastreio antigos,
# liga o app com o ID = número de série e espera o 1º envio. Cada celular sai registrado em registro.txt.

$ErrorActionPreference = 'Continue'
$Kit = $PSScriptRoot
$P = 'br.com.aguasmg.rastreio'
$Apk = Join-Path $Kit 'acquahub-rastreio.apk'
$Registro = Join-Path $Kit 'registro.txt'
$Versao = (Get-Content (Join-Path $Kit 'versao.txt') -ErrorAction SilentlyContinue | Select-Object -First 1)
try { $Host.UI.RawUI.WindowTitle = 'AcquaHub Rastreio — instalador' } catch {}

function Escrever-Linha($txt, $cor = 'Gray') { Write-Host $txt -ForegroundColor $cor }
function Escrever-Ok($txt)    { Write-Host "  [ ok ] $txt" -ForegroundColor Green }
function Escrever-Aviso($txt) { Write-Host "  [aviso] $txt" -ForegroundColor Yellow }
function Escrever-Falha($txt) { Write-Host "  [FALHA] $txt" -ForegroundColor Red }

Write-Host ''
Write-Host ' AcquaHub Rastreio — instalação nos celulares' -ForegroundColor Cyan
if ($Versao) { Write-Host " versão do app no kit: $Versao" -ForegroundColor DarkGray }
Write-Host ''

if (-not (Test-Path $Apk)) { Escrever-Falha "Arquivo acquahub-rastreio.apk não está na pasta do kit."; exit 2 }

# ---------- adb (ferramenta oficial do Google que fala com o celular pelo cabo) ----------
$Adb = $null
foreach ($c in @((Join-Path $Kit 'platform-tools\adb.exe'),
                 (Join-Path $env:LOCALAPPDATA 'acquahub-adb\platform-tools\adb.exe'),
                 (Join-Path $env:LOCALAPPDATA 'Android\Sdk\platform-tools\adb.exe'))) {
  if (-not $Adb -and (Test-Path $c)) { $Adb = $c }
}
if (-not $Adb) { $cmd = Get-Command adb.exe -ErrorAction SilentlyContinue; if ($cmd) { $Adb = $cmd.Source } }
if (-not $Adb) {
  Escrever-Linha 'Falta o "Android Platform-Tools" (programa oficial do Google, ~7 MB) neste computador.' 'Yellow'
  Escrever-Linha 'Ele é baixado do site do Google e usado só para falar com o celular pelo cabo.'
  Escrever-Linha 'Termos de uso: https://developer.android.com/studio/releases/platform-tools'
  $r = Read-Host 'Digite S para baixar e aceitar os termos do Google (qualquer outra tecla cancela)'
  if ($r -notmatch '^[sS]') { Escrever-Linha 'Cancelado.'; exit 1 }
  $dest = Join-Path $env:LOCALAPPDATA 'acquahub-adb'
  $zip = Join-Path $env:TEMP 'platform-tools-latest-windows.zip'
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing 'https://dl.google.com/android/repository/platform-tools-latest-windows.zip' -OutFile $zip
    New-Item -ItemType Directory -Force $dest | Out-Null
    Expand-Archive -Force $zip $dest
    Remove-Item $zip -Force
  } catch { Escrever-Falha "Não consegui baixar: $($_.Exception.Message)"; exit 1 }
  $Adb = Join-Path $dest 'platform-tools\adb.exe'
  if (-not (Test-Path $Adb)) { Escrever-Falha 'Download sem o adb.exe.'; exit 1 }
  Escrever-Ok 'Platform-Tools instalado'
}

function Invocar-Adb { & $Adb @args 2>$null }
function Invocar-Shell($s) { (& $Adb -s $s shell @args 2>$null) -join "`n" -replace "`r", '' }

Invocar-Adb start-server | Out-Null

# ---------- instala em um celular ----------
function Instalar-Celular($S) {
  $fab = Invocar-Shell $S getprop ro.product.manufacturer
  $mod = Invocar-Shell $S getprop ro.product.model
  $and = Invocar-Shell $S getprop ro.build.version.release
  $antes = ((Invocar-Shell $S dumpsys package $P) -split "`n" | Where-Object { $_ -match 'versionName=' } | Select-Object -First 1) -replace '.*versionName=', ''
  Write-Host ''
  Write-Host "=== $fab $mod · Android $and · série $S" -ForegroundColor Cyan
  if ($antes) { Escrever-Linha "  app atual: $antes" 'DarkGray' }

  $out = (& $Adb -s $S install -r $Apk 2>&1 | Out-String)
  if ($out -notmatch 'Success') {
    if ($out -match 'UPDATE_INCOMPATIBLE') {
      Escrever-Falha 'o app instalado foi assinado com outra chave. Desinstale o "AcquaHub Rastreio" do celular e rode de novo.'
    } else { Escrever-Falha "instalação: $($out.Trim())" }
    return @{ ok = $false; serie = $S; modelo = "$fab $mod"; motivo = 'instalação' }
  }
  Escrever-Ok "app instalado$(if ($antes) { " (era $antes)" })"

  foreach ($p in 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION', 'ACCESS_BACKGROUND_LOCATION') {
    Invocar-Shell $S pm grant $P "android.permission.$p" | Out-Null
  }
  Invocar-Shell $S pm revoke $P android.permission.POST_NOTIFICATIONS | Out-Null
  Invocar-Shell $S cmd appops set $P RUN_ANY_IN_BACKGROUND allow | Out-Null
  Invocar-Shell $S cmd appops set $P RUN_IN_BACKGROUND allow | Out-Null
  Invocar-Shell $S cmd appops set $P AUTO_REVOKE_PERMISSIONS_IF_UNUSED ignore | Out-Null
  Invocar-Shell $S dumpsys deviceidle whitelist "+$P" | Out-Null
  $perm = Invocar-Shell $S dumpsys package $P
  if ($perm -match 'ACCESS_BACKGROUND_LOCATION: granted=true') {
    Escrever-Ok 'localização o tempo todo, segundo plano e bateria liberados; sem aviso fixo na barra'
  } else {
    Escrever-Aviso 'a localização "o tempo todo" não foi liberada. Xiaomi: ligue também "Depuração USB (configurações de segurança)" e rode de novo.'
  }
  if ((Invocar-Shell $S settings get secure location_mode) -eq '0') { Escrever-Aviso 'a LOCALIZAÇÃO do celular está desligada — ligue nas Configurações' }
  if ((Invocar-Shell $S settings get global low_power) -eq '1') { Escrever-Aviso 'economia de energia LIGADA no celular' }

  # apps usados no começo do piloto (não são mais aceitos pelo AcquaHub)
  $pacotes = Invocar-Shell $S pm list packages
  foreach ($q in 'org.traccar.client', 'com.codedac.autostart') {
    if ($pacotes -match "package:$([regex]::Escape($q))(\n|$)") {
      Invocar-Adb -s $S uninstall $q | Out-Null
      Escrever-Ok "$q (app antigo) desinstalado"
    }
  }

  # ID do aparelho = número de série (Configurações › Sobre o telefone)
  $ns = Invocar-Shell $S getprop ro.serialno
  if (-not $ns) { $ns = $S }
  Invocar-Adb -s $S logcat -c | Out-Null
  Invocar-Shell $S am start -n "$P/.IniciarActivity" --es id $ns | Out-Null
  Escrever-Linha '  … aguardando o 1º envio (até 40 s)' 'DarkGray'
  $id = ''; $ok = $false; $log = ''
  for ($i = 0; $i -lt 20; $i++) {
    $log = (& $Adb -s $S logcat -d -s AcquaHubRastreio 2>$null) -join "`n"
    $m = [regex]::Matches($log, 'id=([A-Za-z0-9_-]+)')
    if ($m.Count) { $id = $m[$m.Count - 1].Groups[1].Value }
    if ($log -match 'enviadas') { $ok = $true; break }
    Start-Sleep -Seconds 2
  }
  if (-not $id) { $id = $ns }
  if ($ok) { Escrever-Ok "enviando · ID do aparelho: $id" }
  else {
    Escrever-Falha "ainda não enviou (ID: $id). Confira a internet do celular. Últimas linhas:"
    ($log -split "`n" | Select-Object -Last 4) | ForEach-Object { Escrever-Linha "        $_" 'DarkGray' }
  }
  Write-Host "  → No AcquaHub: Piloto › Gerenciar aparelhos › vincule `"$id`" à pessoa." -ForegroundColor White
  return @{ ok = $ok; serie = $S; modelo = "$fab $mod"; id = $id; motivo = $(if ($ok) { '' } else { 'sem envio' }) }
}

# ---------- laço: conecta, instala, próximo ----------
$feitos = @{}
while ($true) {
  $linhas = (Invocar-Adb devices) | Select-Object -Skip 1 | Where-Object { $_ -match '\S' }
  $prontos = @(); $semPermissao = @()
  foreach ($l in $linhas) {
    $c = $l -split '\s+'
    if ($c[1] -eq 'device') { $prontos += $c[0] } elseif ($c[1] -eq 'unauthorized') { $semPermissao += $c[0] }
  }
  $novos = @($prontos | Where-Object { -not $feitos.ContainsKey($_) })

  if ($novos.Count -eq 0) {
    Write-Host ''
    if ($semPermissao.Count) {
      Escrever-Aviso 'celular conectado sem permissão: desbloqueie a tela e toque em PERMITIR no aviso "Permitir depuração USB?".'
    } else {
      Escrever-Linha 'Conecte um celular no cabo. No celular:' 'White'
      Escrever-Linha '  1. Configurações › Sobre o telefone › toque 7 vezes em "Número da versão" (Samsung: Informações do software › Número de compilação)'
      Escrever-Linha '  2. Configurações › Opções do desenvolvedor › ligue "Depuração USB"'
      Escrever-Linha '  3. Conecte o cabo (de dados, não só de carga), desbloqueie a tela e toque em PERMITIR'
      Escrever-Linha '  Se o celular nem reage ao cabo (não aparece "Transferência de arquivos"), troque o cabo: muitos só carregam.' 'Yellow'
    }
    $r = Read-Host 'Enter para procurar de novo · S para sair'
    # $null = entrada fechada (rodado sem teclado): sai em vez de repetir para sempre
    if ($null -eq $r -or $r -match '^[sS]') { break }
    continue
  }

  foreach ($S in $novos) {
    $res = Instalar-Celular $S
    $feitos[$S] = $true
    $situacao = if ($res.ok) { 'ok' } else { "FALHA: $($res.motivo)" }
    $linha = @((Get-Date -Format 'dd/MM/yyyy HH:mm'), $res.modelo, $res.serie, $res.id, $Versao, $situacao) -join "`t"
    Add-Content -Path $Registro -Value $linha -Encoding UTF8
  }
  Write-Host ''
  Write-Host 'Pronto. Pode desconectar. Anotado em registro.txt (pasta do kit).' -ForegroundColor Green
  $r = Read-Host 'Enter para instalar em OUTRO celular · S para sair'
  if ($null -eq $r -or $r -match '^[sS]') { break }
}
