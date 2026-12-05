import { useEffect, useMemo, useState } from 'react'
import { Check, Copy, Search, Ticket } from 'lucide-react'
import { useAuth } from '../../contexts/AuthContext'
import { supabase } from '../../lib/supabase'
import { formatDateTime } from '../../lib/format'
import { EmptyState } from '../../components/ui/EmptyState'
import { LoadingState } from '../../components/ui/LoadingState'

interface CouponRow { id: string; code: string; used: boolean; used_at: string | null }

export default function PartnerSignupCoupons() {
  const { partner } = useAuth()
  const [coupons, setCoupons] = useState<CouponRow[]>([])
  const [loading, setLoading] = useState(true)
  const [search, setSearch] = useState('')
  const [filter, setFilter] = useState<'all' | 'available' | 'used'>('available')
  const [copiedId, setCopiedId] = useState<string | null>(null)

  useEffect(() => {
    if (!partner) return
    setLoading(true)
    supabase.from('signup_coupons').select('id, code, used, used_at').eq('partner_id', partner.id).order('code').then(({ data }) => {
      setCoupons((data as CouponRow[]) ?? [])
      setLoading(false)
    })
  }, [partner])

  const filtered = useMemo(() => coupons.filter((c) => {
    if (filter === 'available' && c.used) return false
    if (filter === 'used' && !c.used) return false
    if (search && !c.code.toLowerCase().includes(search.toLowerCase())) return false
    return true
  }), [coupons, filter, search])

  const usedCount = coupons.filter((c) => c.used).length

  function copyCode(c: CouponRow) {
    navigator.clipboard.writeText(c.code)
    setCopiedId(c.id)
    setTimeout(() => setCopiedId(null), 1500)
  }

  if (loading) return <LoadingState dark label="Carregando cupons..." />

  return (
    <div className="space-y-6">
      <div>
        <h1 className="font-display text-2xl font-semibold">Cupons de assinatura</h1>
        <p className="text-white/50 text-sm">
          Você tem {coupons.length} cupons exclusivos — cada um dá o 1º mês de assinatura grátis a quem você mesmo indicar
          diretamente. São únicos e de uso único, não são renovados nem repostos. Envie o código pra pessoa colar no
          cadastro, no campo "Possui um cupom de desconto?".
        </p>
      </div>

      <div className="card !py-3 flex items-center justify-between">
        <p className="text-sm">
          <span className="font-semibold text-gold-400">{coupons.length - usedCount}</span> disponíveis ·{' '}
          <span className="font-semibold text-white/60">{usedCount}</span> já usados de {coupons.length}
        </p>
      </div>

      <div className="flex flex-wrap gap-2">
        <div className="relative flex-1 min-w-[180px]">
          <Search size={14} className="absolute left-3 top-1/2 -translate-y-1/2 text-white/30" />
          <input className="input !pl-9" placeholder="Buscar código..." value={search} onChange={(e) => setSearch(e.target.value)} />
        </div>
        {(['available', 'used', 'all'] as const).map((f) => (
          <button
            key={f}
            onClick={() => setFilter(f)}
            className={`pill ${filter === f ? 'bg-gold-400/15 text-gold-300' : 'bg-ink-900 text-white/50'}`}
          >
            {f === 'available' ? 'Disponíveis' : f === 'used' ? 'Usados' : 'Todos'}
          </button>
        ))}
      </div>

      <div className="grid sm:grid-cols-2 lg:grid-cols-3 gap-3">
        {filtered.map((c) => (
          <div key={c.id} className={`card !p-3 flex items-center justify-between gap-2 ${c.used ? 'opacity-50' : ''}`}>
            <div className="flex items-center gap-2 min-w-0">
              <Ticket size={15} className="text-gold-400 shrink-0" />
              <div className="min-w-0">
                <p className="font-mono text-sm tracking-wide truncate">{c.code}</p>
                <p className="text-[11px] text-white/40">{c.used ? `Usado em ${formatDateTime(c.used_at!)}` : 'Disponível'}</p>
              </div>
            </div>
            {!c.used && (
              <button onClick={() => copyCode(c)} className="shrink-0 w-8 h-8 rounded-lg bg-ink-900 border border-ink-700 flex items-center justify-center hover:bg-ink-800 transition" aria-label="Copiar código">
                {copiedId === c.id ? <Check size={14} className="text-emerald-400" /> : <Copy size={14} className="text-white/50" />}
              </button>
            )}
          </div>
        ))}
        {!filtered.length && (
          <div className="sm:col-span-2 lg:col-span-3">
            <EmptyState dark icon={Ticket} title="Nenhum cupom encontrado" />
          </div>
        )}
      </div>
    </div>
  )
}
