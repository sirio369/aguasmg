package br.com.aguasmg.rastreio;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.util.Log;

/** Boot (antes e depois do desbloqueio) ou atualização do app → sobe o serviço, sem abrir tela. */
public class BootReceiver extends BroadcastReceiver {
    @Override
    public void onReceive(Context ctx, Intent intent) {
        String acao = intent != null ? intent.getAction() : null;
        Log.i(RastreioService.TAG, "boot: " + acao);
        RastreioService.iniciar(ctx, acao);
    }
}
