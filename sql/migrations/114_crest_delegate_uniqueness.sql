-- A crest is worn in one slot, not two.
--
-- crest_delegate_slots is keyed on (user_id, slot), which says a slot holds one
-- crest but never said a crest holds one slot. So SetCrestDelegateSlot happily
-- wrote the same crest into slot 0 and then slot 1, and the client drew the
-- emblem twice. An operator reported that as "it gave me the crest twice" on
-- 2026-09-12, one second apart in the log:
--
--   16:30:48.087  slot 0 -> 3004
--   16:30:49.493  slot 1 -> 3004
--
-- The server now moves a crest out of its old slot when it is set into a new
-- one, which is what a player dragging an emblem expects and what 0x134F can
-- already express - it carries the whole three-slot vector and CShell clears
-- its own before parsing, so the vacated slot arrives empty on its own.
--
-- This file is the other half: the constraint that makes the duplicate
-- impossible rather than merely unwritten, plus the cleanup for rows that
-- already exist. Both halves have to be replayable, because this deployment
-- has no migration ledger and runs every file on every boot.

-- Keep the lowest slot and drop the rest. Lowest rather than newest because a
-- player who sets the same emblem twice is choosing where it goes, and the
-- earlier slot is the one they still see filled on screen; either is
-- defensible, and picking one deterministically is what matters.
DELETE FROM crest_delegate_slots AS duplicate
USING crest_delegate_slots AS keeper
WHERE duplicate.user_id = keeper.user_id
  AND duplicate.crest_id = keeper.crest_id
  AND duplicate.slot > keeper.slot;

CREATE UNIQUE INDEX IF NOT EXISTS crest_delegate_slots_one_slot_per_crest
    ON crest_delegate_slots (user_id, crest_id);

COMMENT ON INDEX crest_delegate_slots_one_slot_per_crest IS
    'A crest occupies one delegate slot. Without this the same emblem could be '
    'written into two slots and the client would draw it twice.';
