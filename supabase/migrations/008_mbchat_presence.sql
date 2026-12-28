-- =====================================================
-- Staff chat: "online" and "last seen".
--
--   mbchatpresence  one row per staff member. While the app is open it
--                   reports in every minute (online = true); when the app
--                   goes to the background or the user logs out it reports
--                   online = false. last_seen is always the server time of
--                   the latest report, so phone clocks don't matter.
--
-- Someone counts as online only if online = true AND the latest report is
-- under 2 minutes old, so a phone that dies or loses network drops to
-- "last seen" on its own.
-- Run after 006_mbchat.sql. Safe to run more than once.
-- =====================================================

CREATE TABLE IF NOT EXISTS public.mbchatpresence
(
    staff_id   integer      PRIMARY KEY,
    org_id     numeric(3,0) NOT NULL,
    online     boolean      NOT NULL DEFAULT false,
    last_seen  timestamp with time zone NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS mbchatpresence_org_idx ON public.mbchatpresence (org_id);

-- Report in: called every minute while the app is open (p_online = true)
-- and once when it is closed or the user logs out (p_online = false).
CREATE OR REPLACE FUNCTION public.mbchat_seen(
    p_staff_id integer,
    p_org_id   integer,
    p_online   boolean
)
RETURNS void
LANGUAGE sql
AS $$
    INSERT INTO public.mbchatpresence (staff_id, org_id, online, last_seen)
    VALUES (p_staff_id, p_org_id, p_online, now())
    ON CONFLICT (staff_id) DO UPDATE
        SET org_id    = EXCLUDED.org_id,
            online    = EXCLUDED.online,
            last_seen = now();
$$;

-- Everyone in the firm who has used chat: online now, and when last seen.
CREATE OR REPLACE FUNCTION public.mbchat_presence(p_org_id integer)
RETURNS TABLE (staff_id integer, online boolean, last_seen timestamp with time zone)
LANGUAGE sql
STABLE
AS $$
    SELECT p.staff_id,
           p.online AND p.last_seen > now() - interval '2 minutes',
           p.last_seen
      FROM public.mbchatpresence p
     WHERE p.org_id = p_org_id;
$$;

-- Same open policy as the other chat tables (the app uses its own login).
ALTER TABLE public.mbchatpresence ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Mobile app can manage chat presence" ON public.mbchatpresence;
CREATE POLICY "Mobile app can manage chat presence" ON public.mbchatpresence
    FOR ALL USING (true) WITH CHECK (true);

GRANT ALL ON public.mbchatpresence TO anon, authenticated;
GRANT EXECUTE ON FUNCTION
    public.mbchat_seen(integer, integer, boolean),
    public.mbchat_presence(integer)
    TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
