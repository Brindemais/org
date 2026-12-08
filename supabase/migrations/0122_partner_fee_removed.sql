-- Pedido do dono: comerciante não paga mais nada pra ter o painel ativo.
-- Ao concluir o cadastro (e confirmar e-mail), a conta já nasce com o
-- escritório liberado — só fica pendente a verificação da conta Asaas,
-- que já é exigida separadamente pra operar (receber repasse, cadastrar
-- produto com preço). Isso não muda nada pro assinante, que continua
-- pagando normalmente.
--
-- Como não existe mais taxa nenhuma por trás, a comissão de indicação de
-- parceiro ("indicação de parceiro", 19%/19%/1%/1%) deixa de ser paga —
-- não tem receita nenhuma entrando pra sustentar esse bônus.

create or replace function public.complete_partner_signup(
  p_company_name text, p_trade_name text, p_cnpj_cpf text, p_responsible_name text, p_phone text,
  p_whatsapp text, p_email text, p_category text, p_city text, p_neighborhood text, p_address text,
  p_referral_code text, p_my_referral_code text default null, p_address_number text default null,
  p_income_value numeric default null, p_company_type text default null, p_birth_date date default null,
  p_cep text default null
)
returns partners
language plpgsql
security definer
set search_path to 'public'
as $f$
declare
  v_partner partners;
  v_referrer_id uuid;
  v_ref_norm text;
  v_my_norm text;
  v_my_code text;
  v_is_cpf boolean;
begin
  if exists (select 1 from profiles where id = auth.uid()) then
    raise exception 'PROFILE_ALREADY_EXISTS';
  end if;

  if p_cnpj_cpf is not null and length(trim(p_cnpj_cpf)) > 0
    and exists (select 1 from partners where regexp_replace(cnpj_cpf, '\D', '', 'g') = regexp_replace(p_cnpj_cpf, '\D', '', 'g')) then
    raise exception 'CNPJ_ALREADY_REGISTERED';
  end if;

  if exists (select 1 from profiles where phone = regexp_replace(p_phone, '\D', '', 'g')) then
    raise exception 'PHONE_ALREADY_REGISTERED';
  end if;

  if exists (select 1 from partners where phone = regexp_replace(p_phone, '\D', '', 'g')) then
    raise exception 'PHONE_ALREADY_REGISTERED';
  end if;

  if not is_valid_email(p_email) then
    raise exception 'INVALID_EMAIL';
  end if;

  if exists (select 1 from profiles where lower(trim(regexp_replace(full_name, '\s+', ' ', 'g'))) = lower(trim(regexp_replace(p_responsible_name, '\s+', ' ', 'g')))) then
    raise exception 'FULL_NAME_ALREADY_REGISTERED';
  end if;

  if not is_valid_br_phone(p_phone) then
    raise exception 'INVALID_PHONE';
  end if;

  if p_address is null or length(trim(p_address)) = 0 then raise exception 'MISSING_ADDRESS'; end if;
  if p_address_number is null or length(trim(p_address_number)) = 0 then raise exception 'MISSING_ADDRESS_NUMBER'; end if;
  if p_neighborhood is null or length(trim(p_neighborhood)) = 0 then raise exception 'MISSING_NEIGHBORHOOD'; end if;
  if p_cep is null or length(trim(p_cep)) = 0 then raise exception 'MISSING_CEP'; end if;
  if p_income_value is null or p_income_value <= 0 then raise exception 'MISSING_INCOME_VALUE'; end if;

  v_is_cpf := length(regexp_replace(coalesce(p_cnpj_cpf, ''), '\D', '', 'g')) = 11;
  if v_is_cpf then
    if p_birth_date is null then raise exception 'MISSING_BIRTH_DATE'; end if;
  else
    if p_company_type is null or length(trim(p_company_type)) = 0 then raise exception 'MISSING_COMPANY_TYPE'; end if;
  end if;

  v_ref_norm := normalize_referral_code(p_referral_code);
  if v_ref_norm = '' then
    raise exception 'REFERRAL_REQUIRED';
  end if;
  select id into v_referrer_id from profiles where lower(referral_code) = v_ref_norm;
  if v_referrer_id is null then
    raise exception 'REFERRER_NOT_FOUND';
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

  insert into profiles (id, role, full_name, email, phone, referral_code, referred_by)
  values (auth.uid(), 'partner', p_responsible_name, p_email, p_phone, v_my_code, v_referrer_id);

  insert into partners (
    company_name, trade_name, cnpj_cpf, responsible_name, phone, whatsapp, email, category,
    city, neighborhood, address, requires_fee, is_advertiser, advertiser_expires_at,
    address_number, income_value, company_type, birth_date, cep
  )
  values (
    p_company_name, p_trade_name, p_cnpj_cpf, p_responsible_name, p_phone, coalesce(nullif(p_whatsapp, ''), p_phone), p_email, p_category,
    p_city, p_neighborhood, p_address, false, true, null,
    p_address_number, p_income_value,
    case when v_is_cpf then null else p_company_type end,
    case when v_is_cpf then p_birth_date else null end,
    regexp_replace(p_cep, '\D', '', 'g')
  )
  returning * into v_partner;

  insert into partner_staff (partner_id, profile_id) values (v_partner.id, auth.uid());

  insert into referrals (referrer_id, referred_id) values (v_referrer_id, auth.uid());

  insert into signup_coupons (partner_id, code)
  select v_partner.id, generate_signup_coupon_code() from generate_series(1, 100);

  return v_partner;
end;
$f$;

revoke all on function complete_partner_signup(text, text, text, text, text, text, text, text, text, text, text, text, text, text, numeric, text, date, text) from public, anon;
grant execute on function complete_partner_signup(text, text, text, text, text, text, text, text, text, text, text, text, text, text, numeric, text, date, text) to authenticated;

-- award_referral_bonuses(): taxa de anunciante acabou — não paga mais
-- comissão de indicação de parceiro, sem receita nenhuma pra sustentar.
create or replace function public.award_referral_bonuses(p_source_subscriber_id uuid, p_base_amount numeric, p_type text, p_origin_payment_id uuid, p_origin_pickup_id uuid default null)
returns void
language plpgsql
security definer
set search_path to 'public'
as $f$
declare
  v_current uuid;
  v_level int := 1;
  v_pct numeric;
  v_amount numeric;
  v_balance numeric;
  v_ref_type text;
  v_ref_id uuid;
  v_label text;
  v_source_name text;
  v_tx_type wallet_tx_type;
  v_origin_suffix text := '';
  v_payment_method text;
begin
  if p_base_amount <= 0 then
    return;
  end if;

  if p_type = 'partner_fee' then
    return;
  end if;

  select referred_by into v_current from profiles where id = p_source_subscriber_id;
  select full_name into v_source_name from profiles where id = p_source_subscriber_id;

  if p_origin_payment_id is not null then
    select payment_method into v_payment_method from payments where id = p_origin_payment_id;
    v_origin_suffix := case v_payment_method
      when 'wallet' then ' (saldo interno)'
      when 'pix' then ' (Pix)'
      when 'credit_card' then ' (cartão)'
      when 'manual' then ' (ativação manual)'
      else ''
    end;
  end if;

  v_ref_type := case when p_origin_pickup_id is not null then 'pickup' else 'payment' end;
  v_ref_id := coalesce(p_origin_pickup_id, p_origin_payment_id);
  v_label := case p_type when 'subscription' then 'assinatura' else 'consumo' end;
  v_tx_type := case p_type when 'subscription' then 'bonus_subscription'::wallet_tx_type else 'bonus_consumption'::wallet_tx_type end;

  while v_current is not null and v_level <= 4 loop
    if p_type = 'subscription' then
      v_pct := case when v_level <= 2 then 19.0 else 1.0 end;
    else
      v_pct := case when v_level = 1 then 3.0 else 1.0 end;
    end if;

    v_amount := round(p_base_amount * v_pct / 100.0, 2);

    if v_amount > 0 then
      insert into bonuses (beneficiary_id, source_subscriber_id, type, level, percent, amount, origin_payment_id, origin_pickup_id)
      values (v_current, p_source_subscriber_id, p_type, v_level, v_pct, v_amount, p_origin_payment_id, p_origin_pickup_id);

      select current_wallet_balance(v_current) + v_amount into v_balance;

      insert into wallet_transactions (user_id, type, direction, amount, balance_after, reference_type, reference_id, description)
      values (
        v_current, v_tx_type,
        'in', v_amount, v_balance, v_ref_type, v_ref_id,
        'Nível ' || v_level || ' (' || v_pct || '%) · ' || v_label || ' de ' || coalesce(v_source_name, 'alguém da sua rede') || v_origin_suffix
      );

      insert into notifications (user_id, type, title, message)
      values (v_current, 'bonus', 'Nova bonificação recebida', 'Você recebeu R$ ' || v_amount || ' de bonificação (nível ' || v_level || ').');
    end if;

    select referred_by into v_current from profiles where id = v_current;
    v_level := v_level + 1;
  end loop;
end;
$f$;

-- Libera agora quem já estava cadastrado e travado esperando pagar.
-- update direto em migração não passa por nenhuma sessão autenticada
-- (auth.role()/is_admin() vêm nulos), então precisa da válvula de escape
-- que o próprio trigger já previa pra isso.
select set_config('app.bypass_partner_protection', 'on', true);

update partners set requires_fee = false, is_advertiser = true, advertiser_expires_at = null
where requires_fee = true or not is_advertiser or advertiser_expires_at is not null;

insert into signup_coupons (partner_id, code)
select p.id, generate_signup_coupon_code()
from partners p, generate_series(1, 100)
where not exists (select 1 from signup_coupons sc where sc.partner_id = p.id);
