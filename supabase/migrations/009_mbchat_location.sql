-- =====================================================
-- Staff chat: shared locations, and read ticks in the chat list.
--
--   * A location message is file_type = 'location' with latitude /
--     longitude, and the street address (if found) in file_name.
--   * mbchat_rooms gains others_read: my last message has been read by
--     everyone else in the chat (blue ticks in the chat list).
--
-- Run after 007_mbchat_attachments.sql. Safe to run more than once.
-- =====================================================

ALTER TABLE public.mbchatmessages
    ADD COLUMN IF NOT EXISTS latitude  double precision,
    ADD COLUMN IF NOT EXISTS longitude double precision;

ALTER TABLE public.mbchatmessages DROP CONSTRAINT IF EXISTS mbchatmessages_body_chk;
ALTER TABLE public.mbchatmessages
    ADD CONSTRAINT mbchatmessages_body_chk
    CHECK (length(body) <= 4000 AND (
        length(trim(body)) > 0
        OR file_url IS NOT NULL
        OR contact_phone IS NOT NULL
        OR latitude IS NOT NULL
    ));

-- Chat list preview for attachment-only messages
CREATE OR REPLACE FUNCTION public.mbchat_on_message()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    UPDATE public.mbchatrooms
       SET last_message    = CASE
                                 WHEN length(trim(NEW.body)) > 0 THEN left(NEW.body, 200)
                                 WHEN NEW.file_type = 'image'    THEN 'Photo'
                                 WHEN NEW.file_type = 'contact'  THEN 'Contact: ' || coalesce(NEW.file_name, NEW.contact_phone)
                                 WHEN NEW.file_type = 'location' THEN 'Location'
                                 ELSE 'Document: ' || coalesce(NEW.file_name, 'file')
                             END,
           last_message_at = NEW.created_at,
           last_sender_id  = NEW.sender_id,
           updated_at      = now()
     WHERE room_id = NEW.room_id;

    UPDATE public.mbchatmembers
       SET last_read_at = NEW.created_at
     WHERE room_id = NEW.room_id AND staff_id = NEW.sender_id;
    RETURN NEW;
END;
$$;

-- mbchat_rooms with the extra others_read column (the return type changes,
-- so the old function has to be dropped first).
DROP FUNCTION IF EXISTS public.mbchat_rooms(integer);
CREATE FUNCTION public.mbchat_rooms(p_staff_id integer)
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
    created_at       timestamp with time zone,
    others_read      boolean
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
           r.created_at,
           (r.last_sender_id = p_staff_id AND NOT EXISTS (
               SELECT 1 FROM public.mbchatmembers o
                WHERE o.room_id = r.room_id
                  AND o.staff_id <> p_staff_id
                  AND (o.last_read_at IS NULL OR o.last_read_at < r.last_message_at)
           ))                                                           AS others_read
      FROM public.mbchatrooms r
      JOIN public.mbchatmembers m
        ON m.room_id = r.room_id AND m.staff_id = p_staff_id
     -- Hide direct chats until the first message is sent
     WHERE r.room_type = 'G' OR r.last_message_at IS NOT NULL
     ORDER BY coalesce(r.last_message_at, r.created_at) DESC;
$$;

GRANT EXECUTE ON FUNCTION public.mbchat_rooms(integer) TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
