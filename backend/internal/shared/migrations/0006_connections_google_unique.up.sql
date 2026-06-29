-- Personal app, single Google account: reconnecting should replace the
-- existing connection (via ON CONFLICT upsert) rather than create a duplicate.
CREATE UNIQUE INDEX connections_google_unique_idx ON connections(application) WHERE application = 'google';
