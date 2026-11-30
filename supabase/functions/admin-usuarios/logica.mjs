// Regras da Edge Function admin-usuarios, sem dependências (testável fora do Supabase).
// deps: { meuId, souAdmin(), criar(email, senha), apagar(id), atualizar(id, attrs), salvar(id, dados), registrar(id, acao) }
export class Recusa extends Error {
  constructor(msg, status = 400) { super(msg); this.status = status; }
}
const BLOQUEIO = "876000h"; // ~100 anos
const emailOk = (e) => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e);
const idOk = (id) => /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id || "");
const senhaOk = (s) => { if (typeof s !== "string" || s.length < 8 || s.length > 72) throw new Recusa("a senha precisa ter de 8 a 72 caracteres"); };

export async function executar(corpo, deps) {
  // a conferência de admin é a primeira coisa: nada com a chave de serviço roda antes dela
  if (!(await deps.souAdmin())) throw new Recusa("apenas admin", 403);
  const acao = corpo && corpo.acao;

  if (acao === "criar") {
    const email = String(corpo.email || "").trim().toLowerCase();
    if (!emailOk(email)) throw new Recusa("e-mail inválido");
    senhaOk(corpo.senha);
    const dados = { ...(corpo.dados || {}) };
    delete dados.email;
    if (!String(dados.nome || "").trim()) throw new Recusa("o nome é obrigatório");
    const id = await deps.criar(email, corpo.senha);
    try {
      await deps.salvar(id, dados);
    } catch (e) {
      await deps.apagar(id); // não deixa conta pela metade
      throw new Recusa(e.message || String(e));
    }
    await deps.registrar(id, "conta criada");
    if (dados.ativo === false) { await deps.atualizar(id, { ban_duration: BLOQUEIO }); await deps.registrar(id, "login bloqueado"); }
    return { ok: true, id };
  }

  if (!idOk(corpo && corpo.id)) throw new Recusa("colaborador inválido");
  const id = corpo.id;

  if (acao === "senha") {
    senhaOk(corpo.senha);
    await deps.atualizar(id, { password: corpo.senha });
    await deps.registrar(id, "senha redefinida");
    return { ok: true };
  }
  if (acao === "status") {
    if (typeof corpo.ativo !== "boolean") throw new Recusa("status inválido");
    if (!corpo.ativo && id === deps.meuId) throw new Recusa("você não pode desativar a sua própria conta");
    await deps.salvar(id, { ativo: corpo.ativo }); // as travas do cadastro (último admin etc.) valem antes do bloqueio
    await deps.atualizar(id, { ban_duration: corpo.ativo ? "none" : BLOQUEIO });
    await deps.registrar(id, corpo.ativo ? "login liberado" : "login bloqueado");
    return { ok: true };
  }
  if (acao === "email") {
    const email = String(corpo.email || "").trim().toLowerCase();
    if (!emailOk(email)) throw new Recusa("e-mail inválido");
    await deps.atualizar(id, { email, email_confirm: true });
    await deps.salvar(id, { email });
    await deps.registrar(id, "e-mail do login alterado");
    return { ok: true };
  }
  throw new Recusa("ação desconhecida");
}
