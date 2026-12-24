-- What the administrator calls someone. Only the administrator sees it.
ALTER TABLE users ADD COLUMN label text NOT NULL DEFAULT '';
ALTER TABLE invitations ADD COLUMN label text NOT NULL DEFAULT '';
CREATE TABLE policy (
  name text PRIMARY KEY,
  value bigint NOT NULL
);
CREATE INDEX items_replaced ON items (replaced) WHERE summary IS NOT NULL;
CREATE INDEX events_what ON events (what, time);
