-- The address of the Send to computer page, where that's the only part of the
-- server that the internet can reach. Empty where it's at the server's own.
ALTER TABLE server ADD COLUMN page text NOT NULL DEFAULT '';
