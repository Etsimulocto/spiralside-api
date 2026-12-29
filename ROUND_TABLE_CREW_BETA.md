# ACT IV: Capped crew beta

User approved a host-sponsored limit of ten explicitly summoned OpenAI requests
per host per UTC day. This is a separate beta budget, not a deduction of existing
SpiralSide credits. No automatic replies and no retries, including failed
provider attempts; closing/recreating a room does not reset the host cap.

## Privacy
A human-only send stays in the room database and is never selected for the model.
For an explicit crew summon, its author checks a disclosure box, and only that
message plus up to four earlier completed crew-only exchanges are included.
Room notes, private canon, vaults and normal chat history are not retrieved.
One response is shared in the room. The target is the selected core character,
one combined core-crew response, or an individual Order mentor. Character cache
is public persona data only, capped at 500 characters per selected persona.
The provider output is bounded to 500 completion tokens.

## Deploy / stop
Apply additive transaction `migrations/002_roundtable_crew_beta.sql` only after
confirming the two existing room tables and no conflicting AI objects. Verify
RLS and no anon/authenticated access to the two new tables or RPC. Existing
human-only schema and user_usage are untouched. Publish backend with
`ROUNDTABLE_AI_ENABLED` unset, then set it to 1 on the already running
SpiralSide service; existing host allowlist and provider key stay unchanged.
No key is copied into frontend, source or a new service.
Publish paired frontend. For shutdown set ROUNDTABLE_AI_ENABLED=0; human chat
continues. No database rows need to be deleted. Failed AI attempts consume one
daily attempt, so repeated failure cannot lead to unlimited paid calls.

## Acceptance
27 existing database checks + 25 additional beta checks (PGlite, no credit table).
3 existing and 6 new HTTP test groups with fake auth, database and model; no real
provider calls in tests. Browser mock test in both beta-enabled and disabled
modes includes desktop, phone, explicit per-send sharing, a shared response, and
human-only chat regression. After deployment have each user choose a crew seat
and summon with harmless test content. Do not post as a human on their behalf.
