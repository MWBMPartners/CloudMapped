# Standing directives

How the owner wants work run here. These sit above convenience and below the
brief's non-negotiables (§254–§257).

## Work autonomously, but surface questions early

Keep moving. Do not stop after each block to ask permission to continue.

**Surface questions before you need the answers**, not at the moment you become
blocked — that way the answer arrives while other work is still in flight. Batch
them where you can. If you hit an open gate mid-task, do everything that does not
depend on it, then ask.

If usage limits are reached, pause and resume where you left off rather than
degrading the work to finish faster.

## Prefer being right to being fast

GIRFT — get it right first time (§2, §260). Understand before implementing;
check the actual current APIs rather than recalling them; design the failure
behaviour and the tests before the happy path.

This does not mean avoiding iteration. It means not shipping a guess.

## Verify, do not assert

Run the command and paste the output. Test the negative case, not just the
positive one — a gate that never fails is worse than no gate, because it reports
success. When a reviewer disagrees with you, check the code before deciding who
is right; when they are right, fix it and record it.

## Do not invent facts about the estate

Claims about sibling repositories must come from something actually read. The
brief itself contains several premises the survey contradicted — it is
authoritative about *intent*, not about the current state of other codebases.

## Say what is not done

Report what was skipped, what is blocked and what is uncertain. Scaling work
down is the owner's call. A confident summary that hides a gap costs far more
than the gap did.

Never describe unbuilt things as built.
