# 03 Open questions (round 2)

Round 1's questions are answered or replaced; the answers are in `05-decisions.md`. What is still open:

**Q1. Vocabulary.** Settled: the working names stay (`05-decisions.md` D18).

**Q2. Duplicate instance** (D5, tentative): keep it, given that free placement already places a template anywhere?
Duplicate would also copy the source instance's overrides, which free placement does not.

**Q3. Overrides: whole entity or single settings.** Settled: whole entity (D20).

**Q4. Upstream deletion, move or replacement of an overridden piece.** Settled: move keeps the override, replacement
keeps it where it applies, deletion deletes (D21).

**Q5. Cross-block priority view** (D15): its layout and when it is needed (first version, or later with soft spill
until then).

**Q6. Free placement mechanism** (spike S3): blueprint in the cursor, or a selection tool with a drawn preview.

**Q7. Mirroring scope.** Settled: templates without signals and train stops mirror; moving signals and stops is for a
later version (D22).

**Q8. Where an instance belongs when it is moved** across a block edge by changing its placement: does it change block
(its anchor decides) or stay with the block it was placed in?

**Q9. Scope of the first version**: `00-brief.md` lists a proposal. Anything to add or drop before a plan with phases
and estimates is written?

**Q10. How Commit recognises a moved or replaced piece** (D21 needs it): spike S5 recommends 0-things tags plus
`unit_number`, Fabric move and replace tools, and Commit blocked on anything unclear (`06-spike-results.md`). Seppi
and Max to decide.

## Map variants and overrides

On 2026-11-20 Seppi left map variants open. Fabric has no agreed variant UI or
selection model. For the first playable scope, evaluate whether existing
instance overrides cover the concrete examples, such as using infinity
chests in one setup and steel chests in another. A dedicated variant model
can be decided once a real workflow exceeds what overrides can express.

## Sandbox authoring in a regular game

Keep the Template World as a sandbox for free authoring, even when Fabric is
installed in a regular save. Sandbox stock stays in the Template World.
Committing a template updates instance plans.
On the play surface, building and dismantling use Factorio's normal robot,
material, and logistics rules. Keep Instant build as an explicit sandbox
option for now. Revisit whether to remove it after playtesting. Achievement
compatibility is outside the scope of this item.
