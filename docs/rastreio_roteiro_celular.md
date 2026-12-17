# Piloto de rastreamento — roteiro técnico com o celular no cabo

Para o Claude (ou quem for instalar/diagnosticar) quando o usuário conecta um celular do piloto no computador.
O único app aceito é o **AcquaHub Suporte** (até a 1.3 "AcquaHub Rastreio"; `android/rastreio/`, pacote `br.com.aguasmg.rastreio`); a Edge Function `rastreio-ingest` recusa (403)
qualquer envio sem o header `x-rastreio-app`. Módulo: `docs/MODULOS.md §34`.

## 0. Pré-requisitos

- `adb` em `%LOCALAPPDATA%\acquahub-adb\platform-tools\adb.exe` (o script também procura no PATH e no Android SDK).
  Se não houver: **pedir autorização ao usuário** antes de baixar o Platform-Tools oficial
  (`https://dl.google.com/android/repository/platform-tools-latest-windows.zip`, ~7 MB) e extrair nessa pasta.
- APK compilado em `android/rastreio/out/acquahub-rastreio.apk` (`android/rastreio/build.sh`; a chave de assinatura
  fica fora do repositório).
- No celular: Opções do desenvolvedor (7 toques no Número da versão / Samsung: Informações do software › Número de
  compilação) › **Depuração USB** ligada › cabo › **Permitir** no aviso (tela desbloqueada). Xiaomi: ligar também
  "Depuração USB (configurações de segurança)", senão `pm grant` falha.
- Vários celulares podem ficar no cabo ao mesmo tempo; o script trata cada um pelo número de série.

## 1. Instalar (ou atualizar)

```bash
scripts/rastreio/instalar_app.sh                  # todos os conectados
scripts/rastreio/instalar_app.sh <serial>         # um só
scripts/rastreio/instalar_app.sh --remover-antigos  # e desinstala apps de rastreio antigos que sobraram no celular
```

O script instala, libera localização "o tempo todo", segundo plano e bateria, nega a notificação (o serviço roda sem
aviso fixo), liga o app com o ID = número de série e espera o 1º envio. `unauthorized` = falta tocar em Permitir.
Rodar de novo no mesmo celular serve também para **corrigir** permissões que alguém tirou.

### Kit para outras pessoas instalarem (sem o Claude)

```bash
android/rastreio/build.sh && scripts/rastreio/montar_kit.sh --publicar   # → ../Rastreio/AcquaHub-Suporte-kit-v<versão>.zip + cópia em public/rastreio/ (botão de download no Gerenciar)
```

Quem recebe extrai o .zip e dá dois cliques em `Instalar.bat` (passo a passo no `LEIA-ME.txt` do kit). O kit faz o mesmo
que o `instalar_app.sh` (inclusive remover os apps antigos), um celular depois do outro, e anota data/modelo/série/ID/resultado
em `registro.txt`. Na 1ª vez num computador ele baixa o Platform-Tools do Google com o aceite de quem está usando (o adb não
pode ir dentro do kit). App novo = gerar o kit de novo e distribuir; ele atualiza por cima.
O kit confere se o serviço subiu (`dumpsys activity services`); se não subiu (tela bloqueada segura a abertura do app sem
tela), acorda a tela e pede para desbloquear antes de tentar de novo. ⚠️ No `Instalar.ps1`, lembrar que o PowerShell não
diferencia maiúsculas: `$p` e `$P` são a mesma variável (o kit de 07/12 tinha esse defeito e ligava o app errado).

## 2. Confirmar no banco (Supabase MCP)

```sql
select id, app_versao, visto_em at time zone 'America/Sao_Paulo' visto, estado_em at time zone 'America/Sao_Paulo' retrato
  from "22 - rastreio".aparelho order by visto_em desc;
```

Em até 1 min o aparelho aparece em **Piloto › Gerenciar aparelhos › Aparelhos novos**; vincular à pessoa por lá.
Celular que não aparece: conferir a internet e os logs da Edge Function `rastreio-ingest` (403 = não veio do app;
400 = corpo sem `device_id`).

## 3. Não fazer

- Não "device owner"/MDM pelo cabo: exige celular sem contas e o usuário não quer gerenciador de celulares.
- Não desligar a economia de energia nem mudar outras configurações do aparelho sem pedir.
