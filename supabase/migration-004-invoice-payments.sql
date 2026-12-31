-- 3 Lotus CRM - migration 004: let Sales record invoice payments.
-- Run once in the Supabase SQL Editor. Plain ASCII on purpose. Does not depend on migration 003.
--
-- Sales cannot read or write Finance. This function lets them do exactly one thing there:
-- record a payment against an existing open invoice. The income entry and the invoice update
-- happen together, or not at all.

create or replace function public.record_invoice_payment(
  invoice_id uuid, amount numeric, paid_on text, method text, reference text default ''
)
returns void
language plpgsql security definer set search_path = public
as $$
declare
  inv public.invoices%rowtype;
  paid numeric;
begin
  if public.role_level() < 4 then
    raise exception 'You are not allowed to record payments';
  end if;
  if amount is null or round(amount, 2) <= 0 then
    raise exception 'Enter an amount above zero';
  end if;
  if coalesce(paid_on, '') !~ '^\d{4}-\d{2}-\d{2}$' then
    raise exception 'Enter a valid payment date';
  end if;
  if coalesce(method, '') not in ('Cash', 'Bank transfer', 'Card', 'Cheque') then
    raise exception 'Unknown payment method';
  end if;

  -- lock the invoice so two payments at once cannot overwrite each other
  select * into inv from public.invoices where id = invoice_id for update;
  if not found then
    raise exception 'Invoice not found';
  end if;
  if coalesce(inv.data ->> 'status', '') in ('paid', 'cancelled') then
    raise exception 'This invoice is already closed';
  end if;

  paid := round(coalesce(nullif(inv.data ->> 'paidAmount', '')::numeric, 0) + round(amount, 2), 2);

  insert into public.finance (data) values (jsonb_build_object(
    'type', 'income',
    'category', 'Invoice payment',
    'description', 'Payment for ' || coalesce(inv.data ->> 'number', ''),
    'amount', round(amount, 2),
    'date', paid_on,
    'method', method,
    'reference', coalesce(nullif(left(reference, 120), ''), inv.data ->> 'number', ''),
    'party', coalesce(inv.data ->> 'clientName', ''),
    'source', 'invoice',
    'sourceId', invoice_id::text,
    'createdAt', now()
  ));

  update public.invoices
     set data = data || jsonb_build_object(
       'paidAmount', paid,
       'status', case when paid >= coalesce(nullif(data ->> 'total', '')::numeric, 0) then 'paid' else 'partial' end,
       'paymentDate', paid_on)
   where id = invoice_id;
end;
$$;

revoke all on function public.record_invoice_payment(uuid, numeric, text, text, text) from public, anon;
grant execute on function public.record_invoice_payment(uuid, numeric, text, text, text) to authenticated;

notify pgrst, 'reload schema';
