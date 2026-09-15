-- WAB-217: Linear connections. Unlike Google (single account, upsert on
-- application), a user may connect several Linear accounts — one per
-- workspace and Linear user. `workspace` is the workspace's URL key (the
-- `linear.app/<workspace>/…` segment, used to pick the right account when a
-- note links to an issue) and `account_id` the Linear user id; reconnecting
-- the same account replaces its key instead of adding a duplicate row.
ALTER TABLE connections
    ADD COLUMN workspace  TEXT,
    ADD COLUMN account_id TEXT;
CREATE UNIQUE INDEX connections_linear_account_idx
    ON connections(workspace, account_id) WHERE application = 'linear';
