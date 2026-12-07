-- =====================================================================
--  ระบบจองปลา (Reservation) + หลังบ้านแอดมิน
--  รันหลังจาก setup-prices.sql ทั้งไฟล์ใน SQL Editor (หน้า query ปกติ ไม่ใช่ Logs) รันซ้ำได้ไม่พัง
--  หลักการ:
--    fish_taken        = รายการปลาที่ถูกจองแล้ว (มีแค่ รหัสลิงก์+รหัสปลา) ลูกค้าอ่านได้ -> ขึ้น SOLD OUT เรียลไทม์
--    fish_reservations = รายละเอียดการจอง (ใคร จองอะไร เมื่อไร) เฉพาะแอดมินอ่านได้
--    ลูกค้าจองได้ทางฟังก์ชัน reserve_fish เท่านั้น ยกเลิกเองไม่ได้ แอดมินยกเลิกทาง admin_reservation_action
-- =====================================================================

-- 1) แอดมิน ------------------------------------------------------------
create table if not exists public.admins (
  user_id uuid primary key references auth.users(id) on delete cascade
);
alter table public.admins enable row level security;

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.admins where user_id = auth.uid());
$$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated;

-- 2) ตาราง -------------------------------------------------------------
create table if not exists public.fish_taken (
  catalog_key text not null,
  code_key    text not null,
  primary key (catalog_key, code_key)             -- ปลา 1 ตัวถูกจองได้ครั้งเดียว (กันจองชนกัน)
);

create table if not exists public.fish_reservations (
  id          bigint generated always as identity primary key,
  catalog_key text not null,                       -- ลิงก์ เช่น thai-qianhu-wcb
  code_key    text not null,
  fish_code   text,                                -- รหัสตามที่เห็นบนการ์ด
  folder      text,
  file        text,                                -- ชื่อไฟล์รูป/วิดีโอ (ไว้โชว์ภาพย่อในหลังบ้าน)
  base_url    text,
  reserved_by text not null,                       -- ชื่อที่ลูกค้าพิมพ์
  device_id   text,
  ip          text,
  status      text not null default 'reserved' check (status in ('reserved','sold','cancelled')),
  admin_note  text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  updated_by  uuid references auth.users(id) on delete set null
);
create index if not exists fish_res_cat_idx on public.fish_reservations (catalog_key, status, created_at desc);
create index if not exists fish_res_dev_idx on public.fish_reservations (device_id, created_at);
create index if not exists fish_res_ip_idx  on public.fish_reservations (ip, created_at);

-- 3) RLS ---------------------------------------------------------------
alter table public.fish_taken        enable row level security;
alter table public.fish_reservations enable row level security;

revoke all on public.fish_taken, public.fish_reservations from anon, authenticated;
grant select on public.fish_taken to anon, authenticated;
grant select on public.fish_reservations to authenticated;

drop policy if exists "taken public read" on public.fish_taken;
create policy "taken public read" on public.fish_taken
  for select to anon, authenticated using (true);

drop policy if exists "reservations admin read" on public.fish_reservations;
create policy "reservations admin read" on public.fish_reservations
  for select to authenticated using (public.is_admin());
-- ไม่มี policy เขียนข้อมูล: ลูกค้า/แอดมินเขียนได้ผ่านฟังก์ชันด้านล่างเท่านั้น

-- 4) ฟังก์ชันที่ลูกค้าเรียก: จองปลา --------------------------------------------
-- p_items = [{"code":"N 70","folder":"ชื่อโฟลเดอร์","file":"N 70.mp4"}, ...]
-- คืนค่า {"reserved":[...], "conflicts":[...]}  (conflicts = มีคนจองไปก่อนแล้ว)
create or replace function public.reserve_fish(
  p_catalog text, p_name text, p_device text, p_base text, p_items jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  c_max_dev constant integer := 60;     -- จองได้สูงสุดต่ออุปกรณ์ ต่อ 24 ชม.  (ปรับได้)
  c_max_ip  constant integer := 200;    -- จองได้สูงสุดต่อ IP ต่อ 24 ชม.      (ปรับได้)
  v_hdr  text := nullif(current_setting('request.headers', true), '');
  v_ip   text;
  v_cat  text := lower(btrim(coalesce(p_catalog, '')));
  v_name text := left(btrim(coalesce(p_name, '')), 60);
  v_dev  text := left(btrim(coalesce(p_device, '')), 80);
  v_base text := case when p_base like 'https://tqh-fish-catalog.github.io/%' then left(p_base, 300) else null end;
  v_n    integer;
  v_cd   integer;
  v_ci   integer;
  it     jsonb;
  v_code text;
  v_key  text;
  v_ok   jsonb := '[]'::jsonb;
  v_conf jsonb := '[]'::jsonb;
begin
  if v_cat = '' or v_name = '' then raise exception 'invalid_request'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0
     or jsonb_array_length(p_items) > 40 then
    raise exception 'invalid_items';
  end if;
  v_n := jsonb_array_length(p_items);

  v_ip := coalesce(nullif(v_hdr::json ->> 'cf-connecting-ip', ''),
                   nullif(split_part(coalesce(v_hdr::json ->> 'x-forwarded-for', ''), ',', 1), ''),
                   'unknown');

  select count(*) into v_cd from public.fish_reservations
   where v_dev <> '' and device_id = v_dev and created_at > now() - interval '24 hours';
  select count(*) into v_ci from public.fish_reservations
   where ip = v_ip and created_at > now() - interval '24 hours';
  if v_cd + v_n > c_max_dev or v_ci + v_n > c_max_ip then
    raise exception 'too_many_reservations';
  end if;

  for it in select value from jsonb_array_elements(p_items) loop
    v_code := left(btrim(coalesce(it ->> 'code', '')), 80);
    v_key  := regexp_replace(lower(v_code), '[\s_-]+', '', 'g');
    continue when v_key = '';

    insert into public.fish_taken (catalog_key, code_key) values (v_cat, v_key)
    on conflict do nothing;

    if found then
      insert into public.fish_reservations
        (catalog_key, code_key, fish_code, folder, file, base_url, reserved_by, device_id, ip)
      values
        (v_cat, v_key, v_code, left(it ->> 'folder', 200), left(it ->> 'file', 200), v_base, v_name, nullif(v_dev, ''), v_ip);
      v_ok := v_ok || to_jsonb(v_code);
    else
      v_conf := v_conf || to_jsonb(v_code);
    end if;
  end loop;

  return jsonb_build_object('reserved', v_ok, 'conflicts', v_conf);
end $$;
revoke all on function public.reserve_fish(text, text, text, text, jsonb) from public;
grant execute on function public.reserve_fish(text, text, text, text, jsonb) to anon, authenticated;

-- 5) ฟังก์ชันแอดมิน: ยืนยันขาย / ยกเลิก (ปล่อยปลาคืน) / จองคืน / จดโน้ต ----------------
create or replace function public.admin_reservation_action(p_id bigint, p_action text, p_note text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare r public.fish_reservations;
begin
  if not public.is_admin() then raise exception 'not_admin'; end if;
  select * into r from public.fish_reservations where id = p_id for update;
  if not found then raise exception 'not_found'; end if;

  if p_action = 'sold' then
    if r.status = 'cancelled' then raise exception 'already_cancelled'; end if;
    update public.fish_reservations set status = 'sold', updated_at = now(), updated_by = auth.uid() where id = p_id;

  elsif p_action = 'cancel' then
    if r.status <> 'cancelled' then
      update public.fish_reservations set status = 'cancelled', updated_at = now(), updated_by = auth.uid() where id = p_id;
      delete from public.fish_taken where catalog_key = r.catalog_key and code_key = r.code_key;   -- ปล่อยปลาคืน
    end if;

  elsif p_action = 'restore' then
    if r.status <> 'cancelled' then raise exception 'not_cancelled'; end if;
    insert into public.fish_taken (catalog_key, code_key) values (r.catalog_key, r.code_key) on conflict do nothing;
    if not found then raise exception 'already_taken'; end if;
    update public.fish_reservations set status = 'reserved', updated_at = now(), updated_by = auth.uid() where id = p_id;

  elsif p_action = 'note' then
    update public.fish_reservations set admin_note = p_note, updated_at = now(), updated_by = auth.uid() where id = p_id;

  else
    raise exception 'bad_action';
  end if;
end $$;
revoke all on function public.admin_reservation_action(bigint, text, text) from public, anon;
grant execute on function public.admin_reservation_action(bigint, text, text) to authenticated;

-- 6) Realtime ------------------------------------------------------------
alter table public.fish_taken        replica identity full;
alter table public.fish_reservations replica identity full;
do $$
begin
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'fish_taken') then
    alter publication supabase_realtime add table public.fish_taken;
  end if;
  if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'fish_reservations') then
    alter publication supabase_realtime add table public.fish_reservations;
  end if;
end $$;

-- 7) ตั้งแอดมิน (ทำครั้งเดียว) ------------------------------------------------
-- Dashboard > Authentication > Users > Add user (อีเมล+รหัสผ่านที่เดายาก ติ๊ก Auto Confirm)
-- แล้วเอาอีเมลมาใส่ด้านล่าง (เอา -- ออกก่อนรัน):
-- insert into public.admins (user_id)
-- select id from auth.users where email in ('you@example.com', 'staff@example.com')
-- on conflict do nothing;

-- 8) เช็กผล -------------------------------------------------------------------
-- select * from public.fish_taken;
-- select id, catalog_key, fish_code, reserved_by, status, created_at from public.fish_reservations order by id desc;
