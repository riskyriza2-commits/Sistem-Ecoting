-- =====================================================================
-- ECO-TING : skema database SQL (PostgreSQL / Supabase)
-- Menggantikan localStorage ("ecoting") pada versi HTML.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------
-- 1. Master jenis sampah  (array JENIS di JS)
-- ---------------------------------------------------------------------
create table jenis_sampah (
  id            smallint primary key,
  nama          text    not null unique,
  harga_default integer not null check (harga_default >= 0),
  ikon          text    not null
);

insert into jenis_sampah (id, nama, harga_default, ikon) values
  (0, 'Botol plastik', 3500, '🧴'),
  (1, 'Botol kaca',    1000, '🍾'),
  (2, 'Kaleng',        5000, '🥫'),
  (3, 'Kertas/kardus', 2000, '📦'),
  (4, 'Plastik lain',  1500, '🛍️');

-- ---------------------------------------------------------------------
-- 2. Pengguna (pengumpul & pengepul)
--    Kata sandi disimpan sebagai hash bcrypt, bukan teks biasa.
-- ---------------------------------------------------------------------
create table users (
  id                   uuid primary key default gen_random_uuid(),
  nama                 text not null,
  usaha                text,                       -- hanya untuk pengepul
  email                text not null unique,
  pass_hash            text not null,
  role                 text not null check (role in ('pengumpul','pengepul')),
  saldo                numeric(14,0) not null default 0 check (saldo >= 0),
  bank                 text not null default '',
  rek                  text not null default '' check (rek = '' or rek ~ '^[0-9]{8,16}$'),
  jarak_km             numeric(4,1),               -- hanya untuk pengepul
  rating_awal          numeric(2,1) not null default 0,
  jumlah_rating_awal   integer      not null default 0,
  dibuat               timestamptz  not null default now(),
  constraint usaha_wajib_pengepul check (role <> 'pengepul' or usaha is not null)
);

create index idx_users_role on users(role);

-- ---------------------------------------------------------------------
-- 3. Harga beli per pengepul per jenis  (u.harga[] di JS)
--    Baris tidak ada / aktif = false  ->  pengepul tidak menerima jenis itu
-- ---------------------------------------------------------------------
create table harga_pengepul (
  pengepul_id uuid     not null references users(id) on delete cascade,
  jenis_id    smallint not null references jenis_sampah(id),
  harga       integer  not null check (harga > 0),
  aktif       boolean  not null default true,
  primary key (pengepul_id, jenis_id)
);

-- ---------------------------------------------------------------------
-- 4. Setoran / order
-- ---------------------------------------------------------------------
create table orders (
  id            bigint generated always as identity primary key,
  pengumpul_id  uuid     not null references users(id),
  pengepul_id   uuid     not null references users(id),
  jenis_id      smallint not null references jenis_sampah(id),
  berat_est     numeric(8,2) not null check (berat_est > 0),
  harga_per_kg  integer  not null check (harga_per_kg > 0),   -- harga dikunci saat diajukan
  estimasi      numeric(14,0) generated always as (berat_est * harga_per_kg) stored,
  metode        text     not null check (metode in ('Antar sendiri','Dijemput')),
  alamat        text     not null default '',
  ongkir        integer  not null default 0 check (ongkir >= 0),
  status        text     not null default 'Menunggu'
                         check (status in ('Menunggu','Selesai','Ditolak')),
  berat_final   numeric(8,2) check (berat_final > 0),
  total         numeric(14,0),
  rating        smallint check (rating between 1 and 5),
  dibuat        timestamptz not null default now(),
  selesai_pada  timestamptz,
  no_struk      text generated always as ('ET-' || lpad(right(id::text, 6), 6, '0')) stored,
  constraint beda_pihak check (pengumpul_id <> pengepul_id),
  constraint jemput_butuh_alamat check (metode <> 'Dijemput' or length(trim(alamat)) > 0),
  constraint selesai_lengkap check (status <> 'Selesai' or (berat_final is not null and total is not null))
);

create index idx_orders_pengumpul on orders(pengumpul_id, dibuat desc);
create index idx_orders_pengepul  on orders(pengepul_id,  dibuat desc);
create index idx_orders_status    on orders(status);

-- ---------------------------------------------------------------------
-- 5. Penarikan saldo  (DB.wd di JS)
-- ---------------------------------------------------------------------
create table penarikan (
  id        bigint generated always as identity primary key,
  user_id   uuid not null references users(id),
  bank      text not null,
  nominal   numeric(14,0) not null check (nominal >= 10000),
  dibuat    timestamptz not null default now()
);

create index idx_penarikan_user on penarikan(user_id, dibuat desc);

-- =====================================================================
-- FUNGSI TRANSAKSI (atomik, menggantikan terima(), tarik(), rate(), kirim())
-- =====================================================================

-- Ajukan setoran satu jenis sampah. Harga diambil dari harga_pengepul.
create or replace function ajukan_setoran(
  p_pengumpul uuid, p_pengepul uuid, p_jenis smallint,
  p_berat numeric, p_metode text, p_alamat text default '',
  p_ongkir integer default 0
) returns bigint
language plpgsql as $$
declare
  v_harga integer;
  v_saldo numeric;
  v_id    bigint;
begin
  select harga into v_harga
  from harga_pengepul
  where pengepul_id = p_pengepul and jenis_id = p_jenis and aktif;
  if v_harga is null then
    raise exception 'Pengepul tidak menerima jenis sampah ini';
  end if;

  if p_metode = 'Dijemput' and p_ongkir > 0 then
    select saldo into v_saldo from users where id = p_pengumpul;
    if v_saldo < p_ongkir then
      raise exception 'Saldo belum cukup untuk ongkir';
    end if;
  end if;

  insert into orders (pengumpul_id, pengepul_id, jenis_id, berat_est,
                      harga_per_kg, metode, alamat, ongkir)
  values (p_pengumpul, p_pengepul, p_jenis, p_berat,
          v_harga, p_metode, coalesce(p_alamat,''), p_ongkir)
  returning id into v_id;
  return v_id;
end $$;

-- Pengepul menerima setoran: isi berat timbang, saldo pengumpul bertambah.
create or replace function terima_setoran(p_order bigint, p_berat_final numeric)
returns void
language plpgsql as $$
declare
  o orders%rowtype;
  v_total numeric;
begin
  if not (p_berat_final > 0) then
    raise exception 'Isi berat hasil timbang';
  end if;

  select * into o from orders where id = p_order for update;
  if not found then raise exception 'Order tidak ditemukan'; end if;
  if o.status <> 'Menunggu' then raise exception 'Order sudah diproses'; end if;

  v_total := round(p_berat_final * o.harga_per_kg);

  update orders
     set berat_final = p_berat_final,
         total = v_total,
         status = 'Selesai',
         selesai_pada = now()
   where id = p_order;

  update users
     set saldo = saldo + (v_total - o.ongkir)
   where id = o.pengumpul_id;
end $$;

create or replace function tolak_setoran(p_order bigint)
returns void
language sql as $$
  update orders set status = 'Ditolak'
  where id = p_order and status = 'Menunggu';
$$;

-- Penarikan saldo (minimal Rp10.000, tidak boleh melebihi saldo)
create or replace function tarik_saldo(p_user uuid, p_nominal numeric)
returns void
language plpgsql as $$
declare
  u users%rowtype;
begin
  select * into u from users where id = p_user for update;
  if not found then raise exception 'Pengguna tidak ditemukan'; end if;
  if u.rek = '' then raise exception 'Nomor rekening belum diisi di akun'; end if;
  if p_nominal < 10000 then raise exception 'Minimal penarikan Rp10.000'; end if;
  if p_nominal > u.saldo then raise exception 'Saldo tidak cukup'; end if;

  update users set saldo = saldo - p_nominal where id = p_user;
  insert into penarikan (user_id, bank, nominal) values (p_user, u.bank, p_nominal);
end $$;

-- Beri bintang (hanya untuk order selesai, sekali saja)
create or replace function beri_rating(p_order bigint, p_bintang smallint)
returns void
language sql as $$
  update orders set rating = p_bintang
  where id = p_order and status = 'Selesai' and rating is null;
$$;

-- =====================================================================
-- VIEW
-- =====================================================================

-- Rating pengepul = rating awal (data lama) digabung rating dari order
create or replace view v_rating_pengepul as
select u.id as pengepul_id,
       u.usaha,
       u.jarak_km,
       (u.jumlah_rating_awal + count(o.rating))                       as jumlah_rating,
       case when (u.jumlah_rating_awal + count(o.rating)) = 0 then 0
            else round((u.rating_awal * u.jumlah_rating_awal + coalesce(sum(o.rating),0))
                       / (u.jumlah_rating_awal + count(o.rating)), 1)
       end                                                            as rating
from users u
left join orders o on o.pengepul_id = u.id and o.rating is not null
where u.role = 'pengepul'
group by u.id;

-- Daftar pengepul + harga aktif (untuk layar "Cari pengepul")
create or replace view v_pengepul_harga as
select r.pengepul_id, r.usaha, r.jarak_km, r.rating, r.jumlah_rating,
       j.id as jenis_id, j.nama as jenis, j.ikon, h.harga
from v_rating_pengepul r
join harga_pengepul h on h.pengepul_id = r.pengepul_id and h.aktif
join jenis_sampah j   on j.id = h.jenis_id;

-- Buku besar digital pengepul (3 akun) dari order yang selesai
create or replace view v_buku_besar as
select o.pengepul_id, 'Persediaan' as akun, '1-101' as kode,
       o.selesai_pada as tanggal, o.no_struk as bukti,
       'Beli ' || j.nama || ' ' || o.berat_final || ' kg dari ' || p.nama as keterangan,
       o.total as debit, 0::numeric as kredit
from orders o
join jenis_sampah j on j.id = o.jenis_id
join users p        on p.id = o.pengumpul_id
where o.status = 'Selesai'
union all
select o.pengepul_id, 'Kas', '1-100',
       o.selesai_pada, o.no_struk, 'Bayar ' || p.nama,
       0, o.total - o.ongkir
from orders o
join users p on p.id = o.pengumpul_id
where o.status = 'Selesai'
union all
select o.pengepul_id, 'Jemput', '4-101',
       o.selesai_pada, o.no_struk, 'Ongkir jemput ' || p.nama,
       0, o.ongkir
from orders o
join users p on p.id = o.pengumpul_id
where o.status = 'Selesai' and o.ongkir > 0;

-- Ringkasan per jenis (layar "Laporan")
create or replace view v_laporan_jenis as
select o.pengumpul_id, o.pengepul_id, j.id as jenis_id, j.nama as jenis,
       sum(o.berat_final) as total_kg,
       sum(o.total)       as total_rp,
       count(*)           as transaksi
from orders o
join jenis_sampah j on j.id = o.jenis_id
where o.status = 'Selesai'
group by o.pengumpul_id, o.pengepul_id, j.id, j.nama;

-- =====================================================================
-- DATA DEMO  (sama dengan seed() di versi HTML; sandi: demo123)
-- =====================================================================
insert into users (id, nama, usaha, email, pass_hash, role, saldo, bank, rek,
                   jarak_km, rating_awal, jumlah_rating_awal)
values
 ('00000000-0000-0000-0000-000000000001','Dina Mahasiswa',null,
  'mahasiswa@demo.id', crypt('demo123', gen_salt('bf')), 'pengumpul',
  25000,'BCA','1234567890', null, 0, 0),
 ('00000000-0000-0000-0000-000000000002','Budi Santoso','Bank Sampah Tembalang',
  'pengepul@demo.id',  crypt('demo123', gen_salt('bf')), 'pengepul',
  0,'BRI','0987654321', 0.8, 4.8, 127),
 ('00000000-0000-0000-0000-000000000003','Slamet Hartono','Pak Slamet Rongsok',
  'slamet@demo.id',    crypt('demo123', gen_salt('bf')), 'pengepul',
  0,'DANA','081234567890', 1.6, 4.5, 64);

-- Harga Bank Sampah Tembalang
insert into harga_pengepul (pengepul_id, jenis_id, harga) values
 ('00000000-0000-0000-0000-000000000002',0,3500),
 ('00000000-0000-0000-0000-000000000002',1,1000),
 ('00000000-0000-0000-0000-000000000002',2,5000),
 ('00000000-0000-0000-0000-000000000002',3,2000),
 ('00000000-0000-0000-0000-000000000002',4,1500);

-- Harga Pak Slamet (botol kaca & plastik lain tidak diterima)
insert into harga_pengepul (pengepul_id, jenis_id, harga) values
 ('00000000-0000-0000-0000-000000000003',0,3200),
 ('00000000-0000-0000-0000-000000000003',2,5500),
 ('00000000-0000-0000-0000-000000000003',3,1800);

-- =====================================================================
-- KEAMANAN (Supabase): aktifkan RLS bila diakses langsung dari browser.
-- Contoh minimal; sesuaikan dengan Supabase Auth bila dipakai.
-- =====================================================================
-- alter table users          enable row level security;
-- alter table orders         enable row level security;
-- alter table penarikan      enable row level security;
-- alter table harga_pengepul enable row level security;
--
-- create policy "order milik sendiri" on orders for select
--   using (auth.uid() in (pengumpul_id, pengepul_id));
-- create policy "penarikan milik sendiri" on penarikan for select
--   using (auth.uid() = user_id);

-- =====================================================================
-- CONTOH PEMAKAIAN
-- =====================================================================
-- select ajukan_setoran('00000000-0000-0000-0000-000000000001',
--                       '00000000-0000-0000-0000-000000000002', 0::smallint,
--                       2.5, 'Dijemput', 'Kos Tembalang', 3000);
-- select terima_setoran(1, 2.4);
-- select tarik_saldo('00000000-0000-0000-0000-000000000001', 20000);
-- select * from v_buku_besar where pengepul_id = '00000000-0000-0000-0000-000000000002';
