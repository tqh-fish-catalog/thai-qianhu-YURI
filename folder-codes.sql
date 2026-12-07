-- =====================================================================
--  โค้ดองค์กรประจำโฟลเดอร์ (Org Code) — ใช้ใส่ในรายงาน Excel เท่านั้น ไม่แสดงบนหน้าเว็บลูกค้า
--  รันใน SQL Editor (หน้า query ปกติ ไม่ใช่ Logs) ครั้งเดียว รันซ้ำได้ไม่พัง
--  หลักการ: 1 แถว = 1 ชื่อโฟลเดอร์ -> 1 โค้ด  (ใช้ร่วมกันทุกลิงก์ ถ้าแต่ละลิงก์สะกดชื่อโฟลเดอร์ต่างกัน ก็ใส่ชื่อนั้นเพิ่มเป็นอีกแถว)
--  การจับคู่ไม่สนตัวพิมพ์เล็ก-ใหญ่ ช่องว่าง - _  (แต่สนวงเล็บและ &)
-- =====================================================================

create table if not exists public.folder_codes (
  id          bigint generated always as identity primary key,
  folder_name text not null,                       -- ชื่อโฟลเดอร์ตามที่เห็นใน GitHub (ใส่ตรงๆ ได้เลย)
  org_code    text not null,                       -- โค้ดองค์กร เช่น CC-5334
  folder_key  text generated always as (regexp_replace(lower(folder_name), '[\s_-]+', '', 'g')) stored unique,
  note        text,
  created_at  timestamptz not null default now()
);

alter table public.folder_codes enable row level security;
revoke all on public.folder_codes from anon, authenticated;
grant select, insert, update, delete on public.folder_codes to authenticated;

drop policy if exists "folder_codes admin all" on public.folder_codes;
create policy "folder_codes admin all" on public.folder_codes
  for all to authenticated using (public.is_admin()) with check (public.is_admin());
-- ลูกค้า (ไม่ล็อกอิน) อ่านตารางนี้ไม่ได้เลย; อ่าน/แก้ได้เฉพาะแอดมิน

-- ตัวอย่างการใส่โค้ด (เอา -- ออก แก้ชื่อโฟลเดอร์และโค้ดให้ตรงของจริง แล้ว Run)
-- สะกดต่างกันจนไม่เหมือนกันหลัง "ตัดช่องว่าง - _" ให้ใส่เป็นคนละแถว
-- insert into public.folder_codes (folder_name, org_code) values
--   ('AULONACARA_GRADED (S)', 'CC-5334'),
--   ('BLACK STAR AVARTAR _ MALE (N) & FEMALE (FN)', 'ใส่โค้ด')
-- on conflict (folder_key) do update set org_code = excluded.org_code;

-- เช็กผล
-- select folder_name, org_code from public.folder_codes order by folder_name;
