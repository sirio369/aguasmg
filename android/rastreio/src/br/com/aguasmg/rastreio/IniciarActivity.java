package br.com.aguasmg.rastreio;

import android.app.Activity;
import android.os.Bundle;

/** Aberta só pelo script de instalação (adb): liga o serviço e fecha, sem desenhar nada. */
public class IniciarActivity extends Activity {
    @Override
    protected void onCreate(Bundle b) {
        super.onCreate(b);
        RastreioService.iniciar(this, "instalacao");
        finish();
    }
}
