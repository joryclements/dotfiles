---
description: Review a PR with Claude Code's own /code-review, then follow up and post from pi
argument-hint: "[low|medium|high (default)|xhigh|max] <PR url|number|branch> [--max-findings <n|all>] [--include-nits] [--include-pre-existing]"
---
Run Claude Code's built-in `/code-review` for: `$ARGUMENTS`

The point is the exact same review engine as Claude Code. Do not review the PR
yourself before step 3, and do not rewrite or add findings in the report.

1. **Arguments.** Drop `--comment` if present: pi posts, after the user says
   yes (step 5). If the arguments contain `ultra`, stop and say it runs only in
   an interactive Claude Code session. If no level (`low`, `medium`, `high`,
   `xhigh` or `max`) comes first, put `high` first. Pass every other argument
   through unchanged, in the same order.

2. **Run it.** From the root of the PR's repository (the current checkout when
   it is that repo), run, with a timeout of at least 30 minutes:

   ```bash
   mkdir -p tmp && claude -p "/code-review <arguments>" > tmp/cc-code-review.md 2> tmp/cc-code-review.err
   ```

   A high-level review takes several minutes. If the exit code is not 0 or the
   output is empty, show `tmp/cc-code-review.err` and stop.

3. **Report.** The output is a JSON array of findings (`file`, `line`,
   `summary`, `failure_scenario`, `severity`). Show it as a numbered list,
   most severe first, one entry per finding:
   - severity, `file:line`
   - the summary, then the failure scenario, kept to their meaning
   Then say that the findings come from Claude Code's `/code-review`, which
   reads the code and does not run it. If the output is not JSON, show it as is.

4. **Follow-up.** Answer questions about the findings by reading the code. To
   test a finding, ask the user first, then run it; label each finding as
   "read only" or "tested" from then on.

5. **Posting.** Only when the user asks:
   - Draft every comment. Start each posted comment and the review body with
     `JoryBot 🤖`. Phrase findings as questions to the author where the author's
     intent decides the answer. Use the most specific level: inline on the
     line, else file-level, else the review body.
   - Show the exact texts, the target of each, and the review event (approve,
     comment, or request changes) in one table. Wait for a yes.
   - Post them as one review with `gh api repos/<owner>/<repo>/pulls/<n>/reviews`
     (inline comments in `comments[]`, with `path`, `line` and `side: RIGHT`).
     Check each line exists in the diff first; if not, move that comment to
     the review body.
   - Share the review URL after posting.
