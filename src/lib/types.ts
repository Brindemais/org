export type UserRole = 'subscriber' | 'partner' | 'admin' | 'operator'
export type SubscriptionStatus = 'pending' | 'active' | 'overdue' | 'suspended' | 'cancelled'
export type SubscriptionPlan = 'monthly' | 'annual'
export type PaymentStatus = 'pending' | 'confirmed' | 'failed' | 'duplicate' | 'cancelled' | 'refunded'
export type PartnerStatus = 'interested' | 'pending_docs' | 'analyzing' | 'approved' | 'active' | 'suspended' | 'rejected' | 'closed'
export type PickupStatus = 'reserved' | 'ready' | 'withdrawn' | 'cancelled' | 'expired'
export type WithdrawalStatus = 'requested' | 'analyzing' | 'approved' | 'rejected' | 'paid'
export type PromotionStatus = 'draft' | 'pending_approval' | 'approved' | 'rejected' | 'suspended' | 'expired'
export type OrderStatus = 'pending_payment' | 'paid' | 'ready' | 'completed' | 'cancelled'
export type TicketStatus = 'open' | 'in_progress' | 'resolved' | 'closed'

export interface Profile {
  id: string
  role: UserRole
  full_name: string
  cpf: string | null
  birth_date: string | null
  phone: string | null
  email: string | null
  cep: string | null
  address: string | null
  neighborhood: string | null
  city: string | null
  state: string | null
  pix_key: string | null
  avatar_url: string | null
  referral_code: string
  referred_by: string | null
  active: boolean
  created_at: string
}

export interface Partner {
  id: string
  company_name: string
  trade_name: string
  cnpj_cpf: string | null
  responsible_name: string | null
  phone: string | null
  whatsapp: string | null
  email: string | null
  cep: string | null
  address: string | null
  neighborhood: string | null
  city: string | null
  state: string | null
  category: string
  opening_hours: string | null
  logo_url: string | null
  images: string[]
  status: PartnerStatus
  rating: number
  lat: number | null
  lng: number | null
  created_at: string
  approved_at: string | null
  invited_at: string | null
  requires_fee: boolean
  is_advertiser: boolean
  advertiser_expires_at: string | null
  address_number: string | null
  income_value: number | null
  company_type: string | null
  birth_date: string | null
  asaas_account_id: string | null
  asaas_wallet_id: string | null
  asaas_subaccount_status: string
  asaas_subaccount_error: string | null
  asaas_verified_at: string | null
  commission_pct: number
}

export interface Subscription {
  id: string
  subscriber_id: string
  status: SubscriptionStatus
  plan: SubscriptionPlan
  amount: number
  activated_at: string | null
  expires_at: string | null
  cancelled_at: string | null
  created_at: string
}

export interface Payment {
  id: string
  subscriber_id: string
  subscription_id: string | null
  order_id: string | null
  amount: number
  type: 'subscription' | 'store' | 'product_purchase' | 'partner_fee'
  plan: SubscriptionPlan | null
  status: PaymentStatus
  pix_code: string | null
  external_reference: string
  confirmed_at: string | null
  confirmed_by: string | null
  created_at: string
}

export interface ProductRow {
  id: string
  partner_id: string | null
  name: string
  description: string | null
  image_url: string | null
  category: string
  normal_price: number
  subscriber_price: number
  is_gift: boolean
  store_visible: boolean
  active: boolean
  approved: boolean
  created_at: string
  discount_pct: number
  subscriber_discount_pct: number
  catalog_id: string | null
}

export interface StockPartnerRow {
  id: string
  partner_id: string
  product_id: string
  quantity: number
}

export interface Pickup {
  id: string
  subscriber_id: string
  subscription_id: string
  partner_id: string
  product_id: string | null
  status: PickupStatus
  code: string
  cycle_month: number
  cycle_year: number
  authorized_person_id: string | null
  actually_withdrawn_by: string | null
  confirmed_by: string | null
  confirmed_at: string | null
  cancelled_reason: string | null
  deadline: string
  created_at: string
}

export interface WalletTransaction {
  id: string
  user_id: string
  type: string
  direction: 'in' | 'out'
  amount: number
  balance_after: number
  status: string
  reference_type: string | null
  reference_id: string | null
  description: string
  created_at: string
}

export interface Withdrawal {
  id: string
  user_id: string
  amount: number
  fee_amount: number
  net_amount: number
  pix_key: string
  status: WithdrawalStatus
  requested_at: string
  processed_at: string | null
  notes: string | null
}

export interface Promotion {
  id: string
  partner_id: string
  title: string
  description: string | null
  image_url: string | null
  normal_price: number | null
  subscriber_price: number | null
  discount_pct: number | null
  valid_from: string
  valid_until: string
  status: PromotionStatus
  created_at: string
  quantity: number
}

export interface NotificationRow {
  id: string
  user_id: string
  type: string
  title: string
  message: string
  read: boolean
  created_at: string
}

export interface AuthorizedPerson {
  id: string
  subscriber_id: string
  full_name: string
  cpf: string
  phone: string | null
  relationship: string | null
  active: boolean
}

export const PARTNER_CATEGORIES = [
  { value: 'bar', label: 'Bares' },
  { value: 'restaurante', label: 'Restaurantes' },
  { value: 'deposito', label: 'Depósitos de bebidas' },
  { value: 'supermercado', label: 'Balada' },
  { value: 'conveniencia', label: 'Lojas de conveniência' },
  { value: 'adega', label: 'Adegas' },
  { value: 'distribuidora', label: 'Shopping' },
  { value: 'outros', label: 'Outros parceiros' },
]
