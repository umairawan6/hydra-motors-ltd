-- Fictitious local/staging fixtures. Never copy production customer data here.
insert into public.billing_settings (
  id, company_name, address, registration_number, email, phone, payment_details, terms, sale_terms, approved
) values (
  1,
  'Hydra Motors Ltd (local seed)',
  '1 Example Street, Testford, TE1 1ST',
  '00000000',
  'accounts@example.test',
  '01000 000000',
  'Bank transfer to the fictitious local account shown on invoices.',
  'Deposit credited towards purchase price. Balance payable as agreed.',
  'TERMS & CONDITIONS OF SALE' || chr(10) || 'These seeded terms are fictitious and for local development only.',
  true
)
on conflict (id) do update set
  company_name = excluded.company_name,
  address = excluded.address,
  registration_number = excluded.registration_number,
  email = excluded.email,
  phone = excluded.phone,
  payment_details = excluded.payment_details,
  terms = excluded.terms,
  sale_terms = excluded.sale_terms,
  approved = excluded.approved;

insert into public.customers (id, full_name, email, phone, address, archived)
values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1', 'Alex Example', 'alex.example@example.test', '01000 000001', '2 Example Street, Testford, TE1 1ST', false),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2', 'Blair Sample', 'blair.sample@example.test', '01000 000002', '3 Example Street, Testford, TE1 1ST', false)
on conflict (id) do nothing;

insert into public.vehicles (id, registration, vin, make, model, model_year, mileage, status, asking_price, gearbox, fuel_type)
values
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', 'TE57 AAA', 'SEEDVIN0000000001', 'Ford', 'Focus', 2018, 42000, 'available', 7995.00, 'manual', 'petrol'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2', null, null, 'Toyota', 'Prius', 2016, null, 'draft', 4750.00, 'automatic', 'hybrid')
on conflict (id) do nothing;

insert into public.vehicle_costs (vehicle_id, purchase_cost, preparation_cost, other_cost)
values
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', 5200.00, 350.00, 0)
on conflict (vehicle_id) do nothing;
