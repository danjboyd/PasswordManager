-- What the server keeps. It can read none of the entries: `summary` and
-- `secrets` are sealed, and so are the names of devices inside statements.
CREATE TABLE server (
  one boolean PRIMARY KEY DEFAULT true CHECK (one),
  id bytea NOT NULL,
  name text NOT NULL,
  address text NOT NULL,
  -- SHA-256 of the server's own certificate, or empty if it has a public one.
  pin bytea NOT NULL DEFAULT '',
  restores bigint NOT NULL DEFAULT 0
);
CREATE TABLE users (
  id bytea PRIMARY KEY,
  joined timestamptz NOT NULL DEFAULT now(),
  disabled boolean NOT NULL DEFAULT false
);
CREATE TABLE user_statements (
  user_id bytea NOT NULL REFERENCES users ON DELETE CASCADE,
  number bigint NOT NULL,
  hash bytea NOT NULL,
  statement bytea NOT NULL,
  signature bytea NOT NULL,
  PRIMARY KEY (user_id, number)
);
CREATE TABLE devices (
  id bytea PRIMARY KEY,
  user_id bytea NOT NULL REFERENCES users ON DELETE CASCADE,
  signing bytea NOT NULL,
  removed boolean NOT NULL DEFAULT false,
  last_seen timestamptz
);
CREATE INDEX devices_user ON devices (user_id);
CREATE TABLE invitations (
  hash bytea PRIMARY KEY,
  expires timestamptz NOT NULL
);
CREATE TABLE challenges (
  hash bytea PRIMARY KEY,
  device bytea NOT NULL,
  expires timestamptz NOT NULL
);
CREATE TABLE sessions (
  hash bytea PRIMARY KEY,
  device bytea NOT NULL REFERENCES devices ON DELETE CASCADE,
  expires timestamptz NOT NULL
);
CREATE TABLE vaults (
  id bytea PRIMARY KEY,
  number bigint NOT NULL DEFAULT 0,
  hash bytea NOT NULL
);
CREATE TABLE memberships (
  vault bytea NOT NULL REFERENCES vaults ON DELETE CASCADE,
  user_id bytea NOT NULL REFERENCES users ON DELETE CASCADE,
  PRIMARY KEY (vault, user_id)
);
CREATE INDEX memberships_user ON memberships (user_id);
CREATE TABLE items (
  vault bytea NOT NULL REFERENCES vaults ON DELETE CASCADE,
  number bigint NOT NULL,
  log_hash bytea NOT NULL,
  hash bytea NOT NULL,
  revision bytea UNIQUE,
  entry bytea,
  author bytea,
  count bigint,
  body bytea NOT NULL,
  signature bytea NOT NULL,
  summary bytea,
  secrets bytea,
  replaced timestamptz,
  PRIMARY KEY (vault, number),
  UNIQUE (vault, hash),
  UNIQUE (vault, author, count)
);
CREATE TABLE pairings (
  id bytea PRIMARY KEY,
  offer bytea NOT NULL,
  offer_mac bytea NOT NULL,
  answer bytea,
  answer_mac bytea,
  expires timestamptz NOT NULL
);
CREATE TABLE limits (
  key bytea NOT NULL,
  slot bigint NOT NULL,
  count bigint NOT NULL,
  PRIMARY KEY (key, slot)
);
CREATE TABLE events (
  id bigserial PRIMARY KEY,
  time timestamptz NOT NULL DEFAULT now(),
  what text NOT NULL,
  user_id bytea,
  device bytea
);
