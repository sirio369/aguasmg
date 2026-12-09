package br.com.aguasmg.rastreio;

import android.app.job.JobInfo;
import android.app.job.JobParameters;
import android.app.job.JobScheduler;
import android.app.job.JobService;
import android.content.ComponentName;
import android.content.Context;
import android.util.Log;

/**
 * Vigia (1.5): tarefa do Android a cada 15 min que religa o serviço se ele não estiver rodando. Cobre o caso visto no
 * piloto em 08–09/12/2026: o Android mata o app por falta de memória e não o reabre sozinho. Persistida (sobrevive a
 * reiniciar). Não resolve o app "parado" (stopped, depois de restrito em segundo plano): aí o Android cancela tudo e só o cabo religa.
 */
public class Vigia extends JobService {
    static final int JOB_ID = 15;

    static void agendar(Context ctx) {
        JobScheduler js = (JobScheduler) ctx.getSystemService(Context.JOB_SCHEDULER_SERVICE);
        if (js == null || js.getPendingJob(JOB_ID) != null) return;
        try {
            js.schedule(new JobInfo.Builder(JOB_ID, new ComponentName(ctx, Vigia.class))
                .setPeriodic(15 * 60_000L)
                .setPersisted(true)
                .build());
            Log.i(RastreioService.TAG, "vigia agendado (15 min)");
        } catch (Exception e) {
            Log.e(RastreioService.TAG, "vigia não agendou: " + e);
        }
    }

    @Override
    public boolean onStartJob(JobParameters p) {
        if (!RastreioService.rodando) {
            Log.i(RastreioService.TAG, "vigia: serviço não estava rodando, religando");
            RastreioService.iniciar(this, "vigia");
        }
        return false;
    }

    @Override
    public boolean onStopJob(JobParameters p) { return false; }
}
