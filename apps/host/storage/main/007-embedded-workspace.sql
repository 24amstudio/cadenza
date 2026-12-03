PRAGMA foreign_keys = ON;
BEGIN IMMEDIATE;

INSERT INTO paired_remotes(remote_id, display_name, credential_reference, paired_at_ms)
VALUES('61fd326a-5f4c-47a8-9b32-d79a1915b1e4', 'Cadenza Host', 'embedded.workspace', 0);

PRAGMA user_version=8;
COMMIT;
