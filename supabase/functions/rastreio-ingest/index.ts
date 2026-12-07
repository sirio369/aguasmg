// rastreio-ingest — Piloto de rastreamento das equipes (🚧 Em desenvolvimento › Piloto, 2026-12-03).
// Recebe a posição enviada pelo app Traccar Client do celular corporativo e grava pela RPC public.rastreio_ingest
// (docs/migracao_rastreio_piloto.sql). verify_jwt=false: o Traccar Client não manda token. O aparelho se identifica
// pelo "Identificador do dispositivo"; aparelho desconhecido entra como "novo" (sem nome) e só aparece no mapa
// depois que a gestão o nomeia e ativa na tela.
// Formatos aceitos:
//  • OsmAnd (Traccar Client antigo / outros apps): GET ou POST com query/form id, lat, lon, timestamp (unix s ou ISO),
//    speed (nós), bearing, altitude, accuracy, batt (%), charge.
//  • JSON do Traccar Client novo: { device_id, location: { timestamp, coords:{latitude,longitude,accuracy,speed(m/s),
//    heading,altitude}, is_moving, event, battery:{level 0–1, is_charging} } } — location pode vir em lista.
// App próprio "AcquaHub Rastreio" (android/rastreio/, 2026-12-04): manda o JSON acima em lote (fila offline) com o
// header x-rastreio-app e, desde a 1.2 (2026-12-07), também { estado:{...}, eventos:[{ts, tipo, detalhe}] } — o retrato
// do celular (localização, dados móveis, modo avião, permissões…) e o que mudou nele. Pode vir sem posição (só estado
// e eventos). Vai para public.rastreio_app_sync, que devolve o tempo entre pulsos DESTE aparelho; só para o app a
// resposta é JSON ({ok, gravadas, intervalo_s}). O Traccar continua recebendo o "ok" em texto.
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

function deOsmand(q: URLSearchParams): Pos | null {
  const id = q.get("id") ?? q.get("deviceid");
  if (!id) return null;
  let lat = num(q.get("lat")), lon = num(q.get("lon"));
  const loc = q.get("location");
  if ((lat === null || lon === null) && loc) { const [a, b] = loc.split(","); lat = num(a); lon = num(b); }
  const nos = num(q.get("speed"));
  const batt = num(q.get("batt"));
  return {
    aparelho: id, ts: quando(q.get("timestamp")), lat, lon,
    precisao_m: num(q.get("accuracy")), vel_kmh: nos === null ? null : Math.round(nos * 1.852 * 10) / 10,
    rumo: num(q.get("bearing") ?? q.get("heading")), altitude: num(q.get("altitude")),
    bateria: batt, carregando: bool(q.get("charge")), em_movimento: null, evento: q.get("event"),
  };
}

function deJson(b: Record<string, unknown>, idUrl: string | null): Pos[] {
  const id = (b.device_id ?? b.deviceId ?? b.id ?? idUrl) as string | undefined;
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
    const url = new URL(req.url);
    let pos: Pos[] = [];
    let corpo: Record<string, any> | null = null;
    if (req.method === "GET") {
      const p = deOsmand(url.searchParams);
      if (p) pos = [p];
    } else if (req.method === "POST") {
      const ct = req.headers.get("content-type") ?? "";
      const txt = await req.text();
      if (txt.length > 500_000) return new Response("grande demais", { status: 413 });
      if (ct.includes("json") || txt.trim().startsWith("{")) {
        const b = JSON.parse(txt);
        if (!Array.isArray(b)) corpo = b;
        pos = Array.isArray(b) ? b.flatMap((x) => deJson(x, url.searchParams.get("id"))) : deJson(b, url.searchParams.get("id"));
      } else {
        const q = new URLSearchParams(txt);
        url.searchParams.forEach((v, k) => { if (!q.has(k)) q.set(k, v); });
        const p = deOsmand(q);
        if (p) pos = [p];
      }
    } else {
      return new Response("método não permitido", { status: 405 });
    }
    pos = pos.filter((p) => p.aparelho && p.lat !== null && p.lon !== null).slice(0, 500);
    const app = !!req.headers.get("x-rastreio-app");
    const idApp = app && corpo ? String(corpo.device_id ?? url.searchParams.get("id") ?? "") : "";
    if (!pos.length && !idApp) return new Response("sem posição válida", { status: 400 });
    let n = 0;
    if (pos.length) {
      const { data, error } = await sb.rpc("rastreio_ingest", { p: pos });
      if (error) { console.error(error); return new Response("erro ao gravar", { status: 500 }); }
      n = data ?? 0;
    }
    if (app) {
      const est = corpo?.estado && typeof corpo.estado === "object" && !Array.isArray(corpo.estado) ? corpo.estado : null;
      // evento com data ilegível ganha a hora do servidor (um evento ruim não pode travar a fila do celular)
      const evs = Array.isArray(corpo?.eventos)
        ? corpo!.eventos.slice(0, 500).filter((e: any) => e && typeof e.tipo === "string" && e.tipo)
            .map((e: any) => ({ ts: quando(e.ts) ?? new Date().toISOString(), tipo: e.tipo,
                                detalhe: e.detalhe && typeof e.detalhe === "object" && !Array.isArray(e.detalhe) ? e.detalhe : null }))
        : null;
      const { data: cfg, error } = await sb.rpc("rastreio_app_sync", { p_aparelho: idApp, p_estado: est, p_eventos: evs,
        p_versao: req.headers.get("x-rastreio-app")!.slice(0, 20) });
      if (error) { console.error(error); return new Response("erro ao gravar", { status: 500 }); }
      return Response.json({ ok: true, gravadas: n, ...(cfg ?? {}) });
    }
    return new Response("ok", { status: 200 });
  } catch (e) {
    console.error(e);
    return new Response("requisição inválida", { status: 400 });
  }
});
