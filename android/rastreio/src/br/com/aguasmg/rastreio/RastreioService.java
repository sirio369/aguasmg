package br.com.aguasmg.rastreio;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.content.pm.ServiceInfo;
import android.database.ContentObserver;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.wifi.WifiManager;
import android.os.BatteryManager;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.PowerManager;
import android.provider.Settings;
import android.util.Log;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.List;
import java.util.Locale;
import java.util.TimeZone;

/**
 * Rastreio contínuo: a cada "tempo entre pulsos" guarda a posição na fila offline e tenta esvaziar a fila no
 * rastreio-ingest (lotes de até 200). O tempo entre pulsos (de cada aparelho) vem do AcquaHub na resposta de cada envio.
 * Desde a 1.2 cada envio leva também o retrato do celular (Estado) e os eventos do histórico: o que mudou no retrato
 * (localização/dados móveis/modo avião desligados…), celular ligado/desligando, app iniciado/atualizado/parado.
 * Serviço em primeiro plano tipo location (exigido pelo Android para GPS em segundo plano); a notificação
 * existe para o sistema, mas não aparece porque o app não tem permissão de notificação.
 */
public class RastreioService extends Service implements LocationListener {
    static final String TAG = "AcquaHubRastreio";
    static final String URL_INGEST = "https://lwttadkctfznidzvmury.supabase.co/functions/v1/rastreio-ingest";
    static final int LOTE = 200;
    static final int PADRAO_S = 60;
    /** Menor tempo entre pulsos aceito (1.6: 2 s; antes 10 s). */
    static final int MIN_S = 2;
    /** Com pulso abaixo disso, a fila é enviada no máximo a cada 10 s (lote com as posições acumuladas). */
    static final long ENVIO_MIN_MS = 10_000L;

    private HandlerThread thread;
    private Handler h;
    private LocationManager lm;
    private Location ultima;
    private PowerManager.WakeLock wl;
    private Fila fila;
    private SharedPreferences prefs;
    private String id;
    private int intervaloS = PADRAO_S;
    private int intervaloGps = -1;
    private long ultimoEnvio;
    private JSONObject estado;
    private BroadcastReceiver receptor;
    private ContentObserver observador;
    private ConnectivityManager.NetworkCallback redeCb;
    /** true enquanto o serviço está de pé neste processo (o Vigia confere; processo morto = volta a false). */
    static volatile boolean rodando;

    static void iniciar(Context ctx, String origem) {
        try {
            ctx.startForegroundService(new Intent(ctx, RastreioService.class).putExtra("origem", origem));
        } catch (Exception e) {
            Log.e(TAG, "não subiu o serviço (" + origem + "): " + e);
        }
    }

    private final Runnable pulso = new Runnable() {
        @Override public void run() {
            try {
                prefs.edit().putLong("ultimo_pulso", System.currentTimeMillis()).apply();
                registrar();
                verificarEstado();
                // pulso curto (2 s): guarda toda posição, mas só envia a cada ENVIO_MIN_MS (o mapa não precisa de 1 chamada a cada 2 s)
                if (intervaloS * 1000L >= ENVIO_MIN_MS || System.currentTimeMillis() - ultimoEnvio >= ENVIO_MIN_MS) enviar();
            } catch (Exception e) { Log.e(TAG, "pulso: " + e); }
            h.removeCallbacks(this); // o envio pode ter reagendado (tempo novo): fica um pulso só
            h.postDelayed(this, intervaloS * 1000L);
        }
    };

    /** Algo mudou no celular (localização, rede, modo avião…): espera assentar e confere o retrato. */
    private final Runnable mudou = () -> {
        try { if (verificarEstado()) enviar(); } catch (Exception e) { Log.e(TAG, "mudança: " + e); }
    };

    private void avisarMudanca() {
        if (h == null) return;
        h.removeCallbacks(mudou);
        h.postDelayed(mudou, 3_000L);
    }

    @Override public IBinder onBind(Intent i) { return null; }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        primeiroPlano();
        if (prefs != null) { // o script pode ter trocado o ID com o serviço rodando
            String novo = prefs.getString("id", id);
            if (!novo.equals(id)) { Log.i(TAG, "ID trocado: " + id + " → id=" + novo); id = novo; }
        }
        if (thread == null) {
            String origem = intent != null ? intent.getStringExtra("origem") : null;
            preparar(origem);
            Log.i(TAG, "iniciado (" + (origem == null ? "reinício pelo sistema" : origem) + ") id=" + id
                + " intervalo=" + intervaloS + "s fila=" + fila.tamanho());
        }
        return START_STICKY;
    }

    private void primeiroPlano() {
        NotificationManager nm = (NotificationManager) getSystemService(Context.NOTIFICATION_SERVICE);
        nm.createNotificationChannel(new NotificationChannel("rastreio", "Suporte", NotificationManager.IMPORTANCE_MIN));
        Notification n = new Notification.Builder(this, "rastreio")
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setContentTitle("AcquaHub Suporte")
            .setOngoing(true)
            .build();
        if (Build.VERSION.SDK_INT >= 29) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION);
        else startForeground(1, n);
    }

    private void preparar(String origem) {
        Context dp = createDeviceProtectedStorageContext();
        prefs = dp.getSharedPreferences("cfg", MODE_PRIVATE);
        fila = new Fila(dp);
        // ID = número de série (Configurações › Sobre o telefone), gravado pelo script de instalação;
        // sem ele (app ligado sem o script), "ah-" + ANDROID_ID
        id = prefs.getString("id", null);
        if (id == null) {
            String a = Settings.Secure.getString(getContentResolver(), Settings.Secure.ANDROID_ID);
            id = "ah-" + (a == null ? Long.toHexString(System.nanoTime()) : a).toLowerCase(Locale.ROOT);
            prefs.edit().putString("id", id).apply();
        }
        intervaloS = prefs.getInt("intervalo_s", PADRAO_S);
        try { estado = new JSONObject(prefs.getString("estado", "")); } catch (Exception e) { estado = null; }
        eventoInicio(origem);

        PowerManager pm = (PowerManager) getSystemService(Context.POWER_SERVICE);
        wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "acquahub:rastreio");
        wl.setReferenceCounted(false);
        wl.acquire();

        thread = new HandlerThread("rastreio");
        thread.start();
        h = new Handler(thread.getLooper());
        lm = (LocationManager) getSystemService(Context.LOCATION_SERVICE);
        h.post(this::pedirGps);
        h.post(this::ouvirMudancas);
        h.postDelayed(pulso, 10_000L);
        rodando = true;
        Vigia.agendar(this);
    }

    /** Como o app (re)começou: celular ligado, app atualizado, instalação ou o sistema reabriu depois de matar. */
    private void eventoInicio(String origem) {
        long ultimo = prefs.getLong("ultimo_pulso", 0), agora = System.currentTimeMillis();
        long paradoMin = ultimo > 0 ? (agora - ultimo) / 60_000L : -1;
        String tipo;
        if (origem != null && (origem.contains("BOOT_COMPLETED") || origem.contains("QUICKBOOT"))) tipo = "celular_ligado";
        else if (origem != null && origem.contains("MY_PACKAGE_REPLACED")) tipo = "app_atualizado";
        else if ("instalacao".equals(origem)) tipo = "app_iniciado";
        else if ("vigia".equals(origem)) tipo = "app_religado_pelo_vigia";
        else tipo = "app_reaberto";
        try {
            JSONObject d = new JSONObject().put("versao", BuildInfo.VERSAO);
            if (origem != null) d.put("origem", origem);
            if (paradoMin >= 0) d.put("parado_min", paradoMin);
            if (prefs.getBoolean("desligando", false)) d.put("desligado_normalmente", true);
            evento(tipo, d);
            // fora do boot, ficar parado mais de 3 pulsos (mín. 5 min) é o app ter sido fechado/morto
            if (!tipo.equals("celular_ligado") && ultimo > 0 && agora - ultimo > Math.max(300_000L, 3L * intervaloS * 1000L))
                evento("app_ficou_parado", new JSONObject().put("de", iso(ultimo)).put("min", paradoMin));
        } catch (Exception ignorada) {}
        prefs.edit().putBoolean("desligando", false).apply();
    }

    /** Receptores do que o usuário pode mexer: assim o evento sai na hora, não só no próximo pulso. */
    private void ouvirMudancas() {
        receptor = new BroadcastReceiver() {
            @Override public void onReceive(Context c, Intent i) {
                if (Intent.ACTION_SHUTDOWN.equals(i.getAction())) {
                    // celular desligando: grava já (síncrono), não dá tempo de enviar
                    try { evento("desligando", null); } catch (Exception ignorada) {}
                    prefs.edit().putBoolean("desligando", true).commit();
                    return;
                }
                avisarMudanca();
            }
        };
        IntentFilter f = new IntentFilter();
        f.addAction(Intent.ACTION_SHUTDOWN);
        f.addAction(Intent.ACTION_AIRPLANE_MODE_CHANGED);
        f.addAction(LocationManager.PROVIDERS_CHANGED_ACTION);
        f.addAction(LocationManager.MODE_CHANGED_ACTION);
        f.addAction(PowerManager.ACTION_POWER_SAVE_MODE_CHANGED);
        f.addAction(Intent.ACTION_POWER_CONNECTED);
        f.addAction(Intent.ACTION_POWER_DISCONNECTED);
        f.addAction(WifiManager.WIFI_STATE_CHANGED_ACTION);
        // só transmissões do sistema (protegidas), que chegam mesmo com o receptor não exportado
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(receptor, f, null, h, Context.RECEIVER_NOT_EXPORTED);
        else registerReceiver(receptor, f, null, h);

        // dados móveis não tem transmissão: observa a configuração
        observador = new ContentObserver(h) {
            @Override public void onChange(boolean self) { avisarMudanca(); }
        };
        getContentResolver().registerContentObserver(Settings.Global.getUriFor("mobile_data"), true, observador);

        ConnectivityManager cm = (ConnectivityManager) getSystemService(Context.CONNECTIVITY_SERVICE);
        if (cm != null) {
            redeCb = new ConnectivityManager.NetworkCallback() {
                @Override public void onAvailable(Network n) { avisarMudanca(); }
                @Override public void onLost(Network n) { avisarMudanca(); }
            };
            try { cm.registerDefaultNetworkCallback(redeCb, h); } catch (Exception e) { redeCb = null; }
        }
    }

    private static String iso(long ms) {
        SimpleDateFormat f = new SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT);
        f.setTimeZone(TimeZone.getTimeZone("UTC"));
        return f.format(new Date(ms));
    }

    private void evento(String tipo, JSONObject detalhe) throws Exception {
        JSONObject e = new JSONObject().put("ts", iso(System.currentTimeMillis())).put("tipo", tipo);
        if (detalhe != null) e.put("detalhe", detalhe);
        fila.guardar(Fila.EV, e.toString());
        Log.i(TAG, "evento: " + tipo + (detalhe != null ? " " + detalhe : ""));
    }

    private Boolean posicaoOk() {
        if (ultima == null) return null;
        return System.currentTimeMillis() - ultima.getTime() <= Math.max(120_000L, 2L * intervaloS * 1000L);
    }

    /** Tira o retrato do celular e grava como evento o que mudou desde o anterior. true = houve evento. */
    private boolean verificarEstado() throws Exception {
        JSONObject atual = Estado.coletar(this, posicaoOk(), fila.tamanho(), intervaloS);
        List<String[]> difs = Estado.diferencas(estado, atual);
        boolean refazGps = false;
        for (String[] d : difs) {
            evento(d[0], d[1] == null ? null : new JSONObject(d[1]));
            if (d[0].equals("localizacao_ligada") || d[0].startsWith("permissao_localizacao_conc")) refazGps = true;
        }
        estado = atual;
        prefs.edit().putString("estado", atual.toString()).apply();
        if (refazGps) { intervaloGps = -1; pedirGps(); } // localização voltou: pede as atualizações de novo
        return !difs.isEmpty();
    }

    /** (Re)pede atualizações de GPS e rede no ritmo do intervalo atual. */
    private void pedirGps() {
        if (intervaloGps == intervaloS) return;
        try {
            lm.removeUpdates(this);
            long ms = Math.max(1_000L, intervaloS * 500L);
            for (String p : new String[]{LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER}) {
                if (lm.getAllProviders().contains(p)) {
                    lm.requestLocationUpdates(p, ms, 0f, this, thread.getLooper());
                    Location l = lm.getLastKnownLocation(p);
                    if (l != null) onLocationChanged(l);
                }
            }
            intervaloGps = intervaloS;
        } catch (SecurityException e) {
            Log.e(TAG, "sem permissão de localização: " + e);
        }
    }

    @Override public void onLocationChanged(Location l) {
        if (ultima == null) { ultima = l; return; }
        long dt = l.getTime() - ultima.getTime();
        // fica com a mais nova; se forem quase simultâneas, com a mais precisa (GPS × rede)
        // janela de "quase simultâneas" = 10 s, ou o próprio pulso se ele for menor (pulso de 2 s não pode ficar preso numa posição)
        long jan = Math.min(10_000L, intervaloS * 1000L);
        if (dt > jan || (dt > -jan && l.getAccuracy() <= ultima.getAccuracy())) ultima = l;
    }
    @Override public void onProviderEnabled(String p) { avisarMudanca(); }
    @Override public void onProviderDisabled(String p) { avisarMudanca(); }
    @Override public void onStatusChanged(String p, int s, Bundle b) {}

    /** Monta a posição do pulso (JSON que o rastreio-ingest espera) e põe na fila. */
    private void registrar() throws Exception {
        Location l = ultima;
        if (l == null) { Log.w(TAG, "sem posição ainda"); return; }
        long agora = System.currentTimeMillis();
        JSONObject c = new JSONObject()
            .put("latitude", l.getLatitude()).put("longitude", l.getLongitude())
            .put("accuracy", l.getAccuracy());
        if (l.hasSpeed()) c.put("speed", l.getSpeed());
        if (l.hasBearing()) c.put("heading", l.getBearing());
        if (l.hasAltitude()) c.put("altitude", l.getAltitude());
        JSONObject p = new JSONObject().put("timestamp", iso(agora)).put("coords", c)
            .put("is_moving", l.hasSpeed() && l.getSpeed() >= 0.8f);
        // posição velha (sem sinal de GPS/rede): vai assim mesmo, marcada, para o mapa saber que o celular está vivo
        if (!Boolean.TRUE.equals(posicaoOk())) p.put("event", "posicao_antiga");
        Intent b = registerReceiver(null, new IntentFilter(Intent.ACTION_BATTERY_CHANGED));
        if (b != null) {
            int nivel = b.getIntExtra(BatteryManager.EXTRA_LEVEL, -1), escala = b.getIntExtra(BatteryManager.EXTRA_SCALE, 100);
            int st = b.getIntExtra(BatteryManager.EXTRA_STATUS, -1);
            if (nivel >= 0) p.put("battery", new JSONObject().put("level", nivel / (double) escala)
                .put("is_charging", st == BatteryManager.BATTERY_STATUS_CHARGING || st == BatteryManager.BATTERY_STATUS_FULL));
        }
        fila.guardar(p.toString());
    }

    private boolean temRede() {
        ConnectivityManager cm = (ConnectivityManager) getSystemService(Context.CONNECTIVITY_SERVICE);
        return cm != null && cm.getActiveNetwork() != null;
    }

    /**
     * Esvazia a fila em lotes, do mais antigo ao mais novo: até 200 posições + até 200 eventos + o retrato atual por
     * envio. Sempre manda pelo menos um (mesmo sem posição, o retrato vai). Para no primeiro erro de rede/servidor.
     */
    private void enviar() {
        ultimoEnvio = System.currentTimeMillis();
        if (!temRede()) { Log.i(TAG, "sem internet, fila=" + fila.tamanho() + " eventos=" + fila.tamanho(Fila.EV)); return; }
        for (int rodada = 0; rodada < 20; rodada++) {
            List<Fila.Item> itens = fila.primeiras(LOTE);
            List<Fila.Item> evs = fila.primeiras(Fila.EV, LOTE);
            if (rodada > 0 && itens.isEmpty() && evs.isEmpty()) return;
            JSONArray locs = new JSONArray(), eventos = new JSONArray();
            try {
                for (Fila.Item it : itens) locs.put(new JSONObject(it.json));
                for (Fila.Item it : evs) eventos.put(new JSONObject(it.json));
                JSONObject corpoJs = new JSONObject().put("device_id", id).put("location", locs).put("eventos", eventos);
                if (estado != null) corpoJs.put("estado", estado);
                byte[] corpo = corpoJs.toString().getBytes(StandardCharsets.UTF_8);
                HttpURLConnection con = (HttpURLConnection) new URL(URL_INGEST).openConnection();
                con.setRequestMethod("POST");
                con.setConnectTimeout(15_000);
                con.setReadTimeout(20_000);
                con.setDoOutput(true);
                con.setRequestProperty("Content-Type", "application/json");
                con.setRequestProperty("x-rastreio-app", BuildInfo.VERSAO);
                try (OutputStream os = con.getOutputStream()) { os.write(corpo); }
                int code = con.getResponseCode();
                if (code == 200) {
                    String resp;
                    try (InputStream is = con.getInputStream()) { resp = ler(is); }
                    apagar(itens, evs);
                    aplicarConfig(resp);
                    Log.i(TAG, "enviadas " + itens.size() + " (+" + evs.size() + " eventos) → " + resp);
                } else if (code >= 400 && code < 500 && code != 408 && code != 429) {
                    apagar(itens, evs); // lote recusado pelo servidor (dado inválido): descarta para não travar a fila
                    Log.w(TAG, "lote recusado HTTP " + code + ", descartado (" + itens.size() + "+" + evs.size() + ")");
                } else {
                    Log.w(TAG, "HTTP " + code + ", tenta no próximo pulso");
                    con.disconnect();
                    return;
                }
                con.disconnect();
                if (itens.size() < LOTE && evs.size() < LOTE) return;
            } catch (Exception e) {
                Log.w(TAG, "falha no envio (" + e + "), fila=" + fila.tamanho());
                return;
            }
        }
    }

    private void apagar(List<Fila.Item> itens, List<Fila.Item> evs) {
        if (!itens.isEmpty()) fila.apagarAte(itens.get(itens.size() - 1).id);
        if (!evs.isEmpty()) fila.apagarAte(Fila.EV, evs.get(evs.size() - 1).id);
    }

    private static String ler(InputStream is) throws java.io.IOException {
        byte[] buf = new byte[4096];
        StringBuilder sb = new StringBuilder();
        int n;
        while ((n = is.read(buf)) > 0) sb.append(new String(buf, 0, n, StandardCharsets.UTF_8));
        return sb.toString();
    }

    private void aplicarConfig(String resp) {
        try {
            int s = new JSONObject(resp).optInt("intervalo_s", intervaloS);
            // 10 s (ou menos) = pesquisa de vazamento em andamento (trajeto aberto no AcquaHub); senão, o tempo do aparelho
            if (s >= MIN_S && s <= 3600 && s != intervaloS) {
                Log.i(TAG, "tempo entre pulsos: " + intervaloS + "s → " + s + "s");
                intervaloS = s;
                prefs.edit().putInt("intervalo_s", s).apply();
                pedirGps();
                // vale já: reagenda o próximo pulso no tempo novo (antes esperava o pulso agendado no tempo antigo)
                h.removeCallbacks(pulso);
                h.postDelayed(pulso, s * 1000L);
            }
        } catch (Exception ignorada) {}
    }

    @Override
    public void onDestroy() {
        Log.i(TAG, "serviço parado");
        rodando = false;
        try { if (fila != null) evento("servico_parado", null); } catch (Exception ignorada) {}
        try { if (receptor != null) unregisterReceiver(receptor); } catch (Exception ignorada) {}
        if (observador != null) getContentResolver().unregisterContentObserver(observador);
        if (redeCb != null) {
            try { ((ConnectivityManager) getSystemService(Context.CONNECTIVITY_SERVICE)).unregisterNetworkCallback(redeCb); }
            catch (Exception ignorada) {}
        }
        if (lm != null) lm.removeUpdates(this);
        if (h != null) h.removeCallbacksAndMessages(null);
        if (thread != null) thread.quitSafely();
        if (wl != null && wl.isHeld()) wl.release();
        super.onDestroy();
    }
}
