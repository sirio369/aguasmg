package br.com.aguasmg.rastreio;

import android.Manifest;
import android.app.ActivityManager;
import android.content.ContentResolver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.pm.PackageManager;
import android.location.LocationManager;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.wifi.WifiManager;
import android.os.BatteryManager;
import android.os.Build;
import android.os.PowerManager;
import android.os.SystemClock;
import android.provider.Settings;
import android.telephony.TelephonyManager;

import org.json.JSONObject;

import java.util.ArrayList;
import java.util.Iterator;
import java.util.List;

/**
 * Retrato do celular em cada pulso: o que o usuário pode mexer e que atrapalha o rastreio (localização, dados
 * móveis, modo avião, Wi-Fi, economia de energia, permissões, bateria, chip). Vai para "22 - rastreio".aparelho.estado
 * e, comparado com o retrato anterior, vira eventos do histórico do aparelho (localizacao_desligada etc.).
 * Valor que o Android não deixa ler fica de fora (null), nunca chutado.
 */
final class Estado {
    private Estado() {}

    /** chave booleana do retrato → { evento quando vira true, evento quando vira false } */
    private static final String[][] TRANSICOES = {
        {"localizacao", "localizacao_ligada", "localizacao_desligada"},
        {"modo_aviao", "modo_aviao_ligado", "modo_aviao_desligado"},
        {"dados_moveis", "dados_moveis_ligados", "dados_moveis_desligados"},
        {"wifi", "wifi_ligado", "wifi_desligado"},
        {"internet", "internet_voltou", "sem_internet"},
        {"posicao_ok", "gps_sinal_voltou", "gps_sem_sinal"},
        {"economia_energia", "economia_energia_ligada", "economia_energia_desligada"},
        {"perm_localizacao", "permissao_localizacao_concedida", "permissao_localizacao_retirada"},
        {"perm_segundo_plano", "permissao_segundo_plano_concedida", "permissao_segundo_plano_retirada"},
        {"sem_otimizacao_bateria", "otimizacao_bateria_desligada", "otimizacao_bateria_ligada"},
        {"restrito_segundo_plano", "app_restringido", "app_liberado"},
        {"carregando", "carregador_conectado", "carregador_desconectado"},
        {"chip", "chip_inserido", "chip_ausente"},
    };
    static final int BATERIA_BAIXA = 15;

    static JSONObject coletar(Context ctx, Boolean posicaoOk, long fila, int intervaloS) {
        JSONObject e = new JSONObject();
        ContentResolver cr = ctx.getContentResolver();
        try {
            e.put("app_versao", BuildInfo.VERSAO);
            e.put("modelo", (Build.MANUFACTURER + " " + Build.MODEL).trim());
            e.put("android", Build.VERSION.RELEASE);
            e.put("intervalo_s", intervaloS);
            e.put("fila", fila);
            e.put("ligado_ha_min", SystemClock.elapsedRealtime() / 60_000L);
            if (posicaoOk != null) e.put("posicao_ok", posicaoOk);

            LocationManager lm = (LocationManager) ctx.getSystemService(Context.LOCATION_SERVICE);
            if (lm != null) {
                if (Build.VERSION.SDK_INT >= 28) e.put("localizacao", lm.isLocationEnabled());
                e.put("gps", lm.isProviderEnabled(LocationManager.GPS_PROVIDER));
                e.put("loc_rede", lm.getAllProviders().contains(LocationManager.NETWORK_PROVIDER)
                    && lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER));
            }
            e.put("modo_aviao", Settings.Global.getInt(cr, Settings.Global.AIRPLANE_MODE_ON, 0) != 0);

            TelephonyManager tm = (TelephonyManager) ctx.getSystemService(Context.TELEPHONY_SERVICE);
            Boolean dados = null;
            if (tm != null) {
                try { dados = tm.isDataEnabled(); } catch (Exception ignorada) {}
                int sim = tm.getSimState();
                if (sim != TelephonyManager.SIM_STATE_UNKNOWN) e.put("chip", sim == TelephonyManager.SIM_STATE_READY);
                String op = tm.getNetworkOperatorName();
                if (op != null && !op.isEmpty()) e.put("operadora", op);
            }
            if (dados == null) {
                int v = Settings.Global.getInt(cr, "mobile_data", -1);
                if (v >= 0) dados = v != 0;
            }
            if (dados != null) e.put("dados_moveis", dados);

            WifiManager wm = (WifiManager) ctx.getApplicationContext().getSystemService(Context.WIFI_SERVICE);
            if (wm != null) e.put("wifi", wm.isWifiEnabled());

            ConnectivityManager cm = (ConnectivityManager) ctx.getSystemService(Context.CONNECTIVITY_SERVICE);
            String rede = "nenhuma";
            boolean internet = false;
            if (cm != null) {
                Network n = cm.getActiveNetwork();
                NetworkCapabilities nc = n == null ? null : cm.getNetworkCapabilities(n);
                if (nc != null) {
                    rede = nc.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ? "wifi"
                        : nc.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) ? "movel" : "outra";
                    internet = nc.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED);
                }
            }
            e.put("rede", rede);
            e.put("internet", internet);

            PowerManager pm = (PowerManager) ctx.getSystemService(Context.POWER_SERVICE);
            if (pm != null) {
                e.put("economia_energia", pm.isPowerSaveMode());
                e.put("sem_otimizacao_bateria", pm.isIgnoringBatteryOptimizations(ctx.getPackageName()));
            }
            ActivityManager am = (ActivityManager) ctx.getSystemService(Context.ACTIVITY_SERVICE);
            if (am != null && Build.VERSION.SDK_INT >= 28) e.put("restrito_segundo_plano", am.isBackgroundRestricted());

            e.put("perm_localizacao", ctx.checkSelfPermission(Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED);
            if (Build.VERSION.SDK_INT >= 29)
                e.put("perm_segundo_plano", ctx.checkSelfPermission(Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED);

            Intent b = ctx.registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
            if (b != null) {
                int nivel = b.getIntExtra(BatteryManager.EXTRA_LEVEL, -1), escala = b.getIntExtra(BatteryManager.EXTRA_SCALE, 100);
                int st = b.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
                if (nivel >= 0 && escala > 0) e.put("bateria", Math.round(nivel * 100f / escala));
                e.put("carregando", st == BatteryManager.BATTERY_STATUS_CHARGING || st == BatteryManager.BATTERY_STATUS_FULL);
            }
        } catch (Exception ignorada) {
            // retrato parcial é melhor que nenhum
        }
        return e;
    }

    /** Eventos {tipo, detalhe} que levam do retrato anterior ao atual (sem anterior: nenhum). */
    static List<String[]> diferencas(JSONObject ant, JSONObject atual) {
        List<String[]> r = new ArrayList<>();
        if (ant == null) return r;
        for (String[] t : TRANSICOES) {
            if (!ant.has(t[0]) || !atual.has(t[0])) continue;
            boolean a = ant.optBoolean(t[0]), b = atual.optBoolean(t[0]);
            if (a != b) r.add(new String[]{b ? t[1] : t[2], null});
        }
        int ba = ant.optInt("bateria", -1), bb = atual.optInt("bateria", -1);
        if (ba > BATERIA_BAIXA && bb >= 0 && bb <= BATERIA_BAIXA) r.add(new String[]{"bateria_baixa", "{\"bateria\":" + bb + "}"});
        return r;
    }

    /** Resumo legível para o log do aparelho. */
    static String resumo(JSONObject e) {
        StringBuilder sb = new StringBuilder();
        for (Iterator<String> it = e.keys(); it.hasNext(); ) {
            String k = it.next();
            if (k.equals("modelo") || k.equals("android") || k.equals("app_versao")) continue;
            sb.append(k).append('=').append(e.opt(k)).append(' ');
        }
        return sb.toString().trim();
    }
}
