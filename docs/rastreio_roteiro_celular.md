# Piloto de rastreamento — roteiro técnico com o celular no cabo

Para o Claude (ou quem for diagnosticar) quando o usuário conecta um celular do piloto no computador. Roteiro das equipes
(instalação e configuração, sem cabo): doc "Piloto de rastreamento — Roteiro de instalação do Traccar Client"
(https://claude.ai/artifact/NwasUDwmHssEMLdcfyWSDU). Módulo: `docs/MODULOS.md §34`.

## 0. Pré-requisitos

- `adb` em `%LOCALAPPDATA%\acquahub-adb\platform-tools\adb.exe` (o script também procura no PATH e no Android SDK).
  Se não houver: **pedir autorização ao usuário** antes de baixar o Platform-Tools oficial
  (`https://dl.google.com/android/repository/platform-tools-latest-windows.zip`, ~7 MB) e extrair nessa pasta.
- No celular: Opções do desenvolvedor (7 toques no Número da versão / Samsung: Informações do software › Número de
  compilação) › **Depuração USB** ligada › cabo › **Permitir** no aviso (tela desbloqueada). Xiaomi: ligar também
  "Depuração USB (configurações de segurança)", senão `pm grant` falha.
- Vários celulares podem ficar no cabo ao mesmo tempo; o script trata cada um pelo número de série.

## 1. Diagnosticar

```bash
scripts/rastreio/celular.sh            # todos os conectados
scripts/rastreio/celular.sh <serial>   # um só
```

- `unauthorized` = falta tocar em Permitir no celular.
- Cada linha `[FALHA]` é um motivo para parar de enviar. As causas vistas no piloto (03/12/2026, moto g06 Android 15):
  - **Notificações negadas** (nos dois celulares que pararam): sem a notificação fixa, o Android 15 bloqueia o serviço
    em primeiro plano quando o app volta do segundo plano → `code:DENIED` e processo parado.
  - **Bateria em Restrito** (`RUN_ANY_IN_BACKGROUND: ignore`): o app é encerrado em segundo plano.
  - Fora da exceção de bateria (`deviceidle whitelist`): o envio atrasa.
- Linhas de **permissão negada** só valem para o usuário principal (0). Uma "localização em segundo plano negada" que
  aparece no `dumpsys` cru é da Pasta Segura da Motorola (usuário 10): ignorar.

## 2. Corrigir

```bash
scripts/rastreio/celular.sh --corrigir
```

Libera o segundo plano, concede notificações/localização/atividade física, tira da otimização de bateria, abre o
Traccar e roda o diagnóstico de novo. Só mexe no Traccar. Economia de energia e localização do celular só geram aviso:
pedir ao usuário para ajustar no aparelho.

Se ainda der `Serviço de rastreamento parado`: o rastreamento está desligado dentro do Traccar (o app tem **senha**;
quem tem a senha liga na tela inicial do app) ou a URL/identificador estão errados (ver 4).

## 3. Confirmar no banco (Supabase MCP)

O identificador do aparelho é o "Identificador do dispositivo" do Traccar (= `"22 - rastreio".aparelho.id`).

```sql
select aparelho,
       to_char(max(ts) at time zone 'America/Sao_Paulo','HH24:MI:SS') ultima,
       to_char(max(recebido_em) at time zone 'America/Sao_Paulo','HH24:MI:SS') recebida,
       count(*) filter (where ts > now() - interval '30 minutes') envios_30min,
       to_char(now() at time zone 'America/Sao_Paulo','HH24:MI') agora
  from "22 - rastreio".posicao group by aparelho order by 1;
```

Depois de corrigir, uma posição nova chega em até ~1 min (e as guardadas offline chegam juntas, com `ts` antigo e
`recebido_em` novo). Com Intervalo e "Envio de localização em repouso" = 60, o normal é 1 envio por minuto, parado ou andando.

## 4. Configuração esperada no Traccar (conferir na tela do app; o adb não lê, o app não é debuggable)

| Campo | Valor |
| --- | --- |
| URL do servidor | `https://lwttadkctfznidzvmury.supabase.co/functions/v1/rastreio-ingest` |
| Precisão | Máxima |
| Distância / Intervalo / Envio em repouso | 0 (desativada) / 60 / 60 |
| Armazenamento offline, Manter processador ativo, Detecção de parada | ligados |
| Usar localização do sistema | desligado |
| Senha | definida |

Celular que não aparece no AcquaHub: conferir a URL, a internet e se o rastreamento está ligado; ver os logs da Edge
Function `rastreio-ingest` (400 = formato sem posição válida).

## 5. Não fazer

- Não "device owner"/MDM pelo cabo: exige celular sem contas e o usuário não quer gerenciador de celulares.
- Não desligar a economia de energia nem mudar outras configurações do aparelho sem pedir.
- Não forçar parada do Traccar.
