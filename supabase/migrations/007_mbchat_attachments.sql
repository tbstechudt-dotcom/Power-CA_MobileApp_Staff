-- =====================================================
-- Staff chat: document, photo and phone-contact attachments.
--
-- Files go to the existing public Storage bucket "attachments" under
-- chat/<room_id>/... (the same bucket the work log uses). A message can be
-- a file with an optional caption, so body may be empty when file_url is set.
-- A shared phone contact is file_type = 'contact' with the name in
-- file_name and the number in contact_phone (no file_url).
-- Run after 006_mbchat.sql. Safe to run more than once.
-- =====================================================

ALTER TABLE public.mbchatmessages
    ADD COLUMN IF NOT EXISTS file_url  text,
    ADD COLUMN IF NOT EXISTS file_name character varying(200),
    ADD COLUMN IF NOT EXISTS file_size bigint,
    ADD COLUMN IF NOT EXISTS file_type character varying(10),   -- 'image', 'document' or 'contact'
    ADD COLUMN IF NOT EXISTS contact_phone character varying(40);

ALTER TABLE public.mbchatmessages DROP CONSTRAINT IF EXISTS mbchatmessages_body_chk;
ALTER TABLE public.mbchatmessages
    ADD CONSTRAINT mbchatmessages_body_chk
    CHECK (length(body) <= 4000 AND (length(trim(body)) > 0 OR file_url IS NOT NULL OR contact_phone IS NOT NULL));

-- Chat list preview: show the file for attachment-only messages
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

NOTIFY pgrst, 'reload schema';
