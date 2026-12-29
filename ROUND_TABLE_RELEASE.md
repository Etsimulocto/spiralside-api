# ACT IV · Round Table integration (review only)

The Round Table reuses existing confirmed SpiralSide accounts. Host creation is
allowlisted by account UUID, and invitations expire after 24 hours, can be revoked,
are single-use, and can be claimed only by the verified **account email** selected
by the host. The database stores a SHA-256 digest, never the raw invite token.
There is no second login and no migration of staging users, test passwords, or messages.

## First rollout: human chat only

The existing site's credit writers read balances/counters and then overwrite them.
Concurrent room + legacy chat/other paid actions could overwrite a reservation or
refund. Leave `allow_ai=False` in production. The crew seats are visible but not
clickable, and the server rejects crew calls before reaching the database or model.
Human messages do not touch usage or model APIs. Later, move all affected writers to
atomic updates/reservations and run concurrency tests before enabling crew replies.

## Release gate / rollback

The feature branch is not connected to the temporary stage deployment. Do not
merge or deploy without a separate production review.

1. Verify actual production `public.user_usage` schema and its unique user_id
   constraint (read-only). Verify the production service role and current
   authentication flow. Check existing backups / establish rollback point.
2. Review and apply the additive migration `migrations/001_roundtable.sql` to the
   production database only after approval. No legacy rows or tables are edited.
   Confirm browser roles cannot read rt_* or execute rt_command.
3. Deploy backend while disabled (`ROUNDTABLE_ENABLED=0`). Then set
   `ROUNDTABLE_CREATOR_IDS` to the **production** host's authenticated UUID, not a
   staging UUID, and `ROUNDTABLE_ENABLED=1`. Do not publish UUIDs or emails in code.
4. Verify authenticated /roundtable/config, unauthorized access rejection, and
   human-only send (no usage change). Deploy the paired frontend branch.
5. Test two existing signed-in accounts (host and guest), wrong-account link denial,
   phone layout, close/reopen and signout isolation. Use harmless messages.
6. To roll back, set ROUNDTABLE_ENABLED=0 and restore previous frontend/backend
   build. Do not DROP private tables; preserve data for explicit retention decisions.

## Tests (synthetic only)
* `python tests/test_roundtable.py`: fake auth/RPC/provider, including hard production
  AI disable and no reservation on denied calls.
* `node tests/roundtable_database.mjs`: PGlite with synthetic auth and usage schema.
  Install @electric-sql/pglite for test only. Actual production schema is unverified.
* Paired frontend browser test uses synthetic session and mock API, actual shell/tab
  switch and room client. Real existing-account guest join still requires live test.

Closed rooms preserve transcripts but cannot be reopened or inherited by new guests.
Not end-to-end encrypted. Room messages are stored by SpiralSide; potential later
crew calls transmit only shared transcript and host note to OpenAI, never personal
vaults or account-specific private conversation. No automatic model calls.
