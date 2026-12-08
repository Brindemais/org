import { useEffect, useState } from 'react'
import { Megaphone, Check, Gift, Percent } from 'lucide-react'
import { useAuth } from '../../contexts/AuthContext'
import { supabase } from '../../lib/supabase'

export default function PartnerAdvertiser() {
  const { partner } = useAuth()
  const [stats, setStats] = useState({ products: 0, promotions: 0 })

  useEffect(() => {
    if (!partner) return
    supabase.from('products').select('id', { count: 'exact', head: true }).eq('partner_id', partner.id).eq('approved', true)
      .then(({ count }) => setStats((s) => ({ ...s, products: count ?? 0 })))
    supabase.from('promotions').select('id', { count: 'exact', head: true }).eq('partner_id', partner.id).eq('status', 'approved')
      .then(({ count }) => setStats((s) => ({ ...s, promotions: count ?? 0 })))
  }, [partner])

  if (!partner) return null

  return (
    <div className="space-y-6">
      <div>
        <h1 className="font-display text-2xl font-semibold flex items-center gap-2"><Megaphone size={22} className="text-gold-400" /> Anunciante</h1>
        <p className="text-white/50 text-sm">Sem taxa nenhuma — seu painel de anunciante é liberado direto, sem precisar pagar.</p>
      </div>

      {partner.is_advertiser ? (
        <>
          <div className="card !bg-gold-gradient !border-transparent flex items-center gap-3">
            <div className="w-10 h-10 rounded-full bg-ink-950/20 flex items-center justify-center shrink-0"><Check size={20} className="text-ink-950" /></div>
            <div>
              <p className="font-display font-semibold text-ink-950">Você é Anunciante Brinde Mais!</p>
              <p className="text-xs text-ink-950/70">Painel liberado, sem mensalidade.</p>
            </div>
          </div>
          <div className="grid sm:grid-cols-2 gap-4">
            <div className="card flex items-center gap-3">
              <Gift size={20} className="text-gold-400 shrink-0" />
              <div><p className="text-2xl font-bold">{stats.products}</p><p className="text-xs text-white/40">brindes aprovados</p></div>
            </div>
            <div className="card flex items-center gap-3">
              <Percent size={20} className="text-gold-400 shrink-0" />
              <div><p className="text-2xl font-bold">{stats.promotions}</p><p className="text-xs text-white/40">promoções ativas</p></div>
            </div>
          </div>
        </>
      ) : (
        <div className="card">
          <p className="text-sm text-white/60">Sua conta ainda está sendo preparada. Fale com o suporte Brinde Mais se isso persistir.</p>
        </div>
      )}
    </div>
  )
}
