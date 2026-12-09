package br.com.aguasmg.rastreio;

import android.app.Activity;
import android.app.ActivityManager;
import android.content.Intent;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.provider.Settings;
import android.widget.Toast;

/**
 * Aberta pelo script de instalação (adb), com o extra "id" = número de série (o app não consegue lê-lo sozinho desde
 * o Android 10), ou, desde a 1.5, pelo ícone "AcquaHub Suporte" na lista de apps: quem está com o celular toca e o
 * app volta a funcionar, mesmo depois de o Android tê-lo parado. Liga o serviço e fecha, sem desenhar nada.
 */
public class IniciarActivity extends Activity {
    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        String id = getIntent() != null ? getIntent().getStringExtra("id") : null;
        if (id != null && id.matches("[A-Za-z0-9_-]{4,40}")) {
            createDeviceProtectedStorageContext().getSharedPreferences("cfg", MODE_PRIVATE)
                .edit().putString("id", id).commit();
        }
        boolean icone = id == null;
        RastreioService.iniciar(this, icone ? "icone" : "instalacao");
        if (icone) {
            ActivityManager am = (ActivityManager) getSystemService(ACTIVITY_SERVICE);
            if (am != null && Build.VERSION.SDK_INT >= 28 && am.isBackgroundRestricted()) {
                // restrito em segundo plano: o Android volta a parar o app. Abre a tela do app para liberar a bateria.
                Toast.makeText(this, "AcquaHub Suporte ligado. Em Bateria, escolha \"Sem restrições\".", Toast.LENGTH_LONG).show();
                try {
                    startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + getPackageName())));
                } catch (Exception ignorada) {}
            } else {
                Toast.makeText(this, "AcquaHub Suporte ligado", Toast.LENGTH_SHORT).show();
            }
        }
        finish();
    }
}
