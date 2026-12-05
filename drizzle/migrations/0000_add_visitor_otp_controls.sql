CREATE TABLE public.visitor_otp_limits (
  mobile_number text PRIMARY KEY,
  send_window_started_at timestamptz NOT NULL DEFAULT now(),
  send_count integer NOT NULL DEFAULT 0 CHECK (send_count >= 0),
  last_sent_at timestamptz,
  failed_window_started_at timestamptz NOT NULL DEFAULT now(),
  failed_attempts integer NOT NULL DEFAULT 0 CHECK (failed_attempts >= 0),
  locked_until timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT visitor_otp_limits_mobile_format CHECK (mobile_number ~ '^[6-9][0-9]{9}$')
);
GRANT ALL ON public.visitor_otp_limits TO service_role;
ALTER TABLE public.visitor_otp_limits ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.visitor_otp_sessions (
  token_hash text PRIMARY KEY,
  mobile_number text NOT NULL,
  expires_at timestamptz NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT visitor_otp_sessions_mobile_format CHECK (mobile_number ~ '^[6-9][0-9]{9}$')
);
GRANT ALL ON public.visitor_otp_sessions TO service_role;
ALTER TABLE public.visitor_otp_sessions ENABLE ROW LEVEL SECURITY;
CREATE INDEX idx_visitor_otp_sessions_mobile ON public.visitor_otp_sessions(mobile_number, expires_at DESC);

CREATE OR REPLACE FUNCTION public.reserve_visitor_otp_send(_mobile_number text)
RETURNS TABLE(allowed boolean, retry_after_seconds integer, reason text)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v public.visitor_otp_limits%ROWTYPE;
  v_now timestamptz := clock_timestamp();
  v_retry integer;
BEGIN
  IF _mobile_number !~ '^[6-9][0-9]{9}$' THEN
    RAISE EXCEPTION 'Invalid mobile number';
  END IF;

  INSERT INTO public.visitor_otp_limits (mobile_number)
  VALUES (_mobile_number)
  ON CONFLICT (mobile_number) DO NOTHING;

  SELECT * INTO v
  FROM public.visitor_otp_limits
  WHERE mobile_number = _mobile_number
  FOR UPDATE;

  IF v.locked_until IS NOT NULL AND v.locked_until > v_now THEN
    v_retry := GREATEST(1, CEIL(EXTRACT(EPOCH FROM (v.locked_until - v_now)))::integer);
    RETURN QUERY SELECT false, v_retry, 'locked'::text;
    RETURN;
  END IF;

  IF v.failed_window_started_at <= v_now - interval '15 minutes' THEN
    UPDATE public.visitor_otp_limits
    SET failed_window_started_at = v_now, failed_attempts = 0, locked_until = NULL
    WHERE mobile_number = _mobile_number;
    v.failed_window_started_at := v_now;
    v.failed_attempts := 0;
    v.locked_until := NULL;
  END IF;

  IF v.last_sent_at IS NOT NULL AND v.last_sent_at > v_now - interval '30 seconds' THEN
    v_retry := GREATEST(1, CEIL(EXTRACT(EPOCH FROM (v.last_sent_at + interval '30 seconds' - v_now)))::integer);
    RETURN QUERY SELECT false, v_retry, 'cooldown'::text;
    RETURN;
  END IF;

  IF v.send_window_started_at > v_now - interval '15 minutes' AND v.send_count >= 3 THEN
    v_retry := GREATEST(1, CEIL(EXTRACT(EPOCH FROM (v.send_window_started_at + interval '15 minutes' - v_now)))::integer);
    RETURN QUERY SELECT false, v_retry, 'send_limit'::text;
    RETURN;
  END IF;

  IF v.send_window_started_at <= v_now - interval '15 minutes' THEN
    UPDATE public.visitor_otp_limits
    SET send_window_started_at = v_now, send_count = 1, last_sent_at = v_now, updated_at = v_now
    WHERE mobile_number = _mobile_number;
  ELSE
    UPDATE public.visitor_otp_limits
    SET send_count = send_count + 1, last_sent_at = v_now, updated_at = v_now
    WHERE mobile_number = _mobile_number;
  END IF;

  RETURN QUERY SELECT true, 0, ''::text;
END;
$$;
REVOKE ALL ON FUNCTION public.reserve_visitor_otp_send(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.reserve_visitor_otp_send(text) TO service_role;

CREATE OR REPLACE FUNCTION public.record_visitor_otp_failure(_mobile_number text)
RETURNS TABLE(locked boolean, retry_after_seconds integer)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v public.visitor_otp_limits%ROWTYPE;
  v_now timestamptz := clock_timestamp();
  v_attempts integer;
  v_lock_until timestamptz;
  v_retry integer;
BEGIN
  IF _mobile_number !~ '^[6-9][0-9]{9}$' THEN
    RAISE EXCEPTION 'Invalid mobile number';
  END IF;

  INSERT INTO public.visitor_otp_limits (mobile_number)
  VALUES (_mobile_number)
  ON CONFLICT (mobile_number) DO NOTHING;

  SELECT * INTO v
  FROM public.visitor_otp_limits
  WHERE mobile_number = _mobile_number
  FOR UPDATE;

  IF v.locked_until IS NOT NULL AND v.locked_until > v_now THEN
    v_retry := GREATEST(1, CEIL(EXTRACT(EPOCH FROM (v.locked_until - v_now)))::integer);
    RETURN QUERY SELECT true, v_retry;
    RETURN;
  END IF;

  IF v.failed_window_started_at <= v_now - interval '15 minutes' THEN
    v_attempts := 1;
    v.failed_window_started_at := v_now;
  ELSE
    v_attempts := v.failed_attempts + 1;
  END IF;

  IF v_attempts >= 5 THEN
    v_lock_until := v_now + interval '15 minutes';
    v_retry := 900;
  ELSE
    v_lock_until := NULL;
    v_retry := 0;
  END IF;

  UPDATE public.visitor_otp_limits
  SET failed_window_started_at = v.failed_window_started_at,
      failed_attempts = v_attempts,
      locked_until = v_lock_until,
      updated_at = v_now
  WHERE mobile_number = _mobile_number;

  RETURN QUERY SELECT v_attempts >= 5, v_retry;
END;
$$;
REVOKE ALL ON FUNCTION public.record_visitor_otp_failure(text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_visitor_otp_failure(text) TO service_role;