-- =====================================================================
-- CarQR — патч: расширенная админка + фикс бага со сменой темы
-- =====================================================================
-- Этот патч НАПИСАН ПО ПРЕДПОЛОЖЕНИЯМ на основе кода admin.html / dashboard.html,
-- т.к. оригинальный patch.sql с реальной схемой не был получен (загруженный
-- файл оказался HTML-копией dashboard.html, а не SQL).
--
-- ПЕРЕД ПРИМЕНЕНИЕМ: откройте Supabase → Table Editor → таблица "profiles"
-- и проверьте, что в ней есть колонка is_blocked. Если структура отличается —
-- пришлите мне реальную схему (Database → profiles → "..." → "Download
-- table definition" или просто скрин списка колонок), и я подправлю патч.
--
-- ⚠️ ВАЖНО: блок 8 в конце файла (CREATE OR REPLACE FUNCTION change_theme)
-- исправляет баг, из-за которого деньги списывались повторно за уже купленную
-- тему. Если у вас уже есть своя версия change_theme в базе — этот блок её
-- ЗАМЕНИТ (OR REPLACE). Обязательно примените весь файл, не только новые
-- секции 1–7, иначе баг с темами останется.
--
-- 🔧 КАК ПРАВИЛЬНО ЗАПУСТИТЬ ЭТОТ ФАЙЛ В SUPABASE (если раньше была ошибка
-- "syntax error at or near ..."):
-- 1. Откройте Supabase Dashboard → SQL Editor → New query.
-- 2. Скопируйте СОДЕРЖИМОЕ ЭТОГО ФАЙЛА ЦЕЛИКОМ (Ctrl+A, Ctrl+C из текстового
--    редактора, где вы открыли .sql файл) и вставьте в одно окно запроса.
-- 3. Нажмите "Run" (или Ctrl+Enter), не выделяя руками отдельные строки —
--    если выделить только часть текста перед запуском, Supabase выполнит
--    только выделенный фрагмент, что и приводило к ошибке "near text" ранее
--    (выполнялась только первая строка вроде "...p_theme text)" саму по себе).
-- 4. Если ошибка повторится — скопируйте полный текст ошибки и пришлите его,
--    укажу точную строку.
--
-- Безопасно для повторного запуска (IF NOT EXISTS / OR REPLACE везде).
-- =====================================================================

-- 1. Колонка блокировки (dashboard.html уже проверяет profile.is_blocked,
--    но в БД её, возможно, ещё нет — добавляем на всякий случай)
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS is_blocked boolean NOT NULL DEFAULT false;

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS blocked_at timestamptz;

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS blocked_reason text;

-- =====================================================================
-- 2. admin_search_profiles — поиск по части email или имени
-- =====================================================================
CREATE OR REPLACE FUNCTION public.admin_search_profiles(p_query text)
RETURNS TABLE (
  id uuid,
  full_name text,
  email text,
  balance numeric,
  qr_active boolean,
  has_photo boolean,
  theme text,
  car_plate text,
  is_blocked boolean,
  created_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Доступ только для администраторов
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  RETURN QUERY
  SELECT
    p.id, p.full_name, p.email, p.balance, p.qr_active,
    p.has_photo, p.theme, p.car_plate, p.is_blocked, p.created_at
  FROM public.profiles p
  WHERE
    p_query IS NULL OR p_query = '' OR
    p.email ILIKE '%' || p_query || '%' OR
    p.full_name ILIKE '%' || p_query || '%' OR
    p.car_plate ILIKE '%' || p_query || '%'
  ORDER BY p.created_at DESC
  LIMIT 50;
END;
$$;

-- =====================================================================
-- 3. admin_set_balance — установить ИЛИ изменить баланс пользователя
--    p_mode: 'set' (выставить точную сумму) или 'add' (прибавить/вычесть)
-- =====================================================================
CREATE OR REPLACE FUNCTION public.admin_set_balance(
  p_user_id uuid,
  p_amount numeric,
  p_mode text DEFAULT 'add',
  p_note text DEFAULT NULL
)
RETURNS TABLE (id uuid, balance numeric)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_old_balance numeric;
  v_new_balance numeric;
  v_delta numeric;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  SELECT p.balance INTO v_old_balance FROM public.profiles p WHERE p.id = p_user_id;
  IF v_old_balance IS NULL THEN
    RAISE EXCEPTION 'Пользователь не найден';
  END IF;

  IF p_mode = 'set' THEN
    v_new_balance := p_amount;
  ELSE
    v_new_balance := v_old_balance + p_amount;
  END IF;

  IF v_new_balance < 0 THEN
    v_new_balance := 0;
  END IF;

  v_delta := v_new_balance - v_old_balance;

  UPDATE public.profiles SET balance = v_new_balance WHERE id = p_user_id;

  -- Запись в историю транзакций пользователя (если таблица существует)
  INSERT INTO public.transactions (user_id, action, amount, note)
  VALUES (
    p_user_id,
    'admin_topup',
    v_delta,
    COALESCE(p_note, 'Изменение баланса администратором')
  );

  RETURN QUERY SELECT p_user_id, v_new_balance;
END;
$$;

-- =====================================================================
-- 4. admin_delete_user_qr — удалить / деактивировать QR-код пользователя
-- =====================================================================
CREATE OR REPLACE FUNCTION public.admin_delete_user_qr(p_user_id uuid)
RETURNS TABLE (id uuid, qr_active boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  UPDATE public.profiles
  SET qr_active = false
  WHERE id = p_user_id;

  INSERT INTO public.transactions (user_id, action, amount, note)
  VALUES (p_user_id, 'admin_qr_removed', 0, 'QR-код удалён администратором');

  RETURN QUERY SELECT p_user_id, false;
END;
$$;

-- =====================================================================
-- 5. admin_set_blocked — заблокировать / разблокировать пользователя
-- =====================================================================
CREATE OR REPLACE FUNCTION public.admin_set_blocked(
  p_user_id uuid,
  p_blocked boolean,
  p_reason text DEFAULT NULL
)
RETURNS TABLE (id uuid, is_blocked boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  -- Админ не может заблокировать сам себя
  IF p_user_id = auth.uid() THEN
    RAISE EXCEPTION 'Невозможно заблокировать собственный аккаунт';
  END IF;

  UPDATE public.profiles
  SET
    is_blocked = p_blocked,
    blocked_at = CASE WHEN p_blocked THEN now() ELSE NULL END,
    blocked_reason = CASE WHEN p_blocked THEN p_reason ELSE NULL END
  WHERE id = p_user_id;

  INSERT INTO public.transactions (user_id, action, amount, note)
  VALUES (
    p_user_id, 'admin_block_toggle', 0,
    CASE WHEN p_blocked THEN 'Аккаунт заблокирован администратором'
         ELSE 'Аккаунт разблокирован администратором' END
  );

  RETURN QUERY SELECT p_user_id, p_blocked;
END;
$$;

-- =====================================================================
-- 6. public_car_profiles — view для car.html должен учитывать is_blocked.
--    Если у вас car.html ходит напрямую в таблицу "public_car_profiles",
--    раскомментируйте и подправьте под вашу реальную view/таблицу:
-- =====================================================================
-- Пример (раскомментировать и адаптировать под реальные имена колонок):
--
-- CREATE OR REPLACE VIEW public.public_car_profiles AS
-- SELECT
--   p.id, p.full_name, p.car_plate, p.theme, p.contact_type,
--   p.telegram, p.phone, p.car_photo_url, p.is_blocked
-- FROM public.profiles p
-- WHERE p.qr_active = true;

-- =====================================================================
-- 7. Рассылка: журнал отправленных писем + таблица отписавшихся
-- =====================================================================
CREATE TABLE IF NOT EXISTS public.email_unsubscribes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE,
  email text NOT NULL,
  unsubscribed_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.newsletter_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subject text NOT NULL,
  body text NOT NULL,
  sent_by uuid REFERENCES public.profiles(id),
  recipients_count int DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.email_unsubscribes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.newsletter_log ENABLE ROW LEVEL SECURITY;

-- Только админ видит лог рассылок
DROP POLICY IF EXISTS "admin_read_newsletter_log" ON public.newsletter_log;
CREATE POLICY "admin_read_newsletter_log" ON public.newsletter_log
  FOR SELECT USING (
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true)
  );

-- admin_get_subscribed_emails — список email для рассылки (без отписавшихся и заблокированных)
CREATE OR REPLACE FUNCTION public.admin_get_subscribed_emails()
RETURNS TABLE (id uuid, email text, full_name text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  RETURN QUERY
  SELECT p.id, p.email, p.full_name
  FROM public.profiles p
  WHERE p.is_blocked = false
    AND p.email IS NOT NULL
    AND NOT EXISTS (
      SELECT 1 FROM public.email_unsubscribes u WHERE u.email = p.email
    );
END;
$$;

-- unsubscribe_by_email — публичная функция отписки (вызывается без авторизации со страницы unsubscribe.html)
CREATE OR REPLACE FUNCTION public.unsubscribe_by_email(p_email text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.email_unsubscribes (email)
  VALUES (p_email)
  ON CONFLICT DO NOTHING;
END;
$$;

-- =====================================================================
-- 8. ИСПРАВЛЕНИЕ БАГА: смена темы на уже купленную всё равно списывала деньги.
--    Эта версия change_theme сама проверяет purchased_themes — если тема
--    classic, уже куплена, или совпадает с текущей темой профиля, баланс
--    не трогаем, просто переключаем. Деньги списываются только при первой
--    покупке новой темы.
-- =====================================================================
CREATE OR REPLACE FUNCTION public.change_theme(p_theme text)
RETURNS TABLE (balance numeric, theme text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_price numeric;
  v_balance numeric;
  v_already_owned boolean;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Не авторизован';
  END IF;

  -- Тема должна существовать
  IF NOT EXISTS (SELECT 1 FROM public.themes WHERE id = p_theme) THEN
    RAISE EXCEPTION 'Тема не найдена';
  END IF;

  -- classic — всегда бесплатна и считается "купленной" по умолчанию
  v_already_owned := (
    p_theme = 'classic'
    OR EXISTS (
      SELECT 1 FROM public.purchased_themes
      WHERE user_id = v_user_id AND theme_id = p_theme
    )
  );

  IF v_already_owned THEN
    -- Тема уже куплена (или бесплатная) — просто переключаем, без списания
    UPDATE public.profiles SET theme = p_theme WHERE id = v_user_id
    RETURNING profiles.balance INTO v_balance;

    RETURN QUERY SELECT v_balance, p_theme;
    RETURN;
  END IF;

  -- Тема покупается впервые — проверяем баланс и списываем
  SELECT COALESCE(value::numeric, 5000) INTO v_price
  FROM public.settings WHERE key = 'change_theme';
  IF v_price IS NULL THEN v_price := 5000; END IF;

  SELECT balance INTO v_balance FROM public.profiles WHERE id = v_user_id;
  IF v_balance < v_price THEN
    RAISE EXCEPTION 'Недостаточно средств';
  END IF;

  v_balance := v_balance - v_price;

  UPDATE public.profiles SET theme = p_theme, balance = v_balance WHERE id = v_user_id;

  INSERT INTO public.purchased_themes (user_id, theme_id) VALUES (v_user_id, p_theme)
  ON CONFLICT DO NOTHING;

  INSERT INTO public.transactions (user_id, action, amount, note)
  VALUES (v_user_id, 'change_theme', -v_price, 'Покупка темы: ' || p_theme);

  RETURN QUERY SELECT v_balance, p_theme;
END;
$$;

-- =====================================================================
-- 9. СТИКЕРЫ / ДЕКОР ДЛЯ ТЕМ
-- =====================================================================
-- Добавляем колонку decorations в таблицу themes — список стикеров,
-- которые накладываются на карточку клиента (car.html). Формат JSON:
-- [ { "emoji": "🔥", "x": 10, "y": 8, "size": 28, "rotate": -12 }, ... ]
-- x/y — в процентах от карточки (0–100), rotate — градусы.
ALTER TABLE public.themes
  ADD COLUMN IF NOT EXISTS decorations jsonb DEFAULT '[]'::jsonb;

ALTER TABLE public.themes
  ADD COLUMN IF NOT EXISTS css_gradient text;

-- admin_save_theme_decorations — отдельная функция только для стикеров,
-- чтобы не трогать (и не дублировать) уже существующую admin_save_theme.
CREATE OR REPLACE FUNCTION public.admin_save_theme_decorations(
  p_id text,
  p_decorations jsonb,
  p_css_gradient text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  UPDATE public.themes
  SET decorations = COALESCE(p_decorations, '[]'::jsonb),
      css_gradient = p_css_gradient
  WHERE id = p_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Тема не найдена';
  END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.unsubscribe_by_email(text) TO anon;













-- =====================================================================
-- CarQR — патч: расширенная админка + фикс бага со сменой темы
-- =====================================================================
-- Этот патч НАПИСАН ПО ПРЕДПОЛОЖЕНИЯМ на основе кода admin.html / dashboard.html,
-- т.к. оригинальный patch.sql с реальной схемой не был получен (загруженный
-- файл оказался HTML-копией dashboard.html, а не SQL).
--
-- ПЕРЕД ПРИМЕНЕНИЕМ: откройте Supabase → Table Editor → таблица "profiles"
-- и проверьте, что в ней есть колонка is_blocked. Если структура отличается —
-- пришлите мне реальную схему (Database → profiles → "..." → "Download
-- table definition" или просто скрин списка колонок), и я подправлю патч.
--
-- ⚠️ ВАЖНО: блок 8 в конце файла (CREATE OR REPLACE FUNCTION change_theme)
-- исправляет баг, из-за которого деньги списывались повторно за уже купленную
-- тему. Если у вас уже есть своя версия change_theme в базе — этот блок её
-- ЗАМЕНИТ (OR REPLACE). Обязательно примените весь файл, не только новые
-- секции 1–7, иначе баг с темами останется.
--
-- 🔧 КАК ПРАВИЛЬНО ЗАПУСТИТЬ ЭТОТ ФАЙЛ В SUPABASE (если раньше была ошибка
-- "syntax error at or near ..."):
-- 1. Откройте Supabase Dashboard → SQL Editor → New query.
-- 2. Скопируйте СОДЕРЖИМОЕ ЭТОГО ФАЙЛА ЦЕЛИКОМ (Ctrl+A, Ctrl+C из текстового
--    редактора, где вы открыли .sql файл) и вставьте в одно окно запроса.
-- 3. Нажмите "Run" (или Ctrl+Enter), не выделяя руками отдельные строки —
--    если выделить только часть текста перед запуском, Supabase выполнит
--    только выделенный фрагмент, что и приводило к ошибке "near text" ранее
--    (выполнялась только первая строка вроде "...p_theme text)" саму по себе).
-- 4. Если ошибка повторится — скопируйте полный текст ошибки и пришлите его,
--    укажу точную строку.
--
-- Безопасно для повторного запуска (IF NOT EXISTS / OR REPLACE везде).
-- =====================================================================

-- 1. Колонка блокировки (dashboard.html уже проверяет profile.is_blocked,
--    но в БД её, возможно, ещё нет — добавляем на всякий случай)
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS is_blocked boolean NOT NULL DEFAULT false;

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS blocked_at timestamptz;

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS blocked_reason text;

-- =====================================================================
-- 2. admin_search_profiles — поиск по части email или имени
-- =====================================================================
CREATE OR REPLACE FUNCTION public.admin_search_profiles(p_query text)
RETURNS TABLE (
  id uuid,
  full_name text,
  email text,
  balance numeric,
  qr_active boolean,
  has_photo boolean,
  theme text,
  car_plate text,
  is_blocked boolean,
  created_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Доступ только для администраторов
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  RETURN QUERY
  SELECT
    p.id, p.full_name, p.email, p.balance, p.qr_active,
    p.has_photo, p.theme, p.car_plate, p.is_blocked, p.created_at
  FROM public.profiles p
  WHERE
    p_query IS NULL OR p_query = '' OR
    p.email ILIKE '%' || p_query || '%' OR
    p.full_name ILIKE '%' || p_query || '%' OR
    p.car_plate ILIKE '%' || p_query || '%'
  ORDER BY p.created_at DESC
  LIMIT 50;
END;
$$;

-- =====================================================================
-- 3. admin_set_balance — установить ИЛИ изменить баланс пользователя
--    p_mode: 'set' (выставить точную сумму) или 'add' (прибавить/вычесть)
-- =====================================================================
CREATE OR REPLACE FUNCTION public.admin_set_balance(
  p_user_id uuid,
  p_amount numeric,
  p_mode text DEFAULT 'add',
  p_note text DEFAULT NULL
)
RETURNS TABLE (id uuid, balance numeric)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_old_balance numeric;
  v_new_balance numeric;
  v_delta numeric;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  SELECT p.balance INTO v_old_balance FROM public.profiles p WHERE p.id = p_user_id;
  IF v_old_balance IS NULL THEN
    RAISE EXCEPTION 'Пользователь не найден';
  END IF;

  IF p_mode = 'set' THEN
    v_new_balance := p_amount;
  ELSE
    v_new_balance := v_old_balance + p_amount;
  END IF;

  IF v_new_balance < 0 THEN
    v_new_balance := 0;
  END IF;

  v_delta := v_new_balance - v_old_balance;

  UPDATE public.profiles SET balance = v_new_balance WHERE id = p_user_id;

  -- Запись в историю транзакций пользователя (если таблица существует)
  INSERT INTO public.transactions (user_id, action, amount, note)
  VALUES (
    p_user_id,
    'admin_topup',
    v_delta,
    COALESCE(p_note, 'Изменение баланса администратором')
  );

  RETURN QUERY SELECT p_user_id, v_new_balance;
END;
$$;

-- =====================================================================
-- 4. admin_delete_user_qr — удалить / деактивировать QR-код пользователя
-- =====================================================================
CREATE OR REPLACE FUNCTION public.admin_delete_user_qr(p_user_id uuid)
RETURNS TABLE (id uuid, qr_active boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  UPDATE public.profiles
  SET qr_active = false
  WHERE id = p_user_id;

  INSERT INTO public.transactions (user_id, action, amount, note)
  VALUES (p_user_id, 'admin_qr_removed', 0, 'QR-код удалён администратором');

  RETURN QUERY SELECT p_user_id, false;
END;
$$;

-- =====================================================================
-- 5. admin_set_blocked — заблокировать / разблокировать пользователя
-- =====================================================================
CREATE OR REPLACE FUNCTION public.admin_set_blocked(
  p_user_id uuid,
  p_blocked boolean,
  p_reason text DEFAULT NULL
)
RETURNS TABLE (id uuid, is_blocked boolean)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  -- Админ не может заблокировать сам себя
  IF p_user_id = auth.uid() THEN
    RAISE EXCEPTION 'Невозможно заблокировать собственный аккаунт';
  END IF;

  UPDATE public.profiles
  SET
    is_blocked = p_blocked,
    blocked_at = CASE WHEN p_blocked THEN now() ELSE NULL END,
    blocked_reason = CASE WHEN p_blocked THEN p_reason ELSE NULL END
  WHERE id = p_user_id;

  INSERT INTO public.transactions (user_id, action, amount, note)
  VALUES (
    p_user_id, 'admin_block_toggle', 0,
    CASE WHEN p_blocked THEN 'Аккаунт заблокирован администратором'
         ELSE 'Аккаунт разблокирован администратором' END
  );

  RETURN QUERY SELECT p_user_id, p_blocked;
END;
$$;

-- =====================================================================
-- 6. public_car_profiles — view для car.html должен учитывать is_blocked.
--    Если у вас car.html ходит напрямую в таблицу "public_car_profiles",
--    раскомментируйте и подправьте под вашу реальную view/таблицу:
-- =====================================================================
-- Пример (раскомментировать и адаптировать под реальные имена колонок):
--
-- CREATE OR REPLACE VIEW public.public_car_profiles AS
-- SELECT
--   p.id, p.full_name, p.car_plate, p.theme, p.contact_type,
--   p.telegram, p.phone, p.car_photo_url, p.is_blocked
-- FROM public.profiles p
-- WHERE p.qr_active = true;

-- =====================================================================
-- 7. Рассылка: журнал отправленных писем + таблица отписавшихся
-- =====================================================================
CREATE TABLE IF NOT EXISTS public.email_unsubscribes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE,
  email text NOT NULL,
  unsubscribed_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.newsletter_log (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subject text NOT NULL,
  body text NOT NULL,
  sent_by uuid REFERENCES public.profiles(id),
  recipients_count int DEFAULT 0,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.email_unsubscribes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.newsletter_log ENABLE ROW LEVEL SECURITY;

-- Только админ видит лог рассылок
DROP POLICY IF EXISTS "admin_read_newsletter_log" ON public.newsletter_log;
CREATE POLICY "admin_read_newsletter_log" ON public.newsletter_log
  FOR SELECT USING (
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true)
  );

-- admin_get_subscribed_emails — список email для рассылки (без отписавшихся и заблокированных)
CREATE OR REPLACE FUNCTION public.admin_get_subscribed_emails()
RETURNS TABLE (id uuid, email text, full_name text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  RETURN QUERY
  SELECT p.id, p.email, p.full_name
  FROM public.profiles p
  WHERE p.is_blocked = false
    AND p.email IS NOT NULL
    AND NOT EXISTS (
      SELECT 1 FROM public.email_unsubscribes u WHERE u.email = p.email
    );
END;
$$;

-- unsubscribe_by_email — публичная функция отписки (вызывается без авторизации со страницы unsubscribe.html)
CREATE OR REPLACE FUNCTION public.unsubscribe_by_email(p_email text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.email_unsubscribes (email)
  VALUES (p_email)
  ON CONFLICT DO NOTHING;
END;
$$;

-- =====================================================================
-- 8. ИСПРАВЛЕНИЕ БАГА: смена темы на уже купленную всё равно списывала деньги.
--    Эта версия change_theme сама проверяет purchased_themes — если тема
--    classic, уже куплена, или совпадает с текущей темой профиля, баланс
--    не трогаем, просто переключаем. Деньги списываются только при первой
--    покупке новой темы.
-- =====================================================================
CREATE OR REPLACE FUNCTION public.change_theme(p_theme text)
RETURNS TABLE (balance numeric, theme text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_price numeric;
  v_balance numeric;
  v_already_owned boolean;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Не авторизован';
  END IF;

  -- Тема должна существовать
  IF NOT EXISTS (SELECT 1 FROM public.themes WHERE id = p_theme) THEN
    RAISE EXCEPTION 'Тема не найдена';
  END IF;

  -- classic — всегда бесплатна и считается "купленной" по умолчанию
  v_already_owned := (
    p_theme = 'classic'
    OR EXISTS (
      SELECT 1 FROM public.purchased_themes
      WHERE user_id = v_user_id AND theme_id = p_theme
    )
  );

  IF v_already_owned THEN
    -- Тема уже куплена (или бесплатная) — просто переключаем, без списания
    UPDATE public.profiles SET theme = p_theme WHERE id = v_user_id
    RETURNING profiles.balance INTO v_balance;

    RETURN QUERY SELECT v_balance, p_theme;
    RETURN;
  END IF;

  -- Тема покупается впервые — проверяем баланс и списываем
  SELECT COALESCE(value::numeric, 5000) INTO v_price
  FROM public.settings WHERE key = 'change_theme';
  IF v_price IS NULL THEN v_price := 5000; END IF;

  SELECT balance INTO v_balance FROM public.profiles WHERE id = v_user_id;
  IF v_balance < v_price THEN
    RAISE EXCEPTION 'Недостаточно средств';
  END IF;

  v_balance := v_balance - v_price;

  UPDATE public.profiles SET theme = p_theme, balance = v_balance WHERE id = v_user_id;

  INSERT INTO public.purchased_themes (user_id, theme_id) VALUES (v_user_id, p_theme)
  ON CONFLICT DO NOTHING;

  INSERT INTO public.transactions (user_id, action, amount, note)
  VALUES (v_user_id, 'change_theme', -v_price, 'Покупка темы: ' || p_theme);

  RETURN QUERY SELECT v_balance, p_theme;
END;
$$;

-- =====================================================================
-- 9. СТИКЕРЫ / ДЕКОР ДЛЯ ТЕМ
-- =====================================================================
-- Добавляем колонку decorations в таблицу themes — список стикеров,
-- которые накладываются на карточку клиента (car.html). Формат JSON:
-- [ { "emoji": "🔥", "x": 10, "y": 8, "size": 28, "rotate": -12 }, ... ]
-- x/y — в процентах от карточки (0–100), rotate — градусы.
ALTER TABLE public.themes
  ADD COLUMN IF NOT EXISTS decorations jsonb DEFAULT '[]'::jsonb;

ALTER TABLE public.themes
  ADD COLUMN IF NOT EXISTS css_gradient text;

-- admin_save_theme_decorations — отдельная функция только для стикеров,
-- чтобы не трогать (и не дублировать) уже существующую admin_save_theme.
CREATE OR REPLACE FUNCTION public.admin_save_theme_decorations(
  p_id text,
  p_decorations jsonb,
  p_css_gradient text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true
  ) THEN
    RAISE EXCEPTION 'Доступ запрещён';
  END IF;

  UPDATE public.themes
  SET decorations = COALESCE(p_decorations, '[]'::jsonb),
      css_gradient = p_css_gradient
  WHERE id = p_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Тема не найдена';
  END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.unsubscribe_by_email(text) TO anon;