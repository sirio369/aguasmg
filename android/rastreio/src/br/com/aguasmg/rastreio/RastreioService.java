package br.com.aguasmg.rastreio;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.SharedPreferences;
import android.content.pm.ServiceInfo;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.net.ConnectivityManager;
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
 * rastreio-ingest (lotes de até 200). O tempo entre pulsos vem do AcquaHub na resposta de cada envio.
 * Serviço em primeiro plano tipo location (exigido pelo Android para GPS em segundo plano); a notificação
 * existe para o sistema, mas não aparece porque o app não tem permissão de notificação.
 */
public class RastreioService extends Service implements LocationListener {
    static final String TAG = "AcquaHubRastreio";
    static final String URL_INGEST = "https://lwttadkctfznidzvmury.supabase.co/functions/v1/rastreio-ingest";
    static final int LOTE = 200;
    static final int PADRAO_S = 60;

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

    static void iniciar(Context ctx, String origem) {
        try {
            ctx.startForegroundService(new Intent(ctx, RastreioService.class).putExtra("origem", origem));
        } catch (Exception e) {
            Log.e(TAG, "não subiu o serviço (" + origem + "): " + e);
        }
    }

    private final Runnable pulso = new Runnable() {
        @Override public void run() {
            try { registrar(); enviar(); } catch (Exception e) { Log.e(TAG, "pulso: " + e); }
            h.postDelayed(this, intervaloS * 1000L);
        }
    };

    @Override public IBinder onBind(Intent i) { return null; }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        primeiroPlano();
        if (prefs != null) { // o script pode ter trocado o ID com o serviço rodando
            String novo = prefs.getString("id", id);
            if (!novo.equals(id)) { Log.i(TAG, "ID trocado: " + id + " → id=" + novo); id = novo; }
        }
        if (thread == null) {
            String origem = intent != null ? intent.getStringExtra("origem") : "reinício do sistema";
            preparar();
            Log.i(TAG, "iniciado (" + origem + ") id=" + id + " intervalo=" + intervaloS + "s fila=" + fila.tamanho());
        }
        return START_STICKY;
    }

    private void primeiroPlano() {
        NotificationManager nm = (NotificationManager) getSystemService(Context.NOTIFICATION_SERVICE);
        nm.createNotificationChannel(new NotificationChannel("rastreio", "Rastreio", NotificationManager.IMPORTANCE_MIN));
        Notification n = new Notification.Builder(this, "rastreio")
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setContentTitle("AcquaHub Rastreio")
            .setOngoing(true)
            .build();
        if (Build.VERSION.SDK_INT >= 29) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION);
        else startForeground(1, n);
    }

    private void preparar() {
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

        PowerManager pm = (PowerManager) getSystemService(Context.POWER_SERVICE);
        wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "acquahub:rastreio");
        wl.setReferenceCounted(false);
        wl.acquire();

        thread = new HandlerThread("rastreio");
        thread.start();
        h = new Handler(thread.getLooper());
        lm = (LocationManager) getSystemService(Context.LOCATION_SERVICE);
        h.post(this::pedirGps);
        h.postDelayed(pulso, 10_000L);
    }

    /** (Re)pede atualizações de GPS e rede no ritmo do intervalo atual. */
    private void pedirGps() {
        if (intervaloGps == intervaloS) return;
        try {
            lm.removeUpdates(this);
            long ms = Math.max(5_000L, intervaloS * 500L);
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
        if (dt > 10_000L || (dt > -10_000L && l.getAccuracy() <= ultima.getAccuracy())) ultima = l;
    }
    @Override public void onProviderEnabled(String p) {}
    @Override public void onProviderDisabled(String p) {}
    @Override public void onStatusChanged(String p, int s, Bundle b) {}

    private static String iso(long ms) {
        SimpleDateFormat f = new SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.ROOT);
        f.setTimeZone(TimeZone.getTimeZone("UTC"));
        return f.format(new Date(ms));
    }

    /** Monta a posição do pulso (formato JSON do Traccar Client, já aceito pelo rastreio-ingest) e põe na fila. */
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
        if (agora - l.getTime() > Math.max(120_000L, 2L * intervaloS * 1000L)) p.put("event", "posicao_antiga");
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

    /** Esvazia a fila em lotes, do mais antigo ao mais novo. Para no primeiro erro de rede/servidor. */
    private void enviar() {
        if (!temRede()) { Log.i(TAG, "sem internet, fila=" + fila.tamanho()); return; }
        for (int rodada = 0; rodada < 20; rodada++) {
            List<Fila.Item> itens = fila.primeiras(LOTE);
            if (itens.isEmpty()) return;
            JSONArray locs = new JSONArray();
            try {
                for (Fila.Item it : itens) locs.put(new JSONObject(it.json));
                byte[] corpo = new JSONObject().put("device_id", id).put("location", locs).toString()
                    .getBytes(StandardCharsets.UTF_8);
                HttpURLConnection con = (HttpURLConnection) new URL(URL_INGEST).openConnection();
                con.setRequestMethod("POST");
                con.setConnectTimeout(15_000);
                con.setReadTimeout(20_000);
                con.setDoOutput(true);
                con.setRequestProperty("Content-Type", "application/json");
                con.setRequestProperty("x-rastreio-app", BuildInfo.VERSAO);
                try (OutputStream os = con.getOutputStream()) { os.write(corpo); }
                int code = con.getResponseCode();
                long ultimoId = itens.get(itens.size() - 1).id;
                if (code == 200) {
                    String resp;
                    try (InputStream is = con.getInputStream()) { resp = ler(is); }
                    fila.apagarAte(ultimoId);
                    aplicarConfig(resp);
                    Log.i(TAG, "enviadas " + itens.size() + " → " + resp);
                } else if (code >= 400 && code < 500 && code != 408 && code != 429) {
                    fila.apagarAte(ultimoId); // lote recusado pelo servidor (dado inválido): descarta para não travar a fila
                    Log.w(TAG, "lote recusado HTTP " + code + ", descartado (" + itens.size() + ")");
                } else {
                    Log.w(TAG, "HTTP " + code + ", tenta no próximo pulso");
                    con.disconnect();
                    return;
                }
                con.disconnect();
                if (itens.size() < LOTE) return;
            } catch (Exception e) {
                Log.w(TAG, "falha no envio (" + e + "), fila=" + fila.tamanho());
                return;
            }
        }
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
            if (s >= 15 && s <= 3600 && s != intervaloS) {
                Log.i(TAG, "tempo entre pulsos: " + intervaloS + "s → " + s + "s");
                intervaloS = s;
                prefs.edit().putInt("intervalo_s", s).apply();
                pedirGps();
            }
        } catch (Exception ignorada) {}
    }

    @Override
    public void onDestroy() {
        Log.i(TAG, "serviço parado");
        if (lm != null) lm.removeUpdates(this);
        if (h != null) h.removeCallbacksAndMessages(null);
        if (thread != null) thread.quitSafely();
        if (wl != null && wl.isHeld()) wl.release();
        super.onDestroy();
    }
}
