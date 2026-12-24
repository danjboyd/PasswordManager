-- Work accounts. `work` says whose account it is at the provider: its address,
-- a space, and the provider's own ID for them.
ALTER TABLE users ADD COLUMN work text UNIQUE;
ALTER TABLE users ADD COLUMN signed_in timestamptz;
-- How to reach the provider, in JSON, or empty. Never its secret.
ALTER TABLE server ADD COLUMN sign_in text NOT NULL DEFAULT '';
-- Sign-ins under way in a browser.
CREATE TABLE sign_ins (
  state bytea PRIMARY KEY,
  browser bytea NOT NULL,
  challenge text NOT NULL,
  app_state text NOT NULL,
  port integer NOT NULL,
  flow text NOT NULL,
  expires timestamptz NOT NULL
);
-- Codes on their way to an app, each good once.
CREATE TABLE sign_in_codes (
  hash bytea PRIMARY KEY,
  challenge text NOT NULL,
  work text NOT NULL,
  label text NOT NULL,
  expires timestamptz NOT NULL
);
