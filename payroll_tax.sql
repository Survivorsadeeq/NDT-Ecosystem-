-- PAYE and pension for NDT ECO payroll. Existing records keep their amounts.
alter table public.eco_payroll
  add column paye numeric not null default 0 check (paye >= 0),
  add column pension_employee numeric not null default 0 check (pension_employee >= 0),
  add column pension_employer numeric not null default 0 check (pension_employer >= 0);

alter table public.eco_payroll
  alter column net set expression as (gross - loan_deduction - paye - pension_employee);

-- Nigeria Tax Act 2025 bands on annual chargeable income (no rent relief: rent is not recorded)
create function eco_private.annual_paye(x numeric) returns numeric
language sql immutable set search_path to '' as $$
  select greatest(x - 800000, 0) * 0.15 + greatest(x - 3000000, 0) * 0.03 + greatest(x - 12000000, 0) * 0.03
       + greatest(x - 25000000, 0) * 0.02 + greatest(x - 50000000, 0) * 0.02
$$;

create function eco_private.tax_payroll() returns trigger
language plpgsql set search_path to '' as $$
declare s public.eco_staff_records; base numeric := 0;
begin
  if tg_op = 'UPDATE' then
    if old.status <> 'Draft' or new.gross is not distinct from old.gross then return new; end if;
  end if;
  select * into s from public.eco_staff_records where member_id = new.member_id;
  if coalesce(s.annual_salary, 0) > 0 then
    base := new.gross * (coalesce(s.basic_salary,0) + coalesce(s.housing_allowance,0) + coalesce(s.transport_allowance,0)) / s.annual_salary;
  end if;
  new.pension_employee := round(base * 0.08, 2);
  new.pension_employer := round(base * 0.10, 2);
  new.paye := case when new.gross <= 70000 then 0
    else round(eco_private.annual_paye((new.gross - new.pension_employee) * 12) / 12, 2) end;
  new.loan_deduction := least(new.loan_deduction, greatest(new.gross - new.paye - new.pension_employee, 0));
  return new;
end $$;

create trigger eco_payroll_tax before insert or update on public.eco_payroll
  for each row execute function eco_private.tax_payroll();

-- lock the new amounts once approved
create function eco_private.guard_payroll_tax() returns trigger
language plpgsql set search_path to '' as $$
begin
  if old.status <> 'Draft' and (new.paye, new.pension_employee, new.pension_employer)
     is distinct from (old.paye, old.pension_employee, old.pension_employer) then
    raise exception 'Approved amounts cannot be changed';
  end if;
  return new;
end $$;

create trigger eco_payroll_tax_guard before update on public.eco_payroll
  for each row execute function eco_private.guard_payroll_tax();
