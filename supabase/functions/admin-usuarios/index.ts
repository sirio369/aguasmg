// admin-usuarios — contas de login geridas pelo módulo Administração › Colaboradores do AcquaHub.
// Ações: criar, senha, status (bloqueia/libera o login) e email. Publicar com verify_jwt=true.
// A chave de serviço só é usada DEPOIS de confirmar, com o JWT de quem chamou, que a pessoa é admin ativa
// (app_adm_sou_admin). O cadastro é gravado com o JWT do próprio admin, então as travas do SQL valem sempre
// (docs/migracao_admin_colaboradores.sql). Senha nunca é registrada nem devolvida.
import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { executar, Recusa } from "./logica.mjs";

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (b: unknown, status = 200) =>
  new Response(JSON.stringify(b), { status, headers: { ...CORS, "Content-Type": "application/json" } });

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS });
  if (req.method !== "POST") return json({ ok: false, erro: "método não permitido" }, 405);
  const auth = req.headers.get("Authorization");
  if (!auth) return json({ ok: false, erro: "não autenticado" }, 401);
  const url = Deno.env.get("SUPABASE_URL")!;
  const quem = createClient(url, Deno.env.get("SUPABASE_ANON_KEY")!, { global: { headers: { Authorization: auth } } });
  const { data: u } = await quem.auth.getUser();
  if (!u?.user) return json({ ok: false, erro: "não autenticado" }, 401);
  const servico = createClient(url, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, { auth: { persistSession: false } });
  const falha = (e: { message?: string } | null) => { if (e) throw new Recusa(e.message || "falha"); };
  const rpc = async (nome: string, args?: Record<string, unknown>) => {
    const { data, error } = await quem.rpc(nome, args);
    falha(error);
    return data;
  };
  try {
    const corpo = await req.json().catch(() => null);
    const r = await executar(corpo, {
      meuId: u.user.id,
      souAdmin: async () => (await rpc("app_adm_sou_admin")) === true,
      criar: async (email: string, senha: string) => {
        const { data, error } = await servico.auth.admin.createUser({ email, password: senha, email_confirm: true });
        falha(error);
        return data.user!.id;
      },
      apagar: async (id: string) => { await servico.auth.admin.deleteUser(id); },
      atualizar: async (id: string, attrs: Record<string, unknown>) => {
        const { error } = await servico.auth.admin.updateUserById(id, attrs);
        falha(error);
      },
      salvar: async (id: string, dados: Record<string, unknown>) => { await rpc("app_adm_colaborador_salvar", { p_id: id, p: dados }); },
      registrar: async (id: string, acao: string) => { await rpc("app_adm_registrar", { p_alvo: id, p_acao: acao }); },
    });
    return json(r);
  } catch (e) {
    const status = e instanceof Recusa ? e.status : 500;
    return json({ ok: false, erro: (e as Error).message || "falha" }, status);
  }
});
