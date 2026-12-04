package br.com.aguasmg.rastreio;

import android.app.Activity;
import android.os.Bundle;

/**
 * Aberta só pelo script de instalação (adb): grava o ID do aparelho (extra "id" = número de série, que o app não
 * consegue ler sozinho desde o Android 10), liga o serviço e fecha, sem desenhar nada.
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
        RastreioService.iniciar(this, "instalacao");
        finish();
    }
}
