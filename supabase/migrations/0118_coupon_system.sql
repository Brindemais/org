-- Pedido do dono: o "Brinde" passa a ser um cupom de 50% a 100% de
-- desconto, resgatado direto na vitrine "Produtos e descontos"
-- (promotions) — o próprio comerciante decide quais produtos oferece
-- como cupom, configurando preço normal + percentual de desconto
-- (entre 50% e 100%) no cadastro do produto. Quando o desconto não é
-- 100%, a pessoa paga a diferença (Pix, cartão ou saldo), igual uma
-- compra normal.
--
-- Regra: até 10 cupons por mês, nunca 2 no mesmo parceiro no mesmo mês,
-- sem acumular pro mês seguinte. A regra de qualificação continua a
-- mesma de sempre: o primeiro cupom da vida é livre pra todo mundo —
-- do segundo em diante (daí pra frente, não só naquele mês) precisa
-- estar qualificado no mínimo VIP. Vale igual pra assinante e pra
-- comerciante (cada um com sua própria cota de 10/mês), já que a
-- contagem de qualificação é a mesma, independente do papel.

alter table product_orders add column if not exists is_coupon boolean not null default false;
alter table product_orders add column if not exists coupon_discount_pct numeric;

create or replace function public.coupon_status(p_user_id uuid default auth.uid())
returns table(used_this_month int, remaining int, is_first_free boolean, tier text)
language plpgsql
stable
security definer
set search_path to 'public'
as $f$
declare
  v_used int;
  v_ever boolean;
  v_counts record;
begin
  if p_user_id <> auth.uid() and not is_admin() then
    raise exception 'NOT_AUTHORIZED';
  end if;

  select count(*)::int into v_used from product_orders
  where subscriber_id = p_user_id and is_coupon = true
    and status <> 'cancelled'
    and extract(year from created_at) = extract(year from now())
    and extract(month from created_at) = extract(month from now());

  select exists(select 1 from product_orders where subscriber_id = p_user_id and is_coupon = true and status <> 'cancelled') into v_ever;

  select * into v_counts from _subscriber_referral_active_counts(p_user_id);

  return query select v_used, greatest(0, 10 - v_used), not v_ever, _qualification_tier(v_counts.direct_active, v_counts.l1_l2_active);
end;
$f$;

revoke all on function public.coupon_status(uuid) from public, anon;
grant execute on function public.coupon_status(uuid) to authenticated;

-- Precisa dropar a versão de 2 parâmetros antes de criar a de 3 — senão
-- as duas convivem como sobrecargas e uma chamada só com p_items/
-- p_payment_method fica ambígua entre elas (a de 3 parâmetros tem
-- default pro terceiro, então também bateria com 2 argumentos).
drop function if exists create_product_order_cart(jsonb, text);

create or replace function create_product_order_cart(p_items jsonb, p_payment_method text, p_use_coupon boolean default false)
returns payments
language plpgsql
security definer
set search_path to 'public'
as $f$
declare
  v_item record;
  v_promo promotions;
  v_order product_orders;
  v_payment payments;
  v_commission_pct numeric;
  v_has_wallet boolean;
  v_partner_id uuid;
  v_available numeric;
  v_item_total numeric;
  v_grand_total numeric := 0;
  v_order_ids uuid[] := '{}';
  v_item_count int := 0;
  v_caller_role text;
  v_caller_active boolean;
  v_coupon_pct numeric;
  v_coupon_used_this_month int;
  v_coupon_used_this_partner int;
  v_coupon_ever boolean;
  v_counts record;
begin
  select role, active into v_caller_role, v_caller_active from profiles where id = auth.uid();

  if v_caller_role = 'subscriber' then
    if not is_active_subscriber() then
      raise exception 'ACCOUNT_SUSPENDED';
    end if;
  elsif v_caller_role = 'partner' then
    if not coalesce(v_caller_active, false) then
      raise exception 'ACCOUNT_SUSPENDED';
    end if;
  else
    raise exception 'NOT_AUTHORIZED';
  end if;

  if p_payment_method not in ('pix', 'credit_card', 'wallet') then
    raise exception 'INVALID_PAYMENT_METHOD';
  end if;
  if p_items is null or jsonb_array_length(p_items) = 0 then
    raise exception 'EMPTY_CART';
  end if;

  if p_use_coupon and jsonb_array_length(p_items) <> 1 then
    raise exception 'COUPON_SINGLE_ITEM_ONLY';
  end if;

  -- 1ª passada: valida preço/status e descobre o parceiro único do carrinho
  for v_item in select * from jsonb_to_recordset(p_items) as x(promotion_id uuid, quantity int)
  loop
    v_item_count := v_item_count + 1;
    if v_item.promotion_id is null or v_item.quantity is null or v_item.quantity <= 0 then
      raise exception 'INVALID_ITEM';
    end if;
    if p_use_coupon and v_item.quantity <> 1 then
      raise exception 'COUPON_SINGLE_ITEM_ONLY';
    end if;

    select * into v_promo from promotions where id = v_item.promotion_id and status = 'approved';
    if v_promo.id is null then
      raise exception 'PRODUCT_NOT_FOUND';
    end if;

    if p_use_coupon then
      if v_promo.normal_price is null or v_promo.normal_price <= 0
         or v_promo.discount_pct is null or v_promo.discount_pct < 50 or v_promo.discount_pct > 100 then
        raise exception 'COUPON_NOT_ELIGIBLE';
      end if;
    else
      if v_promo.subscriber_price is null or v_promo.subscriber_price <= 0 then
        raise exception 'PRODUCT_HAS_NO_PRICE';
      end if;
    end if;

    if v_partner_id is null then
      v_partner_id := v_promo.partner_id;
    elsif v_partner_id <> v_promo.partner_id then
      raise exception 'PARTNER_MISMATCH';
    end if;

    if p_use_coupon then
      v_coupon_pct := v_promo.discount_pct;
      v_grand_total := v_grand_total + round(v_promo.normal_price * (100 - v_promo.discount_pct) / 100.0, 2);
    else
      v_grand_total := v_grand_total + round(v_promo.subscriber_price * v_item.quantity, 2);
    end if;
  end loop;

  if v_item_count = 0 then
    raise exception 'EMPTY_CART';
  end if;

  if v_caller_role = 'partner' and is_partner_staff(v_partner_id) then
    raise exception 'CANNOT_BUY_OWN_PARTNER';
  end if;

  if p_use_coupon then
    -- Primeiro cupom da vida é livre; do segundo em diante (pra sempre,
    -- não só naquele mês) precisa estar qualificado no mínimo VIP.
    select exists(select 1 from product_orders where subscriber_id = auth.uid() and is_coupon = true and status <> 'cancelled') into v_coupon_ever;
    if v_coupon_ever then
      select * into v_counts from _subscriber_referral_active_counts(auth.uid());
      if _qualification_tier(v_counts.direct_active, v_counts.l1_l2_active) = 'none' then
        raise exception 'NOT_QUALIFIED_VIP';
      end if;
    end if;

    select count(*)::int into v_coupon_used_this_month from product_orders
    where subscriber_id = auth.uid() and is_coupon = true and status <> 'cancelled'
      and extract(year from created_at) = extract(year from now())
      and extract(month from created_at) = extract(month from now());
    if v_coupon_used_this_month >= 10 then
      raise exception 'COUPON_MONTHLY_LIMIT';
    end if;

    select count(*)::int into v_coupon_used_this_partner from product_orders
    where subscriber_id = auth.uid() and is_coupon = true and status <> 'cancelled' and partner_id = v_partner_id
      and extract(year from created_at) = extract(year from now())
      and extract(month from created_at) = extract(month from now());
    if v_coupon_used_this_partner > 0 then
      raise exception 'COUPON_PARTNER_ALREADY_USED';
    end if;
  end if;

  select commission_pct, (asaas_wallet_id is not null) into v_commission_pct, v_has_wallet
  from partners where id = v_partner_id;

  if p_payment_method = 'wallet' and v_grand_total > 0 then
    select available_balance(auth.uid()) into v_available;
    if coalesce(v_available, 0) < v_grand_total then
      raise exception 'INSUFFICIENT_BALANCE';
    end if;
  end if;

  -- 2ª passada: trava estoque de verdade e cria um pedido por item
  for v_item in select * from jsonb_to_recordset(p_items) as x(promotion_id uuid, quantity int)
  loop
    select * into v_promo from promotions where id = v_item.promotion_id and status = 'approved' for update;

    update promotions set quantity = quantity - v_item.quantity where id = v_item.promotion_id and quantity >= v_item.quantity;
    if not found then
      raise exception 'OUT_OF_STOCK';
    end if;

    if p_use_coupon then
      v_item_total := round(v_promo.normal_price * (100 - v_promo.discount_pct) / 100.0, 2);
    else
      v_item_total := round(v_promo.subscriber_price * v_item.quantity, 2);
    end if;

    insert into product_orders (
      subscriber_id, partner_id, promotion_id, quantity, unit_price, total_amount,
      commission_pct, commission_amount, net_amount, status, code, deadline, split_applied,
      is_coupon, coupon_discount_pct
    ) values (
      auth.uid(), v_partner_id, v_promo.id, v_item.quantity, v_item_total, v_item_total,
      v_commission_pct, round(v_item_total * v_commission_pct / 100.0, 2),
      v_item_total - round(v_item_total * v_commission_pct / 100.0, 2),
      case when v_item_total <= 0 or p_payment_method = 'wallet' then 'ready'::product_order_status else 'pending_payment'::product_order_status end,
      generate_product_order_code(), now() + interval '7 days',
      v_item_total > 0 and (p_payment_method <> 'wallet') and coalesce(v_has_wallet, false),
      p_use_coupon, v_coupon_pct
    ) returning * into v_order;

    v_order_ids := array_append(v_order_ids, v_order.id);
  end loop;

  insert into payments (subscriber_id, partner_id, amount, type, payment_method, status, confirmed_at, confirmed_by)
  values (
    auth.uid(), v_partner_id, v_grand_total, 'product_purchase', p_payment_method,
    (case when v_grand_total <= 0 or p_payment_method = 'wallet' then 'confirmed' else 'pending' end)::payment_status,
    case when v_grand_total <= 0 or p_payment_method = 'wallet' then now() else null end,
    case when v_grand_total <= 0 or p_payment_method = 'wallet' then auth.uid() else null end
  ) returning * into v_payment;

  update product_orders set payment_id = v_payment.id where id = any(v_order_ids);

  if v_grand_total > 0 and p_payment_method = 'wallet' then
    for v_order in select * from product_orders where id = any(v_order_ids)
    loop
      insert into wallet_transactions (user_id, type, direction, amount, balance_after, reference_type, reference_id, description)
      values (auth.uid(), 'purchase', 'out', v_order.total_amount, current_wallet_balance(auth.uid()) - v_order.total_amount, 'product_order', v_order.id,
        'Compra de produto com saldo - ' || (select title from promotions where id = v_order.promotion_id));
    end loop;
  end if;

  if v_grand_total <= 0 or p_payment_method = 'wallet' then
    insert into notifications (user_id, type, title, message)
    values (auth.uid(), 'order', 'Compra confirmada', case when v_grand_total <= 0 then 'Cupom resgatado! Apresente o código ao parceiro para retirar.' else 'Pagamento feito com seu saldo. Apresente os códigos ao parceiro para retirar.' end);
  end if;

  return v_payment;
end;
$f$;

revoke all on function create_product_order_cart(jsonb, text, boolean) from public;
revoke all on function create_product_order_cart(jsonb, text, boolean) from anon;
grant execute on function create_product_order_cart(jsonb, text, boolean) to authenticated;
