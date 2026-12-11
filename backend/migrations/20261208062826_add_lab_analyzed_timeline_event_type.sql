BEGIN;

DO $migration$
DECLARE
    current_definition text;
    old_definition constant text := $old$CHECK ((event_type = ANY (ARRAY['onboarding_completed'::text, 'profile_updated'::text, 'symptoms_logged'::text, 'complaint_added'::text, 'lab_uploaded'::text, 'biomarkers_extracted'::text, 'protocol_generated'::text, 'weekly_checkin_submitted'::text, 'adherence_updated'::text, 'insight_created'::text, 'red_flag_triggered'::text, 'notification_sent'::text, 'integration_synced'::text])))$old$;
    new_definition constant text := $new$CHECK ((event_type = ANY (ARRAY['onboarding_completed'::text, 'profile_updated'::text, 'symptoms_logged'::text, 'complaint_added'::text, 'lab_uploaded'::text, 'biomarkers_extracted'::text, 'lab_analyzed'::text, 'protocol_generated'::text, 'weekly_checkin_submitted'::text, 'adherence_updated'::text, 'insight_created'::text, 'red_flag_triggered'::text, 'notification_sent'::text, 'integration_synced'::text])))$new$;
    constraint_validated boolean;
BEGIN
    SELECT pg_get_constraintdef(c.oid), c.convalidated
      INTO current_definition, constraint_validated
      FROM pg_constraint AS c
     WHERE c.conrelid = 'public.timeline_events'::regclass
       AND c.conname = 'timeline_events_event_type_check'
       AND c.contype = 'c';

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Expected public.timeline_events_event_type_check was not found';
    END IF;

    IF NOT constraint_validated THEN
        RAISE EXCEPTION 'Expected timeline event type constraint to be validated';
    END IF;

    IF current_definition = new_definition THEN
        RAISE NOTICE 'lab_analyzed is already allowed; no change required';
        RETURN;
    END IF;

    IF current_definition IS DISTINCT FROM old_definition THEN
        RAISE EXCEPTION 'Unexpected timeline event type constraint definition; refusing to modify it';
    END IF;

    ALTER TABLE public.timeline_events
        DROP CONSTRAINT timeline_events_event_type_check;

    ALTER TABLE public.timeline_events
        ADD CONSTRAINT timeline_events_event_type_check
        CHECK (event_type = ANY (ARRAY[
            'onboarding_completed'::text,
            'profile_updated'::text,
            'symptoms_logged'::text,
            'complaint_added'::text,
            'lab_uploaded'::text,
            'biomarkers_extracted'::text,
            'lab_analyzed'::text,
            'protocol_generated'::text,
            'weekly_checkin_submitted'::text,
            'adherence_updated'::text,
            'insight_created'::text,
            'red_flag_triggered'::text,
            'notification_sent'::text,
            'integration_synced'::text
        ]));
END
$migration$;

COMMIT;
