-- Fictitious local/staging fixtures. Never copy production customer data here.
insert into public.tenants (id, name, slug, status, invoice_prefix, tagline, contact_email, contact_phone)
values
  ('11111111-1111-4111-8111-111111111111', 'Hydra Motors', 'hydra-motors', 'active', 'HM', 'Local seed dealership', 'accounts@hydra.example.test', '01000 000000'),
  ('22222222-2222-4222-8222-222222222222', 'Value Rides', 'value-rides', 'active', 'VR', 'Local seed dealership', 'accounts@valuerides.example.test', '01000 000100')
on conflict (id) do update set
  name = excluded.name,
  slug = excluded.slug,
  status = excluded.status,
  invoice_prefix = excluded.invoice_prefix,
  tagline = excluded.tagline,
  contact_email = excluded.contact_email,
  contact_phone = excluded.contact_phone;

insert into public.invoice_sequences (tenant_id, kind)
values
  ('22222222-2222-4222-8222-222222222222', 'customer'),
  ('22222222-2222-4222-8222-222222222222', 'credit'),
  ('22222222-2222-4222-8222-222222222222', 'finance')
on conflict (tenant_id, kind) do nothing;

insert into public.billing_settings (
  tenant_id, company_name, address, registration_number, email, phone, payment_details, terms, sale_terms, approved
) values
  (
    '11111111-1111-4111-8111-111111111111',
    'Hydra Motors Ltd (local seed)',
    '1 Example Street, Testford, TE1 1ST',
    '00000000',
    'accounts@hydra.example.test',
    '01000 000000',
    'Bank transfer to the fictitious local account shown on invoices.',
    'Deposit credited towards purchase price. Balance payable as agreed.',
    'TERMS & CONDITIONS OF SALE' || chr(10) || 'These seeded Hydra terms are fictitious and for local development only.',
    true
  ),
  (
    '22222222-2222-4222-8222-222222222222',
    'Value Rides Ltd (local seed)',
    '9 Sample Road, Demoford, DE2 2MO',
    '00000001',
    'accounts@valuerides.example.test',
    '01000 000100',
    'Bank transfer to the fictitious Value Rides account shown on invoices.',
    'Deposit credited towards purchase price. Balance payable as agreed.',
    'TERMS & CONDITIONS OF SALE' || chr(10) || 'These seeded Value Rides terms are fictitious and for local development only.',
    true
  )
on conflict (tenant_id) do update set
  company_name = excluded.company_name,
  address = excluded.address,
  registration_number = excluded.registration_number,
  email = excluded.email,
  phone = excluded.phone,
  payment_details = excluded.payment_details,
  terms = excluded.terms,
  sale_terms = excluded.sale_terms,
  approved = excluded.approved;

insert into public.customers (id, tenant_id, full_name, email, phone, address, archived)
values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1', '11111111-1111-4111-8111-111111111111', 'Alex Example', 'alex.example@example.test', '01000 000001', '2 Example Street, Testford, TE1 1ST', false),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2', '11111111-1111-4111-8111-111111111111', 'Blair Sample', 'blair.sample@example.test', '01000 000002', '3 Example Street, Testford, TE1 1ST', false),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3', '22222222-2222-4222-8222-222222222222', 'Casey Rider', 'casey.rider@example.test', '01000 000101', '8 Sample Road, Demoford, DE2 2MO', false)
on conflict (id) do nothing;

insert into public.vehicles (id, tenant_id, registration, vin, make, model, model_year, mileage, status, asking_price, gearbox, fuel_type)
values
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', '11111111-1111-4111-8111-111111111111', 'TE57 AAA', 'SEEDVIN0000000001', 'Ford', 'Focus', 2018, 42000, 'available', 7995.00, 'manual', 'petrol'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2', '11111111-1111-4111-8111-111111111111', null, null, 'Toyota', 'Prius', 2016, null, 'draft', 4750.00, 'automatic', 'hybrid'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb3', '22222222-2222-4222-8222-222222222222', 'TE57 AAA', 'SEEDVIN0000000001', 'Vauxhall', 'Corsa', 2019, 31000, 'available', 6495.00, 'manual', 'petrol')
on conflict (id) do nothing;

insert into public.vehicle_costs (tenant_id, vehicle_id, purchase_cost, preparation_cost, other_cost)
values
  ('11111111-1111-4111-8111-111111111111', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', 5200.00, 350.00, 0),
  ('22222222-2222-4222-8222-222222222222', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb3', 4100.00, 200.00, 0)
on conflict (vehicle_id) do nothing;
