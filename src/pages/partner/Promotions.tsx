import { useEffect, useState, type FormEvent } from 'react'
import { Link } from 'react-router-dom'
import { Percent, Trash2, Wallet } from 'lucide-react'
import { formatDate, formatBRL } from '../../lib/format'
import { useAuth } from '../../contexts/AuthContext'
import { supabase } from '../../lib/supabase'
import type { Promotion } from '../../lib/types'
import { StatusBadge } from '../../components/ui/StatusBadge'
import { EmptyState } from '../../components/ui/EmptyState'
import { ImageUpload } from '../../components/ui/ImageUpload'

const MISSING_FIELD_LABELS: Record<string, string> = {
  trade_name: 'nome fantasia',
  email: 'e-mail',
  cnpj_cpf: 'CNPJ/CPF',
  address: 'endereço',
  address_number: 'número do endereço',
  neighborhood: 'bairro',
  cep: 'CEP',
  income_value: 'faturamento mensal estimado',
  birth_date: 'data de nascimento',
  company_type: 'tipo de empresa',
}

export default function PartnerPromotions() {
  const { partner, refreshProfile } = useAuth()
  const [promotions, setPromotions] = useState<Promotion[]>([])
  const [form, setForm] = useState({ title: '', description: '', image_url: '', normal_price: '', subscriber_price: '', valid_until: '', quantity: '', isCoupon: false, discountPct: '' })
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState<string | null>(null)
  const [deleting, setDeleting] = useState<string | null>(null)
  const [editingQtyId, setEditingQtyId] = useState<string | null>(null)
  const [editQty, setEditQty] = useState('')
  const [linking, setLinking] = useState(false)
  const [linkError, setLinkError] = useState<string | null>(null)
  const [showWalletInput, setShowWalletInput] = useState(false)
  const [walletIdInput, setWalletIdInput] = useState('')

  // Produto com preço só pode ser publicado com a subconta Asaas já
  // aprovada (trigger no banco bloqueia de qualquer forma) — pra nunca
  // gerar venda com repasse num saldo que ainda não existe de verdade.
  const asaasApproved = partner?.asaas_subaccount_status === 'approved'

  async function requestAsaasLink(walletId?: string) {
    if (!partner) return
    setLinking(true)
    setLinkError(null)
    const { data: sessionData } = await supabase.auth.getSession()
    const { data, error: fnError } = await supabase.functions.invoke('asaas-create-subaccount', {
      body: walletId ? { partner_id: partner.id, wallet_id: walletId } : { partner_id: partner.id },
      headers: { Authorization: `Bearer ${sessionData.session?.access_token}` },
    }).catch((e) => ({ data: null, error: e }))
    setLinking(false)
    if (fnError || data?.error) {
      if (data?.error === 'MISSING_KYC_FIELDS') {
        const labels = (data.missing ?? []).map((f: string) => MISSING_FIELD_LABELS[f] ?? f)
        setLinkError(`Complete em "Meu estabelecimento": ${labels.join(', ')}.`)
      } else if (data?.error === 'INVALID_WALLET_ID') {
        setLinkError('Esse Wallet ID não parece válido — confira no painel da Asaas, em Integrações.')
      } else {
        setLinkError('Não foi possível vincular agora. Tente novamente em instantes.')
      }
      return
    }
    setWalletIdInput('')
    setShowWalletInput(false)
    await refreshProfile()
  }

  async function load() {
    if (!partner) return
    const { data } = await supabase.from('promotions').select('*').eq('partner_id', partner.id).order('created_at', { ascending: false })
    setPromotions((data as Promotion[]) ?? [])
  }

  useEffect(() => { load() }, [partner])

  async function handleSubmit(e: FormEvent) {
    e.preventDefault()
    if (!partner || !form.valid_until) return
    setError(null)

    const discountPct = form.isCoupon ? Number(form.discountPct || 0) : null
    if (form.isCoupon && (discountPct === null || discountPct < 0 || discountPct > 100)) {
      setError('Pra oferecer como cupom, o desconto precisa ser entre 0% e 100%.')
      return
    }
    if (form.isCoupon && Number(form.normal_price || 0) <= 0) {
      setError('Pra oferecer como cupom, informe o preço normal (é sobre ele que o desconto do cupom é calculado).')
      return
    }

    setSaving(true)
    const { error: insertError } = await supabase.from('promotions').insert({
      partner_id: partner.id,
      title: form.title,
      description: form.description,
      image_url: form.image_url || null,
      normal_price: Number(form.normal_price || 0),
      subscriber_price: Number(form.subscriber_price || 0),
      discount_pct: discountPct,
      valid_until: form.valid_until,
      quantity: Math.max(0, Number(form.quantity || 0)),
      // Produto vai ao ar na hora — não passa mais por aprovação de
      // conteúdo do admin. Um trigger no banco força status='approved'
      // pro insert de não-admin, então o valor aqui é só informativo.
      status: 'approved',
    })
    setSaving(false)
    if (insertError) {
      setError(insertError.message.includes('ASAAS_SUBACCOUNT_NOT_APPROVED')
        ? 'Sua conta Asaas ainda não foi aprovada — isso é obrigatório pra cadastrar produto com preço, pra garantir que o repasse é de verdade.'
        : 'Não foi possível enviar o produto. Tente novamente.')
      return
    }
    setForm({ title: '', description: '', image_url: '', normal_price: '', subscriber_price: '', valid_until: '', quantity: '', isCoupon: false, discountPct: '' })
    load()
  }

  async function remove(id: string) {
    if (!window.confirm('Excluir este produto? Essa ação não pode ser desfeita.')) return
    setDeleting(id)
    await supabase.from('promotions').delete().eq('id', id)
    setDeleting(null)
    load()
  }

  async function saveQty(id: string) {
    await supabase.from('promotions').update({ quantity: Math.max(0, Number(editQty || 0)) }).eq('id', id)
    setEditingQtyId(null)
    load()
  }

  return (
    <div className="space-y-6">
      <div>
        <h1 className="font-display text-2xl font-semibold">Produtos e descontos</h1>
        <p className="text-white/50 text-sm">Cadastre produtos com preço normal e preço assinante. O produto fica visível pros assinantes assim que você publicar.</p>
      </div>

      {!asaasApproved && (
        <div className="card border-gold-500/30 bg-gold-500/5 space-y-2">
          <p className="font-semibold flex items-center gap-1.5"><Wallet size={16} className="text-gold-400" /> Falta aprovar sua conta Asaas</p>
          <p className="text-sm text-white/60">
            Pra cadastrar um produto com preço é obrigatório ter a subconta Asaas aprovada — assim garantimos que o
            repasse das vendas é de verdade, sem saldo fictício. {partner?.asaas_subaccount_status === 'created' && 'A Asaas já recebeu seus dados e está analisando; você recebe um e-mail quando aprovar.'}
            {partner?.asaas_subaccount_status === 'rejected' && 'A Asaas rejeitou a verificação — revise seus dados com o suporte.'}
            {(!partner?.asaas_subaccount_status || partner.asaas_subaccount_status === 'pending' || partner.asaas_subaccount_status === 'failed') && 'Ainda não iniciamos essa vinculação com seus dados.'}
          </p>
          {(!partner?.asaas_subaccount_status || partner.asaas_subaccount_status === 'pending' || partner.asaas_subaccount_status === 'failed') && (
            <>
              <div className="flex flex-wrap gap-2">
                <button onClick={() => requestAsaasLink()} disabled={linking} className="btn-gold !py-2 !px-4 text-sm">
                  {linking ? 'Enviando...' : 'Criar conta Asaas agora'}
                </button>
                <button type="button" onClick={() => setShowWalletInput((v) => !v)} className="btn-dark !py-2 !px-4 text-sm">
                  Já tenho conta Asaas
                </button>
              </div>
              {showWalletInput && (
                <div className="flex flex-col sm:flex-row sm:items-center gap-3 bg-ink-950/40 rounded-lg p-3">
                  <div className="text-xs text-white/50 leading-relaxed sm:flex-1">
                    <p className="font-semibold text-white/70 mb-0.5">Como encontrar seu Wallet ID na Asaas:</p>
                    <p>1. Entre na sua conta em <strong className="text-white/70">asaas.com</strong></p>
                    <p>2. Vá em <strong className="text-white/70">Integrações</strong> (menu lateral)</p>
                    <p>3. Copie o código em <strong className="text-white/70">Wallet ID</strong> e cole aqui ao lado</p>
                  </div>
                  <div className="flex gap-2 sm:shrink-0">
                    <input
                      className="input !py-2 text-sm flex-1 sm:w-56"
                      placeholder="00000000-0000-0000-0000-000000000000"
                      value={walletIdInput}
                      onChange={(e) => setWalletIdInput(e.target.value)}
                    />
                    <button onClick={() => requestAsaasLink(walletIdInput)} disabled={linking || !walletIdInput.trim()} className="btn-gold !py-2 !px-4 text-sm shrink-0">
                      Vincular
                    </button>
                  </div>
                </div>
              )}
              {linkError && (
                <p className="text-sm text-red-400">
                  {linkError} <Link to="/parceiro/perfil" className="underline">Ir pra "Meu estabelecimento"</Link>
                </p>
              )}
            </>
          )}
        </div>
      )}

      <form onSubmit={handleSubmit} className="card grid sm:grid-cols-2 gap-3">
        <div className="sm:col-span-2">
          <ImageUpload value={form.image_url || null} onChange={(url) => setForm({ ...form, image_url: url })} folder="promotions" label="Foto do produto" />
        </div>
        <div className="sm:col-span-2">
          <label className="label">Nome do produto</label>
          <input className="input" required value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} />
        </div>
        <div className="sm:col-span-2">
          <label className="label">Descrição</label>
          <input className="input" value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} />
        </div>
        <div>
          <label className="label">Preço normal</label>
          <input className="input" type="number" step="0.01" value={form.normal_price} onChange={(e) => setForm({ ...form, normal_price: e.target.value })} />
        </div>
        <div>
          <label className="label">Preço assinante</label>
          <input className="input" type="number" step="0.01" value={form.subscriber_price} onChange={(e) => setForm({ ...form, subscriber_price: e.target.value })} />
        </div>
        <div>
          <label className="label">Quantidade em estoque</label>
          <input className="input" type="number" min="0" placeholder="0" value={form.quantity} onChange={(e) => setForm({ ...form, quantity: e.target.value })} />
        </div>
        {!!Number(form.subscriber_price) && (
          <p className="sm:col-span-2 text-xs text-white/40 -mt-1">
            Comissão Brinde Mais: <span className="text-white/70 font-semibold">{partner?.commission_pct ?? 15}%</span> sobre o preço assinante —
            você recebe <span className="text-emerald-400 font-semibold">{formatBRL(Number(form.subscriber_price) * (1 - (partner?.commission_pct ?? 15) / 100))}</span> líquido por unidade.
          </p>
        )}

        <div className="sm:col-span-2 rounded-lg bg-ink-950/50 border border-ink-800 p-3 space-y-2">
          <label className="flex items-center gap-2 text-sm">
            <input type="checkbox" checked={form.isCoupon} onChange={(e) => setForm({ ...form, isCoupon: e.target.checked })} />
            Oferecer como cupom (Brinde)
          </label>
          <p className="text-xs text-white/40">
            Produto marcado como cupom entra na cota de brindes do assinante/comerciante: até 1 por mês no seu
            estabelecimento, sem limite de uso em estabelecimentos diferentes. O desconto do cupom é calculado sobre o{' '}
            <strong>preço normal</strong> — se não for 100%, a pessoa paga a diferença.
          </p>
          {form.isCoupon && (
            <div>
              <label className="label !text-xs">Desconto do cupom (0% a 100%)</label>
              <input
                className="input !py-2 text-sm !w-32"
                type="number"
                min={0}
                max={100}
                step={1}
                placeholder="100"
                value={form.discountPct}
                onChange={(e) => setForm({ ...form, discountPct: e.target.value })}
              />
            </div>
          )}
        </div>
        <div className="sm:col-span-2">
          <label className="label">Válida até</label>
          <input className="input" type="date" required value={form.valid_until} onChange={(e) => setForm({ ...form, valid_until: e.target.value })} />
        </div>
        {error && <p className="text-sm text-red-400 sm:col-span-2">{error}</p>}
        <button type="submit" disabled={saving} className="btn-gold sm:col-span-2">{saving ? 'Publicando...' : 'Publicar produto'}</button>
        {!asaasApproved && (
          <p className="text-xs text-white/40 sm:col-span-2">
            Produto sem preço (campo "Preço assinante" em 0) pode ser publicado mesmo sem a Asaas aprovada.
          </p>
        )}
      </form>

      <div className="space-y-2">
        {promotions.map((p) => (
          <div key={p.id} className="card flex items-center justify-between gap-3">
            <div className="flex items-center gap-3 min-w-0">
              {p.image_url && <img src={p.image_url} alt="" className="w-12 h-12 rounded-lg object-cover shrink-0" />}
              <div className="min-w-0">
                <p className="font-medium text-sm truncate">{p.title}</p>
                <p className="text-xs text-white/40">Válida até {formatDate(p.valid_until)}</p>
                {editingQtyId === p.id ? (
                  <div className="flex items-center gap-1.5 mt-1">
                    <input className="input !py-1 !px-2 !text-xs !w-20" type="number" min="0" value={editQty} onChange={(e) => setEditQty(e.target.value)} autoFocus />
                    <button onClick={() => saveQty(p.id)} className="btn-gold !py-1 !px-2 text-xs">Salvar</button>
                    <button onClick={() => setEditingQtyId(null)} className="btn-ghost !py-1 !px-2 text-xs">Cancelar</button>
                  </div>
                ) : (
                  <button onClick={() => { setEditingQtyId(p.id); setEditQty(String(p.quantity)) }} className="text-xs text-white/40 mt-0.5">
                    Estoque: <span className={`font-semibold ${!p.quantity ? 'text-red-400' : p.quantity <= 5 ? 'text-gold-300' : 'text-emerald-400'}`}>{p.quantity}</span>
                  </button>
                )}
              </div>
            </div>
            <div className="flex items-center gap-2 shrink-0">
              {!!p.discount_pct && <span className="pill bg-gold-400/15 text-gold-300">Cupom {p.discount_pct}%</span>}
              <StatusBadge status={p.status} />
              <button
                onClick={() => remove(p.id)}
                disabled={deleting === p.id}
                className="w-8 h-8 rounded-lg flex items-center justify-center text-white/40 hover:text-red-400 hover:bg-red-500/10 transition"
                aria-label="Excluir produto"
              >
                <Trash2 size={15} />
              </button>
            </div>
          </div>
        ))}
        {!promotions.length && <EmptyState dark icon={Percent} title="Nenhum produto cadastrado" description="Publique o primeiro produto no formulário acima." />}
      </div>
    </div>
  )
}
