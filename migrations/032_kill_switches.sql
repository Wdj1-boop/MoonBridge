BEGIN;
ALTER TABLE bridge.settings ADD COLUMN IF NOT EXISTS stop_new_tasks boolean NOT NULL DEFAULT false;
ALTER TABLE bridge.settings ADD COLUMN IF NOT EXISTS stop_new_dryrun boolean NOT NULL DEFAULT false;
ALTER TABLE bridge.settings ADD COLUMN IF NOT EXISTS capability_write_kills jsonb NOT NULL DEFAULT '[]'::jsonb;
GRANT UPDATE(stop_new_tasks,stop_new_dryrun,capability_write_kills) ON bridge.settings TO mb_runtime;
COMMIT;
