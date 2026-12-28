-- =====================================================
-- Staff chat: one-to-one and group chats between staff of the same firm
-- (mbstaff rows with the same org_id).
--
--   mbchatrooms     one row per chat. room_type D = direct (two people),
--                   G = group. direct_key keeps one direct chat per pair.
--   mbchatmembers   who is in each chat, and when they last read it.
--   mbchatmessages  the messages. A trigger copies the latest message onto
--                   the room so the chat list needs no extra query.
--
-- The app uses its own mbstaff login (not Supabase Auth), so access uses
-- the same open policy as the other mobile tables.
-- Safe to run more than once.
-- =====================================================

CREATE TABLE IF NOT EXISTS public.mbchatrooms
(
    room_id          bigserial PRIMARY KEY,
    org_id           numeric(3,0) NOT NULL,
    room_type        character(1) NOT NULL DEFAULT 'D',      -- D = direct, G = group
    room_name        character varying(60),                  -- groups only
    direct_key       character varying(40) UNIQUE,           -- direct only: 'D<low id>-<high id>'
    created_by       integer      NOT NULL,                  -- staff_id
    last_message     text,
    last_message_at  timestamp with time zone,
    last_sender_id   integer,
    created_at       timestamp with time zone NOT NULL DEFAULT now(),
    updated_at       timestamp with time zone NOT NULL DEFAULT now(),

    CONSTRAINT mbchatrooms_type_chk CHECK (room_type IN ('D', 'G')),
    CONSTRAINT mbchatrooms_group_name_chk
        CHECK (room_type = 'D' OR length(trim(coalesce(room_name, ''))) > 0)
);

CREATE INDEX IF NOT EXISTS mbchatrooms_org_idx ON public.mbchatrooms (org_id);

CREATE TABLE IF NOT EXISTS public.mbchatmembers
(
    room_id       bigint  NOT NULL REFERENCES public.mbchatrooms (room_id) ON DELETE CASCADE,
    staff_id      integer NOT NULL,
    is_admin      boolean NOT NULL DEFAULT false,
    joined_at     timestamp with time zone NOT NULL DEFAULT now(),
    last_read_at  timestamp with time zone NOT NULL DEFAULT now(),
    PRIMARY KEY (room_id, staff_id)
);

CREATE INDEX IF NOT EXISTS mbchatmembers_staff_idx ON public.mbchatmembers (staff_id);

CREATE TABLE IF NOT EXISTS public.mbchatmessages
(
    msg_id      bigserial PRIMARY KEY,
    room_id     bigint  NOT NULL REFERENCES public.mbchatrooms (room_id) ON DELETE CASCADE,
    sender_id   integer NOT NULL,
    body        text    NOT NULL,
    created_at  timestamp with time zone NOT NULL DEFAULT now(),

    CONSTRAINT mbchatmessages_body_chk CHECK (length(trim(body)) BETWEEN 1 AND 4000)
);

CREATE INDEX IF NOT EXISTS mbchatmessages_room_idx ON public.mbchatmessages (room_id, msg_id);

-- Copy the newest message onto its room (chat list preview and order)
CREATE OR REPLACE FUNCTION public.mbchat_on_message()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE public.mbchatrooms
       SET last_message    = left(NEW.body, 200),
           last_message_at = NEW.created_at,
           last_sender_id  = NEW.sender_id,
           updated_at      = now()
     WHERE room_id = NEW.room_id;

    -- The sender has read everything up to their own message
    UPDATE public.mbchatmembers
       SET last_read_at = NEW.created_at
     WHERE room_id = NEW.room_id AND staff_id = NEW.sender_id;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS mbchatmessages_after_insert ON public.mbchatmessages;
CREATE TRIGGER mbchatmessages_after_insert
    AFTER INSERT ON public.mbchatmessages
    FOR EACH ROW EXECUTE FUNCTION public.mbchat_on_message();

-- =====================================================
-- Functions called by the app
-- =====================================================

-- Chats of one staff member, newest activity first, with unread counts.
CREATE OR REPLACE FUNCTION public.mbchat_rooms(p_staff_id integer)
RETURNS TABLE (
    room_id          bigint,
    room_type        character(1),
    room_name        character varying,
    other_staff_id   integer,
    member_count     integer,
    last_message     text,
    last_message_at  timestamp with time zone,
    last_sender_id   integer,
    unread           integer,
    created_at       timestamp with time zone
)
LANGUAGE sql
STABLE
AS $$
    SELECT r.room_id,
           r.room_type,
           r.room_name,
           (SELECT o.staff_id FROM public.mbchatmembers o
             WHERE o.room_id = r.room_id AND o.staff_id <> p_staff_id
             ORDER BY o.staff_id LIMIT 1)                               AS other_staff_id,
           (SELECT count(*) FROM public.mbchatmembers c
             WHERE c.room_id = r.room_id)::integer                      AS member_count,
           r.last_message,
           r.last_message_at,
           r.last_sender_id,
           (SELECT count(*) FROM public.mbchatmessages g
             WHERE g.room_id = r.room_id
               AND g.sender_id <> p_staff_id
               AND g.created_at > m.last_read_at)::integer              AS unread,
           r.created_at
      FROM public.mbchatrooms r
      JOIN public.mbchatmembers m
        ON m.room_id = r.room_id AND m.staff_id = p_staff_id
     -- Hide direct chats until the first message is sent
     WHERE r.room_type = 'G' OR r.last_message_at IS NOT NULL
     ORDER BY coalesce(r.last_message_at, r.created_at) DESC;
$$;

-- Total unread messages (side menu badge).
CREATE OR REPLACE FUNCTION public.mbchat_unread_total(p_staff_id integer)
RETURNS integer
LANGUAGE sql
STABLE
AS $$
    SELECT count(*)::integer
      FROM public.mbchatmembers m
      JOIN public.mbchatmessages g
        ON g.room_id = m.room_id
       AND g.sender_id <> p_staff_id
       AND g.created_at > m.last_read_at
     WHERE m.staff_id = p_staff_id;
$$;

-- Returns the direct chat between two staff, creating it if needed.
CREATE OR REPLACE FUNCTION public.mbchat_open_direct(p_org_id integer, p_staff_id integer, p_other_id integer)
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_key  text := 'D' || least(p_staff_id, p_other_id) || '-' || greatest(p_staff_id, p_other_id);
    v_room bigint;
BEGIN
    IF p_staff_id = p_other_id THEN
        RAISE EXCEPTION 'Cannot start a chat with yourself';
    END IF;

    SELECT room_id INTO v_room FROM public.mbchatrooms WHERE direct_key = v_key;
    IF v_room IS NULL THEN
        INSERT INTO public.mbchatrooms (org_id, room_type, direct_key, created_by)
        VALUES (p_org_id, 'D', v_key, p_staff_id)
        ON CONFLICT (direct_key) DO NOTHING
        RETURNING room_id INTO v_room;

        IF v_room IS NULL THEN   -- created at the same moment by the other person
            SELECT room_id INTO v_room FROM public.mbchatrooms WHERE direct_key = v_key;
        END IF;
    END IF;

    INSERT INTO public.mbchatmembers (room_id, staff_id)
    VALUES (v_room, p_staff_id), (v_room, p_other_id)
    ON CONFLICT DO NOTHING;

    RETURN v_room;
END;
$$;

-- Creates a group chat. The creator is added as admin.
CREATE OR REPLACE FUNCTION public.mbchat_create_group(
    p_org_id integer, p_staff_id integer, p_name text, p_members integer[])
RETURNS bigint
LANGUAGE plpgsql
AS $$
DECLARE
    v_room bigint;
BEGIN
    IF length(trim(coalesce(p_name, ''))) = 0 THEN
        RAISE EXCEPTION 'Enter a group name';
    END IF;

    INSERT INTO public.mbchatrooms (org_id, room_type, room_name, created_by)
    VALUES (p_org_id, 'G', left(trim(p_name), 60), p_staff_id)
    RETURNING room_id INTO v_room;

    INSERT INTO public.mbchatmembers (room_id, staff_id, is_admin)
    VALUES (v_room, p_staff_id, true);

    INSERT INTO public.mbchatmembers (room_id, staff_id)
    SELECT v_room, s
      FROM unnest(coalesce(p_members, '{}'::integer[])) AS s
     WHERE s <> p_staff_id
    ON CONFLICT DO NOTHING;

    RETURN v_room;
END;
$$;

-- Marks a chat as read up to now (server clock).
CREATE OR REPLACE FUNCTION public.mbchat_mark_read(p_room_id bigint, p_staff_id integer)
RETURNS void
LANGUAGE sql
AS $$
    UPDATE public.mbchatmembers
       SET last_read_at = now()
     WHERE room_id = p_room_id AND staff_id = p_staff_id;
$$;

-- =====================================================
-- Row Level Security (same open policy as the other mobile tables)
-- =====================================================
ALTER TABLE public.mbchatrooms    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mbchatmembers  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.mbchatmessages ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Mobile app can manage chat rooms" ON public.mbchatrooms;
CREATE POLICY "Mobile app can manage chat rooms" ON public.mbchatrooms
    FOR ALL USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Mobile app can manage chat members" ON public.mbchatmembers;
CREATE POLICY "Mobile app can manage chat members" ON public.mbchatmembers
    FOR ALL USING (true) WITH CHECK (true);

DROP POLICY IF EXISTS "Mobile app can manage chat messages" ON public.mbchatmessages;
CREATE POLICY "Mobile app can manage chat messages" ON public.mbchatmessages
    FOR ALL USING (true) WITH CHECK (true);

GRANT ALL ON public.mbchatrooms, public.mbchatmembers, public.mbchatmessages TO anon, authenticated;
GRANT USAGE, SELECT ON SEQUENCE public.mbchatrooms_room_id_seq, public.mbchatmessages_msg_id_seq
    TO anon, authenticated;
GRANT EXECUTE ON FUNCTION
    public.mbchat_rooms(integer),
    public.mbchat_unread_total(integer),
    public.mbchat_open_direct(integer, integer, integer),
    public.mbchat_create_group(integer, integer, text, integer[]),
    public.mbchat_mark_read(bigint, integer)
    TO anon, authenticated;

-- =====================================================
-- Realtime: new messages and chat list changes reach open screens live
-- =====================================================
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_publication_tables
                    WHERE pubname = 'supabase_realtime' AND tablename = 'mbchatmessages') THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.mbchatmessages;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_publication_tables
                    WHERE pubname = 'supabase_realtime' AND tablename = 'mbchatrooms') THEN
        ALTER PUBLICATION supabase_realtime ADD TABLE public.mbchatrooms;
    END IF;
END;
$$;

NOTIFY pgrst, 'reload schema';
