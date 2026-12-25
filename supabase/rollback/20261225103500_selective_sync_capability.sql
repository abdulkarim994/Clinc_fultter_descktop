-- This removes the read-only handshake only. Already-admitted clients
-- fail closed and retain their scoped data/pending intents.
drop function if exists public.selective_sync_capability_v1();
notify pgrst,'reload schema';
