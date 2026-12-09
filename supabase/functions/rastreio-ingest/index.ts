// rastreio-ingest — Piloto de rastreamento das equipes (🚧 Em desenvolvimento › Piloto, 2026-12-03).
// Recebe o que o app próprio "AcquaHub Rastreio" (android/rastreio/) manda do celular corporativo e grava pela RPC
// public.rastreio_ingest (posições) e public.rastreio_app_sync (retrato do celular, eventos e tempo entre pulsos).
// verify_jwt=false: o app não tem login; ele se identifica pelo header x-rastreio-app (versão) e pelo device_id
// (número de série do celular). Desde 2026-12-07 (sw v562) SÓ o app é aceito: qualquer outra origem leva 403 e nada
// é gravado.
// Corpo (JSON, em lote por causa da fila offline): { device_id, location: [{ timestamp, coords:{latitude,longitude,
// accuracy,speed(m/s),heading,altitude}, is_moving, event, battery:{level 0–1, is_charging} }], estado:{...},
// eventos:[{ts, tipo, detalhe}] } — pode vir sem posição (só estado e eventos). Resposta {ok, gravadas, intervalo_s}.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});

type Pos = Record<string, unknown>;
const num = (v: unknown): number | null => {
  if (v === null || v === undefined || v === "") return null;
  const n = Number(v);
  return Number.isFinite(n) ? n : null;
};
const bool = (v: unknown): boolean | null =>
  v === undefined || v === null || v === "" ? null : v === true || v === "true" || v === "1" || v === 1;

function quando(v: unknown): string | null {
  if (v === undefined || v === null || v === "") return null;
  const n = Number(v);
  if (Number.isFinite(n)) return new Date(n > 1e12 ? n : n * 1000).toISOString();
  const d = new Date(String(v));
  return isNaN(d.getTime()) ? null : d.toISOString();
}

function posicoes(b: Record<string, unknown>, id: string): Pos[] {
  const locs = Array.isArray(b.location) ? b.location : b.location ? [b.location] : [];
  return locs.map((l: Record<string, any>) => {
    const c = l.coords ?? {};
    const ms = num(c.speed);
    const nivel = num(l.battery?.level);
    return {
      aparelho: id, ts: quando(l.timestamp), lat: num(c.latitude), lon: num(c.longitude),
      precisao_m: num(c.accuracy), vel_kmh: ms === null || ms < 0 ? null : Math.round(ms * 3.6 * 10) / 10,
      rumo: num(c.heading) !== null && num(c.heading)! >= 0 ? num(c.heading) : null, altitude: num(c.altitude),
      bateria: nivel === null || nivel < 0 ? null : Math.round((nivel <= 1 ? nivel * 100 : nivel) * 10) / 10,
      carregando: bool(l.battery?.is_charging), em_movimento: bool(l.is_moving), evento: l.event ?? null,
    };
  });
}

Deno.serve(async (req) => {
  try {
    const versao = (req.headers.get("x-rastreio-app") ?? "").trim().slice(0, 20);
    // só o app AcquaHub Rastreio: sem o header, recusa sem ler nada
    if (!versao) return new Response("aceito só do app AcquaHub Rastreio", { status: 403 });
    if (req.method !== "POST") return new Response("método não permitido", { status: 405 });
    const txt = await req.text();
    if (txt.length > 500_000) return new Response("grande demais", { status: 413 });
    const b = JSON.parse(txt);
    if (!b || typeof b !== "object" || Array.isArray(b)) return new Response("requisição inválida", { status: 400 });
    const id = String(b.device_id ?? new URL(req.url).searchParams.get("id") ?? "").trim();
    if (!id) return new Response("sem identificador do aparelho", { status: 400 });
    const pos = posicoes(b, id).filter((p) => p.lat !== null && p.lon !== null).slice(0, 500);
    let n = 0;
    if (pos.length) {
      const { data, error } = await sb.rpc("rastreio_ingest", { p: pos });
      if (error) { console.error(error); return new Response("erro ao gravar", { status: 500 }); }
      n = data ?? 0;
    }
    const est = b.estado && typeof b.estado === "object" && !Array.isArray(b.estado) ? b.estado : null;
    // evento com data ilegível ganha a hora do servidor (um evento ruim não pode travar a fila do celular)
    const evs = Array.isArray(b.eventos)
      ? b.eventos.slice(0, 500).filter((e: any) => e && typeof e.tipo === "string" && e.tipo)
          .map((e: any) => ({ ts: quando(e.ts) ?? new Date().toISOString(), tipo: e.tipo,
                              detalhe: e.detalhe && typeof e.detalhe === "object" && !Array.isArray(e.detalhe) ? e.detalhe : null }))
      : null;
    const { data: cfg, error } = await sb.rpc("rastreio_app_sync", { p_aparelho: id, p_estado: est, p_eventos: evs, p_versao: versao });
    if (error) { console.error(error); return new Response("erro ao gravar", { status: 500 }); }
    return Response.json({ ok: true, gravadas: n, ...(cfg ?? {}) });
  } catch (e) {
    console.error(e);
    return new Response("requisição inválida", { status: 400 });
  }
});
