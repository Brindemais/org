-- Pedido do dono: tirar a exigência de VIP (10 indicados) tanto da
-- retirada de brinde antiga (pickups) quanto do cupom novo (promotions) —
-- em ambos passa a valer só "até 1 por mês no mesmo estabelecimento, sem
-- limite total por mês, em estabelecimentos diferentes". E o desconto do
-- cupom passa de 50%-100% para 0%-100%.

-- choose_pickup_partner(): tira o bloqueio de VIP a partir da 2ª retirada;
-- a restrição de "já escolhido neste ciclo" passa a ser por parceiro, não
-- mais global (um assinante pode ter uma retirada ativa em cada
-- estabelecimento diferente no mesmo mês).
create or replace function public.choose_pickup_partner(p_subscription_id uuid, p_partner_id uuid)
returns pickups
language plpgsql
security definer
set search_path to 'public'
as $f$
declare
  v_sub subscriptions;
  v_total_stock int;
  v_pickup pickups;
  v_month int; v_year int;
  v_subscriber_name text;
begin
  if not is_active_subscriber() then
    raise exception 'ACCOUNT_SUSPENDED';
  end if;

  select * into v_sub from subscriptions where id = p_subscription_id and subscriber_id = auth.uid();
  if v_sub.id is null or v_sub.status <> 'active' then
    raise exception 'SUBSCRIPTION_NOT_ACTIVE';
  end if;

  v_month := extract(month from now())::int;
  v_year := extract(year from now())::int;

  if exists (
    select 1 from pickups where subscriber_id = auth.uid() and partner_id = p_partner_id
      and cycle_month = v_month and cycle_year = v_year
      and status in ('reserved','ready','withdrawn')
  ) then
    raise exception 'PICKUP_ALREADY_CHOSEN';
  end if;

  select coalesce(sum(sp.quantity),0) into v_total_stock
  from stock_partner sp
  join products pr on pr.id = sp.product_id
  where sp.partner_id = p_partner_id and pr.is_gift = true and pr.approved = true and pr.active = true;
  if v_total_stock <= 0 then
    raise exception 'PARTNER_OUT_OF_STOCK';
  end if;

  insert into pickups (subscriber_id, subscription_id, partner_id, status, code, cycle_month, cycle_year, deadline)
  values (auth.uid(), p_subscription_id, p_partner_id, 'ready', generate_pickup_code(), v_month, v_year, now() + interval '30 days')
  returning * into v_pickup;

  insert into notifications (user_id, type, title, message)
  values (auth.uid(), 'pickup', 'Ponto de retirada escolhido', 'Retire seu brinde em até 30 dias.');

  select full_name into v_subscriber_name from profiles where id = auth.uid();
  insert into notifications (user_id, type, title, message)
  select ps.profile_id, 'pickup', 'Nova retirada reservada',
    coalesce(v_subscriber_name, 'Um assinante') || ' escolheu seu estabelecimento para retirar o brinde do mês.'
  from partner_staff ps where ps.partner_id = p_partner_id;

  return v_pickup;
end;
$f$;

-- coupon_status(): não existe mais VIP nem cota mensal total — a única
-- regra é "1 por estabelecimento por mês". Passa a devolver só a lista de
-- parceiros já usados neste mês, pro front desabilitar o botão certo.
drop function if exists public.coupon_status(uuid);

create or replace function public.coupon_status(p_user_id uuid default auth.uid())
returns table(partner_id uuid)
language sql
stable
security definer
set search_path to 'public'
as $f$
  select po.partner_id from product_orders po
  where po.subscriber_id = p_user_id and po.is_coupon = true and po.status <> 'cancelled'
    and extract(year from po.created_at) = extract(year from now())
    and extract(month from po.created_at) = extract(month from now())
  group by po.partner_id;
$f$;

revoke all on function public.coupon_status(uuid) from public, anon;
grant execute on function public.coupon_status(uuid) to authenticated;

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
  v_coupon_used_this_partner int;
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
         or v_promo.discount_pct is null or v_promo.discount_pct < 0 or v_promo.discount_pct > 100 then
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
