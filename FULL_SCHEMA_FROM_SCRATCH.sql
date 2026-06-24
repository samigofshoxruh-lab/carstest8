-- ================================================================
-- CarQR — ПОЛНАЯ СХЕМА С НУЛЯ
-- Запустите ВЕСЬ этот файл в Supabase SQL Editor → New query → Run
-- Безопасно для повторного запуска (IF NOT EXISTS / OR REPLACE)
-- ================================================================

-- ================================================================
-- ТАБЛИЦЫ
-- ================================================================

-- Профили пользователей (расширяет auth.users)
CREATE TABLE IF NOT EXISTS public.profiles (
  id              UUID REFERENCES auth.users(id) ON DELETE CASCADE PRIMARY KEY,
  email           TEXT,
  full_name       TEXT,
  car_plate       TEXT,
  car_photo_url   TEXT,
  telegram        TEXT,
  phone           TEXT,
  contact_type    TEXT DEFAULT 'telegram',   -- 'telegram' | 'phone' | 'both'
  theme           TEXT DEFAULT 'classic',
  balance         INTEGER DEFAULT 0,
  is_admin        BOOLEAN DEFAULT FALSE,
  qr_active       BOOLEAN DEFAULT FALSE,
  has_photo       BOOLEAN DEFAULT FALSE,
  has_phone       BOOLEAN DEFAULT FALSE,
  is_blocked      BOOLEAN DEFAULT FALSE,
  blocked_at      TIMESTAMPTZ,
  blocked_reason  TEXT,
  created_at      TIMESTAMPTZ DEFAULT NOW()
);

-- Цены (управляются админом)
CREATE TABLE IF NOT EXISTS public.settings (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL,
  label TEXT
);

-- Транзакции
CREATE TABLE IF NOT EXISTS public.transactions (
  id         UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id    UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
  type       TEXT,
  action     TEXT,
  amount     INTEGER DEFAULT 0,
  note       TEXT,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Темы оформления
CREATE TABLE IF NOT EXISTS public.themes (
  id              TEXT PRIMARY KEY,
  name            TEXT NOT NULL,
  css_card_bg     TEXT NOT NULL DEFAULT '#1a1e28',
  css_card_border TEXT NOT NULL DEFAULT '#2a2f3e',
  css_card_shadow TEXT,
  css_text        TEXT DEFAULT '#e8e9ec',
  css_gradient    TEXT,
  decorations     JSONB DEFAULT '[]'::JSONB,
  is_dark         BOOLEAN DEFAULT TRUE,
  created_at      TIMESTAMPTZ DEFAULT NOW()
);

-- Купленные темы (каждая тема покупается один раз, потом переключение бесплатно)
CREATE TABLE IF NOT EXISTS public.purchased_themes (
  id           UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id      UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
  theme_id     TEXT REFERENCES public.themes(id) ON DELETE CASCADE,
  purchased_at TIMESTAMPTZ DEFAULT NOW(),
  UNIQUE(user_id, theme_id)
);

-- Фото автомобиля (несколько на одного пользователя)
CREATE TABLE IF NOT EXISTS public.car_photos (
  id         UUID DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id    UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
  url        TEXT NOT NULL,
  path       TEXT NOT NULL,
  created_at TIMESTAMPTZ DEFAULT NOW()
);

-- Email отписки
CREATE TABLE IF NOT EXISTS public.email_unsubscribes (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id         UUID REFERENCES public.profiles(id) ON DELETE CASCADE,
  email           TEXT NOT NULL UNIQUE,
  unsubscribed_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Лог рассылок
CREATE TABLE IF NOT EXISTS public.newsletter_log (
  id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subject          TEXT NOT NULL,
  body             TEXT NOT NULL,
  sent_by          UUID REFERENCES public.profiles(id),
  recipients_count INT DEFAULT 0,
  created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ================================================================
-- ДАННЫЕ ПО УМОЛЧАНИЮ
-- ================================================================

INSERT INTO public.settings (key, value, label) VALUES
  ('get_qr',      '10000', 'Активация QR-кода'),
  ('change_theme', '5000', 'Смена темы'),
  ('add_photo',    '3000', 'Добавить фото авто'),
  ('add_phone',    '2000', 'Добавить контакт')
ON CONFLICT (key) DO NOTHING;

INSERT INTO public.themes (id, name, css_card_bg, css_card_border, css_card_shadow, css_text, is_dark) VALUES
  ('classic', 'Classic', '#1a1e28', '#2a2f3e', NULL,                              '#e8e9ec', TRUE),
  ('dark',    'Dark',    '#0a0a0a', '#1a1a1a', NULL,                              '#e8e9ec', TRUE),
  ('neon',    'Neon',    '#0a0a1a', '#00ffaa', '0 0 40px rgba(0,255,170,.2)',     '#e8e9ec', TRUE),
  ('minimal', 'Minimal', '#f8f9fa', '#dee2e6', NULL,                              '#111111', FALSE),
  ('luxury',  'Luxury',  '#1a1408', '#b8860b', '0 0 60px rgba(184,134,11,.15)',   '#e8e9ec', TRUE)
ON CONFLICT (id) DO NOTHING;

-- ================================================================
-- STORAGE BUCKET
-- ================================================================

INSERT INTO storage.buckets (id, name, public)
  VALUES ('car-photos', 'car-photos', true)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "Anyone can view car photos"        ON storage.objects;
DROP POLICY IF EXISTS "Auth users can upload own car photos" ON storage.objects;
DROP POLICY IF EXISTS "Users can update own car photos"   ON storage.objects;
DROP POLICY IF EXISTS "Users can delete own car photos"   ON storage.objects;

CREATE POLICY "Anyone can view car photos" ON storage.objects
  FOR SELECT USING (bucket_id = 'car-photos');

CREATE POLICY "Auth users can upload own car photos" ON storage.objects
  FOR INSERT WITH CHECK (
    bucket_id = 'car-photos'
    AND auth.role() = 'authenticated'
    AND auth.uid()::text = (storage.foldername(name))[1]
  );

CREATE POLICY "Users can update own car photos" ON storage.objects
  FOR UPDATE USING (bucket_id = 'car-photos' AND auth.uid()::text = (storage.foldername(name))[1]);

CREATE POLICY "Users can delete own car photos" ON storage.objects
  FOR DELETE USING (bucket_id = 'car-photos' AND auth.uid()::text = (storage.foldername(name))[1]);

-- ================================================================
-- RLS
-- ================================================================

ALTER TABLE public.profiles           ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.transactions       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.settings           ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.themes             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchased_themes   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.car_photos         ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.email_unsubscribes ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.newsletter_log     ENABLE ROW LEVEL SECURITY;

-- Удаляем старые политики
DROP POLICY IF EXISTS "Users can view own profile"          ON public.profiles;
DROP POLICY IF EXISTS "Public can view active profiles"     ON public.profiles;
DROP POLICY IF EXISTS "Users can update own safe fields"    ON public.profiles;
DROP POLICY IF EXISTS "Service role full access on profiles" ON public.profiles;
DROP POLICY IF EXISTS "Anyone can read settings"            ON public.settings;
DROP POLICY IF EXISTS "Service role can modify settings"    ON public.settings;
DROP POLICY IF EXISTS "Users see own transactions"          ON public.transactions;
DROP POLICY IF EXISTS "Service role can insert transactions" ON public.transactions;
DROP POLICY IF EXISTS "Anyone can read themes"              ON public.themes;
DROP POLICY IF EXISTS "Service role manage themes"          ON public.themes;
DROP POLICY IF EXISTS "Users see own themes"                ON public.purchased_themes;
DROP POLICY IF EXISTS "Service role manage purchased_themes" ON public.purchased_themes;
DROP POLICY IF EXISTS "Users see own photos"                ON public.car_photos;
DROP POLICY IF EXISTS "Public view photos"                  ON public.car_photos;
DROP POLICY IF EXISTS "Users insert own photos"             ON public.car_photos;
DROP POLICY IF EXISTS "Users delete own photos"             ON public.car_photos;
DROP POLICY IF EXISTS "admin_read_newsletter_log"           ON public.newsletter_log;

-- profiles
CREATE POLICY "Users can view own profile" ON public.profiles
  FOR SELECT USING (auth.uid() = id);

CREATE POLICY "Public can view active profiles" ON public.profiles
  FOR SELECT USING (qr_active = true AND is_blocked = false);

CREATE POLICY "Users can update own safe fields" ON public.profiles
  FOR UPDATE USING (auth.uid() = id)
  WITH CHECK (auth.uid() = id);

CREATE POLICY "Service role full access on profiles" ON public.profiles
  TO service_role USING (true) WITH CHECK (true);

-- settings
CREATE POLICY "Anyone can read settings" ON public.settings
  FOR SELECT USING (true);

CREATE POLICY "Service role can modify settings" ON public.settings
  TO service_role USING (true) WITH CHECK (true);

-- transactions
CREATE POLICY "Users see own transactions" ON public.transactions
  FOR SELECT USING (auth.uid() = user_id);

CREATE POLICY "Service role can insert transactions" ON public.transactions
  TO service_role USING (true) WITH CHECK (true);

-- themes — публично читаемы
CREATE POLICY "Anyone can read themes" ON public.themes
  FOR SELECT USING (true);

CREATE POLICY "Service role manage themes" ON public.themes
  TO service_role USING (true) WITH CHECK (true);

-- purchased_themes
CREATE POLICY "Users see own purchased themes" ON public.purchased_themes
  FOR SELECT USING (auth.uid() = user_id);

CREATE POLICY "Service role manage purchased_themes" ON public.purchased_themes
  TO service_role USING (true) WITH CHECK (true);

-- car_photos
CREATE POLICY "Public can view car photos" ON public.car_photos
  FOR SELECT USING (true);

CREATE POLICY "Users insert own photos" ON public.car_photos
  FOR INSERT WITH CHECK (auth.uid() = user_id);

CREATE POLICY "Users delete own photos" ON public.car_photos
  FOR DELETE USING (auth.uid() = user_id);

-- newsletter_log
CREATE POLICY "admin_read_newsletter_log" ON public.newsletter_log
  FOR SELECT USING (
    EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true)
  );

-- ================================================================
-- ПУБЛИЧНОЕ VIEW (для car.html — без приватных полей)
-- ================================================================

CREATE OR REPLACE VIEW public.public_car_profiles AS
SELECT id, full_name, car_plate, car_photo_url,
       telegram, phone, contact_type, theme,
       qr_active, has_photo, has_phone
FROM public.profiles
WHERE qr_active = true AND is_blocked = false;

GRANT SELECT ON public.public_car_profiles TO anon, authenticated;
GRANT SELECT ON public.purchased_themes TO authenticated;

-- ================================================================
-- ТРИГГЕР: создать профиль при регистрации
-- ================================================================

CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO public.profiles (id, email, full_name)
  VALUES (
    NEW.id,
    NEW.email,
    COALESCE(NEW.raw_user_meta_data->>'full_name', '')
  )
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS on_auth_user_created ON auth.users;
CREATE TRIGGER on_auth_user_created
  AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();

-- ================================================================
-- ФУНКЦИЯ: активация QR
-- ================================================================

CREATE OR REPLACE FUNCTION public.activate_qr()
RETURNS SETOF public.profiles AS $$
DECLARE
  v_cost    INTEGER;
  v_profile public.profiles;
BEGIN
  SELECT value::INTEGER INTO v_cost FROM public.settings WHERE key = 'get_qr';
  SELECT * INTO v_profile FROM public.profiles WHERE id = auth.uid();

  IF v_profile IS NULL     THEN RAISE EXCEPTION 'Профиль не найден'; END IF;
  IF v_profile.is_blocked  THEN RAISE EXCEPTION 'Аккаунт заблокирован'; END IF;
  IF v_profile.qr_active   THEN RAISE EXCEPTION 'QR уже активирован'; END IF;
  IF v_profile.balance < v_cost THEN RAISE EXCEPTION 'Недостаточно средств'; END IF;

  UPDATE public.profiles
    SET balance = balance - v_cost, qr_active = true
    WHERE id = auth.uid()
    RETURNING * INTO v_profile;

  INSERT INTO public.transactions (user_id, type, action, amount, note)
    VALUES (auth.uid(), 'purchase', 'get_qr', -v_cost, 'Активация QR-кода');

  RETURN NEXT v_profile;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ================================================================
-- ФУНКЦИЯ: покупка фичи (фото, телефон)
-- ================================================================

CREATE OR REPLACE FUNCTION public.purchase_feature(p_action TEXT)
RETURNS SETOF public.profiles AS $$
DECLARE
  v_cost    INTEGER;
  v_profile public.profiles;
BEGIN
  SELECT value::INTEGER INTO v_cost FROM public.settings WHERE key = p_action;
  IF v_cost IS NULL THEN RAISE EXCEPTION 'Неизвестное действие: %', p_action; END IF;

  SELECT * INTO v_profile FROM public.profiles WHERE id = auth.uid();
  IF v_profile IS NULL    THEN RAISE EXCEPTION 'Профиль не найден'; END IF;
  IF v_profile.is_blocked THEN RAISE EXCEPTION 'Аккаунт заблокирован'; END IF;
  IF v_profile.balance < v_cost THEN RAISE EXCEPTION 'Недостаточно средств'; END IF;

  IF p_action = 'add_photo' THEN
    UPDATE public.profiles
      SET balance = balance - v_cost, has_photo = TRUE
      WHERE id = auth.uid()
      RETURNING * INTO v_profile;
  ELSIF p_action = 'add_phone' THEN
    UPDATE public.profiles
      SET balance = balance - v_cost, has_phone = TRUE
      WHERE id = auth.uid()
      RETURNING * INTO v_profile;
  ELSE
    UPDATE public.profiles
      SET balance = balance - v_cost
      WHERE id = auth.uid()
      RETURNING * INTO v_profile;
  END IF;

  INSERT INTO public.transactions (user_id, type, action, amount, note)
    VALUES (auth.uid(), 'purchase', p_action, -v_cost,
      CASE p_action
        WHEN 'add_photo' THEN 'Разблокировка фото авто'
        WHEN 'add_phone' THEN 'Разблокировка контакта'
        ELSE p_action
      END);

  RETURN NEXT v_profile;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ================================================================
-- ФУНКЦИЯ: смена темы (покупка однократная, переключение бесплатно)
-- ================================================================

CREATE OR REPLACE FUNCTION public.change_theme(p_theme TEXT)
RETURNS SETOF public.profiles AS $$
DECLARE
  v_cost           INTEGER;
  v_profile        public.profiles;
  v_already_owned  BOOLEAN;
BEGIN
  SELECT * INTO v_profile FROM public.profiles WHERE id = auth.uid();
  IF v_profile IS NULL    THEN RAISE EXCEPTION 'Профиль не найден'; END IF;
  IF v_profile.is_blocked THEN RAISE EXCEPTION 'Аккаунт заблокирован'; END IF;

  IF NOT EXISTS (SELECT 1 FROM public.themes WHERE id = p_theme) THEN
    RAISE EXCEPTION 'Тема не найдена: %', p_theme;
  END IF;

  -- Куплена ли уже тема?
  SELECT EXISTS(
    SELECT 1 FROM public.purchased_themes
    WHERE user_id = auth.uid() AND theme_id = p_theme
  ) INTO v_already_owned;

  -- classic всегда бесплатна, и уже купленные темы переключаются бесплатно
  IF p_theme = 'classic' OR p_theme = v_profile.theme OR v_already_owned THEN
    UPDATE public.profiles SET theme = p_theme WHERE id = auth.uid()
      RETURNING * INTO v_profile;

    INSERT INTO public.purchased_themes (user_id, theme_id)
      VALUES (auth.uid(), p_theme) ON CONFLICT DO NOTHING;

    RETURN NEXT v_profile;
    RETURN;
  END IF;

  -- Первая покупка — списываем деньги
  SELECT value::INTEGER INTO v_cost FROM public.settings WHERE key = 'change_theme';
  IF v_profile.balance < v_cost THEN RAISE EXCEPTION 'Недостаточно средств'; END IF;

  UPDATE public.profiles
    SET balance = balance - v_cost, theme = p_theme
    WHERE id = auth.uid()
    RETURNING * INTO v_profile;

  INSERT INTO public.purchased_themes (user_id, theme_id)
    VALUES (auth.uid(), p_theme) ON CONFLICT DO NOTHING;

  INSERT INTO public.transactions (user_id, type, action, amount, note)
    VALUES (auth.uid(), 'purchase', 'change_theme', -v_cost, 'Смена темы: ' || p_theme);

  RETURN NEXT v_profile;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ================================================================
-- ФУНКЦИЯ: поиск по номеру авто (только для авторизованных)
-- ================================================================

CREATE OR REPLACE FUNCTION public.search_by_plate(p_plate TEXT)
RETURNS TABLE(
  id UUID, full_name TEXT, car_plate TEXT,
  car_photo_url TEXT, theme TEXT, qr_active BOOLEAN
) AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Требуется авторизация'; END IF;
  RETURN QUERY
    SELECT p.id, p.full_name, p.car_plate, p.car_photo_url, p.theme, p.qr_active
    FROM public.profiles p
    WHERE UPPER(p.car_plate) LIKE '%' || UPPER(p_plate) || '%'
      AND p.qr_active = true AND p.is_blocked = false
    LIMIT 10;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ================================================================
-- ФУНКЦИИ АДМИНИСТРАТОРА
-- ================================================================

-- Получить всех пользователей
CREATE OR REPLACE FUNCTION public.admin_get_all_profiles()
RETURNS SETOF public.profiles AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true) THEN
    RAISE EXCEPTION 'Нет прав администратора';
  END IF;
  RETURN QUERY SELECT * FROM public.profiles ORDER BY created_at DESC;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Поиск пользователей по email / имени / номеру
CREATE OR REPLACE FUNCTION public.admin_search_profiles(p_query TEXT)
RETURNS TABLE(
  id UUID, full_name TEXT, email TEXT, balance INTEGER,
  qr_active BOOLEAN, has_photo BOOLEAN, theme TEXT,
  car_plate TEXT, is_blocked BOOLEAN, created_at TIMESTAMPTZ
) AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true) THEN
    RAISE EXCEPTION 'Нет прав администратора';
  END IF;
  RETURN QUERY
    SELECT p.id, p.full_name, p.email, p.balance, p.qr_active,
           p.has_photo, p.theme, p.car_plate, p.is_blocked, p.created_at
    FROM public.profiles p
    WHERE p_query IS NULL OR p_query = ''
       OR p.email    ILIKE '%' || p_query || '%'
       OR p.full_name ILIKE '%' || p_query || '%'
       OR p.car_plate ILIKE '%' || p_query || '%'
    ORDER BY p.created_at DESC LIMIT 50;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Изменить баланс
CREATE OR REPLACE FUNCTION public.admin_set_balance(
  p_user_id UUID, p_amount INTEGER, p_mode TEXT DEFAULT 'add', p_note TEXT DEFAULT NULL
)
RETURNS SETOF public.profiles AS $$
DECLARE
  v_old INTEGER; v_new INTEGER; v_delta INTEGER; v_profile public.profiles;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true) THEN
    RAISE EXCEPTION 'Нет прав'; END IF;
  SELECT prof.balance INTO v_old FROM public.profiles prof WHERE prof.id = p_user_id;
  IF v_old IS NULL THEN RAISE EXCEPTION 'Пользователь не найден'; END IF;
  v_new := CASE WHEN p_mode = 'set' THEN p_amount ELSE v_old + p_amount END;
  IF v_new < 0 THEN v_new := 0; END IF;
  v_delta := v_new - v_old;
  UPDATE public.profiles SET balance = v_new WHERE id = p_user_id RETURNING * INTO v_profile;
  INSERT INTO public.transactions (user_id, type, action, amount, note)
    VALUES (p_user_id, 'topup', 'admin_topup', v_delta, COALESCE(p_note,'Изменение баланса администратором'));
  RETURN NEXT v_profile;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Заблокировать / разблокировать
CREATE OR REPLACE FUNCTION public.admin_set_blocked(
  p_user_id UUID, p_blocked BOOLEAN, p_reason TEXT DEFAULT NULL
)
RETURNS SETOF public.profiles AS $$
DECLARE v_profile public.profiles;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true) THEN
    RAISE EXCEPTION 'Нет прав'; END IF;
  IF p_user_id = auth.uid() THEN
    RAISE EXCEPTION 'Нельзя заблокировать себя'; END IF;
  UPDATE public.profiles
    SET is_blocked = p_blocked,
        blocked_at = CASE WHEN p_blocked THEN NOW() ELSE NULL END,
        blocked_reason = CASE WHEN p_blocked THEN p_reason ELSE NULL END
    WHERE id = p_user_id RETURNING * INTO v_profile;
  INSERT INTO public.transactions (user_id, type, action, amount, note)
    VALUES (p_user_id, 'admin', 'admin_block_toggle', 0,
      CASE WHEN p_blocked THEN 'Аккаунт заблокирован' ELSE 'Аккаунт разблокирован' END);
  RETURN NEXT v_profile;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Сброс QR
CREATE OR REPLACE FUNCTION public.admin_reset_qr(p_user_id UUID)
RETURNS SETOF public.profiles AS $$
DECLARE v_profile public.profiles;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true) THEN
    RAISE EXCEPTION 'Нет прав'; END IF;
  UPDATE public.profiles SET qr_active = false WHERE id = p_user_id RETURNING * INTO v_profile;
  INSERT INTO public.transactions (user_id, type, action, amount, note)
    VALUES (p_user_id, 'admin', 'admin_qr_removed', 0, 'QR-код удалён администратором');
  RETURN NEXT v_profile;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Обновить цену
CREATE OR REPLACE FUNCTION public.admin_update_price(p_key TEXT, p_value TEXT)
RETURNS SETOF public.settings AS $$
DECLARE v_setting public.settings;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true) THEN
    RAISE EXCEPTION 'Нет прав'; END IF;
  UPDATE public.settings SET value = p_value WHERE key = p_key RETURNING * INTO v_setting;
  RETURN NEXT v_setting;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Сохранить тему
CREATE OR REPLACE FUNCTION public.admin_save_theme(
  p_id TEXT, p_name TEXT, p_css_card_bg TEXT, p_css_card_border TEXT,
  p_css_card_shadow TEXT, p_css_text TEXT, p_is_dark BOOLEAN
)
RETURNS SETOF public.themes AS $$
DECLARE v_theme public.themes;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true) THEN
    RAISE EXCEPTION 'Нет прав'; END IF;
  INSERT INTO public.themes (id, name, css_card_bg, css_card_border, css_card_shadow, css_text, is_dark)
    VALUES (p_id, p_name, p_css_card_bg, p_css_card_border, p_css_card_shadow, p_css_text, p_is_dark)
  ON CONFLICT (id) DO UPDATE SET
    name = EXCLUDED.name, css_card_bg = EXCLUDED.css_card_bg,
    css_card_border = EXCLUDED.css_card_border, css_card_shadow = EXCLUDED.css_card_shadow,
    css_text = EXCLUDED.css_text, is_dark = EXCLUDED.is_dark
  RETURNING * INTO v_theme;
  RETURN NEXT v_theme;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- Удалить тему (только не-стандартные)
CREATE OR REPLACE FUNCTION public.admin_delete_theme(p_id TEXT)
RETURNS VOID AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true) THEN
    RAISE EXCEPTION 'Нет прав'; END IF;
  IF p_id IN ('classic','dark','neon','minimal','luxury') THEN
    RAISE EXCEPTION 'Нельзя удалить стандартную тему'; END IF;
  DELETE FROM public.themes WHERE id = p_id;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

-- ================================================================
-- РАССЫЛКА
-- ================================================================

CREATE OR REPLACE FUNCTION public.admin_get_subscribed_emails()
RETURNS TABLE(id UUID, email TEXT, full_name TEXT) AS $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = auth.uid() AND is_admin = true) THEN
    RAISE EXCEPTION 'Нет прав'; END IF;
  RETURN QUERY
    SELECT p.id, p.email, p.full_name FROM public.profiles p
    WHERE p.is_blocked = false AND p.email IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM public.email_unsubscribes u WHERE u.email = p.email);
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

CREATE OR REPLACE FUNCTION public.unsubscribe_by_email(p_email TEXT)
RETURNS VOID AS $$
BEGIN
  INSERT INTO public.email_unsubscribes (email) VALUES (p_email) ON CONFLICT DO NOTHING;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER;

GRANT EXECUTE ON FUNCTION public.unsubscribe_by_email(TEXT) TO anon;

-- ================================================================
-- КАК СДЕЛАТЬ СЕБЯ АДМИНИСТРАТОРОМ (выполнить один раз вручную):
-- UPDATE public.profiles SET is_admin = true WHERE email = 'ВАШ@EMAIL.COM';
-- ================================================================
