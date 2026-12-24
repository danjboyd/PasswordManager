-- Vaults with several people in them. Whoever was ever in one signed parts of
-- its log, so their lists of devices are still needed to check it.
CREATE TABLE vault_people (
  vault bytea NOT NULL REFERENCES vaults ON DELETE CASCADE,
  user_id bytea NOT NULL REFERENCES users ON DELETE CASCADE,
  PRIMARY KEY (vault, user_id)
);
CREATE INDEX vault_people_user ON vault_people (user_id);
INSERT INTO vault_people SELECT vault, user_id FROM memberships;
-- Company recovery may let someone in, but gets no contents itself.
ALTER TABLE memberships ADD COLUMN recovery boolean NOT NULL DEFAULT false;
-- The log number a change's author had seen, if that agreed with this log.
ALTER TABLE items ADD COLUMN seen bigint NOT NULL DEFAULT 0;
-- Bytes a person has added, so that one can't fill the disk for all.
ALTER TABLE users ADD COLUMN stored bigint NOT NULL DEFAULT 0;
