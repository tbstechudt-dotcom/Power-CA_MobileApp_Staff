-- =====================================================
-- Staff chat extras: pinned chats, profile photos, search inside a chat,
-- and job cards.
--
--   * mbchatmembers.pinned_at   set when someone pins a chat (pins are per
--                               person). mbchat_rooms lists pinned chats
--                               first, most recently pinned on top.
--   * mbstaffphoto              one profile photo per staff member. It is a
--                               separate mobile-only table so the desktop
--                               sync of mbstaff never sees it. The files are
--                               in the "attachments" bucket under chat/photos/.
--   * mbchatrooms.photo_url     group photo.
--   * mbchatmessages.job_id /   a job shared as a card. job_info keeps the job
--     job_info                  no, client, description and status as they
--                               were when shared, so the card shows without
--                               extra queries.
--   * mbchat_search             ids of the messages in a chat that contain
--                               some text (newest first).
--
-- Run after 009_mbchat_location.sql. Safe to run more than once.
-- =====================================================

-- ---------------------------------------------------------------- pins
ALTER TABLE public.mbchatmembers
    ADD COLUMN IF NOT EXISTS pinned_at timestamp with time zone;

-- ---------------------------------------------------------------- photos
ALTER TABLE public.mbchatrooms
    ADD COLUMN IF NOT EXISTS photo_url text;

CREATE TABLE IF NOT EXISTS public.mbstaffphoto
(
    staff_id    integer      PRIMARY KEY,
    org_id      numeric(3,0) NOT NULL,
    photo_url   text         NOT NULL,
    updated_at  timestamp with time zone NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS mbstaffphoto_org_idx ON public.mbstaffphoto (org_id);

ALTER TABLE public.mbstaffphoto ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Mobile app can manage staff photos" ON public.mbstaffphoto;
CREATE POLICY "Mobile app can manage staff photos" ON public.mbstaffphoto
    FOR ALL USING (true) WITH CHECK (true);

GRANT ALL ON public.mbstaffphoto TO anon, authenticated;

-- ---------------------------------------------------------------- job cards
ALTER TABLE public.mbchatmessages
    ADD COLUMN IF NOT EXISTS job_id   bigint,
    ADD COLUMN IF NOT EXISTS job_info jsonb;

ALTER TABLE public.mbchatmessages DROP CONSTRAINT IF EXISTS mbchatmessages_body_chk;
ALTER TABLE public.mbchatmessages
    ADD CONSTRAINT mbchatmessages_body_chk
    CHECK (length(body) <= 4000 AND (
        length(trim(body)) > 0
        OR file_url IS NOT NULL
        OR contact_phone IS NOT NULL
        OR latitude IS NOT NULL
        OR job_id IS NOT NULL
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
                                 WHEN NEW.file_type = 'job'      THEN 'Job: ' || left(concat_ws(' · ',
                                                                      nullif(trim(NEW.job_info->>'job_no'), ''),
                                                                      nullif(trim(NEW.job_info->>'client'), '')), 190)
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

-- ---------------------------------------------------------------- chat list
-- mbchat_rooms gains pinned_at and photo_url (the return type changes, so the
-- old function has to be dropped first).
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
    others_read      boolean,
    pinned_at        timestamp with time zone,
    photo_url        text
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
           ))                                                           AS others_read,
           m.pinned_at,
           r.photo_url
      FROM public.mbchatrooms r
      JOIN public.mbchatmembers m
        ON m.room_id = r.room_id AND m.staff_id = p_staff_id
     -- Hide direct chats until the first message is sent
     WHERE r.room_type = 'G' OR r.last_message_at IS NOT NULL
     ORDER BY m.pinned_at DESC NULLS LAST,
              coalesce(r.last_message_at, r.created_at) DESC;
$$;

-- ---------------------------------------------------------------- search
-- Messages in a chat whose text, file / contact / place name or job card
-- contains p_query (any case). A plain text match, so % and _ need no escaping.
CREATE OR REPLACE FUNCTION public.mbchat_search(p_room_id bigint, p_query text)
RETURNS TABLE (msg_id bigint)
LANGUAGE sql
STABLE
AS $$
    SELECT g.msg_id
      FROM public.mbchatmessages g
     WHERE g.room_id = p_room_id
       AND length(trim(coalesce(p_query, ''))) > 0
       AND strpos(
               lower(concat_ws(' ',
                   g.body,
                   g.file_name,
                   g.contact_phone,
                   g.job_info->>'job_no',
                   g.job_info->>'client',
                   g.job_info->>'work')),
               lower(trim(p_query))) > 0
     ORDER BY g.msg_id DESC
     LIMIT 500;
$$;

GRANT EXECUTE ON FUNCTION
    public.mbchat_rooms(integer),
    public.mbchat_search(bigint, text)
    TO anon, authenticated;

NOTIFY pgrst, 'reload schema';
