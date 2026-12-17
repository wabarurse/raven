-- 0022 deleted the stored Linear keys (and any other connection row). A data
-- delete cannot be undone by a migration; the schema is unchanged, so there is
-- nothing to restore here. Reconnect by hand if the feature ever returns.
SELECT 1;
