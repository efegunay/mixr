# Mixr: notes for Codex

Mixr is a macOS menu bar audio mixer (Core Audio) with a local control API used by deckOS.

## Code Review Rules

- Look harder at the local control API (`Mixr/Control/`): Unix socket for the same user only,
  peer check, and every received value validated (deckOS `docs/security.md` section 8).
- Flag Core Audio calls on the main thread that can block, leaked audio objects or listeners,
  and real-time audio callbacks that allocate, lock or log.
- Flag a changed existing test unless the PR says "Tests: may change".
- Do not comment on style or formatting.
