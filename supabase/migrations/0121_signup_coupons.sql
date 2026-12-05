-- Pedido do dono: cupom de assinatura grátis. Cada comerciante recebe
-- 100 cupons únicos (gerados automaticamente quando ele se torna
-- anunciante, seja via pagamento real ou ativação manual gratuita do
-- admin) pra oferecer o 1º mês de assinatura grátis a quem ele mesmo
-- indicar diretamente. O cupom também serve como indicação, se a pessoa
-- ainda não tiver uma — mas é rejeitado se ela já foi indicada por outra
-- pessoa/estabelecimento (sem indicação indireta ou crossline). Não gera
-- bônus de rede (passamos amount = 0 pra award_referral_bonuses nunca
-- rodar) e some sozinho depois de 30 dias pelo cron de expiração que já
-- existe (expire_overdue_subscriptions), igual qualquer assinatura que
-- vence sem renovar.

create table if not exists signup_coupons (
  id uuid primary key default gen_random_uuid(),
  partner_id uuid not null references partners(id) on delete cascade,
  code text not null unique,
  used boolean not null default false,
  used_by uuid references profiles(id),
  used_at timestamptz,
  created_at timestamptz not null default now()
);

alter table signup_coupons enable row level security;

drop policy if exists signup_coupons_select on signup_coupons;
create policy signup_coupons_select on signup_coupons for select
  using (is_partner_staff(partner_id) or is_admin());

revoke all on signup_coupons from public, anon;
grant select on signup_coupons to authenticated;

create or replace function public.generate_signup_coupon_code()
returns text
language plpgsql
set search_path to 'public'
as $f$
declare
  v_code text;
  exists_code boolean;
begin
  v_code := 'BM-' || upper(substr(md5(random()::text || clock_timestamp()::text), 1, 8));
  select exists(select 1 from signup_coupons where code = v_code) into exists_code;
  if exists_code then
    return generate_signup_coupon_code();
  end if;
  return v_code;
end;
$f$;

-- confirm_payment(): quando a taxa de anunciante é confirmada (pagamento
-- real ou ativação manual gratuita do admin, dá no mesmo caminho) e o
-- parceiro ainda não tem nenhum cupom de assinatura, gera os 100 de uma
-- vez. Nunca gera de novo (idempotente mesmo em renovação futura).
create or replace function public.confirm_payment(p_payment_id uuid, p_confirmed_by uuid default null, p_award_bonus boolean default true)
returns payments
language plpgsql
security definer
set search_path to 'public'
as $f$
declare
  v_payment payments;
  v_sub subscriptions;
  v_interval interval;
begin
  if not (is_admin() or auth.role() = 'service_role') then
    raise exception 'NOT_AUTHORIZED';
  end if;

  update payments set status = 'confirmed', confirmed_at = now(), confirmed_by = coalesce(p_confirmed_by, auth.uid())
  where id = p_payment_id and status = 'pending'
  returning * into v_payment;

  if v_payment.id is null then
    select * into v_payment from payments where id = p_payment_id;
    return v_payment;
  end if;

  insert into audit_logs (actor_id, action, entity, entity_id, after)
  values (auth.uid(), 'confirm_payment', 'payments', v_payment.id, jsonb_build_object('amount', v_payment.amount, 'type', v_payment.type, 'award_bonus', p_award_bonus));

  if v_payment.type = 'subscription' then
    v_interval := case coalesce(v_payment.plan, 'monthly') when 'annual' then interval '365 days' else interval '30 days' end;

    if v_payment.subscription_id is not null then
      update subscriptions set status = 'active', activated_at = now(),
        plan = coalesce(v_payment.plan, 'monthly'), amount = v_payment.amount,
        expires_at = greatest(coalesce(expires_at, now()), now()) + v_interval,
        renewal_reminder_sent_at = null
      where id = v_payment.subscription_id
      returning * into v_sub;
    else
      insert into subscriptions (subscriber_id, status, plan, amount, activated_at, expires_at)
      values (v_payment.subscriber_id, 'active', coalesce(v_payment.plan, 'monthly'), v_payment.amount, now(), now() + v_interval)
      returning * into v_sub;
      update payments set subscription_id = v_sub.id where id = v_payment.id;
    end if;

    if p_award_bonus then
      perform award_referral_bonuses(v_payment.subscriber_id, v_payment.amount, 'subscription', v_payment.id);
    end if;

    insert into notifications (user_id, type, title, message)
    values (v_payment.subscriber_id, 'payment', 'Pagamento confirmado', 'Sua assinatura Brinde Mais está ativa! Escolha seu ponto de retirada.');

  elsif v_payment.type = 'store' then
    update store_orders set status = 'paid', payment_id = v_payment.id where id = v_payment.order_id;
    insert into notifications (user_id, type, title, message)
    values (v_payment.subscriber_id, 'order', 'Pedido confirmado', 'Seu pedido na loja Brinde Mais foi confirmado.');

  elsif v_payment.type = 'product_purchase' then
    update product_orders set status = 'ready' where payment_id = v_payment.id;
    insert into notifications (user_id, type, title, message)
    values (v_payment.subscriber_id, 'order', 'Compra confirmada', 'Seu pagamento foi confirmado. Apresente o(s) código(s) ao parceiro para retirar.');

  elsif v_payment.type = 'partner_fee' then
    update partners set is_advertiser = true,
      advertiser_expires_at = greatest(coalesce(advertiser_expires_at, now()), now()) + interval '30 days',
      status = case when status in ('interested', 'pending_docs', 'analyzing') then 'approved'::partner_status else status end,
      approved_at = case when status in ('interested', 'pending_docs', 'analyzing') then now() else approved_at end
    where id = v_payment.partner_id;

    if not exists (select 1 from signup_coupons where partner_id = v_payment.partner_id) then
      insert into signup_coupons (partner_id, code)
      select v_payment.partner_id, generate_signup_coupon_code() from generate_series(1, 100);
    end if;

    if p_award_bonus then
      perform award_referral_bonuses(v_payment.subscriber_id, v_payment.amount, 'partner_fee', v_payment.id);
    end if;

    insert into notifications (user_id, type, title, message)
    values (v_payment.subscriber_id, 'payment', 'Você é Anunciante Brinde Mais!', 'Sua taxa de anunciante foi confirmada. Acesse a área de anunciante no seu painel.');
  end if;

  return v_payment;
end;
$f$;

-- complete_signup(): precisa dropar a assinatura antiga (7 parâmetros)
-- antes de criar a de 8 — mesmo motivo do create_product_order_cart em
-- 0118 (senão as duas convivem como sobrecargas ambíguas).
drop function if exists public.complete_signup(text, text, date, text, text, text, text);

create or replace function public.complete_signup(
  p_full_name text, p_cpf text, p_birth_date date, p_phone text, p_email text,
  p_referral_code text, p_my_referral_code text default null, p_signup_coupon_code text default null
)
returns profiles
language plpgsql
security definer
set search_path to 'public'
as $f$
declare
  v_referrer_id uuid;
  v_profile profiles;
  v_ref_norm text;
  v_my_norm text;
  v_my_code text;
  v_coupon signup_coupons;
  v_coupon_norm text;
  v_coupon_owner_id uuid;
begin
  if exists (select 1 from profiles where cpf = p_cpf) then
    raise exception 'CPF_ALREADY_REGISTERED';
  end if;

  if exists (select 1 from profiles where phone = regexp_replace(p_phone, '\D', '', 'g')) then
    raise exception 'PHONE_ALREADY_REGISTERED';
  end if;

  if not is_valid_email(p_email) then
    raise exception 'INVALID_EMAIL';
  end if;

  if exists (select 1 from profiles where lower(trim(regexp_replace(full_name, '\s+', ' ', 'g'))) = lower(trim(regexp_replace(p_full_name, '\s+', ' ', 'g')))) then
    raise exception 'FULL_NAME_ALREADY_REGISTERED';
  end if;

  if age(p_birth_date) < interval '18 years' then
    raise exception 'MINOR_NOT_ALLOWED';
  end if;

  if not is_valid_br_phone(p_phone) then
    raise exception 'INVALID_PHONE';
  end if;

  -- Resolve o cupom (se veio algum) antes de decidir o indicador.
  v_coupon_norm := upper(trim(coalesce(p_signup_coupon_code, '')));
  if v_coupon_norm <> '' then
    select * into v_coupon from signup_coupons where code = v_coupon_norm for update;
    if v_coupon.id is null then
      raise exception 'COUPON_NOT_FOUND';
    end if;
    if v_coupon.used then
      raise exception 'COUPON_ALREADY_USED';
    end if;
    if not exists (
      select 1 from partners where id = v_coupon.partner_id and is_advertiser = true
        and (advertiser_expires_at is null or advertiser_expires_at > now())
    ) then
      raise exception 'COUPON_PARTNER_INACTIVE';
    end if;
    select profile_id into v_coupon_owner_id from partner_staff where partner_id = v_coupon.partner_id limit 1;
    if v_coupon_owner_id is null then
      raise exception 'COUPON_PARTNER_INACTIVE';
    end if;
  end if;

  v_ref_norm := normalize_referral_code(p_referral_code);
  if v_ref_norm is null then
    if v_coupon.id is null then
      raise exception 'REFERRAL_REQUIRED';
    end if;
    -- Sem indicação digitada, mas com cupom válido: o próprio cupom
    -- define o indicador como o comerciante dono dele.
    v_referrer_id := v_coupon_owner_id;
  else
    select id into v_referrer_id from profiles where lower(referral_code) = v_ref_norm;
    if v_referrer_id is null then
      raise exception 'REFERRER_NOT_FOUND';
    end if;
    -- Indicação e cupom foram informados juntos: só aceita se forem do
    -- mesmo comerciante (sem indicação indireta ou crossline).
    if v_coupon.id is not null and v_referrer_id <> v_coupon_owner_id then
      raise exception 'COUPON_PARTNER_MISMATCH';
    end if;
  end if;

  v_my_norm := normalize_referral_code(p_my_referral_code);
  if v_my_norm = '' then
    v_my_code := generate_referral_code();
  else
    if length(v_my_norm) < 3 then
      raise exception 'REFERRAL_LOGIN_TOO_SHORT';
    end if;
    if exists (select 1 from profiles where lower(referral_code) = v_my_norm) then
      raise exception 'REFERRAL_LOGIN_TAKEN';
    end if;
    v_my_code := v_my_norm;
  end if;

  insert into profiles (id, full_name, cpf, birth_date, phone, email, referral_code, referred_by)
  values (auth.uid(), p_full_name, p_cpf, p_birth_date, p_phone, p_email, v_my_code, v_referrer_id)
  returning * into v_profile;

  insert into referrals (referrer_id, referred_id) values (v_referrer_id, auth.uid());

  if v_coupon.id is not null then
    update signup_coupons set used = true, used_by = auth.uid(), used_at = now() where id = v_coupon.id;

    insert into subscriptions (subscriber_id, status, plan, amount, activated_at, expires_at)
    values (auth.uid(), 'active', 'monthly', 0, now(), now() + interval '30 days');

    insert into notifications (user_id, type, title, message)
    values (auth.uid(), 'payment', 'Primeiro mês grátis ativado!', 'Seu cupom foi aplicado — sua assinatura está ativa por 30 dias, sem custo.');
  end if;

  return v_profile;
end;
$f$;

revoke all on function complete_signup(text, text, date, text, text, text, text, text) from public, anon;
grant execute on function complete_signup(text, text, date, text, text, text, text, text) to authenticated;
