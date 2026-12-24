-- Send to computer: one password on its way to a page, for two minutes at most.
CREATE TABLE sends (
  id bytea PRIMARY KEY,
  key bytea NOT NULL,
  -- The hash of what only the page knows.
  page bytea NOT NULL,
  sealed bytea,
  expires timestamptz NOT NULL
);
