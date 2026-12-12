# Consumer setup

How a repo adopts the ceremony — bootstrap for a greenfield repo, a
conversion checklist for a repo carrying its own copy of the machinery,
and the policies that keep either honest afterwards. The doctrine (what a
release *is*, the doors, the guards, the drill) lives in
[../README.md](../README.md); this guide is the how-to. It is meant to be
sufficient on its own: a conversion executed from this guide should need
zero out-of-band knowledge, and gaps found while converting are filed as
edits to this guide (#12).

## Prerequisites

- **Repo shape**: work lands on a `main` default branch by PR; fork PRs
  are fine — the merge door rides `push` to `main`, never `pull_request`
  ([release.yml](../.github/workflows/release.yml#L70-L74), box#97), and
  the label read goes through the API
  ([lib/facts.sh](../lib/facts.sh#L88-L101)), so the ceremony never needs
  the PR's own context. No PAT, no secrets: every permission the flow uses
  is the caller-declared `GITHUB_TOKEN` grant.
- **Carry the release caller with the doctrine mirror**:
  `.github/workflows/release.yml` contains the single `uses:` line whose ref
  `docs-sync` reads to verify `.ceremony/`, so one pin governs machinery and
  doctrine instead of creating a second thing to bump. A repository that
  publishes no artifact still carries this caller: the pin lives here and the
  artifact hook is optional.
- **Pick the version backend**: `file` (a `VERSION` file — box, rig,
  incubator) or `package-json` (the `version` field, lockfile kept in sync
  on the post-release bump — cast). This is the workflow's one input; the
  full configuration surface of the ceremony is enumerated in
  [#1](https://github.com/heavy-duty/ceremony/issues/1) ("The
  configuration axes").
- **The `release` label must exist** before the first ceremony PR — it is
  the merge door's declared-intent read
  ([lib/facts.sh](../lib/facts.sh#L88-L101)). Bootstrap it via the labels
  housekeeping caller's `workflow_dispatch`
  ([Housekeeping caller](#housekeeping-caller)), or create it by hand,
  matching the core table
  ([actions/labels-reconcile/labels-reconcile.sh](../actions/labels-reconcile/labels-reconcile.sh#L369)):

  ```sh
  gh label create release --color 0E8A16 \
    --description "Release flow and version/packaging work"
  ```

## On-board a fleet-worked repo

The ordinary bootstrap paths below assume a human can land the first PR. A
repo the fleet will work has an earlier gate: **its queue taxonomy must exist
before the repo enters the fleet registry.** The taxonomy is normally created
by a dispatch in a workflow that a builder still has to land, but that builder
cannot claim the bootstrap issue until the queue labels exist. Resolve that
bootstrap-order problem explicitly: the operator hand-creates the minimum
set, the builder lands labels automation, the operator dispatches it, and only
after verifying the full taxonomy adds the repo to `repos.txt`.

The minimum hand-created set is `ready`, `release`, `claimed`, `blocked`,
`epic`, and `state:needs-human`. Do not retype their colors or descriptions.
Read the complete canonical rows from `core_label_rows()` at the same ceremony
ref the new repo will pin, then use those rows for the hand-created labels:

```bash
repo=OWNER/REPO
ceremony_ref=X.Y.Z # replace with the exact tag this repo will pin
minimum='^(ready|release|claimed|blocked|epic|state:needs-human)$'

gh api "/repos/heavy-duty/ceremony/contents/actions/labels-reconcile/labels-reconcile.sh?ref=${ceremony_ref}" \
  --jq .content | base64 --decode |
  awk -F '|' -v minimum="$minimum" '
    /^core_label_rows\(\) \{/ { in_function = 1; next }
    in_function && /^  cat <<.*EOF/ { in_rows = 1; next }
    in_rows && /^EOF$/ { exit }
    in_rows && $1 ~ minimum { print }
  ' |
  while IFS='|' read -r name color description; do
    gh label create "$name" --repo "$repo" --color "$color" \
      --description "$description" --force
  done
```

`state:needs-human` belongs in a *minimum* set for a reason: it is the one
state label the PR author sets by hand at handoff, and it is exactly what the
operator notifier sweeps for. Without it, the first PR can become mergeable
without telling anybody that the human now owns the move.

With those six labels present, a builder can claim and land the bootstrap
below, including the housekeeping caller and `.github/labels.conf`. Immediately
after that PR merges, dispatch the housekeeping caller with taxonomy bootstrapping
enabled and wait for that exact run to succeed:

```bash
me="$(gh api /user --jq .login)"
dispatched_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
gh workflow run housekeeping.yml --repo "$repo" -f bootstrap=yes
run_id=
for attempt in {1..12}; do
  run_id="$(gh api -X GET \
    "/repos/$repo/actions/workflows/housekeeping.yml/runs" \
    -f event=workflow_dispatch -f "created=>=$dispatched_at" \
    -f per_page=100 |
    jq -r --arg me "$me" \
      'first(.workflow_runs[] | select(.actor.login == $me) | .id) // empty')"
  [ -z "$run_id" ] || break
  sleep 5
done
test -n "$run_id" || { echo "labels bootstrap run did not appear" >&2; false; }
gh run watch "$run_id" --repo "$repo" --exit-status
```

**The resolver discriminates on `actor.login`, and nothing weaker does.**
The trigger job dispatches the sweep too, so a repository with any traffic
at all has other `workflow_dispatch` runs of this same workflow landing in
the same window. Measured on a trafficked board on 2026-08-27: of 100
`workflow_dispatch` runs that day, 98 were the trigger job's and 2 the
operator's. `--event workflow_dispatch … --limit 1` therefore takes
whichever run is newest and reports its conclusion as yours, and `gh run
list -u <login>` does not narrow it either — `-u` filters
`triggering_actor`, which is the operator's login on the trigger job's
dispatches as well. Only `actor.login` separates the two, and only the REST
representation carries it: `gh run list --json` has no actor member to
select (#505).

Do not treat six familiar-looking labels as proof that the dispatch ran.
Verify the repository contains every core row declared at the pinned ref:

```bash
expected="$(gh api "/repos/heavy-duty/ceremony/contents/actions/labels-reconcile/labels-reconcile.sh?ref=${ceremony_ref}" \
  --jq .content | base64 --decode |
  awk -F '|' '
    /^core_label_rows\(\) \{/ { in_function = 1; next }
    in_function && /^  cat <<.*EOF/ { in_rows = 1; next }
    in_rows && /^EOF$/ { exit }
    in_rows { print $1 }
  ' | sort)"
actual="$(gh label list --repo "$repo" --limit 1000 --json name \
  --jq '.[].name' | sort)"
missing="$(comm -23 <(printf '%s\n' "$expected") <(printf '%s\n' "$actual"))"
test -z "$missing" || { printf 'missing core labels:\n%s\n' "$missing" >&2; false; }
```

The first bootstrap dispatch also removes GitHub's six retired defaults:
`duplicate`, `invalid`, `question`, `wontfix`, `help wanted`, and
`good first issue`. That deletion is expected; `question` is a discussion in
this flow, and the other five are likewise outside the shared taxonomy.

Only after the successful run and the full-taxonomy comparison may the
operator add the repository to the fleet's `repos.txt`. Pointing the fleet at
it earlier turns a missing label from a setup omission into a partially
mutated claim that the builder cannot repair.

### The doctrine ref before a pin exists

A governed repo answers "which ceremony rules govern me?" with its pin:
`AGENTS.md` routes every role to `.ceremony/`, and `docs-sync` verifies that
mirror against the single `uses:` ref in `.github/workflows/release.yml`. One
pin, one ref. A fleet-worked repository that carries neither half — no
`.ceremony/` mirror and no workflow caller, so no pin — has no such ref, and
an instruction to read ceremony directly names none.

**A fleet-worked repository with no ceremony pin reads doctrine at the latest
published ceremony release tag, never at `main`.** The reason travels with the
rule: every other board in this fleet runs at a released tag, so a rule that
has not shipped should not reshape an unpinned board that no other agent is
reading the same way. Two agents given the same instruction on the same day
otherwise resolve it differently, and unshipped doctrine both adds and removes
work depending on which board it lands on (#548).

**The latest release is the newest published, non-draft, non-prerelease
release** — not the newest tag, which may be a prerelease or a tag no release
was cut from, and not what `VERSION` holds on the default branch, which names
the version being prepared rather than one that has shipped. Resolve it:

```sh
gh release view --repo heavy-duty/ceremony --json tagName -q .tagName
```

With no tag argument `gh release view` returns the repository's latest
release, which is the same read as the releases API's
`/repos/heavy-duty/ceremony/releases/latest`. Read the whole vendored
doctrine set at that tag — the files `docs/VENDORED.txt` declares — not a
mixture of refs. The rule governs only while the pin is
absent: once the repository carries one, the pin is the ref,
[as it is everywhere else](#version-pinning).

## Bootstrap a new repo

The greenfield path (incubator's, #16) — the repo never owns a copy of
the machinery at all:

1. **`VERSION` at `X.Y.Z-dev` — never bare.** A first version that never
   carried `-dev` hits the decide table's refuse row and has to ship by
   the tag door (the known first-release edge, cast#111;
   [lib/decide.sh](../lib/decide.sh#L70-L74)). Bootstrapping at `-dev`
   keeps the repo clear of it entirely. (`package-json` backend: the
   `version` field, same rule.)
2. **An armed changelog: a `CHANGELOG.md` preamble plus `changelog.d/`.**
   The changelog file starts as preamble only — no section; the first
   release writes the first one. The fragments directory beside it is the
   arming (#112): it carries a `README.md` marker naming the assembler and
   the doctrine — take ceremony's own
   [changelog.d/README.md](../changelog.d/README.md) at the pin — which is
   what keeps the directory tracked while it holds no fragments and what
   `changelog-armed` asserts. Every behavior-change PR then writes
   `changelog.d/<issue>.md` ([The changelog rule](#the-changelog-rule));
   the release PR assembles the section
   ([Assembling a release section](#assembling-a-release-section)).

   Fragment mode is available at `0.2.0` and later, and not in `0.1.0`.
   A consumer pinned to `0.1.0` bootstraps the legacy shape instead — the
   preamble plus an empty `## Unreleased` section for entries to land
   under — and converts on the pin bump to `0.2.0` or later; never mix
   refs to adopt it early.
3. **`drills/README.md`** defining what a drill *means* in this repo —
   each repo names its own
   ([the drill doctrine](../README.md#the-drill-doctrine)). Plain
   `drills`, not a dot-directory
   ([drill-recorded.sh](../actions/drill-recorded/drill-recorded.sh#L49-L52)).
4. **`.github/workflows/release.yml`** — the caller, verbatim from
   [Release workflow](#release-workflow) below.
5. **CI guard steps** in the repo's `ci.yml`:

   ```yaml
       - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
         with:
           # changelog-monotonic and changelog-assembled compare HEAD
           # against the merge base; a checkout that cannot resolve it is
           # a hard failure in CI, not a skip (a guard that can quietly
           # stop guarding is the failure shape these checks exist to
           # refuse).
           fetch-depth: 0
       - uses: heavy-duty/ceremony/actions/changelog-armed@<pinned-tag>
       - uses: heavy-duty/ceremony/actions/changelog-monotonic@<pinned-tag>
       # changelog-assembled is available at 0.2.0 and later, not in
       # 0.1.0. Adopt this step with the pin bump to 0.2.0 or later;
       # never mix refs. Green NOTICE on every non-release PR; on a
       # release PR it asserts the stamped section is exactly the
       # fragments it consumed.
       - uses: heavy-duty/ceremony/actions/changelog-assembled@<pinned-tag>
       - uses: heavy-duty/ceremony/actions/drill-recorded@<pinned-tag>
       # runner-isolated is available at 0.2.0 and later, not in 0.1.0.
       # Adopt this step with the pin bump to 0.2.0 or later; never mix
       # refs.
       - uses: heavy-duty/ceremony/actions/runner-isolated@<pinned-tag>
       - uses: heavy-duty/ceremony/actions/sha-pinned@<pinned-tag>
       # runner-lanes: adopt with the pin bump to the first release that
       # carries it; never mix refs.
       - uses: heavy-duty/ceremony/actions/runner-lanes@<pinned-tag>
   ```

   `changelog-armed` and `drill-recorded` take
   `version-source: package-json` where that is the backend; every guard's
   inputs and defaults are in its `action.yml`
   ([actions/](../actions/)). Adopting the agent team flow adds the
   `docs-sync` step ([below](#adopting-the-agent-team-flow)).

   `sha-pinned` enforces the vendored rule that third-party actions and
   reusable workflows use a full lowercase commit SHA followed by a readable
   trailing comment. Adopt it only after pinning every existing reference,
   then add the guard in that same PR: adding the step first merely makes the
   known sweep red. Its two scan inputs are `workflows-dir` (default
   `.github/workflows`, direct `*.yml`/`*.yaml` children) and `actions-dir`
   (default `.github/actions`, one-level `*/action.yml`/`*/action.yaml`). A
   repo that keeps composite actions at `actions/`, as ceremony does, passes
   `actions-dir: actions`. Both directories may be absent. The scan is
   deliberately non-recursive, so workflow fixtures nested elsewhere do not
   become shipping policy by accident.

   Local `./` references and references owned by `GITHUB_REPOSITORY`'s owner
   are exempt. The latter keeps ceremony's one-release-pin model intact; use
   `first-party-owner` only to override that derived owner. With neither a
   repository value nor an override, no owner is exempt. The guard performs
   no network lookup and cannot judge whether a publisher is established;
   `docker://` references also remain outside it because image digests use a
   different syntax.

   Pin the commit a release tag ultimately names, not an annotated tag object.
   Inspect the ref first, then dereference when its object type is `tag`:

   ```sh
   gh api /repos/O/R/git/ref/tags/vX --jq .object
   gh api /repos/O/R/git/tags/<tag-object-sha> --jq .object
   ```

   The second command is required only for an annotated tag; its returned
   commit SHA is the value that belongs after `@`. `actions/delete-package-versions@v5`
   is a worked example where pinning the tag object's SHA would look plausible
   but name the wrong object. The trailing comment may be `# v4`, a full
   semantic version, or a date—the guard requires useful text but cannot
   prove that prose true.

   `runner-lanes` checks the two lane rules where a consumer splits work
   across runner lanes. Jobs on the **untrusted** lane declare
   read-only `permissions:` (job level, or workflow level when the job sets
   none), reference no secret but `GITHUB_TOKEN`, and set no
   `environment:`: an untrusted guest must hold nothing worth stealing. Jobs
   on the **deploy** lane run bare `run:` steps only — no `uses:` (checkout
   included), no `container:`/`services:`, no `docker` — because anything
   that pulls code or writes images fills or poisons the one persistent
   guest. A job's lane is read from `runs-on:` either way it is routed: a
   literal label (`untrusted-labels`, `deploy-labels`; defaults cover
   today's `untrusted`/`pr-runner`/`deploy-runner` and gig's `gig-*`
   labels) or a lane variable (`untrusted-vars`, `deploy-vars`; defaults
   `LANE_UNTRUSTED`, `LANE_UNTRUSTED_*`, `LANE_TRUSTED_DEPLOY`) written as
   `runs-on: ${{ vars.LANE_UNTRUSTED }}`. A reusable-workflow caller is
   classified by its `runner` input (`runner-inputs`); a local callee is
   followed one level, and a deploy-lane caller of a remote callee fails,
   since its steps cannot be read. The trusted lane is not checked. The
   guard needs `yq` (v4) and `jq` on the runner; the action's description
   lists what it cannot see.

   `runner-isolated` asserts that no workflow file which **executes
   PR-authored code** names a self-hosted runner you have not vouched
   for — such a file runs the branch's code, and unreviewed fork code
   must never execute on your own hardware
   ([#58](https://github.com/heavy-duty/ceremony/issues/58)). A file
   executes PR-authored code when it is `pull_request`-triggered,
   always, or when it is `pull_request_target`-triggered **and** checks
   out a PR ref — base-branch privileges running PR-authored code, the
   shape the guard was blind to until `0.7.2` (#395). A
   `pull_request_target` file that checks out no PR ref executes none of
   it and passes however it is routed. Self-hosted labels are read from
   `runs-on:` and from `with:` input values alike — quoted, flow or
   block-scalar (`runner: |`) — each value judged on its own: two inputs
   passed on one line are two runners, and vouching for one of them does
   not vouch for the other, at any nesting depth. A value is read to its
   own closing bracket, so a mapping or list written across several
   lines is scanned like any other, and a quoted scalar is opaque: a
   bracket or comma inside quotes is that value's text, not its end. It
   is read wherever it begins, too: a value written on the line
   **after** its key — a flow list or mapping, or a plain or quoted
   scalar such as a wrapped `'["self-hosted","ci-runner"]'` — is that
   key's value as much as a `- …` list is, and so is a block mapping under
   `runs-on:`: its `labels:` key is the runner spec's label set, read in
   both of that key's own spellings, while the mapping's other keys
   contribute nothing and close nothing, so a `group:` above the `labels:`
   does not hide it. The surviving gap is the `group:` key itself: it
   selects no label fragment, so a group named `self-hosted` with no
   `labels:` key beside it passes (#402). A plain scalar that **folds** onto further
   lines is read on its first line only, which it always was: it is the
   one value that spans lines with no bracket, quote or block indicator
   to follow, and it can only name a label containing spaces.
   An **alias** is its anchor's value — a
   `runner: *runner-input` passes the labels `&runner-input` names and
   is judged on them, and the anchor is found wherever the line writes
   one, inside a flow collection included — while a `*name` inside a
   **quoted** scalar is that scalar's own text and not an alias at all.
   A
   comment is the other way round — it is never part of a value, ends
   with its own line and closes nothing, so a `}` written inside one
   leaves the collection open and the labels below it are still read,
   and it may begin anywhere YAML lets one begin: after a space, after a
   `{`, `[`, `,`, `]` or `}` **in flow context**, or after a quoted
   scalar's closing quote. A `#` is part of a value only where it
   continues a plain scalar (`ci#runner`, and `a,#b` in block context,
   where a `,` may sit in one) or sits inside a quoted one. Every
   input's value is
   read this way whatever the key is called, so prose passed to a
   reusable workflow by a PR-code file is reported as a label set —
   documented rather than narrowed, which
   [discussion #403](https://github.com/heavy-duty/ceremony/discussions/403#discussioncomment-17996195)
   ruled on 2026-08-13: the callee names its own inputs and this guard
   never opens that file, so a key allowlist would be a false negative
   sized by somebody else's naming. It
   fires on the PR that first puts PR-authored code on an unvouched
   self-hosted label; the two unblocks are splitting the workflow and
   [vouching for the tier](#vouching-for-a-runner-that-may-execute-pr-code).
   A repo with **no** self-hosted runner still wants it: the guard's
   value is the day somebody adds one.

   This guide documents `main`. A marker is the literal token
   `**unreleased**` immediately followed by its issue citation (for example,
   `(#238)`); whitespace between them may include a line break. A citation is
   mandatory, because a marker the guard cannot trace is a marker it cannot
   prove false. A token inside an inline-code span is a mention, not a marker;
   spans are ignored individually, so unrelated inline code cannot hide one.
   A marker for this repository's own issue uses bare `#N`. Cross-repo
   citations such as `(crew#293)` satisfy the traceability rule but are not
   compared with this repository's release section. The ceremony-only
   `marker-check.sh` guard enforces these rules. The release PR that ships the machinery clears, in that same PR,
   every marker its own assembled section makes false: the section cites its
   issues, each marker cites the same issue, and the release PR's diff is the
   one place both halves are visible at once (#221). If an action does not exist at the
   consumer's pinned tag, adopt it with the pin bump to the first tag that
   carries it; never mix a moving or newer ref into an otherwise exact-pin
   consumer. In particular, `0.1.0` carries `changelog-armed`,
   `changelog-monotonic` and `drill-recorded` plus `docs-sync`, but not
   `changelog-assembled` or `runner-isolated`.
6. **`.github/workflows/housekeeping.yml`** — the
   [housekeeping caller](#housekeeping-caller): the labels automation, the
   sweep, rerun servicing and the body-aware refs guard, one file. The guard
   (`refs-not-closing`, available at `0.6.0` and later) costs no other
   machinery; `edited` is load-bearing for it, because a closing keyword can
   arrive in a body edit after the PR opened, with no push to wake ordinary
   CI. Adopt the caller with the ordinary pin bump; never point
   only this file at a moving or newer ref.
7. **Labels configuration**: `.github/labels.conf` (panel + the repo's
   `scope:*` rows) and `.github/labeler.yml` (the path→scope globs), per
   [Labels automation](#labels-automation). Run the housekeeping caller's
   `workflow_dispatch` once —
   **this bootstraps the taxonomy, `release` label included** — and use it
   again whenever an operator needs a full-board sweep immediately.
8. **The artifact hook** (optional): `.github/actions/release-artifact/`
   per [The artifact hook](#the-artifact-hook). No hook → the source
   tarball is the package.
9. **Record this board in your operator's catalog.** Adopting the ceremony
   makes this repository one of the boards your operator governs, and
   nothing outside it records that it did. A roster re-derived on demand —
   scanning an organisation for the labels caller — is only ever as
   complete as the token running the scan: on `2026-08-30` three fleet
   identities enumerated 82, 41 and 36 of the same 82 repositories, so a
   gate written against that scan was clearable by credential rather than
   by work (#567). The answer is a checked-in list, and a list is only
   worth reading if joining it is part of joining.

   Add this repository to whatever tracked list your operator already
   keeps of the boards it governs. Where the operator keeps none, this is
   the step that creates one: a tracked file naming every governed board,
   in whatever format that repository already reads. No repository and no
   filename is required of you — where the list lives is the operator's
   call, not ceremony's. heavy-duty's own is
   [`catalog.yaml`](https://github.com/heavy-duty/infra/blob/main/catalog.yaml),
   named here as an example and not as a destination for your board; it
   sits in that operator's own state repository, so treat the link as a
   citation rather than as a page to open — nothing this step asks of you
   depends on reading it.

   This is not the fleet's `repos.txt` a second time. That registry
   answers which repositories the fleet *works*, and
   [On-board a fleet-worked repo](#on-board-a-fleet-worked-repo) gates
   entry to it on a verified taxonomy; the catalog answers which boards
   the operator *governs*. A governed board need not be fleet-worked, so
   ticking this step by pointing at `repos.txt` loses exactly the boards
   the census exists to count.

   Skipping this step fails no check; it removes the board from every
   later count. A board absent from the catalog is not enumerated by the
   censuses that a taxonomy change, a pin bump or a label retirement each
   run first — so those land without it, and the omission surfaces only
   when somebody scans by credential again (#576).

From there the flow is the doctrine: ordinary PRs write their fragment,
the ceremony PR makes
[the three stamps](../README.md#what-a-release-is), and the merge ships it:
a human presses by default, or an opted-in sweep presses and dispatches the
release caller with that exact merged head. The machine then transcribes.

## Convert an existing repo

The box/rig/cast path — the repo carries its own copy of the machinery
and hands it over. The conversion PR is release-flow work: label it
`release` if the repo's conventions ask for that, and either way it lands
as a green `NOTICE` no-op on main — the decide table's green rows exist
precisely so the machinery is safe to work on
([lib/decide.sh](../lib/decide.sh#L6-L12)).

- [ ] Replace `.github/workflows/release.yml` with the caller from
      [Release workflow](#release-workflow) — **whole file**, keeping its
      load-bearing comments. Check the result has **one** `push:` key
      carrying both filters: YAML maps are last-key-wins, and a second
      sibling `push:` silently kills a door (rig's review catch).
- [ ] Swap the guard *script* steps in `ci.yml` for the `uses:` steps in
      the bootstrap list above (with `fetch-depth: 0` on the checkout).
- [ ] Replace `labels.yml` (and any refs guard or rerun caller) with the
      [housekeeping caller](#housekeeping-caller), at the same ceremony
      pin as the release caller and CI guard steps; extract
      `.github/labels.conf` from the old reconciler's embedded config —
      the `panel=` roster line and the repo's `scope:*` rows
      ([the format](#labels-automation)). `.github/labeler.yml` stays as
      it is (path globs are inherently repo-specific).
- [ ] Convert the changelog to fragments (requires a pin at the first tag
      carrying fragment mode — not `0.1.0`): move every entry under
      `## Unreleased` to `changelog.d/<issue>.md`, verbatim — the filename
      is derivable from the entry's own `(#N)`, which is the *filename*
      rule and not the whole of what `(#N)` has to satisfy: a moved entry
      also meets the entry rules in
      [The changelog rule](#the-changelog-rule), the 300-character bound
      and the single citation group closing the entry. `## Unreleased`
      prose has not shipped, so an entry that misses either is rewritten
      here rather than carried in — an entry citing several issues folds
      them into its one closing group, `(#61, #62).`, and goes to the file
      for the first cited. Then delete the
      `## Unreleased` heading, and add the `changelog.d/README.md` marker
      ([bootstrap step 2](#bootstrap-a-new-repo)). Published sections stay
      byte-identical; `changelog-monotonic` proves that on the conversion
      PR, and `changelog-armed` refuses a surviving `## Unreleased` the
      moment the directory exists. Rewrite the repo's own contributor
      docs that say "add a line under `## Unreleased`" in the same PR —
      split either way, main lies for as long as the split lasts.
- [ ] Delete the now-shadowed copies — zero shared scripts remain:
      `.github/scripts/release-notes.sh` (box, cast) or
      `release-lib.sh` (rig), `changelog-armed.sh` (box),
      `changelog-monotonic.sh`, `drill-recorded.sh`,
      `labels-reconcile.sh`.
- [ ] Trim the repo's test suite to repo-specific tests: the machinery
      tests go — they live in this repo's `test/` now, run by its CI —
      while the repo's own surfaces stay (box/rig's install-channel halves
      of `test/release.sh`, cast's `install-sh` tests). A machinery test
      *file* goes whole when its subject moved (rig's
      `test/labels-reconcile.sh` sourced the deleted reconciler), and so
      do tests that pin the old workflow's shape — a grep or awk against
      `release.yml`/`ci.yml` internals fails against the caller stub, not
      because the stub is wrong (rig #13's conversion).
- [ ] Sweep the repo's other docs for pointers at the deleted paths —
      `drills/README.md` and any labels doc typically cite the old
      `.github/scripts/*.sh` by path; repoint them at the pinned actions.
      A repo carrying its own copy of a doc the mirror vendors (rig's
      root `LABELS.md`) retires it in the same PR: a hand-maintained
      copy beside a machine-verified mirror is the drift the mirror
      exists to end.
- [ ] Shrink CONTRIBUTING's release section to a pointer at
      [this repo's README](../README.md) plus what is genuinely per-repo:
      the drill meaning (`drills/README.md`), artifact notes, the
      changelog house style if it differs from
      [the portable rule](#the-changelog-rule).
- [ ] Record this board in your operator's catalog — the step
      [bootstrap step 9](#bootstrap-a-new-repo) names, owed here for the
      same reason: a converted repository is a governed board by exactly
      the same test as a bootstrapped one. Add it to whatever tracked list
      your operator already keeps of the boards it governs; where the
      operator keeps none, this is the step that creates one — a tracked
      file naming every governed board, in whatever format that repository
      already reads. No repository and no filename is required of you.
      heavy-duty's own is
      [`catalog.yaml`](https://github.com/heavy-duty/infra/blob/main/catalog.yaml),
      named as an example and not as a destination for your board; it sits
      in that operator's own state repository, so the link is a citation
      and not a page you need to open. This is not the fleet's `repos.txt`
      a second time: that registry answers which repositories the fleet
      *works*, the catalog which boards the operator *governs*, and a
      governed board need not be fleet-worked. A board absent from the
      catalog is not enumerated by the censuses that a taxonomy change, a
      pin bump or a label retirement each run first, so those land without
      it (#576).
- [ ] What stays, per repo, forever: `VERSION` (or the `package.json`
      version), `CHANGELOG.md`, `changelog.d/`, `drills/`, `.github/labeler.yml`,
      `.github/labels.conf`, the optional
      `.github/actions/release-artifact/` — the full kept-vs-moved table
      is in [#1](https://github.com/heavy-duty/ceremony/issues/1).

## Runner routing

The reusable `release.yml`, `labels.yml`, `labels-sweep.yml` and
`ci-rerun.yml` workflows each accept one optional `runner` input and apply it to every job they own.
The value is JSON, even for one label: omit it to keep `ubuntu-latest`, pass
`'"ubuntu-22.04"'` to select another hosted label, or pass
`'["self-hosted","ci-runner"]'` to require both labels on a self-hosted
runner. A bare `ubuntu-latest` is invalid JSON and fails loudly; it never
falls back to the default.

These jobs carry the permissions declared by their callers. In particular,
`labels.yml` runs under `pull_request_target`: it still checks out and
executes no consumer PR code, but its write-scoped token now executes on the
selected hardware. **Route these to a runner isolated from anything the token should not reach — never to a host that is itself part of the deploy path.**
Self-hosted runners do **not** reset state between jobs unless run ephemerally.
Persistent installs therefore need consumer-owned cleanup, at minimum a
scheduled `docker system prune`. **One runner process executes one job at a
time.** A busy consumer needs several runner services. Several services on one
host are enough and require no per-job provisioning.

Keep these runners repo-scoped unless the organization can restrict a runner
group to selected repositories. On GitHub Free, an organization runner in the
Default group is available to every repository, including public repositories
where a fork PR supplies the workflow file and can name the runner label. The
`actions/runner-isolated` guard reads this `runner` input's **value** where
a caller spells it — `0.7.2` (#395) — but it still
does not follow the reusable-workflow call into the callee's own `runs-on:`,
nor resolve a runner group, matrix or expression, so consumers must enforce
this registration and isolation boundary themselves.

incubator's worked example has two guests on one `ci-server` host.
`deploy-box` is the sole guest with the Coolify/tailnet grant.
`ci-box` has no grants and carries the `ci-runner` label. Ceremony jobs go to
`ci-runner`, keeping them off deploy-path hardware and out of the deploy
runner's single-job queue.

### Vouching for a runner that may execute PR code

`actions/runner-isolated` takes one optional input,
`pr-code-runner-labels` — a comma-separated list of runner labels on which
you assert PR-authored code may execute — `0.7.2` (#395). It is empty by
default, and an empty allowlist vouches for nothing: a consumer that passes
nothing keeps the verdict it had on every file that executes PR-authored
code.

That is the input's compatibility claim, and it is deliberately narrower than
"nothing changes". The same release corrects the axis, and the correction
moves one verdict on its own: a file triggered by `pull_request_target` that
names a self-hosted runner but checks out **no** PR ref executes no PR code,
so it stops failing — it needs no allowlist entry and never did. If a pin
bump makes this guard go quiet on a file you expected it to flag, that is the
shape to check first: adding a PR-ref checkout to such a file brings the
failure straight back.

```yaml
      - uses: heavy-duty/ceremony/actions/runner-isolated@<pinned-tag>
        with:
          pr-code-runner-labels: pr-runner
```

**This input is an assertion, not a proof.** Whether a file checks out a PR
ref can be read off the file, so the guard derives it and never asks. Whether
a runner tier is isolated cannot be read off any file, so it is the one thing
left to you — and every assertion is a place the guard can be told something
false. The bar the label carries, all three clauses:

- it **publishes no artifact any trusted job consumes** — no image, package
  or cache that a later privileged job pulls;
- it **holds no credential the job should not have** — no registry login, no
  deploy token, no tailnet membership;
- it **reaches nothing the PR author should not reach** — network position
  included, not just secrets.

A tier that fails any clause is not vouched for by writing it here; it is
merely no longer guarded. `runs-on:` label sets are conjunctions, so naming
one label of a set vouches for the whole set — and naming `self-hosted`
itself vouches for **every** self-hosted tier you own, which is almost never
what you mean. A set is one **value**: where a job or a caller names two
runners — two `with:` inputs on one line, say — vouching for one leaves the
other guarded, and a set spread over `- ` list items, or over the lines of a
`{…}`/`[…]` collection, is read as the one set it is.

**Name the untrusted tier, never the trusted one.** incubator is the worked
example, and the direction of its split is the whole point:

| label | guest | publishes | in `pr-code-runner-labels`? |
|---|---|---|---|
| `ci-runner` | `ci-box` | **yes** — release images to `ghcr.io` | **never** |
| `pr-runner` | `pr-box` | nothing; no registry credential, not a tailnet member | yes |

`ci-runner` is the tier incubator's release seat uses, and it holds the GHCR
push. It is *more* trusted than a hosted runner, which is exactly why
PR-authored code must never be told it may run there. `pr-runner` is the tier
built to be spent: it publishes nothing, so the worst a malicious fork PR
gets is a box that already assumes it is hostile. The failure mode this table
exists to prevent is a reader opting in the runner their release job uses,
because that is the one whose name they know.

## Release workflow

The reusable release workflow implements both doors of the ceremony — the
merge door (merging the `release`-labeled ceremony PR ships it) and the tag
door (a bare `X.Y.Z` tag push as the manual fallback and backfill). The
design essay lives in the workflow's own header comment; the doctrine in
issue #1.

The consumer's **entire** `release.yml`:

```yaml
# category: release
name: release
# Triggers and permissions MUST live here (a called workflow cannot define them):
on:
  # ONE push key, both filters — YAML maps are last-key-wins; a second sibling
  # `push:` silently replaces the first and kills a door (rig's review catch).
  push:
    tags: ["**"]      # every tag — a wrong tag must FAIL the assert loudly,
                      # never be skipped by a shape filter that didn't match
    branches: [main]
permissions:
  contents: write       # tag ref create + release create + the bump push
  pull-requests: write  # decide's label read; the bump-fallback `gh pr create`
  issues: write         # --label on that fallback PR rides the issues API
jobs:
  release:
    uses: heavy-duty/ceremony/.github/workflows/release.yml@<pinned-tag>
    with:
      version-source: file   # or: package-json
```

To route this caller, add one of these lines under its existing `with:` key:

```yaml
runner: '"ubuntu-22.04"'
runner: '["self-hosted","ci-runner"]' # choose one; do not repeat the key
```

To declare a tag namespace that is intentionally not a release, add this line
under the same `with:` key. Omit it to keep the empty default:

```yaml
non-release-namespace: drill/**
```

`version-source` selects `file` (a `VERSION` file — box, rig, incubator) or
`package-json` (the version field, lockfile kept in sync on the post-release
bump — cast). `runner` is the shared scheduling input described above.
`non-release-namespace` is an optional shell glob naming one tag namespace
that is deliberately not a release, for example `drill/**`. It defaults to
empty. A matching non-version tag exits successfully before the tree-version
assertion, release notes, artifact hook, or publication, and logs both the
matched namespace and that no release was created. With the empty default,
every tag follows the pre-existing release-or-loud-failure behavior unchanged.
Everything else a repo might vary is a change to the ceremony itself, made in
this repo, once.

#### Release tracks: several version lines in one repository

A repository that ships two apps on their own versions releases each app as
a **release track**: a directory holding the
app's own `VERSION` (or `package.json`), `CHANGELOG.md`, `changelog.d/` and
`drills/`, released under its own tag prefix. Two inputs name it:

- `path` — the track's directory, relative to the repository root. The
  version source, the changelog and the re-arm all resolve under it. The
  default `.` is the repository's one track, exactly as before.
- `tag-prefix` — prepended literally to the version for the track's tags and
  release names: `admin-` releases `admin-2.1.0`. It starts with a letter
  and holds only letters, digits, `.`, `_`, `/` or `-`. The default, empty,
  keeps bare `X.Y.Z` tags.

Release tracks are available at `0.7.9` and later. Both inputs default to the
repository's one track, so a caller that names neither is unchanged.

Every tag push reaches every track's tag door, so each track declares the
others' tags through `non-release-namespace`.

Call the workflow from **one** caller job, with one matrix leg per track.
Never write a second job with its own `uses:` line: `docs-sync` reads the pin
from the single `uses: heavy-duty/ceremony/.github/workflows/release.yml@<ref>`
line, and refuses two as an ambiguous pin. The legs run one at a time
(`max-parallel: 1`), because each leg's merge door pushes its re-arm to
`main`, and two legs racing that push would leave one of them opening a bump
PR instead. `fail-fast: false` keeps one track's failure from cancelling the
other's release:

```yaml
jobs:
  release:
    strategy:
      max-parallel: 1   # one leg at a time: the re-arm pushes never race
      fail-fast: false  # one track failing never cancels the other
      matrix:
        include:
          - path: .     # the default track: bare tags at the root
            tag-prefix: ""
            non-release-namespace: admin-*
          - path: apps/admin
            tag-prefix: admin-
            non-release-namespace: "[0-9]*"
    uses: heavy-duty/ceremony/.github/workflows/release.yml@<pinned-tag>
    with:
      version-source: file
      path: ${{ matrix.path }}
      tag-prefix: ${{ matrix.tag-prefix }}
      non-release-namespace: ${{ matrix.non-release-namespace }}
```

The version guards take the same `path` input, one step per track:
`changelog-armed`, `changelog-assembled`, `changelog-monotonic` and
`drill-recorded` read that track's files and nothing else. A ceremony PR
stamps one track's `VERSION` and `CHANGELOG.md`; the other track's merge door
sees an ordinary merge on the same push. The assembler is run by hand with
the track's paths: `bin/changelog-assemble 2.1.0 <date> --changelog
apps/admin/CHANGELOG.md --dir apps/admin/changelog.d`.

Keep the merge door on `push` to `main` — never `pull_request`: a
`pull_request` run from a public fork gets a read-only `GITHUB_TOKEN` that
`permissions:` cannot raise (box#97), and every ceremony PR in this org is
cross-repo from a bot fork.

Bootstrap the version at `X.Y.Z-dev`, not bare: a first version that never
carried `-dev` hits the decide table's refuse row and has to ship by the
tag door instead (the known first-release edge, cast#111).

### The artifact hook

If the repository contains `.github/actions/release-artifact/action.yml`,
both doors invoke it — after the tag exists, before `gh release create` —
with the release `version` as input and `RELEASE_ASSETS_DIR` exported.
`RELEASE_TAG` (the tag being published — the version itself on the default
track, `admin-2.1.0` on a prefixed one) and `RELEASE_TRACK_PATH` (the
track's directory, `.` by default) are exported too, so one hook can serve
several release tracks. `version` stays the bare version, so a single-track
hook needs no change.
Contract for hook authors:

- Drop finished files into `$RELEASE_ASSETS_DIR`; every file there is
  uploaded as a release asset.
- Exit non-zero to abort the release.
- The hook owns its own toolchain (checkout is done; install node, docker,
  whatever it needs, itself).

A failed hook leaves the tag created but no release published. Recovery is
the tag door's semantics: fix the cause, then delete and re-push the same
tag (the tag door publishes for it), or run `gh release create` by hand from
a fixed tree. The merge door's nothing-exists assert will refuse a re-run of
the completed merge, by design.

No hook → no assets: for a pure-bash tree, GitHub's source tarball for the
tag IS the package. Worked examples land with the conversions: cast's tgz
build (#15) and incubator's GHCR image push (#16).

Native release-candidate cuts and deterministic rc re-arming are available
at `0.7.0` and later (#322). Adopt them with the ordinary pin bump and
doctrine re-sync; earlier pins do not carry the rc release path.

**[`ceremony-upgrade`](#ceremony-upgrade--the-bump-run-for-you) mechanises
this `0.7.0` crossing**, and crossing it is the whole of the migration: the
release workflow's `workflow_call` inputs are unchanged in name and in
requiredness across this tag, so a caller valid on an earlier pin is valid
here unchanged and the command asks your tree for no edit. The capability
arrives inside the called workflow, which moving the pin already moves.

## Workflow categories

Every workflow file a consumer carries starts with one comment line naming
what kind of work it is:

```yaml
# category: housekeeping
```

| category | the work |
| --- | --- |
| `build` | produces an artifact — an image, a package, a site bundle |
| `test` | proves the tree: suites, linters, the CI floor |
| `release` | the release ceremony's doors — cut, publish, re-arm |
| `deploy` | moves a built artifact onto something running |
| `housekeeping` | bookkeeping about the work rather than the work — labels, sweeps, reruns, ledgers |
| `guard` | a check that refuses a PR or a release on a rule rather than on a test |

The line is the first line of the file, exactly `# category: ` followed by
one word from the table, and a file carries one. A file whose jobs span two
kinds takes the kind of most of its runs: `ci.yml` is `test` even with a
guard step in it, and the housekeeping caller is `housekeeping` though it
carries the refs guard, whose check keeps its own name. Readers — crew,
Fleet World, any dashboard — classify a run by this line and never by a
list of file names, so a new workflow is classified the moment it lands. Every caller stub in this guide carries its
line, and so does every workflow ceremony ships, reusable ones included.

## Housekeeping caller

One caller carries all of a consumer's bookkeeping: the labels
automation, the sweep, rerun servicing and the refs guard, each a job routed
by the event that woke the run. Before `0.7.14` these were four
files — `labels.yml`, `labels-sweep.yml`, `ci-rerun.yml` and
`refs-guard.yml` — and a single `labeled` event started two runs of them.

The complete housekeeping caller, `.github/workflows/housekeeping.yml`:

```yaml
# category: housekeeping
name: housekeeping
# The one bookkeeping caller (#644): the labels automation, the sweep, rerun
# servicing and the refs guard, routed by event so one event makes one run.
# The trigger job still wakes the sweep with a dispatch of THIS file, which
# is a second run on purpose: a sweep displaced in its shared queue then
# cancels on the Actions tab, attached to no PR (#209).
on:
  pull_request_target:
    # Fork PRs: the head/draft/review facts state:* derives from. labeled and
    # unlabeled are the handoff wake; synchronize re-derives on every push;
    # review_requested/review_request_removed clear blocker:unrequested;
    # edited wakes the refs guard alone, because a closing keyword can arrive
    # in a body edit with no push (#218).
    types: [opened, reopened, ready_for_review, converted_to_draft, synchronize, labeled, unlabeled, review_requested, review_request_removed, edited]
  issues:
    # The actions carrying a queue-state change the hourly cron cannot wait
    # one cadence for (#199).
    types: [opened, closed, edited, reopened]
  # The sweep's cadence, which the consumer owns (#203). Hourly is the cron's
  # floor for the four transitions no event carries; do not delete it.
  schedule: [{cron: "0 * * * *"}]
  # A manual full-board sweep; a bare dispatch also bootstraps the taxonomy.
  # The trigger job dispatches with bootstrap=no, so the input is part of the
  # contract: a dispatch naming an undeclared input is refused.
  workflow_dispatch:
    inputs:
      bootstrap:
        description: Bootstrap the label taxonomy before sweeping
        type: choice
        options: ["yes", "no"]
        default: "yes"
# Every job names its own grant, so no job holds another's.
permissions: {}
# A burst of events on one PR or issue collapses to its newest run of the
# same kind, and never across kinds: a push or open (which derives scope:*),
# a label or review event (the handoff wake), and a body edit (the guard
# alone) each queue apart, so no event cancels work its own run would not
# redo. A rerun-owed label gets a group of its own and is never cancelled:
# its servicing acts once, and a cancelled one leaves the label forever.
# Sweeps never cancel here; they serialize in the sweep's own queue.
concurrency:
  group: housekeeping-${{ github.event.pull_request.number || github.event.issue.number || github.run_id }}-${{ github.event_name != 'pull_request_target' && github.event_name || github.event.action == 'labeled' && github.event.label.name == 'rerun-owed' && format('rerun-{0}', github.run_id) || contains(fromJSON('["opened","reopened","synchronize","ready_for_review","converted_to_draft"]'), github.event.action) && 'scope' || github.event.action == 'edited' && 'edited' || 'label' }}
  cancel-in-progress: ${{ github.event_name == 'pull_request_target' || github.event_name == 'issues' }}
jobs:
  labels:
    if: github.event_name == 'issues' || (github.event_name == 'pull_request_target' && github.event.action != 'edited')
    permissions:
      contents: read
      checks: read          # mergeability/check-rollup read for PR state
      statuses: read        # commit-status rollup read for PR state
      actions: write        # the trigger job's dispatch of this file's sweep
      issues: write
      pull-requests: write
    uses: heavy-duty/ceremony/.github/workflows/labels.yml@<pinned-tag>
    with:
      sweep_workflow: housekeeping.yml
  ci-rerun:
    if: github.event_name == 'pull_request_target' && github.event.action == 'labeled' && github.event.label.name == 'rerun-owed'
    permissions:
      contents: read        # .github/labels.conf (the fleet roster) — never the head
      actions: write        # the rerun no fork PR author can start
      pull-requests: write  # remove rerun-owed, post the outcome
    uses: heavy-duty/ceremony/.github/workflows/ci-rerun.yml@<pinned-tag>
  sweep:
    if: github.event_name == 'schedule' || github.event_name == 'workflow_dispatch'
    permissions:
      contents: read
      checks: read          # mergeability/check-rollup read for PR state
      statuses: read        # commit-status rollup read for PR state
      actions: read         # workflow-run nodes inside the check rollup — private repos do not imply it
      issues: write
      pull-requests: write
    uses: heavy-duty/ceremony/.github/workflows/labels-sweep.yml@<pinned-tag>
    with:
      pr_workflow_name: housekeeping
  refs-not-closing:
    # On every PR event, never skipped there: a skipped check reads as
    # passing, so a label event must not stand in for a red guard. It reads
    # the closing-issue graph through the API and checks out nothing.
    if: github.event_name == 'pull_request_target'
    permissions:
      contents: read
      pull-requests: read
    runs-on: ubuntu-latest
    steps:
      - uses: heavy-duty/ceremony/actions/refs-not-closing@<pinned-tag>
  release-label:
    # The release guard (#652): a pull request that turns a version into a
    # release carries the `release` label. On every PR event and never
    # skipped there, for the refs guard's reason: a skipped check reads as
    # passing. It reads the pull request, its merge base and labels.conf's
    # version_file= through the API and checks out nothing. A driver=crew
    # repository leaves this job out: crew's engine posts the same check.
    if: github.event_name == 'pull_request_target'
    permissions:
      contents: read        # labels.conf and the version files, through the API
      pull-requests: read   # the labels, the head and the merge base
    runs-on: ubuntu-latest
    steps:
      - uses: heavy-duty/ceremony/actions/release-label@<pinned-tag>
```

What the routing does, event by event:

| event | jobs that run |
| --- | --- |
| a PR event other than `edited` | `labels` (`scope`, `trigger`), `refs-not-closing` and `release-label`; `ci-rerun` too when the label is `rerun-owed` |
| a PR body `edited` | `refs-not-closing` and `release-label` |
| an issue event | `labels` |
| the hourly `schedule`, or a dispatch | `sweep` |

**One event, one run — and the sweep it wakes.** The `trigger` job still
dispatches the sweep as a run of its own, which is a second run on purpose:
every sweep serializes in one shared queue, and a sweep displaced there
records a CANCELLED check. Inside the event's own run that check would land
on the PR as fake red CI that GitHub refuses to rerun; as a dispatched
run it lands on the Actions tab, attached to no PR. So a
`labeled` event is one housekeeping run plus the sweep it wakes, where the
four files made it three runs.

**The check names are the ones the four files produced**: `labels / scope`,
`labels / trigger`, `ci-rerun / service`, `sweep / bootstrap`,
`sweep / reconcile` and `refs-not-closing`, plus `release-label` from
`0.8.0` on (see [The release guard](#the-release-guard)). A job its event does not
route to shows as skipped under its bare job id — `sweep` and `ci-rerun` on
most PR runs, `labels` on a body edit, `refs-not-closing` on a scheduled
run on the default branch. The sweep grades none of its own workflow's
skipped entries — not even a skipped `refs-not-closing` — so none of them
stands in for a check that ran. Keep the job ids as shown — a
check's name is its caller job id, then the called job's. What changes is
the workflow they sit in, so a reader that keys on the workflow name as well
as the check name reads them under `housekeeping` from this tag on.

**The refs guard runs on every PR event and is never skipped there.** It
moved from `pull_request` to `pull_request_target` with the rest of the
file, and `edited` joined the trigger list for it alone. A skipped check
reads as passing, so a guard that skipped on, say, a `labeled` event would
let that event's run stand in for a red guard at the same head; running on
every PR event keeps its newest verdict a real one. It reads the
closing-issue graph through the API and checks out nothing, so the
privileged token never meets PR code. The sweep grades it toward
`blocker:ci-red` although it sits in the label machinery's own workflow —
`pr_workflow_graded`, whose default is `refs-not-closing release-label`,
names it and the release guard below — and the rest of that workflow stays
out of the grade. For the label machinery
that is as before; for `ci-rerun / service` it is new: in its own file a
red servicing run counted toward `blocker:ci-red`, and in this one it
reports on the Actions tab and in the servicing comment instead, because no
edit to the PR can fix it.

**Bursts collapse, by kind.** Each PR and each issue has its concurrency
groups, and a newer event cancels the older run still in the same group.
A PR's events fall in three groups that never cancel one another: the
events that derive `scope:*` (`opened`, `reopened`, `synchronize`,
`ready_for_review`, `converted_to_draft`), the label and review events
that wake the handoff, and a body edit, whose run carries the guard alone.
So a label written seconds after a push cannot take that push's `scope`
work with it, and a cancelled run's `labels / scope` always sits beside the
same kind of run's newer verdict on the same head, as the per-PR `scope`
job always has — never the cross-PR displacement the dispatched sweep
exists to avoid. The run a `rerun-owed` label starts gets a group of its
own and is never cancelled, because its servicing acts once on one label
event. Scheduled and dispatched sweeps never cancel here; they wait in the
sweep's own queue.

**Permissions are per job** — `permissions: {}` at the top, and each job
names exactly the grant its four-file caller held — so the sweep never
holds the trigger's `actions: write`, and the guard holds two reads.

To route the jobs, add one of these lines under the `with:` of each job that
calls a reusable workflow — `labels`, `ci-rerun` (give it a `with:` key) and
`sweep` — alongside the inputs already there; do not repeat the key:

```yaml
runner: '"ubuntu-22.04"'
runner: '["self-hosted","ci-runner"]' # choose one
```

and set the guard's own `runs-on:` to match. A private repository routes the
three calls and the guard to its lanes the same way:

```yaml
      runner: ${{ vars.LANE_TRUSTED || '["self-hosted","trusted"]' }}
    runs-on: ${{ fromJSON(vars.LANE_UNTRUSTED || '["self-hosted","untrusted"]') }}
```

Each job takes the other inputs its reusable workflow declares in the same
`with:` — the sweep's merge toggles in
[Letting the sweep merge a converged PR](#letting-the-sweep-merge-a-converged-pr)
among them. Two are fixed by this layout and must stay as shown:
`sweep_workflow: housekeeping.yml`, which is where `trigger` dispatches the
sweep, and `pr_workflow_name: housekeeping`, which is this file's `name:`.

The housekeeping caller is available at `0.7.14` and later. A
consumer adopts it in **one PR**: bump every ceremony ref, add
`housekeeping.yml`, and delete `labels.yml`, `labels-sweep.yml`,
`ci-rerun.yml` and `refs-guard.yml` — whichever of the four it carries. A
job whose old file the repository never had is left out: a repository with
no `ci-rerun.yml` gets no `ci-rerun` job, and one with no `refs-guard.yml`
gets no guard — and no `edited` in its `pull_request_target` types, nor the
stub's comment sentence about it: a body edit wakes only the guard, so
without one every edit would start a run whose every job skips. Keep both
halves in the same PR: the old callers beside the new one double every run
and every sweep, and the new one alone without the
deletions is the same thing.

**The PR that makes this move runs no refs guard of its own.** A
`pull_request_target` run reads the workflow file from the base branch,
which has no `housekeeping.yml` until the PR merges, and a `pull_request`
run reads the PR's own tree, where `refs-guard.yml` is gone. So read that
one PR's body for a closing keyword by hand; every PR after it is guarded
by the new job. The labels jobs are unaffected: the base branch's
`labels.yml` still runs for it. On a PR open across
the move, a red verdict of the old guard workflow stays in that
workflow's own context, which the new guard never replaces: it clears on
a push, or on a rerun of the old run from the Actions tab. And the old
`labels` workflow's runs on such a PR's head are graded again, since the
sweep now excludes `housekeeping` instead; a red one among them clears
the same way, and a cancelled one only by a push, since GitHub refuses
to rerun a queue-displaced run.

**[`ceremony-upgrade`](#ceremony-upgrade--the-bump-run-for-you) performs
this migration for you**: it writes `housekeeping.yml` from the stub above
at the crossed tag, carries over your runner routing (each reusable call's
`with:` inputs, and the guard's `runs-on:`) and your cron, deletes the old
callers, and moves every other ceremony ref. Where it writes no guard job
it drops `edited` and its comment sentence, as above. It refuses whenever
it cannot read one of the four files unambiguously — a `housekeeping.yml` already in
the tree, a job, trigger, `if:`, `env:`, `concurrency:` or `steps:` of your
own in one of them, an `on:` surface other than the stub's (a `branches:` or
`paths:` filter included), a guard caller whose job is not the one
`refs-not-closing` job, a `with:` it cannot
read, a second schedule — and a refusal leaves the tree byte-identical.
Comments in the deleted files go with them; the war stories that matter are
in the stub's own. The command stamps the `# category:` line on the file it
writes; your other workflows take theirs by hand, from the table in
[Workflow categories](#workflow-categories).

## The release guard

A PR that turns a version into a release must carry the `release` label,
so a version bump never becomes a release by accident. "Turns into a
release" is the merge door's own reading: at the PR's head, a version file
holds a version that is not a `-dev` tree and differs from the one at the
merge base. Merged without the label, such a PR is the merge door's refusal
on `main`, a red run with nothing shipped. The guard moves that refusal
onto the PR, before the merge. A `release` label on a PR that releases
nothing passes, because work on the release machinery carries the label
too.

The guard is one command, `actions/release-label/release-label.sh`, and
it always reports as a check named **`release-label`**. Which driver runs
it depends on the repository:

| `driver=` in `.github/labels.conf` | who runs the guard | how it reports |
| --- | --- | --- |
| `actions`, or no line | the `release-label` job of the [housekeeping caller](#housekeeping-caller), on every PR event | the job's check run |
| `crew` | crew's engine, whenever it sees the PR change (a push or a label); no runner | an App check run |

**Ceremony's own gate enforces `release-label`.** The fleet uses no branch
protection: the sweep grades the `release-label` check as a verdict about
the pull request (as it grades `refs-not-closing`), so a red one keeps the
pull request out of `state:needs-human` and off auto-merge, and crew's
engine reads it the same way before it presses merge. A guard nothing
posts gates nothing, so make sure one of the two drivers posts it.

**The version files** come from `version_file=` in `.github/labels.conf`,
with paths relative to the repository root. The value is everything after
the `=`; labels.conf has no comment syntax, so write nothing else on the
line. One path:

```text
version_file=VERSION
```

A repository with release tracks lists one path per track, separated by
spaces:

```text
version_file=VERSION apps/admin/VERSION
```

A path ending in `package.json` is read through its `version` field:

```text
version_file=package.json
```

When the line is absent the guard reads `VERSION`. Every listed file must
exist on the base branch, the tree labels.conf is read from, unless the PR
is the one adding it; one that exists in neither place is a configuration
error, so a misspelt track path never leaves that track unguarded. A track
on the base branch that is at neither end of the PR — added to `main`
after the PR branched — is one the PR does not reach, and releases
nothing.

**What the command reads.** It reads the PR, its merge base and each
version file through the API with `GH_TOKEN`, plus `.github/labels.conf`
from the default branch (`LABELS_CONF` overrides the path). It never checks
out the PR's head, so the privileged token never meets PR code. It
compares against the merge base, not the tip of the base branch: a branch
that never touched `VERSION` leaves it unchanged on merge, however far
`main` has moved since.

```sh
bash actions/release-label/release-label.sh --repo <owner>/<repo> --pr <n> [--format json]
```

| exit | meaning | `--format json` prints |
| --- | --- | --- |
| `0` | the check passes | the check run, `conclusion: success` |
| `1` | the check fails, or the repository's configuration is wrong | the check run, `conclusion: failure` |
| `2` | no verdict for now: a usage error or a transient unreadable fact | nothing; post nothing |

The JSON is the body `POST /repos/{owner}/{repo}/check-runs` takes, so the
poster adds nothing: `name`, `head_sha`, `status: completed`,
`conclusion`, `output.title` and `output.summary`, and `external_id`,
`release=yes` or `release=no`: the label state the verdict was judged on,
read with `head_sha`. A driver that merges on the verdict compares the PR
against both.

The two kinds of fault are reported differently, because only one of them
fixes itself:

- **A transient fault** — the API failed to answer, or answered anything
  but "Not Found" for a file (a 404 for a ref it cannot resolve yet
  included) — exits `2`. A driver posts nothing and tries again on its next pass;
  meanwhile the missing required check blocks the merge.
- **A configuration fault** — a missing labels.conf, a malformed
  `version_file=`, a listed file on neither the base branch nor the PR's
  head, a path naming a directory or a symlink, a `package.json` with no
  `version` field, a version holding a `|`, tab or
  line break — exits `1` with a failing check titled
  `no verdict: configuration error` and the fault in its summary. No retry
  would fix it, so it shows on the PR instead of leaving the check
  "Expected" with its reason in a log. It is never a pass.

The sweep grades the `release-label` job toward `blocker:ci-red`, like the
refs guard. `pr_workflow_graded`'s default names both.

A repository that ran its own release-label workflow before this tag
deletes it in the PR that adds the job. Any other check it ran there that
is not the release guard moves into that repository's `ci.yml`, where a
release PR is re-checked on every push.

The release guard is available at `0.8.0` and later.

## Engine tools: the driver and ceremony-maintain

Ceremony states the rules; a driver runs them. Each repository names its
driver in `.github/labels.conf`, and exactly one driver sweeps it, because
the reconciler assumes it never races itself. The engine tools are
available at `0.8.0` and later, and every part of them is opt-in.

### `driver=`, `planning=` and the merge policy

Optional lines in `.github/labels.conf`:

| line | meaning | no line |
| --- | --- | --- |
| `driver=actions` | the Actions sweep runs the board, as it always has | this is the default |
| `driver=crew` | crew's engine runs the board with `bin/ceremony-maintain`; the Actions sweep and rerun service stand down | — |
| `planning=crew` | crew holds the plan: the epic sweep and its two nudges (`release-init-due`, `epic-complete`) are off | `planning=ceremony`: ceremony's epic sweep runs |
| `auto_merge=MODE` | under `driver=crew`, `ceremony-maintain` merges an ordinary PR on the panel's verdict with `MODE` (`merge`, `squash` or `rebase`), as the sweep's `auto_merge` input does | `off`: a human merges |
| `auto_merge_release=MODE` | the same for release PRs, as the sweep's `auto_merge_release` input | `off` |

Ceremony states the merge policy and the driver presses merge, so the
policy lives in the repository, never in crew's configuration. Under
`driver=actions` the sweep caller's `auto_merge` and `auto_merge_release`
inputs keep governing the Actions sweep, which does not read these two
lines.

Any other value, or a line written twice, fails the run that reads it: a
typo that silently meant `actions` would put two sweepers on one board.
Each of these lines is a parse failure on a pin below `0.8.0`, where the
whole label board goes down, so never move a pin back below `0.8.0` with
one written.
There is no automatic fallback and no heartbeat. When crew's engine is
down, crew alerts; a human dispatches the sweep by hand from the Actions
tab, or sets `driver=actions` to hand the repository back.

**The single-driver guard.** Under `driver=crew`, the sweep in
`labels-sweep.yml` runs on a `workflow_dispatch` by a person and on
nothing else: a schedule, or a dispatch by a bot (the `trigger` job of a
caller not yet rewritten), stands down at its first step. The rerun
service in `ci-rerun.yml` always stands down, because the engine services
rerun asks. `lib/driver.sh` decides; `test/driver.test.sh` pins each step to
it. So a repository that sets `driver=crew` before rewriting its caller
runs empty jobs, never a second sweeper.

`planning=crew` changes nothing else. Epics keep their queue label and
every other duty, `blocked` keeps its dependency rule, and the epic parser
is unchanged.

### The housekeeping caller under `driver=crew`

Under `driver=crew` the housekeeping caller keeps no PR or issue
trigger and no schedule: only a sweep and a taxonomy bootstrap a human
dispatches by hand. The engine's own label writes then start no runs.

The complete housekeeping caller for a `driver=crew` repository:

```yaml
# category: housekeeping
name: housekeeping
# driver=crew (#652): crew's engine runs this repository's bookkeeping with
# bin/ceremony-maintain. This caller is the hand-operated fallback and
# nothing else: no PR or issue trigger, no schedule. Dispatch it from the
# Actions tab while the engine is down; a bare dispatch also bootstraps the
# label taxonomy.
on:
  workflow_dispatch:
    inputs:
      bootstrap:
        description: Bootstrap the label taxonomy before sweeping
        type: choice
        options: ["yes", "no"]
        default: "yes"
permissions: {}
jobs:
  sweep:
    permissions:
      contents: read
      checks: read          # mergeability/check-rollup read for PR state
      statuses: read        # commit-status rollup read for PR state
      actions: read         # workflow-run nodes inside the check rollup — private repos do not imply it
      issues: write
      pull-requests: write
    uses: heavy-duty/ceremony/.github/workflows/labels-sweep.yml@<pinned-tag>
    with:
      pr_workflow_name: housekeeping
```

It passes no `post_merge_workflow` or `release_workflow`: see
[The trigger audit](#the-trigger-audit-one-release-merge-one-release-run).
A `runner:` line routes the sweep as in
[Housekeeping caller](#housekeeping-caller).

**The refs guard moves into CI.** With no PR trigger left in the
housekeeping caller, `refs-not-closing` runs as a job of the repository's
own CI workflow, on `pull_request`. It reads the closing-issue graph
through the API and checks out nothing, so the read-only token of a fork
PR is enough:

```yaml
  refs-not-closing:
    if: github.event_name == 'pull_request'
    runs-on: ubuntu-latest
    permissions:
      contents: read
      pull-requests: read
    steps:
      - uses: heavy-duty/ceremony/actions/refs-not-closing@<pinned-tag>
```

CI's `pull_request` trigger runs on `opened`, `synchronize` and `reopened`,
so a closing keyword added by a body edit alone is caught at the next push.
Adding `edited` to CI's types would re-run every CI job on every body edit,
and a skipped job reads as passing; so keep the default types.

**Moving a repository to `driver=crew`** is one PR, made once crew's
engine drives the repository: add `driver=crew` to `.github/labels.conf`,
move the sweep caller's `auto_merge` and `auto_merge_release` inputs into
`.github/labels.conf` as `auto_merge=` and `auto_merge_release=` lines (the
stub above passes neither, and a repository that skips this stops
auto-merging), replace `housekeeping.yml` with the stub above (keeping your
`runner:` routing), and add the guard job to CI. The check name,
`refs-not-closing`, is unchanged, so the sweep and crew's engine keep
grading it.

**[`ceremony-upgrade`](#ceremony-upgrade--the-bump-run-for-you) makes this
move at the `0.8.0` crossing** when `.github/labels.conf` already names
`driver=crew`. It replaces `housekeeping.yml` with the stub above at the
crossed tag, carrying the sweep job's `permissions:` block and its
`runner:` and `pr_workflow_graded` inputs. It writes the sweep's
`auto_merge` and `auto_merge_release` inputs into `.github/labels.conf` (a
line already there must agree), and drops `post_merge_workflow`,
`release_workflow` and the jobs crew's engine now does: `labels`,
`ci-rerun` and `release-label`. `auto_merge_release` moves only if it was
in force: with no `release_workflow` the Actions sweep never merged a
release PR, so no line is written and the plan says so. It adds the guard
job above to `ci.yml` with the old guard job's `runs-on:` and grant, unless
a workflow that stays already has a `refs-not-closing` job running the
guard: a guard step inside another job posts that job's check, not the
`refs-not-closing` check the sweep and crew's engine grade. Either way, the workflow carrying that job must
run on every pull request, with no filter on its `pull_request` trigger. It
also adds the `release-trigger` job from
[The trigger audit](#the-trigger-audit-one-release-merge-one-release-run)
to `ci.yml`, on the guide's `ubuntu-latest` (the action needs mikefarah's
`yq` v4), unless a workflow that stays already runs
`actions/release-trigger` on `pull_request` or `push`. It does this for
every tree it leaves on `driver=crew`, a caller moved by hand included.
Where `ci.yml` cannot take the job — it is missing, a symlink, written with
CRLF line endings, or sits beside a `ci.yaml`; it is not triggered on
`pull_request`, or filters that trigger other than by a `branches:` list
naming the default branch (read from `origin/HEAD`; with none recorded, any
`branches:` filter counts); its job ids are not indented two spaces; or it
already has a job of that name — the plan says to add it by hand rather than
refusing, because `release-trigger` is not a required check. A tree still carrying the four callers from before
`0.7.14` is read too: they are merged first, as the `0.7.14` crossing
merges them. A repository on `0.7.13` or earlier moves straight to `0.8.0`
in one PR: run the command twice, once per rung (the first run stops at
`0.7.14`), and commit both runs together. It refuses whatever it cannot
place — a job, key, trigger, `if:`, dispatch input or sweep input of your own, a merge
mode written as an expression, a `labels.conf` merge line that disagrees
with the sweep, a `ci.yml` that is missing, is not triggered on
`pull_request`, filters that trigger (`paths:`, `branches:`, `types:`) or
already has a job called `refs-not-closing` that does not run the guard —
and a refusal leaves the tree byte-identical. Under `driver=actions`, or with no `driver=` line, the
crossing asks your tree for nothing. A repository already pinned at `0.8.0`
or later makes this move by hand.

### `ceremony-maintain`

One entry point for every bookkeeping and housekeeping script, outside
Actions. Crew's engine runs it from a checkout of the repository's pinned
ceremony, with the repository's default branch checked out beside it:

```sh
# the tick: the whole board, from the cursor the last pass printed
GH_TOKEN=… ceremony/bin/ceremony-maintain --repo owner/name --tree ./checkout --cursor v1.1765190000.1765188000
# an outbox message: one item, now
GH_TOKEN=… ceremony/bin/ceremony-maintain --repo owner/name --tree ./checkout --pr 412
GH_TOKEN=… ceremony/bin/ceremony-maintain --repo owner/name --tree ./checkout --issue 398
```

It runs ceremony's own scripts, the ones the Actions sweep runs:
`labels-scope`, `ci-rerun`, `labels-reconcile` (with auto-merge) and
`issueflow-reconcile`, plus the release guard where the pinned ceremony
carries it. The guard posts its check before `labels-reconcile` grades and
merges, so a merge is decided on this pass's verdict:

- Only a posted success lets auto-merge proceed. `labels-reconcile` then
  refuses the merge if the PR's head or its `release` label no longer match
  what the guard's own read saw (the verdict's `head_sha` and
  `external_id`). A label moved after that read is merged on a later pass,
  once judged.
- A failing verdict is posted and the PR is swept with auto-merge off, so a
  lagging read of the checks cannot merge it on the previous success.
- With no verdict (the guard could not answer, or its check did not post),
  the PR is swept with auto-merge off. Where the newest `release-label` run
  at its head is a success (stale, now) or there is none, an in-progress
  run is posted there: the required check is then pending, so no merge path
  proceeds, the maintainer's `merge-approved` included. A failure is left
  standing, never masked. The next verdict is a newer run of the same name
  and replaces the pending one, whose start time re-nominates the PR on the
  next pass. If one is already pending, or the head or its runs cannot be
  read, nothing new is posted and the PR is retried when it next moves, or
  at the hourly full pass at the latest.

It never checks out a PR head. Its inputs are a GitHub token
(`GH_TOKEN`) and the checked-out default branch, for `.github/labels.conf`;
`.github/labeler.yml` is read through the API at the default branch.

**The interface is stable from `0.8.0`.** Arguments, exit codes and the
`maintain:` lines change only with a major version.

| argument | meaning |
| --- | --- |
| `--repo OWNER/NAME` | required: the repository |
| `--pr N` | one pull request: scope, rerun ask, state, release guard |
| `--issue N` | one issue: the issue flow |
| `--cursor TOKEN` | a `--repo` pass resumes from the cursor the previous pass printed |
| `--full` | a full `--repo` pass whatever the cursor says |
| `--tree DIR` | the checked-out default branch (default `.`) |
| `--lock FILE` | the per-repository lock (default: `${XDG_STATE_HOME:-$HOME/.local/state}/ceremony/maintain.<owner>.<name>.lock`, the name lowercased, so every session and every spelling of the repository on one host share it) |
| `--lock-wait SECONDS` | how long to wait for that lock (default `600`) |
| `--dry-run` | narrate every write instead of making it |

| environment | meaning |
| --- | --- |
| `GH_TOKEN` | required: a token whose writes raise events |
| `CEREMONY_ACTOR` | the login that token writes as. An App installation token cannot ask GitHub who it is, so its driver passes the App's bot login, `<slug>[bot]` (the `[bot]` suffix may be left off and case does not matter: logins match case-insensitively); a user token falls back to asking. Rerun outcomes count when this login or any Bot account posted them (the comments `github-actions[bot]` posted before the move to `driver=crew` included), never when a user did |

The merge policy is not an argument: it is `auto_merge=` and
`auto_merge_release=` in the tree's `.github/labels.conf`.

**One invocation per repository at a time.** The reconciler assumes it
never races itself, so every invocation takes the repository's lock before
it reads anything, and a second invocation waits for it. An outbox `--pr`
run therefore never overlaps a tick. Point every invocation for one
repository at the same lock file; the default does that on one host.

| exit | meaning |
| --- | --- |
| `0` | the pass ran and every step succeeded or had nothing to do |
| `1` | the pass ran to the end and a step failed; its `step <name> failed` line names it. Retry next tick |
| `2` | usage or configuration error; nothing was written |
| `3` | the repository's driver is not `crew`; nothing was read or written |
| `4` | another invocation held the repository's lock past `--lock-wait`; nothing was read or written. Retry next tick |

Every output line is `<component>: <text>`, the components being
`maintain` and the scripts it runs. The lines a driver may parse:

```text
maintain: pass <full|incremental> repo=<owner/name> scope=<repo|pr:N|issue:N>
maintain: step <name> <ok|failed|skipped> [— <reason>]
maintain: cursor <token>
```

`cursor` is the last line of every `--repo` pass that exits `0` or `1`. The
token is opaque: store it and hand it back. A pass whose board read failed,
or whose issues step failed, hands back the cursor it was given, so nothing
it missed falls out of the next window: an opened issue whose triage check
did not complete is named again next tick. (A failed PR step advances the
cursor; the hourly full pass nominates every open PR again.)

**Incremental, safe every five minutes.** With a cursor, a pass reads only
what moved: PRs updated since the last pass, PRs whose head's checks
started or finished, and PRs whose mergeability disagrees with
`blocker:conflict` or is still being computed; issues updated, every open
`blocked` issue (a blocker closing moves the blocked issue without touching
it), the issues those PRs link (a red head moves an issue's board flags
without touching the issue) and, unless `planning=crew`, every open `epic`.
Issues opened inside the window (the same lookback, so clock skew between
the host and GitHub loses none) get the opened-issue rule an `issues:
opened` run applied, once: the rule stands down on an issue whose history
already shows `needs-triage` or a queue label set by triage, so naming an
issue in two windows is safe. With
no cursor, with `--full`, and once an hour whatever the cursor says, the
pass is full: staleness, claim reclaim and the weekly nudges are judged
there. Every step converges, and a `rerun-owed` ask is serviced once: a
pass services it only when the label is newer than the last rerun outcome
this token's login or a Bot account posted, so a refused rerun is never
retried, and a marker a user types suppresses nothing.

**The token must raise events.** Crew's App installation token does, as a
personal token does; Actions' `GITHUB_TOKEN` does not. An auto-merge made
by `ceremony-maintain` raises `push` like a human's merge, so it dispatches
nothing by hand (next section).

### The trigger audit: one release merge, one release run

A merge made with Actions' `GITHUB_TOKEN` raises no `push`, which is why
the sweep's auto-merge dispatches `release_workflow` and
`post_merge_workflow` by hand. A merge made with crew's App token raises
`push` like a human's, so in an engine-driven repository each hand
dispatch would start its workflow a second time: two release runs for one
merge. So:

- `ceremony-maintain` never dispatches either workflow, and merges a
  release PR under `auto_merge_release=` in `.github/labels.conf` without
  one: the release caller
  runs once, on the push the merge raised.
- A `driver=crew` caller passes neither input. Under `driver=actions` both
  keep their meaning, because there the merge is `GITHUB_TOKEN`'s.

`actions/release-trigger` checks the repository's side of this. Add it to
CI beside the other guards:

```yaml
      - uses: heavy-duty/ceremony/actions/release-trigger@<pinned-tag>
```

Where no CI job checks out the tree for it, give it a job of its own. This
is the job `ceremony-upgrade` adds to `ci.yml` when it moves a repository
to `driver=crew`:

```yaml
  release-trigger:
    runs-on: ubuntu-latest
    permissions:
      contents: read
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
      - uses: heavy-duty/ceremony/actions/release-trigger@<pinned-tag>
```

It reads the workflows with `yq` (preinstalled on GitHub's Ubuntu runners;
a self-hosted runner needs mikefarah's `yq` v4), so indentation and flow
style do not change its answer. It fails when:

- no caller of ceremony's `release.yml` is started by a push to the
  default branch, so a release merge would ship nothing. A push trigger
  counts only when its `branches` or `branches-ignore` filter admits the
  default branch; a `tags`-only filter starts no branch push;
- a release caller's push trigger has a `paths` or `paths-ignore` filter,
  or its release job has a job-level `if:`; either can skip a release
  merge;
- two callers start on one push for the same release track, so it would
  ship twice. The track is the `path` input and the `tag-prefix`; `./`,
  `.` and an empty path are one track, and `apps/x/` is `apps/x`;
- the text names ceremony's `release.yml` in a `uses:` no job accounts
  for, or a workflow does not parse (an alias with no anchor included;
  anchors are resolved, so `uses: *release` counts as the call it names);
- under `driver=crew`, anything dispatches a release run by hand: a
  non-empty `release_workflow` or `post_merge_workflow` in any job's
  `with:`; a step that runs `gh workflow run` on a release caller, by file
  name or workflow name, with or without flags such as `-R` or `--ref`
  before it, and over continued lines (a name in a later command after
  `&&`, `;` or `|` is not a dispatch); a step's `run:` or `with:` that
  calls the caller's `dispatches` API, or a `createWorkflowDispatch` call
  whose own `workflow_id` names it (github-script); or a dispatch action (a `uses:` whose name contains
  `dispatch`) handed the caller's file or name.

A repository with no release caller passes. The default branch is the
action's `default-branch` input, which defaults to the repository's. Together with `ceremony-maintain`'s own rule (pinned in
`test/labels-reconcile.test.sh`), that is one release merge, one release
run.

## CI on ready

CI runs when a pull request reaches the state a reviewer will read, not on
every commit. A builder works in draft and pushes freely there;
marking the pull request ready is the submit, and that is when the test
and guard workflows run, once, on that head. The invariant is that CI ran
on exactly the head being reviewed, and three events would break it, so
each returns the pull request to draft:

| event on a ready pull request | what returns it to draft |
| --- | --- |
| a push | the housekeeping caller's `ready-gate` job, on the push's `synchronize` |
| a test or guard run on its head goes red (`failure`, `timed_out`, `startup_failure`) | the same job, on that run's `workflow_run` completion |
| a review round closes without full approval | the sweep, at round close (crew's engine runs it under `driver=crew`) |

The builder marks it ready again when the work is done, which starts CI on
the new head; only the builder undrafts. The review request follows the
ready head's green CI, as [BUILDER.md](../BUILDER.md) already orders it.
A cancelled run converts nothing: a newer ready moment cancels the older
run, and the newer run is the verdict.

**Round close, never the first changes-requested verdict.** The round
closes when every required reviewer has an approve or changes-requested
verdict at the current head and none is still requested, and at least one
verdict is changes-requested. Drafting at the first verdict would freeze
the reviewers still reading it. A verdict on an older head closes no round
at this one, and a ready moment newer than the round's last verdict (the
builder answering without a push) keeps the pull request ready, and so
does the builder's round-answered comment (`📣 round answered at head
<sha>`, crew's signal) naming the current head, posted after the round's
last verdict. Strictly after: in the same second the order is unknown, and
the pull request is drafted. Any other
engine that converts at round close is safe beside this one, in either
order: converting a draft is a no-op.

Two differences from crew's own round-close rule remain. The required
reviewers here are `labels.conf`'s `panel=` for the author, every one of
them, where crew may ask a risk-sized subset of its bench: a pull request
crew asked of two reviewers closes for crew at two verdicts and for the
sweep only when the rest of `panel=` has a verdict too, so the sweep drafts
later, never earlier. And a dismissed review is the reviewer's newest word
here: a dismissed changes-requested verdict is no verdict, so it closes no
round, as GitHub's own newest-opinionated-review reading treats it.

The feature is opt-in, available at `0.8.1` and later. A repository turns
it on with one line in `.github/labels.conf`:

```text
ci=ready
```

No line means `ci=push`: CI on every push, nothing converted, the
behaviour of every earlier tag. Any other value, or a second line, fails
the run that reads it. The line is a parse failure on a pin below `0.8.1`,
where the whole label board goes down, so write it only at `0.8.1` or
later and never move the pin back below `0.8.1` with it written.

### The test and guard workflows

The rule covers every workflow whose first line is `# category: test` or
`# category: guard` ([Workflow categories](#workflow-categories)) and that
runs on pull requests. Release, build and deploy workflows keep their
triggers. Each covered workflow takes three edits, shown on a minimal CI:

```yaml
# category: test
name: CI
on:
  pull_request:
    # CI on ready (#645): opened ready, reopened, or marked ready — never on
    # a push. A push to a ready pull request returns it to draft instead.
    types: [opened, reopened, ready_for_review]
  push:
    branches: [main]
# A ready, draft, ready flip does not stack runs: the newer ready moment
# cancels the older run. A run whose payload is a draft (opened as a draft)
# has a group of its own, so it can never cancel a ready run. Pushes to the
# default branch never cancel.
concurrency:
  group: ci-${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}-${{ github.event.pull_request.draft && 'draft' || 'ready' }}
  cancel-in-progress: ${{ github.event_name == 'pull_request' }}
permissions:
  contents: read
jobs:
  test:
    # A pull request opened as a draft starts nothing.
    if: github.event.pull_request.draft != true
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
      - run: make test
```

- **The trigger types are exactly `[opened, reopened, ready_for_review]`.**
  No `synchronize`: the push is the housekeeping caller's to answer, and a
  CI run started by it would only skip every job.
- **Every job carries the draft gate.** A job that has an `if:` of its own
  joins it: `if: (<yours>) && github.event.pull_request.draft != true`.
  On a push to the default branch the event has no pull request, so the
  gate reads true and the job runs.
- **The concurrency group is per pull request** and cancels there only. A
  draft-payload run sits in its own group: its jobs all skip, and in the
  ready group it could cancel the ready run that started beside it.

### The housekeeping caller

The housekeeping caller gains one trigger and one job. Add the trigger to
its `on:`, naming every covered workflow by its `name:`:

```yaml
  workflow_run:
    # CI on ready (#645): a red test or guard run on a ready head returns the
    # pull request to draft. Name every workflow whose first line is
    # `# category: test` or `# category: guard` and that runs on pull requests.
    workflows: [CI]
    types: [completed]
```

and the job to its `jobs:`:

```yaml
  ready-gate:
    # CI on ready (#645): a push to a ready pull request, or a red run on its
    # ready head, returns it to draft. Under ci=push it reads labels.conf and
    # stops. It reads the event, the pull request and labels.conf through the
    # API and checks out nothing, so the write token never meets PR code.
    if: >-
      (github.event_name == 'pull_request_target' && github.event.action == 'synchronize' && !github.event.pull_request.draft) ||
      (github.event_name == 'workflow_run' && github.event.workflow_run.event == 'pull_request' &&
      contains(fromJSON('["failure","timed_out","startup_failure"]'), github.event.workflow_run.conclusion))
    permissions:
      contents: read        # labels.conf through the API — never the head
      pull-requests: write  # convertPullRequestToDraft
      actions: read         # this run's own creation time: when the push happened
    runs-on: ubuntu-latest
    steps:
      - uses: heavy-duty/ceremony/actions/ready-gate@<pinned-tag>
```

Two optional inputs. `token:` replaces the job's `GITHUB_TOKEN` with a
GitHub App installation token where GitHub refuses `GITHUB_TOKEN` the
conversion (see [Feedback, forks and the merge gate](#feedback-forks-and-the-merge-gate)).
`sweep-workflow:` names the housekeeping caller's own file, and after a
conversion the job dispatches it so the `state:*` labels follow the draft
at once; it needs `actions: write` added to the job's permissions. Without
it the labels follow at the next event or scheduled sweep. A conversion
the API refuses fails the job and comments on the pull request once per
head, so a ready, untested head is never left silently.

The stub's other jobs route by event and none of them names
`workflow_run`, so a completed run starts this job alone. Its run belongs
to the default branch, as every `workflow_run` run does, so its skipped
jobs land on no pull request's head. The concurrency expression already
gives it a group of its own that never cancels. A `runs-on:` routes it as
the guard jobs are routed in [Housekeeping caller](#housekeeping-caller).

A `driver=crew` caller has no pull request trigger, so it gains that too,
limited to `synchronize`, and its sweep job keeps to a hand dispatch. The
complete housekeeping caller for a `driver=crew` repository under
`ci=ready`:

```yaml
# category: housekeeping
name: housekeeping
# driver=crew (#652): crew's engine runs this repository's bookkeeping with
# bin/ceremony-maintain, and this caller's sweep is the hand-operated
# fallback. Under ci=ready (#645) it also returns a ready pull request to
# draft on a push or a red test or guard run; nothing else triggers it.
on:
  pull_request_target:
    types: [synchronize]
  workflow_run:
    # Name every workflow whose first line is `# category: test` or
    # `# category: guard` and that runs on pull requests.
    workflows: [CI]
    types: [completed]
  workflow_dispatch:
    inputs:
      bootstrap:
        description: Bootstrap the label taxonomy before sweeping
        type: choice
        options: ["yes", "no"]
        default: "yes"
permissions: {}
# Pushes to one pull request collapse to the newest; nothing else cancels.
concurrency:
  group: housekeeping-${{ github.event.pull_request.number || github.run_id }}
  cancel-in-progress: ${{ github.event_name == 'pull_request_target' }}
jobs:
  sweep:
    if: github.event_name == 'workflow_dispatch'
    permissions:
      contents: read
      checks: read          # mergeability/check-rollup read for PR state
      statuses: read        # commit-status rollup read for PR state
      actions: read         # workflow-run nodes inside the check rollup — private repos do not imply it
      issues: write
      pull-requests: write
    uses: heavy-duty/ceremony/.github/workflows/labels-sweep.yml@<pinned-tag>
    with:
      pr_workflow_name: housekeeping
  ready-gate:
    if: >-
      (github.event_name == 'pull_request_target' && !github.event.pull_request.draft) ||
      (github.event_name == 'workflow_run' && github.event.workflow_run.event == 'pull_request' &&
      contains(fromJSON('["failure","timed_out","startup_failure"]'), github.event.workflow_run.conclusion))
    permissions:
      contents: read        # labels.conf through the API — never the head
      pull-requests: write  # convertPullRequestToDraft
      actions: read         # this run's own creation time: when the push happened
    runs-on: ubuntu-latest
    steps:
      - uses: heavy-duty/ceremony/actions/ready-gate@<pinned-tag>
```

### Feedback, forks and the merge gate

**No conversion feeds another.** The `ready-gate` job and the Actions sweep
convert with the job's `GITHUB_TOKEN`, and GitHub starts no workflow run
from an event that token raises, so the `converted_to_draft` event wakes
nothing. A conversion made with an App token does raise it: it reaches the
label derivation only, which reads the pull request as a draft and
converts nothing (converting a draft is a no-op, and the round-close check
skips a draft first); `ready-gate` routes `synchronize` alone. Crew's engine converts with its own token, and its
`converted_to_draft` reaches only the housekeeping caller's label
derivation under `driver=actions`: no covered workflow triggers on it, and
`ready-gate` routes `synchronize` alone. A draft push starts no CI run,
and the push's `ready-gate` job skips on the draft flag.

**The write token never meets PR code.** `ready-gate` runs under
`pull_request_target` and `workflow_run`, both of which hold a write token
on a fork's pull request, which is why the conversion lives there: CI
under `pull_request` holds a read-only token on a fork and cannot convert
anything. The job checks out nothing. It reads the event payload, the pull
request and `labels.conf` through the API, and the strings a fork controls
(its branch name, its run's title) are read as data and never spliced into
a command or an expression. The covered workflows keep `pull_request` and
its read-only token.

**Ceremony is the merge gate.** The fleet's repositories run with no
branch protection, so nothing in GitHub stops a merge on a head where no
CI ran: the sweep's state and its auto-merge, the maintainer merge gate
and crew's engine are the only gate. Under `ci=ready` the sweep grades a
ready head by its check suites, not the check rollup, before it reads
`state:needs-human` or auto-merges, and `bin/ceremony-merge-gate` grades
it again at the head it answers for:

- **CI is what the default branch runs on pull requests**: every workflow
  file on the default branch with a `pull_request` trigger, except a
  `# category: housekeeping`, `release`, `build` or `deploy` one, plus
  any other app's checks and commit statuses. It is read from the default
  branch, so a pull request cannot remove its own CI from the count, and
  keyed by the workflow's file, never its `name:`.
- Only suites created since the newest ready moment count: a green run of
  an earlier ready moment at the same head is not this one's.
- A workflow's newest suite is its word (in a same-second tie, the worse
  one). Anything red is red: a failed, cancelled, timed-out or
  never-started run or suite, or a failed status. Anything still queued or
  running, waiting on approval, stale, or too large to read in one page
  holds.
- A suite whose runs were all skipped or neutral (the run a pull request
  opened as a draft starts) has not run yet, and is never a pass, however
  long it stands.
- A covered workflow that has not reported since ready holds the pull
  request, and after 15 minutes every sweep warns about it: a dropped
  trigger, a `paths:` or `branches:` filter, or a run never created.
  A `paths:`-filtered workflow that legitimately skipped is held too;
  under-merging is the safe side, and the warning says why.
- Green needs every covered workflow to have passed, and nothing red.
- A repository whose default branch has no covered workflow and whose
  head reported nothing is held for a grace of 15 minutes from its newest
  ready moment, then read as **no CI**, and the state derives as it would
  without CI: `state:needs-human` and auto-merge are allowed, as crew's
  engine allows them. Every sweep warns, once for the repository, that it
  runs `ci=ready` with no PR CI.

Under `ci=push` the sweep's rollup reading is unchanged. The merge gate
grades the same rollup at the head with the rulings above: red or pending
refuses, a check waiting on approval holds, a rollup whose graded checks
all skipped refuses (nothing ran), and no checks at all waits 15 minutes
from the pull request's last update, then passes with a warning. **This
is a change for `ci=push` consumers**: the gate used to pass an
all-skipped rollup, and no checks at all, at once.

How the checks themselves read, and why the rollup is not enough:

- A push to a ready pull request starts no CI run, so the new head carries
  no result at all, and the pull request is a draft besides.
- A pull request opened as a draft starts one run whose jobs all skip on
  the draft gate. GitHub's rollup counts a skipped check as **passing**.
  That is why the sweep grades suites, and why the gate is a job `if:` on
  the event payload and never on another job's output: a failed
  prerequisite skips its dependants, and a skipped check reads green.
- A red run or a round close leaves the head's results as they are and the
  pull request a draft. Marking it ready runs them again.

A workflow that filters `paths:` or `branches:` starts no run on a ready
moment that matches no filter, exactly as a push did. If no workflow runs
at all, the head reads as no CI after the grace and proceeds with the
warning. But if any other covered workflow does run, the filtered one is
**missing**, and missing holds **permanently**: the grace only adds a
warning, and no sweep, rerun or wait clears it. A person has to act. The
way out is the `ci:waived` label (create it once in the repository),
honoured only when a login on the `maintainer=` line of
`.github/labels.conf` applied it after the pull request's newest ready
moment. It waives a missing workflow and nothing
else: red, pending and all-skipped still refuse. It lapses when the pull
request is marked ready again, so a push (which returns it to draft) needs
a fresh waiver. With no `maintainer=` line, nothing waives; then drop the
filter, or make the workflow report on every pull request (a job that
always runs and exits early when nothing it tests changed).

**Which suites count.** Red from any Actions workflow since the ready
moment reddens, whether or not the workflow is covered (only the
housekeeping caller is never graded); the covered list decides only what
must be present. Suites from other apps (CircleCI, Buildkite) are graded
at the head regardless of when they were created: an app that does not
rerun on ready keeps its word. The ready moment allows a minute of clock
skew, and a pull request opened ready is bounded by its opening. When one
workflow has both a push run and a pull request run at the head, red from
either counts.

**Rerun servicing.** A red run on a ready head returns the pull request to
draft before any `rerun-owed` servicing. A rerun that then passes leaves a
green draft, and marking it ready runs CI again on that head.

### Moving a repository to `ci=ready`

One PR, made by hand at a pin of `0.8.1` or later: add `ci=ready` to
`.github/labels.conf`, make the three edits to every covered workflow, and
add the trigger and the job to the housekeeping caller (a `driver=crew`
caller becomes the stub above, keeping its `runner:` routing). Keep them
together: the job without the workflow edits drafts a pull request whose
CI then never runs on ready, and the workflow edits without the job leave
a pushed ready head untested.

The PR's own CI follows its own workflow files, so it runs the new way
from that PR on; the housekeeping caller and the sweep read the base
branch, so the conversions start once it merges.
`ceremony-upgrade`'s `0.8.1` crossing asks a tree for nothing, because no
tree below `0.8.1` can carry `ci=ready`: it moves the refs and the mirror,
and this move stays a deliberate one.

### No duplicate test CI after a merge

A merge to the default branch starts the test workflows on `push`, and
most of those runs re-test content the pull request's own run already
passed. The `tested-tree` action skips them, in a workflow that opts in.
It is independent of `ci=ready` and available at `0.8.1` and later.

A `pull_request` run tests `refs/pull/N/merge`, the head merged into the
base as the base stood then. In an opted-in workflow every tied job
records, right after its checkout, the tree it actually checked out
(`git rev-parse HEAD^{tree}`), and only when that is the merge ref's tree,
as an artifact, `ceremony-tested-tree-<tree>-<job>`, kept 30 days. A job
that checked out anything else (the pull request's head, another ref)
records nothing. On the push a merge makes, the `tested-tree` job compares
**trees, not commits**: a merge commit, a squash and a rebase each mint a
new SHA over the same content. It answers `duplicate: true` only when all
of these hold, and `false` on any doubt, so CI runs:

- this workflow's first line is `# category: test` or `# category: guard`
  (release, build and deploy workflows are never skipped, whatever they
  call), and it carries the line `# tested-tree: merge-ref`, which says
  its tied jobs test the merge ref;
- no job the push would skip (a tied job, or any job that needs one,
  transitively) may run differently on the push. A best-effort lint over
  the workflow's text, not a guarantee, refuses the skip when such a job,
  or the workflow-level `env:` or `defaults:`, reads the event, a ref or a
  secret: `github.event_name`, `github[...]`, `toJSON(github...)`,
  `github.ref`, `ref_name`, `ref_type`, `ref_protected`, `base_ref`,
  `head_ref`, `github.event.*` beyond the draft flag, `$GITHUB_EVENT_NAME`,
  `$GITHUB_REF` and its kin, `$GITHUB_EVENT_PATH`, `secrets.*`,
  `env.*SECRET*` or `vars.*`; or when it calls a reusable workflow or a
  local action (`uses: ./…`, other than `tested-tree`), runs in an
  `environment:`, or is a matrix job;
- the pushed commit is a merged pull request's merge commit (a direct
  push runs);
- one `pull_request` run of this same workflow on that pull request's head
  concluded `success` and recorded the pushed tree **in every job the push
  would skip**, and none of those artifacts has expired.

A base that moved after the pull request's run gives a different tree,
so CI runs; a pull request updated with its base before the merge makes
the trees match. Every failed read answers `false`, and neither step of
the action ever fails its job.

The run that counts is the merged pull request's own successful run of
this workflow, the run the merge gate (the sweep, or crew's engine)
accepted as the merge's proof. That run is the pull request's own: it
executed the pull request's code, from the pull request's own copy of the
workflow, and its jobs' records of the trees they tested are
self-reported. The skip therefore trusts that run's report of what it
tested, a little more than the merge gate trusts its verdict. Its limits:
a pull request that edits its own workflow or the record step can make
its run record a tree it never tested, and the scan reads the pushed
commit's workflow text, which the pull request also wrote. What stands
behind it is the review of that change and the merge gate on the pull
request's head, not the artifact. The binding
to the merged head, to this workflow's path and to each job is what keeps
another pull request's run from vouching for this merge.

Opt in with the marker line, add the `tested-tree` job, and tie to it the
**root jobs** (the jobs that need nothing else), each with a record step
right after its checkout. The post-merge duplicate is skipped:

```yaml
# category: test
# tested-tree: merge-ref
name: CI
# ...
jobs:
  tested-tree:
    # No duplicate test CI after a merge (#645): on a push, answers whether
    # the merged pull request's run already tested this tree in every tied
    # job. Never fails the run.
    if: github.event.pull_request.draft != true
    continue-on-error: true
    runs-on: ubuntu-latest
    permissions:
      contents: read        # the tree, and this workflow's text
      actions: read         # the tested-tree artifacts and their runs
      pull-requests: read   # the merged pull request behind a push
    outputs:
      duplicate: ${{ steps.tree.outputs.duplicate }}
    steps:
      - id: tree
        uses: heavy-duty/ceremony/actions/tested-tree@<pinned-tag>
  test:
    # A root job: tested-tree is its only need.
    needs: tested-tree
    if: ${{ !cancelled() && github.event.pull_request.draft != true && needs.tested-tree.outputs.duplicate != 'true' }}
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
      # The tree this job checked out, recorded when it is the merge ref's.
      - uses: heavy-duty/ceremony/actions/tested-tree@<pinned-tag>
        with:
          record: "true"
      - run: make test
```

- **`needs: tested-tree` is a root job's only need.** `!cancelled()`
  drops the implicit `success()` for every need at once, so a job that
  needs `[lint, test, tested-tree]` with it would run, and pass, after
  `test` failed. A job that already needs other jobs gets neither the
  `needs:` entry nor the `if:`: it keeps its default, and a duplicate push
  skips it through the root jobs it needs.
- **`!cancelled()` is load-bearing on a root job.** Without a status
  function a job is skipped when a job it needs fails, and the rollup
  reads a skipped check as passing. The action's steps never fail the
  job. A failure that does happen (a lost runner) still shows as a red
  `tested-tree` check run, which ceremony's gates grade as red even with
  `continue-on-error`: `continue-on-error` only keeps it from failing the
  run. With `!cancelled()` the root job then runs on an empty answer,
  which is not `true`.
- **Every job the push would skip records.** That is every job whose text
  reads `needs.tested-tree.outputs.duplicate` (or
  `needs['tested-tree']`), and every job that needs one of them, however
  deep. The answer needs a record from each, from one run; one without
  the record step means the workflow never skips. A matrix job never
  skips today. Give its record step `matrix: ${{ toJSON(matrix) }}`
  anyway: each leg's record then names its values, so no leg's record can
  stand for another's.
- **No event- or secret-dependent steps in a tied job.** A step gated on
  the event, a ref or a secret, an event-dependent matrix, or a reusable
  workflow can do on the push what it never did on the pull request. The
  action refuses the skip for the whole workflow when a tied job's text
  reads any of them; move such a step into a job that is not tied.
- The draft gate is the one from [The test and guard
  workflows](#the-test-and-guard-workflows); a `ci=push` repository leaves
  it out of both jobs.
- **A skipped duplicate is not a verdict on the default branch.** Its run
  concludes success with the tied jobs skipped, which says only that the
  merged tree was tested on the pull request. Nothing in ceremony reads
  the default branch's checks to admit another merge: every merge is
  gated on its own pull request's head, and under `ci=ready` a suite
  whose jobs all skipped is never a pass there. Do not make a deploy or
  another gate read this run's success as "the default branch is green"
  beyond that: tie no such job, and keep a `workflow_run` deploy on a
  release, build or deploy workflow, which never skips.

**Jobs that must not be tied**, because a skip on the push would lose work
the pull request's run never did:

- a job that runs only on `push`: an upload, a coverage report, or an
  artifact a `workflow_run` deploy consumes;
- a job that is filtered on a pull request (by changed paths, a label, or
  an `if:` of its own) but runs in full on the push: its pull request run
  did not test what its push run would;
- a job that checks out the pull request's head instead of the merge ref:
  its record step finds a different tree and records nothing, so the
  workflow never skips; leave it untied and the rest can.

Such a job stays as it was. If a whole workflow is made of them, it does
not opt in at all.

## Labels automation

The labels automation is two reusable workflows since #209, adopted
together at the same pin:

- **`labels.yml`** — the event-facing half, called on PR and issue events.
  Two jobs: additive path-based `scope:*` labels, and a few-seconds
  `trigger` job that wakes the sweep by dispatching the consumer's sweep
  caller (`gh workflow run`, plain `GITHUB_TOKEN` — `workflow_dispatch` is
  one of the two documented exemptions from the token's no-retrigger rule,
  so no PAT anywhere in the path and no loop: the sweep dispatches
  nothing).
- **`labels-sweep.yml`** — the reconcile sweep: PR state, blockers,
  handoff, stale status, the issue work queue, and the `needs-ruling`
  invariants on both surfaces — the bare-flag check and the 7-day
  comment-only nudge (#52; the sweep reads that flag and never writes it).
  Detached from PR-triggered runs on purpose: all sweeps serialize through
  one shared concurrency group, and GitHub records every queue-displaced
  run as CANCELLED — harmless (the surviving sweep does its work) until it
  rode a `pull_request_target` run and the ❌ landed on that PR's checks
  as fake red CI that GitHub refuses to rerun (crew#250: `gh run rerun`
  and its `--failed`/`--job` forms all decline a queue-displaced run).
  Behind its own run — from `0.7.14` a dispatched run of the housekeeping
  caller — a displaced sweep cancels on the
  Actions tab, attached to no PR; of the labels jobs, PR checks show `scope` and the green
  `trigger` only. **Two jobs since `0.7.7`** (#506): a `bootstrap` job that
  upserts the taxonomy and does nothing else, and the `reconcile` sweep
  above. They carry separate concurrency groups, so a bootstrap press waits
  in an effectively uncontended queue instead of competing with every sweep
  the board raises — the upsert being the one displaced work item no
  surviving sweep redoes. Both take the caller's `runner` input, and the
  caller's `with:` block, `permissions:` and `workflow_dispatch` inputs are
  unchanged: consumers get the split at their next pin bump with no edit.

The consumer keeps its path mapping in `.github/labeler.yml` and its
review panel plus scope taxonomy in `.github/labels.conf`.

`0.7.4` (#441) — the sweep also diagnoses four board shapes:
`idle`, `deep`, `cycle` and `stalled`. These diagnostics are comment-only: they
add no label, change no queue state and re-point no dependency edge. `deep`
posts on each chain head. `idle` does too when the graph has a head; when an
idle graph has none, it posts on each blocked cycle member instead. `cycle`
posts on every member because a cycle has no head. `stalled` posts on the head
alone — head meaning zero indegree, exactly as `deep` means it — so a cycle
member never carries it and the `cycle` family reports that set instead. It
fires only where three terms hold together, none of which implies another: the
head is `claimed`; the head has an open PR whose check rollup concludes
`FAILURE` (that alone — pending, absent or unreadable is a different sentence
from "this head is red"); and the chain it heads is at or above the stalled
threshold, counting the head itself. So a chain deep enough to trip `deep`
behind a `claimed` head whose PR is green is silent here, and so is a `claimed`
red head with nothing queued behind it — the first is ordinary work and the
second is one builder's fix round, and only the conjunction is the whole
chain's problem. That red-head term is graded with the same classifier that
decides `blocker:ci-red`, so the flag and that label cannot disagree, and
`rerun-owed` does not exempt a head from the flag: that label says the builder
owes nothing, not that the board does. Deduplication is per family and keyed to
the shape, so an unchanged shape does not re-post and a changed one does. The
`deep` and `stalled` thresholds are each a constant in the shared automation,
not a consumer setting in `.github/labels.conf`, and neither is derived from
the other — they answer different questions; a different threshold belongs in
that shared implementation. The comments themselves carry their current wording
and remedies rather than duplicating them here.

**Additive means additive** (available at `0.3.0` and later — #130): the
scope job's only label
write is `POST /issues/{n}/labels`, which adds the derived scopes and removes
nothing, so a label applied while the job runs survives it. Earlier tags used
`actions/labeler@v5`, which — even under `sync-labels: false` — replaces the
whole label set and silently drops a label written mid-job (ceremony#128 lost
its `release` that way). With the same pin bump, `.github/labeler.yml` keeps
its format but the accepted shape becomes exactly the one this guide has
always shown: label → `changed-files` → `any-glob-to-any-file`, block or flow
style, globs over `**`, `*` and `?` (`**` crosses `/`, the others do not; the
whole path must match). Any other labeler key — `all-globs-to-all-files`,
branch matchers, negations — fails the run loudly instead of being
half-honoured. The reconcile sweep also notices (never sets) when a non-draft
PR carries a bare `X.Y.Z` version differing from its base but no `release`
label. The merge itself is refused by nothing; what the release path refuses,
*after* that merge, is creating the release — the version transitioned and no
merged, release-labeled PR is behind the commit, so nothing publishes. At
`0.7.7` and later (#501) the sweep says so as **a comment on the pull
request**, once per episode, retracted when the label arrives; the
`::warning::` annotation it has always emitted stays beside it. That
annotation alone was the whole notice until `0.7.7`, and it attaches to the
check run that emitted it — a run on the sweep's own branch, so it is not
reachable from the pull request. ceremony#500 merged unlabelled and published
nothing with 21 such annotations standing behind it.

Both callers are jobs of the [housekeeping caller](#housekeeping-caller):
`labels`, the event-facing half, and `sweep`, the detached one, which the
`trigger` job wakes by dispatching `housekeeping.yml` itself. Tags before
`0.7.14` published them as two files, `labels.yml` and
`labels-sweep.yml`; the history below is told in that layout, and the
published stubs of those tags remain the ones their crossing writes.

Naming any permission sets every unnamed permission to `none`. Public
repositories allow check data to be read regardless, but a private consumer
needs the explicit reads in the stub; without them the failure appears as an empty
`state:*` axis on the board rather than a red workflow run. The `labels`
job's `actions: write` is different — it is required everywhere, public
repos included: the trigger job's `gh workflow run` is a write, and without
it every event run goes red at the trigger.

**The failure mode to know before bumping**: a consumer that bumps its pin
to a #209-carrying tag without adding the sweep caller keeps green-looking
silence nowhere — the trigger job goes **red on every PR and issue event**
(workflow-not-found; likewise on a sweep caller missing its `bootstrap`
input, or a labels caller missing `actions: write`), and event-woken sweeps
stop until the caller lands. That loudness is deliberate: never read
silence, or a green `scope` alone, as health. Make the adoption one atomic
PR — pin bump, sweep caller file, `actions: write` line together.

The `issues:` trigger is available at `0.2.0` and later — `0.2.0` is the
first tag carrying ceremony#32. A consumer pinned to `0.1.0` omits it. Adopt
it only by bumping every ceremony reference to `0.2.0` or later; never mix
refs to adopt it early. The type list has grown then narrowed across tags:
`0.2.0` (ceremony#32) shipped `[opened, labeled, unlabeled, assigned,
unassigned, closed]`; `0.3.0` (ceremony#144) added `edited` and `reopened`;
ceremony#199 narrows it to `[opened, closed, edited, reopened]` and relaxes the
cron to hourly, so a consumer picks up the smaller trigger surface at the pin
bump to the first tag carrying ceremony#199. The narrowing drops
`labeled`/`unlabeled`/`assigned`/`unassigned` — validation and the 48h claim
clock, which the hourly cron catches within one cadence, and `labeled`/
`unlabeled` were the issues-churn source — while **keeping** #144's `edited`/
`reopened`: those carry a queue-state change an event uniquely carries (a body
rewrite of `Blocked by #N`, and a closed issue re-entering the queue), so the
must-fail in ceremony#199 keeps them on events. `opened` drives the
mint→`needs-triage` check and `closed` the blocker-closes→`ready` self-heal;
the stub and ceremony's own caller stay byte-for-byte identical, the parity
#144 established.

The two-caller split (ceremony#209) is available at `0.4.1` and later. A
consumer pinned to `0.4.0` or earlier keeps the previous single-caller
shape — the labels caller carrying the cron, `workflow_dispatch`, and
`actions: read` — and adopts the split at the pin bump to `0.4.1` or
later. Never mix refs to adopt it early.

The migration is **one atomic PR** with exactly four edits — crew, the
consumer whose displaced-check evidence drove #209 (crew#227, crew#250),
is the worked example; written here against `0.4.1`, the first tag
carrying the split:

1. **Pin bump, every reference together** ([Version pinning](#version-pinning)):
   `0.4.0` → `0.4.1` in the labels caller's `uses:` line **and in every
   other ceremony `uses:` in the repo** — crew also pins in
   `release.yml` and its `ci.yml` guard steps. A repo on the doctrine
   mirror re-runs `docs-sync --fix` in the same PR.
2. **New file `.github/workflows/labels-sweep.yml`** — the sweep caller
   stub as `0.4.1` published it, verbatim, `bootstrap` input included (the trigger's
   `-f bootstrap=no` dispatch is refused if the input is undeclared).
3. **The hourly cron RELOCATES — it is moved, never copied.** Delete the
   `schedule:` block (and the bare `workflow_dispatch:`) from the labels
   caller in the same edit that adds the sweep caller.
   **Warning**: a consumer that copies the sweep caller and leaves the
   old schedule on the labels caller gets DOUBLE sweeps — every cron tick
   fires both callers into the one shared `labels-reconcile` group — so
   displacement goes **up**, and the fix reads as the bug getting worse.
4. **`actions: write` on the labels caller** — consumers carry
   `actions: read` today (crew does); the trigger job's `gh workflow run`
   is a write. The sweep caller keeps `actions: read`.

Bump without the sweep caller and the trigger job goes red on every PR
and issue event — the loud failure mode above — so never split these
four edits across PRs.

**[`ceremony-upgrade`](#ceremony-upgrade--the-bump-run-for-you) performs
this migration for you**: point
it at `0.4.1` from the root of your checkout and it moves every ceremony
ref, writes `.github/workflows/labels-sweep.yml` from the stub `0.4.1` published,
relocates your cron onto it with your own cadence, grants `actions: write`,
and re-syncs the mirror — the same four edits, in one commit's worth of
tree. It stops at `0.4.1` whatever tag you asked for, tells you the pin it
left you at, and grades the rest of the move the next time you run it. The
four edits above stay the procedure: they are what the command performs,
they are what a reader checks its output against, and they are the answer
where it refuses. It refuses whenever it cannot anchor an edit
unambiguously — a sweep caller already in the tree under either spelling,
two `schedule:` keys, a `workflow_dispatch:` carrying inputs of your own,
no `permissions:` block, an `actions:` grant it did not write (anything
other than one `actions: read`, a write you granted by hand included, and
the value is compared as written, so a quoted `'read'` is not one), a
`name:` whose quoting it cannot decode, a `with:` it cannot read, an `on:`
block carrying nothing but the two triggers it relocates (performing the
edits there would leave your caller with no trigger at all, and what
triggers it instead is yours to decide) — and a
refusal leaves the tree byte-identical, so the hand procedure is always
still open to you. Every refusal names the file, the line and the shape,
so what to do by hand is one edit away from what it told you.

`pull_request_target` is intentional: fork PRs need the base repository's
token to write labels. The reusable workflows execute no PR code. They check
out only the consumer's base branch and the pinned ceremony implementation.
The #52 ruling invariants ride exactly these triggers — but the caller above
is no longer the #18 shape, so adopting current triggers is a stub edit, not
a bare pin bump. `review_requested` and `review_request_removed` on
`pull_request_target:` shipped in `0.3.0` (ceremony#137) — the wake that
clears `blocker:unrequested` the moment the panel is asked, without which a
quiet repo wears that flag until the backstop cron; a consumer picks them up
by pinning `0.3.0` or later, never through mixed refs.

`.github/labels.conf` has one mandatory panel setting, one mandatory
`triage-actors` setting, zero or more optional per-author panel rows, and
then zero or more scope rows:

```text
panel=claude-bot example-codex-bot example-grok-bot
panel[example-builder]=example-codex-bot example-grok-bot
triage-actors=example-triage-bot
scope:cli|C5DEF5|The command-line surface
scope:docs|C5DEF5|Documentation
```

The mandatory `triage-actors=` setting is likewise accepted at `0.2.0` and
later, and not by `0.1.0`. At that tag the file contains `panel=` plus scope
rows only; adding `triage-actors=` is a parse failure, not an ignored setting.
Add it at the same pin bump as the `issues:` trigger — `0.2.0` or later —
never before it and never through mixed refs.

The optional `panel[<login>]=` rows are available at `0.5.0` and later (#224). A row names
the effective panel for PRs authored by exactly that login — the reconciler
computes that PR's required set from the row, minus the author as always —
and every other author keeps the base `panel=`, which stays mandatory. The
panel is configured or it is the base one: ceremony never infers a reviewer
set from the model behind a login. On any earlier pin a bracketed row is a
**parse failure, not an ignored setting** — the same shape `triage-actors=`
bought at `0.2.0`, but harsher in practice: the reconcile job dies on every
PR event and every sweep until the row is removed, so the whole label board
goes down. Add the row only at or after the pin bump that carries it, never
before it and never through mixed refs.

**[`ceremony-upgrade`](#ceremony-upgrade--the-bump-run-for-you) crosses this
tag for you**, and crossing it is the whole of the migration: `0.5.0` asks a
tree moving forwards for nothing. Point the command at `0.5.0` and it moves
every ceremony ref and re-syncs the mirror, and that is the migration
performed — it writes no `panel[<login>]=` row, because the row is optional
and which logins are on which panel is yours to choose. The hazard the
paragraph above names is a move *backwards* across this tag with a bracketed
row already written, and the command refuses every backwards move outright,
so there is no shape of this crossing it performs half.

Both actor lists are whitespace-separated. `triage-actors` names the identities
allowed to mint issues without the sweep applying `needs-triage`. Label rows use exactly
`name|color|description`; blank lines are ignored and extra pipes are refused.
There are no comment lines: every non-blank line must be the `panel=`
setting, a `panel[<login>]=` row, the `triage-actors=` setting, or a label
row, so `#`-prefixed prose is a parse failure, not a comment (rig #13's
conversion found this the hard way — keep the file data only).
Core state, blocker, work-queue, and release labels come from ceremony. Scope
rows remain consumer-owned because paths and surfaces differ by repository.

After adding the callers and configuration, dispatch the sweep caller once
to bootstrap labels on a fresh repository. A bare dispatch is also the
operator's general manual full-board sweep — the answer when the board
looks wrong now rather than after the next scheduled cadence:

```sh
gh workflow run housekeeping.yml -R <owner>/<repo>
```

A repository still on the four-file layout dispatches `labels-sweep.yml`
instead. Ceremony dogfoods the caller under the filename
`self-housekeeping.yml`, so the equivalent command in this repository
substitutes that filename. Scheduled and trigger-driven runs only
reconcile; they do not repeatedly upsert the taxonomy (the trigger's
dispatch carries `bootstrap=no`). **The taxonomy changes only on a
bootstrap dispatch** — the reconciler's one gate is that `bootstrap`
input, so no board event and no cadence can install, rename or retire a
label. When a ceremony pin bump adds a core label, bump the pin first and
then re-dispatch: the label arrives on that dispatch and on no earlier
run. That re-dispatch is the press below, and it is verified rather than
assumed. The scheduled sweep warns when the pinned taxonomy declares a
core label the repository lacks, which is the nag in the meantime (#472).

### A bootstrap press that reports whether it ran

The bare dispatch above needs no check, because a displaced one costs
nothing: a reconcile sweep evicted from the queue is redone by the next
sweep, and the board converges either way. **A bootstrap press is the one
dispatch that is not lossless.** Every sweep that could survive in its
place is one of the reconcile-only runs named above — which is why an
evicted reconcile sweep costs nothing and an evicted bootstrap press costs
the row it was pressed for.

The queue is the shared `concurrency` group every sweep in the repository
runs under, and GitHub holds one running run plus one pending run there. A
third arrival evicts the pending one, which ends `cancelled` having
executed no steps. `gh workflow run` prints `✓ Created workflow_dispatch
event` for that press exactly as it does for one that runs, so at the
terminal the press that installed the taxonomy and the press that
installed nothing are the same two words. Resolve the run and read its
conclusion:

```bash
repo=<owner>/<repo>
ceremony_ref=<pinned-tag>
me="$(gh api /user --jq .login)"
dispatched_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
gh workflow run housekeeping.yml --repo "$repo" -f bootstrap=yes
run_id=
for attempt in {1..12}; do
  run_id="$(gh api -X GET \
    "/repos/$repo/actions/workflows/housekeeping.yml/runs" \
    -f event=workflow_dispatch -f "created=>=$dispatched_at" \
    -f per_page=100 |
    jq -r --arg me "$me" \
      'first(.workflow_runs[] | select(.actor.login == $me) | .id) // empty')"
  [ -z "$run_id" ] || break
  sleep 5
done
test -n "$run_id" || { echo "bootstrap dispatch never appeared" >&2; false; }
gh run watch "$run_id" --repo "$repo" --exit-status
```

The resolution discriminates on `actor.login` for the reason given under
[On-board a fleet-worked repo](#on-board-a-fleet-worked-repo): the trigger
job dispatches this same workflow, so on any trafficked board the newest
`workflow_dispatch` run is almost certainly not yours, and `-u` filters
`triggering_actor`, which does not separate the two.

**A `cancelled` conclusion here means the taxonomy was not touched.** It is
not an error and not a transient. It is eviction from the shared queue: the
run executed no steps, and every label the press was for is still absent.
The correct response is to press again — re-run the block above, and keep
pressing until it exits zero. Do not go looking at the pin. A pin that is
behind fails the run or leaves rows missing afterwards; it does not cancel
the run.

**Where several presses in a row have been evicted, create the rows by
hand.** This is the same escape hatch the on-boarding section above uses
for the bootstrap-order problem, and it is evidence and not a workaround
around the check: the rows come from `core_label_rows()` at the ref the
repository is pinned to — the same source a bootstrap dispatch upserts
from — and the reconciler upserts rather than replaces, so a later
surviving press makes them canonical either way.

```bash
gh api "/repos/heavy-duty/ceremony/contents/actions/labels-reconcile/labels-reconcile.sh?ref=${ceremony_ref}" \
  --jq .content | base64 --decode |
  awk -F '|' '
    /^core_label_rows\(\) \{/ { in_function = 1; next }
    in_function && /^  cat <<.*EOF/ { in_rows = 1; next }
    in_rows && /^EOF$/ { exit }
    in_rows { print }
  ' |
  while IFS='|' read -r name color description; do
    gh label create "$name" --repo "$repo" --color "$color" \
      --description "$description" --force
  done
```

`--force` makes that idempotent, so it is safe over a partially applied
press. Confirm the result with the full-taxonomy comparison under
[On-board a fleet-worked repo](#on-board-a-fleet-worked-repo) — six
familiar-looking labels are still not proof that the dispatch ran.

### Letting the sweep merge a converged PR

*Only humans merge* is this organization's default and stays the default
here. A repository may delegate that one press to the reconciler, and this
subsection is the whole of what that costs. It is a diff you apply
deliberately: the stubs above pass no auto-merge input and grant no write,
so a repository that copies them is unaffected by everything below.

**1. The four inputs.** All live on the **sweep** caller and default inert.
The merge toggles govern disjoint sets: `auto_merge` selects ordinary PRs and
`auto_merge_release` selects `release`-labelled PRs.

| input | accepted | default | what it does |
|---|---|---|---|
| `auto_merge` | `off`, `merge`, `squash`, `rebase` | `off` | governs ordinary PRs; the non-`off` value is their merge method |
| `auto_merge_release` | `off`, `merge`, `squash`, `rebase` | `off` | governs release PRs; the non-`off` value is their merge method |
| `post_merge_workflow` | a workflow filename or name in this repository | *(empty)* | dispatched once after a merge this sweep performed; empty dispatches nothing |
| `release_workflow` | the release caller's filename or name | *(empty)* | dispatched with `merged-sha` after a release merge; empty prevents release auto-merges |

Any other merge-toggle value fails loudly rather than being read as `off`.
Workflow names are not validated here: existence, a `workflow_dispatch:`
entrance and token access are questions `gh workflow run` answers by failing.

```yaml
jobs:
  sweep:
    uses: heavy-duty/ceremony/.github/workflows/labels-sweep.yml@<pinned-tag>
    with:
      auto_merge: squash            # off | merge | squash | rebase
      auto_merge_release: merge     # independent; omit to keep releases human
      post_merge_workflow: ci.yml   # omit to dispatch nothing
      release_workflow: release.yml # required when auto-merging releases
```

Add those under the `sweep` job's existing `with:` key alongside
`pr_workflow_name` and `runner`; do not repeat the key.

**2. The two permission changes, on the caller.** A called workflow cannot
raise what its caller grants (box#97, as at
[Release workflow](#release-workflow) above), so these go on **your**
housekeeping caller's `sweep` job — its own `permissions:` block — and
nowhere else. Change that job's `contents:
read` to `contents: write` — the merge is a write to `main` — and its
`actions: read` to `actions: write`, which `gh workflow run` needs for either
dispatch. Take `actions: write` only if you set a workflow input;
`contents: write` only if you set a merge toggle. **A consumer that changes
neither permission is unaffected by this whole feature**, inputs included:
without `contents: write` the merge simply fails and is logged.

**3. What the reconciler refuses to merge**, in the order it asks, and it
merges only when all five pass:

1. **Not opted in** — the governing toggle is `off` (`auto_merge_release` for
   a release PR, `auto_merge` for every other PR).
2. **Not this pass's own `state:needs-human` verdict.** The trigger is the
   conclusion this sweep just computed from the PR's blockers, draft state
   and current-head approvals — **never the `state:needs-human` label**,
   whoever set it. A builder, a reviewer or an operator who applies that
   label by hand merges nothing: the sweep re-derives the verdict from
   scratch every pass, so a hand-set label that the facts do not support is
   corrected rather than obeyed. The label being writable by anyone is
   exactly why it is not the trigger.
3. **Release dispatch absent** — a release PR is refused when
   `release_workflow` is empty, even if `auto_merge_release` is on.
4. **Not authored by a fleet login** — the author must appear in this
   repository's `.github/labels.conf`, in `panel=`, in any
   `panel[<login>]=` row, or in `triage-actors=`. A human's PR and an
   outside contributor's PR are never auto-merged.
5. **Not `MERGEABLE`** — GitHub's own mergeability, so a conflicted or
   blocked PR is refused.

Two locks, not one: the head is re-read immediately before the merge and
the merge itself is pinned to that SHA, so a push arriving in the seconds
between the grading and the press loses the race rather than the review.
Every merge the sweep performs posts a provenance comment on the PR naming
the head, the method and the setting that authorised it. A release-label
change in either direction during confirmation refuses rather than reselecting.

**4. The push-run cost — read this before opting in.** A commit merged with
the workflow's own `GITHUB_TOKEN` raises **no `push` event**, so a `push`-
triggered workflow does not run and your `main` stops being graded. Nothing
goes red; it goes quiet, which is worse. Two lines fix it, and you need
both:

- name that workflow in `post_merge_workflow` on the sweep caller;
- add `workflow_dispatch:` to that workflow's **own** `on:` triggers, since
  a workflow without it cannot be dispatched at all.

A failed dispatch is logged and non-fatal: the merge has already happened
and stands.

For a release auto-merge, overlay this entrance and pass-through on the
consumer release caller from [Release workflow](#release-workflow), then name
that caller in `release_workflow`:

```yaml
on:
  workflow_dispatch:
    inputs:
      merged-sha:
        description: Full release-PR head SHA already merged to main
        required: true
        type: string
jobs:
  release:
    with:
      merged-sha: ${{ inputs.merged-sha }}
```

The sweep dispatches it only after the release merge, using the exact head it
graded and pinned. A failed release dispatch is loud and non-fatal because the
merge already stands.

**5. The approval-latency note.** The housekeeping caller carries no
`pull_request_review` trigger, so the round's final approval wakes nothing
and the merge waits for the next scheduled sweep — up to an hour on the
recommended cron. A consumer that wants the press to follow the approval
makes these edits to its **own** housekeeping caller, and never the first
alone: the trigger, the `labels` job's `if:` so the event reaches the
dispatch, and each guard's `if:` (`refs-not-closing`, and `release-label`
from `0.8.0`) so the run a review starts on the PR head runs the guards
too. A review run with a guard skipped would be the newest entry of that
guard on that head, and a skipped entry grades as passing — it would hide a
red guard from the sweep, the only gate in front of the merge.

```yaml
on:
  # ...the stub's triggers, then:
  pull_request_review:
    types: [submitted]

jobs:
  labels:
    if: github.event_name == 'issues' || github.event_name == 'pull_request_review' || (github.event_name == 'pull_request_target' && github.event.action != 'edited')
  # ...
  refs-not-closing:
    if: github.event_name == 'pull_request_target' || github.event_name == 'pull_request_review'
  release-label:
    if: github.event_name == 'pull_request_target' || github.event_name == 'pull_request_review'
```

**6. The stubs above stay minimum-permission and are not edited by this.**
The copyable `sweep` job keeps `contents: read`, keeps `actions: read` and
passes neither input; the copyable caller keeps its trigger list as
shown. Opting in is the diff in points 1, 2 and 5 applied on purpose, never
the default anyone pastes.

### Letting the maintainer merge

The operator merges by default, and the maintainer's verdict is advice
([MAINTAINER.md](../MAINTAINER.md)). Two settings in `.github/labels.conf`
hand the press to the maintainer's `merge-approved`. They are independent
of each other and of the sweep's `auto_merge` toggles above (under
`driver=crew`, the `auto_merge=` and `auto_merge_release=` lines
`ceremony-maintain` reads from the same file). The two families answer
different questions: `auto_merge` lets the sweep merge a PR that is ready
and green with nobody's say-so, and `maintainer_merge` lets one named
identity's `merge-approved` merge it through the gate below. Both select
release PRs by the `release` label, and either may be on alone:

```text
maintainer=<login>
maintainer_merge=squash
maintainer_merge_release=off
```

Each value is everything after the `=`, and labels.conf has no comment
syntax, so write nothing else on the line. This example names the
maintainer, lets it merge ordinary PRs with squash, and keeps release PRs
for the operator.

| setting | default | when not `off` |
| --- | --- | --- |
| `maintainer` | *(nobody)* | names the identity whose `merge-approved` the gate accepts; several, space-separated, are allowed |
| `maintainer_merge` | `off` | the maintainer's `merge-approved` merges any PR that does not carry `release`, with this method |
| `maintainer_merge_release` | `off` | the same for PRs carrying `release` |

So a repository can let the maintainer merge ordinary PRs and keep
releases for the operator, or turn both on. A value outside the closed set
is refused. So is a dial turned on with no `maintainer=` line, because a
dial nobody can turn is a conf error, not an open gate.

Ceremony states the gate and the driver presses the button. The gate is
the command `bin/ceremony-merge-gate`:

```sh
bin/ceremony-merge-gate --repo <owner>/<repo> --pr <n> --sender <login> --head <sha> [--format json]
```

It answers `merge` (exit `0`) only when all of these hold, checked in this
order:

1. the sender is a `maintainer=` identity;
2. the dial for the PR's kind is not `off`;
3. the PR is open and not a draft;
4. the PR carries `state:needs-human`, so the panel has converged;
5. the PR's head is still `--head`, the sha the maintainer judged. The
   flag is required: an approval never carries over to a push nobody
   judged;
6. CI at that head is mergeable now, graded by the command itself and not
   read from the label: under `ci=ready` the check-suite grade of
   [CI on ready](#ci-on-ready) (green, or no CI after the grace), under
   `ci=push` the check rollup the sweep grades (passing with at least one
   check that ran, or no checks 15 minutes after the pull request's last
   update), with the housekeeping caller's own runs dropped and its guards
   kept. A covered workflow that never reported passes only with a
   maintainer's `ci:waived`. A
   rerun or a status that went red after the sweep labelled the PR refuses
   here.

Anything else answers `refuse` (exit `1`) with the reason. A missing
flag, an unreadable fact or a malformed conf exits `2`, with no verdict.
`--format json` prints `{"verdict", "setting", "method", "head_sha",
"reason"}`, where `method` is the dial's value and the method to merge
with, and `head_sha` is the head the gate checked. The command reads and
never merges. In a crew-driven repository, crew's engine asks it when the
maintainer's `merge-approved` message arrives, takes the sender from the
box the message came from (never from a field of the message), and on
`merge` merges with that method and with `head_sha` as the merge API's
`sha`, so a push between the gate and the press fails the merge instead
of landing unjudged code. Without an engine, a human maintainer reads the
same gate and presses merge themselves wherever the dial allows. No branch
protection stands behind that merge: the gate's own reading of the guards,
`release-label` included, is the check.

Maintainer merging is available at `0.8.0` and later.

## Rerun servicing

`0.7.4` — the `ci-rerun` job of the
[housekeeping caller](#housekeeping-caller) (its own `ci-rerun.yml` caller
before `0.7.14`), independent of the labels jobs.

A fork PR's `pull_request` run lives in the **base** repository, and rerunning
it needs `actions: write` there. No fleet identity holds that right — builders
are fork authors and the review bots measure `triage: true` and nothing more —
so a head that is red on a flaky runner used to wait for a human to press the
button. `rerun-owed` names that state; `ci-rerun.yml` services it. The builder
sets the label with its evidence comment (`🔁 rerun owed at head <sha>`), and
this workflow starts the one rerun, removes the label, and comments the new
attempt's URL.

Four gates are measured at service time and none is inherited from the label:
the label's actor is a fleet identity named in this repository's own
`.github/labels.conf` — the `panel=` line, a `panel[<login>]=` row's bracketed
login or its listed reviewers, or the `triage-actors=` line — the
PR's head still is the one the evidence names, the newest non-successful run at
that head concluded `failure` — a cancelled or in-flight run is not a verdict
(#139, #209) — and that run is on attempt 1. **A refusal leaves the label
standing** and comments which gate refused and what a human would have to do;
only a started attempt clears it.

Which runs are candidates is bounded the same way. A `pull_request_target` run
carries the PR **head's** SHA, so every workflow the label event wakes — your
housekeeping caller itself, any other caller triggered on `labeled` —
appears in the run list at that head alongside the checks. None of them is the
run the label is about, so a candidate must have been **created before the
evidence comment that names the head**: the builder evidenced a head it saw
red, and a run that did not exist when that comment was written cannot be the
one it names. Beyond the housekeeping workflow's own runs, below, nothing is
filtered by workflow name or by event kind, so a red
`pull_request_target` check of your own — as unrerunnable by a fork author as
any other — is serviced like the rest, as long as it was there to be
evidenced.

The job holds a privileged token, so what it does is bounded by construction:
it checks out this repository's default branch and the pinned ceremony
implementation, never the PR head, runs no PR-authored code, and makes API
calls only. There is no schedule and no retry — it acts on one label event and
stops.

The job runs only on a `labeled` event whose label is `rerun-owed`, and the
run that event starts is never cancelled by a later one. The housekeeping
workflow's own runs are never candidates (a workflow does not grade its
own runs), which costs nothing for the refs guard in it — every PR
event runs the guard again, the `rerun-owed` label's own included.

**Keep the job's `permissions` block or it refuses every time.** Naming any
permission sets every unnamed one to `none`, and each of these three is load-
bearing: without `actions: write` the rerun call comes back `403` and the
workflow goes red with the label still standing; without `pull-requests: write`
it can neither clear the label nor say why; without `contents: read` the
checkout of this repository's default branch fails, so the job never reaches
the gate that reads `.github/labels.conf` at all. A consumer that adopts the
label without this job
gets the state and no servicing — which is where the fleet was before #424, and
the operator services it by hand.

**The roster is the second precondition, and it is measured against your own
conf.** A consumer whose `.github/labels.conf` names none of the identities
that set the label gets a refusal at gate 1 every time — the happy path above,
where the builder sets the label with its evidence comment and the rerun
starts, does not happen until the conf names that builder by one of the fields
the gate reads. So read your own file, and ask of it the question the gate
will: does it name whoever will actually set `rerun-owed` here? Gate 1 reads
three fields, listed with the gates above — the `panel=` line, a
`panel[<login>]=` row (its bracketed login as much as the reviewers it lists),
and the `triage-actors=` line — and a conf whose roster is review bots alone
answers **no** for every builder who is not also a reviewer. The skeleton in
`.github/labels.conf`'s own section above is the other way round: it carries a
`panel[example-builder]=` row, and a bracketed login is a fleet identity on
its own, so an adopter who copies it unchanged has a builder in the roster and
is **admitted**. The precondition bites the repository that drops
that row, or never writes one, and then has a builder set `rerun-owed`. Who
belongs in that roster is the repository's own call and is not something this
workflow decides: it reads the file and refuses anyone absent from it, and the
refusal comment names both the actor and the file so the fix is one edit away.

## Doctrine mirror

Machinery is consumed by reference — GitHub fetches the workflows and
actions above from the pin at run time — but documents have no runtime: an
agent reads the working tree it stands in. So the agent-facing doc set
declared by ceremony's `docs/VENDORED.txt` is vendored into each consumer at **`.ceremony/`**,
byte-identical to ceremony at the pin, plus a generated `.ceremony/README.md`
marking the directory machine-managed. `actions/docs-sync` owns the copy:
`--fix` writes it (and deletes what the manifest dropped — mirror means
mirror), `--check` re-diffs it in CI on every PR, so a hand edit or a stale
pin goes red instead of quietly governing.

`RELEASES.md` joins that mirror with the first tag carrying ceremony#248,
and is available at `0.6.0` and later: consumers add `.ceremony/RELEASES.md`
only with the ordinary pin bump and re-sync, never by copying it ahead of
their pinned doctrine set.

**[`ceremony-upgrade`](#ceremony-upgrade--the-bump-run-for-you) mechanises
this `0.6.0` crossing**: its plan names `.ceremony/RELEASES.md`, and the
end-of-run mirror re-sync writes it through `docs-sync --fix`. The same plan
says `refs-not-closing` becomes available, but the command writes no
`.github/workflows/refs-guard.yml`; adopting the guard remains the
consumer's own call under [Bootstrap a new repo](#bootstrap-a-new-repo),
whose housekeeping caller carries it as a job from `0.7.14`.

### Read the manifest, never a copy of it

Anything on the consumer's side that needs to know *which* documents are
vendored — a re-vendor script, a `docs-sync` equivalent, the task list of a
conversion issue — reads **the pin's `docs/VENDORED.txt`** and never names
the files itself. The manifest is available at the pinned ref from `0.1.0`
and later — it shipped with `actions/docs-sync` itself (ceremony#19), in the
same commit, and that tool has read it rather than a list since — and it is
one path per line, relative to ceremony's root, blank lines ignored:

```sh
# the vendored doc set at the ref this repo is pinned to
curl -fsSL "https://raw.githubusercontent.com/heavy-duty/ceremony/<pinned-tag>/docs/VENDORED.txt"
```

That is the whole benefit: a doctrine file added in ceremony — `RELEASES.md`
was the last, ceremony#248 — reaches every consumer at its next **ordinary
pin bump**, with **zero list edits** anywhere. A hardcoded list propagates
nothing, and its staleness is silent rather than red: `docs-sync --check`
asserts byte-identity for the files the list names and says nothing at all
about one it omits, so a consumer keeps a green guard while governing
itself with doctrine it no longer has.

What makes reading the manifest *sufficient* — rather than merely better
than a copy — is that ceremony's CI now refuses a root doctrine file that is
declared in neither the manifest nor a short in-script exemption list
(`.github/scripts/vendored-check.sh`), so the manifest at a tag is the
complete set as of that tag. That guarantee holds at `0.6.0` and later
(#251); the manifest is worth reading at every earlier pin regardless, since
it is what `actions/docs-sync` has always mirrored.

The consumer's ci.yml gains the guard alongside the others:

```yaml
      - uses: actions/checkout@v4
      - uses: heavy-duty/ceremony/actions/docs-sync@<pinned-tag>
```

`mode` defaults to `check`. There is no ref input: the action reads the pin
from the consumer's own `.github/workflows/release.yml` — the same single
`uses: …/release.yml@<ref>` line that pins the machinery, so one pin governs
machinery and doctrine alike, and a second pin cannot fall out of sync.

**Bootstrap on adoption**: add the release and labels callers first (the pin
must exist — the mirror is verified against it), then run `--fix` once from
the repo root and commit `.ceremony/` together with the callers:

```sh
curl -fsSL "https://raw.githubusercontent.com/heavy-duty/ceremony/<pinned-tag>/actions/docs-sync/docs-sync.sh" \
  | bash -s -- --fix
```

If the repo has no root `AGENTS.md`, `--fix` also scaffolds the thin stub
that routes agents to `.ceremony/AGENTS.md` — created once, never
overwritten; it is per-repo content the moment you edit it, so `--check`
asserts only that it exists.

Bumping the pin re-syncs the mirror in the same PR —
[the pin-bump procedure](#the-pin-bump-procedure).

### The guarded scaffold — ceremony owns a block, you own the rest

`.github/pull_request_template.md` is a third kind of file, and it is neither
of the two above. It cannot join the mirror: a pull request template only
works where GitHub reads it, and `.ceremony/` is not that place. It cannot be
a stub either — a file scaffolded once and never revisited sits at the
version it was written from while the machinery that renders into it moves
on, which is the measured failure this exists to stop.

So ceremony owns a **delimited region** of it and you own every other byte:

```
<!-- ceremony:pr-template:start -->
…ceremony's template at your pin, verbatim…
<!-- ceremony:pr-template:end -->
```

The markers are HTML comments, so they render as nothing in a pull request.
They are written by `--fix` and do **not** exist in ceremony's own copy of
the file, which is what keeps the comparison exact: the block's bytes and the
source's bytes are one thing to diff, not two.

**[`ceremony-upgrade`](#ceremony-upgrade--the-bump-run-for-you) mechanises the
`0.7.8` crossing**: its plan names this guarded-scaffold edit, and the mirror
re-sync at the end of the run writes the block through `docs-sync --fix`
rather than giving the upgrade command a second writer or a second reader of
the scaffold manifest.

- **`--fix`** replaces the block and touches nothing outside it. A
  *"Deployment notes"* section you added below, a house preamble above —
  both survive every future bump, byte for byte. Where the file exists with
  no block, `--fix` **appends** one rather than overwriting: a
  hand-maintained template is content, not garbage. Where the file does not
  exist, it is created carrying the block alone.
- **`--check`** fails at the mirror's severity — not a warning — when the
  file is missing, carries no block, or carries a block that has drifted from
  your pin.
- **Broken markers are a refusal, in both modes.** A start with no end, or a
  second start, means the block's boundaries are unknown, and every repair
  from there guesses at which of your bytes are ceremony's. Fix the markers
  by hand and re-run `--fix`; the tool will not delete content below a
  truncated block to make itself succeed.

The set is read from **the pin's `docs/SCAFFOLDED.txt`**, exactly as the
mirror's set is read from `docs/VENDORED.txt` and for the same reason: what
is scaffolded is decided at the pinned ref, so a bump that adds or drops one
re-shapes it in the same PR with no second list to maintain. It is one path
per line, relative to ceremony's root, blank lines ignored. A ref that
carries no such file has no guarded scaffolds and syncs exactly as it always
did.

The guarded scaffold is available at `0.7.8` and later (#559). **The pin bump
and the `--fix` run are one PR.** A bump onto this ref reds `docs-sync --check`
until the block exists, the same way a bump that adds a doctrine file reds
it until the mirror is re-synced — so run `--fix` from the repo root in the
bump PR itself and commit `.github/pull_request_template.md` alongside
`.ceremony/`. Splitting them leaves the default branch red in between, and
the repair is a second PR nobody scheduled.

## Requesting a doctrine change

The section above is how a document **reaches** you, and it is one-way by
construction: the marker in every `.ceremony/README.md` says these files are
never edited where they land. That leaves the opposite question unanswered —
what you do when the doctrine you were handed is itself the problem. This
section is the answer. It is a **route and not a mechanism**: nothing
automated crosses a repository boundary, and this repository is never told
who its consumers are or what they run.

**The address is a discussion here**, the door everything else already comes
through — `TRIAGE.md` opens *"You are the only door issues come through.
Humans and agents open discussions."* A request that arrives from a consumer
is not special enough to earn a second door, and a second door is how one of
them rots. Open it in
[this repository's discussions](https://github.com/heavy-duty/ceremony/discussions);
triage converges it to one of its five outcomes like anything else.

**A good ask carries four things**, and each is here because it was missing
somewhere real:

1. **The rule, quoted from the vendored file at your pin, naming the pin** —
   because doctrine moves, and an ask argued against a remembered rule spends
   its first round establishing which text is under discussion.
2. **The case the rule cannot express**, concretely, naming the issue or pull
   request in your own repo where it is visible — because that is the
   evidence, and it is what makes the ask triageable rather than an opinion.
3. **The local workaround now in force** — because there always is one, you
   had to ship something, and triage needs to know what is holding while the
   fix is written.
4. **What retires the workaround**, the condition in your own words — because
   that is what turns a workaround into a debt somebody can pay, rather than
   a paragraph indistinguishable from a decision.

**Bring three of the four and you are still triaged**, and triage asks for the
fourth. These are the shape of a good ask, written here where someone
preparing one will read them, and deliberately not gates at the door: the
ideas form these asks arrive through is light on purpose, because discussions
are where ambiguity is allowed and a form demanding rigor at the door defeats
the room (#24 D4).

**Your half is one link, and it is what makes the debt visible**: the local
workaround **names the upstream discussion or issue, in the body where the
workaround lives**. A workaround citing nothing reads exactly like a
decision, so a correct and complete finding can sit on a board for days while
the work around it copies the workaround forward. That link is the only
obligation this route places on you.

**The return path is the ordinary pin bump, and neither side polls.** The
upstream issue names in prose the consumers waiting on it, as any issue names
anything; your workaround names that issue; and the fix arrives the way every
other doctrine change arrives — at your next pin bump and re-sync
([the pin-bump procedure](#the-pin-bump-procedure)), the same carrier that
gives the manifest its zero-list-edits property. Retire the workaround and
drop its citation in that same PR, where the rule that replaced it is already
in the diff.

## Version pinning

- **Pin an exact ceremony release tag** — `@0.1.0`, never a branch and
  never a moving major pointer: the family pins things and reviews
  updates ([#1 D2](https://github.com/heavy-duty/ceremony/issues/1)).
  Every `uses:` of this repo in the consumer — the workflow callers
  and the guard steps — names the same tag.
- **Bump by PR, every reference together.** Before bumping, read the
  ceremony's own `CHANGELOG.md` section for the new version (the release
  body on its
  [releases page](https://github.com/heavy-duty/ceremony/releases) is
  that section, verbatim). One bump PR updates **every** ceremony `uses:`
  reference in the repo to the new tag — the workflow callers *and* each
  guard step. The exact count is tag-dependent: it is the workflow caller
  or callers plus the guards that the pinned tag carries. Changing only
  one line leaves the consumer split across ceremony versions, which the
  same-tag rule above forbids. A repo that has adopted the agent team flow
  additionally bumps the mirror in the same PR —
  [the pin-bump procedure](#the-pin-bump-procedure).
- **One pin governs machinery and doctrine.** The ref in the consumer's
  `release.yml` `uses:` line is the single pin: `docs-sync` reads it from
  exactly there and verifies the `.ceremony/` mirror against it — there
  is no second pin to fall out of sync (#19).

## The changelog rule

The portable version of the family's contributor rule — the repo's own
CONTRIBUTING may sharpen it, but this is the floor the guards assume:

- **Every PR that changes behavior writes one fragment**:
  `changelog.d/<issue>.md`, named for the authorizing issue —
  `<repo>-<issue>.md` for cross-repo work carrying `Part of <repo>#N` —
  so the name is known at claim time and two builders can only collide by
  working the same issue (#112 D2). Never an edit to `CHANGELOG.md`: the
  release PR assembles the section
  ([below](#assembling-a-release-section)).

  The sole exception is the release PR: it writes no fragment. It consumes
  the directory and stamps the section, so a fragment it created would be
  absent from
  [`changelog-assembled`](https://github.com/heavy-duty/ceremony/blob/a602fd0/actions/changelog-assembled/changelog-assembled.sh)'s
  merge-base replay if consumed, or refused by
  [`changelog-armed`](https://github.com/heavy-duty/ceremony/blob/a602fd0/actions/changelog-armed/changelog-armed.sh)
  if left to survive into the next release. A change that must ship inside
  the release PR therefore ships without an entry. If it can wait and wants
  an entry, land it as an ordinary PR before the release PR, then rebase and
  re-assemble the release.
- **The fragment is the prose, not a description of it** (#112 D3): the
  exact lines that will be published — no front-matter, no `## ` heading
  (that one is the assembler's to write). `changelog-armed` refuses a
  malformed fragment on the PR that wrote it.
- **Grouped repos group inside the fragment**: `### Added`, `### Changed`,
  `### Fixed` headings with bullets under them; create `Deprecated`,
  `Removed`, or `Security` only when a change genuinely needs that rarer
  kind. A repo is grouped or flat, never both (#112 D4). The assembler
  merges groups in canonical order — Added, Changed, Fixed, Removed,
  Deprecated, Security, then anything else first-seen — and inside a
  group entries read newest issue first (#112 D5). Which shape binds is
  inferred from the newest published section, unless an optional sentinel
  `changelog.d/shape` — one line, exactly `flat` or `grouped` — declares
  it and outranks the inference (#182). To flip a repo's shape, land one
  PR that adds the sentinel and converts every pending fragment to the
  declared shape, bullets byte-identical; the sentinel stays after the
  release, as the declaration a reader in the directory finds.
- **One line: say what changed, and stop.** Lead with the surface, not
  the mechanism — "`state:needs-human` is set at handoff" beats "the
  labels workflow now also wakes on `labeled`". The why and the how
  belong in the PR body, where anyone chasing the reasoning already goes.
- **An entry is at most 300 characters**, and `changelog-armed` refuses a
  longer one on the PR that wrote it. The count is taken on the *whole*
  entry — the `- ` bullet and every line continuing it, joined into one
  string with runs of whitespace collapsed to single spaces and the ends
  trimmed — so it is not a per-line bound, and wrapping a long entry over
  three lines does not shorten it. Over the bound, split it into several
  `- ` entries in the same fragment (#571).
- **Cite the issue or PR, and let the citation close the entry**: exactly
  one `(#N)` group ends it, with the final `.` after that group. One group
  may carry several references separated by a comma and a space, and a
  reference may name another repository, so `(#N).`, `(#N, #M).` and
  `(owner/repo#N, #M).` are all admitted — an entry needing two references
  writes `(#141, #163).`, and one citing a sibling repository writes
  `(heavy-duty/ceremony#567, #61).` or the bare `(ceremony#567, #61).`.
  What `changelog-armed` refuses is a **second parenthesised citation group
  anywhere in the entry**, because with two groups no single group closes
  the entry and so none is terminal: `(#141) (#163).` fails where
  `(#141, #163).` passes, and so does anything trailing after the closing
  `.` (#571).
- **Mark a breaking change** with a leading `BREAKING:`.
- A repo not yet on fragment mode — no `changelog.d/` — keeps the legacy
  floor until its conversion: one line under `## Unreleased`, inserted
  **above** the heading below it, never over it (replacing a shipped
  heading deletes that release's section silently — box#122, why the
  [monotonic guard](../README.md#changelog-monotonic--shipped-headings-are-append-only)
  exists), appended under a standing `### ` heading where the repo groups.

## Assembling a release section

The ceremony PR's changelog stamp is one command, run **by hand, never in
CI** — the assembled section must land in the release PR's diff, where
the panel reads it (#112 D12). A consumer runs the tool from a ceremony
checkout at its own pin:

```sh
git clone --depth 1 --branch <pinned-tag> https://github.com/heavy-duty/ceremony /tmp/ceremony
/tmp/ceremony/bin/changelog-assemble <X.Y.Z>
```

Run it at the repo root. It folds every `changelog.d/` fragment into a
new `## X.Y.Z — DATE` section on top of `CHANGELOG.md` (DATE is today's
UTC date; pass one as a second argument to choose it) and deletes the
fragments it consumed — commit both halves together. `--check` prints the
would-be section body without touching anything; read it before running
the real thing. In CI, `changelog-assembled` replays the run from the
merge base and refuses a stamp that is not byte-for-byte what the
fragments assemble to — a mis-run hand step fails the PR, not the
published release.

## Adopting the agent team flow

The team flow (discussion → triage → issue → build → review → human
merge) is **optional per repo and separable from the release ceremony**:
a repo can adopt release-only and take the team flow later — incubator's
initial posture (#16). The model is this repo's own
[CONTRIBUTING](../CONTRIBUTING.md) ("How the other repos use this");
this is the checklist:

- [ ] **Enable Discussions** — the triage door exists or the pipeline
      has no intake.
- [ ] **Vendor the doctrine**: run `docs-sync --fix` (#19) to materialize
      `.ceremony/{AGENTS,TRIAGE,BUILDER,REVIEWER,LABELS}.md` —
      byte-identical to this repo at the pinned ref — plus the generated
      `.ceremony/README.md` (machine-managed marker) and, if the repo has
      none, the thin root `AGENTS.md` stub ("governed by
      heavy-duty/ceremony; read `.ceremony/AGENTS.md` first; repo
      specifics in CONTRIBUTING"). The stub is scaffolded once and never
      overwritten; the mirror is machine-written and never hand-edited.
      Commit `.ceremony/` together with the workflow callers.
- [ ] **Guard the mirror in CI**: add the `docs-sync` check step
      alongside the other guards —

      ```yaml
          - uses: heavy-duty/ceremony/actions/docs-sync@<pinned-tag>
      ```

      (`mode: check` is the default.) Hand-editing a vendored file, or
      bumping the pin without re-syncing, goes red (#19).
- [ ] **Reduce tool-specific files** (`CLAUDE.md`, …) to one pointer line
      at the root `AGENTS.md`, so every harness converges on the same
      router.
- [ ] **Point CONTRIBUTING at the mirror**: a short header telling agents
      to read `.ceremony/` first — agents never leave the working tree to
      read the rules — followed by only what is genuinely per-repo: the
      review panel roster, the `scope:*` set, the drill meaning, the
      repo's code conventions.
- [ ] **Name the review panel**: the roster table in CONTRIBUTING and the
      `panel=` line in `.github/labels.conf` — the required verdicts for
      any PR are the panel minus its author (#10).
- [ ] **Bootstrap the issue-flow labels**: the labels
      `workflow_dispatch` once ([above](#labels-automation)), or the hand
      commands in [LABELS.md](../LABELS.md).
- [ ] **State the single-writer rule** in the repo's own docs: only
      triage mints issues; everyone else opens discussions.

### The pin-bump procedure

Bumping the ceremony pin is **one PR carrying both halves**: every
ceremony `uses:` reference — the workflow callers *and* each guard step,
[all to the same new tag](#version-pinning) — and the re-synced
`.ceremony/` mirror —
run `docs-sync --fix` locally, or let the red `--check` on the bump PR
tell you what is stale. The CI guard is what makes a half-done bump —
pin without mirror, or mirror without pin — unmergeable (#19). This is
how a process change rolls out to a governed repo: deliberately, per
repo, reviewed. Both halves can be done for you —
[`ceremony-upgrade`](#ceremony-upgrade--the-bump-run-for-you), below —
which is also what refuses a bump that crosses a migration.

A bump that adds a core label is not finished at the merge: the bootstrap
re-dispatch that carries the new row into the repository is a separate
act, and its press can be evicted from the shared queue without saying so.
Run it in the verified form —
[A bootstrap press that reports whether it ran](#a-bootstrap-press-that-reports-whether-it-ran)
— which is where that block lives and the only place in this file it is
written out.

### `ceremony-upgrade` — the bump, run for you

`bin/ceremony-upgrade` performs the procedure above against a working
tree: it moves every ceremony `uses:` reference to one tag, re-syncs the
mirror by calling `docs-sync --fix`, and **refuses** where the move
crosses a migration. Run it from the root of your checkout, from a
ceremony checkout of any recent tag (#561):

```sh
# what would happen — changes not one byte
path/to/ceremony/bin/ceremony-upgrade 0.7.7

# do it
path/to/ceremony/bin/ceremony-upgrade --fix 0.7.7
```

`--check` is the default, as it is in `docs-sync`, and `--source <dir>`
substitutes a local ceremony checkout for the network so a move can be
previewed against an unreleased tree. The command opens no PR and pushes
nothing: it edits the tree and stops, and committing the refs and the
mirror **together** is still yours to do, for the reason above — a
half-done bump is what the CI guard refuses.

**It is not `sed 's/0.7.4/0.7.7/g'`, and that is the whole point.** A
bare version string is not a pin: a README that mentions the old version,
or your own `CHANGELOG.md` heading for your own `0.7.6` release, is
silently corrupted by a tree-wide substitution. The pin shape is the one
`docs-sync` reads the pin by, so the two can never disagree about what
this repo is pinned to — and `--fix` rewrites exactly the lines `--check`
listed, by line number, looking at no other line in the file. It then
re-reads the tree and checks that against what it told you: the counts it
announced, every ref at the target, and every file it rewrote unchanged
outside those lines, down to whether it ended with a newline. A run that
did something other than its own plan undoes itself and says so.

**And several pin moves are migrations rather than substitutions.** The
*"available at `X` and later"* notes throughout this guide say what a tag
changed about the tree a consumer must carry, and crossing one without
its hand edit does not leave you half-upgraded — it leaves a tree that
fails loudly. Crossing `0.4.1` without
[the two-caller split](#labels-automation) leaves the trigger job red on
every pull request and issue event. So the command refuses rather than
guesses. **A refusal leaves the tree byte-identical** — there is nothing
to undo and nothing to inspect.

That holds however deep the refusal comes from, and it takes two things
to hold. Every check this command makes runs before any write. But it
does not write alone — it calls `docs-sync`, which has refusals of its
own that come *after* it has started writing, such as a
`pull_request_template.md` whose ceremony markers are unbalanced. So
`--fix` also takes a snapshot of everything the pair can touch
(`.github/`, `.ceremony/`, and your root's own files) before the first
byte is written, and restores it if anything goes wrong at any depth —
including a `docs-sync` refusal, and including a `Ctrl-C` mid-run. You
never end up pinned forward with a half-written mirror.

The refusals, and what each one means:

| refusal | what it means | what to do |
| --- | --- | --- |
| **no ceremony pin** | no `uses: heavy-duty/ceremony/…@<ref>` line under `.github/`, so there is no pin to move *from* | this is bootstrap, not an upgrade, and it is not something this command does: follow [Bootstrap a new repo](#bootstrap-a-new-repo) by hand |
| **the refs are not all at one ref** | two ceremony refs in one tree, so it has no single pin — usually a bump that moved some lines and not others | put them on one ref by hand, then re-run; the message names the files that differ |
| **the current pin is not a released tag** | a branch or a commit SHA cannot be placed on the release ladder, so which migrations the move crosses is unknowable | pin to a released tag first |
| **the target tag does not exist** | the tag was never cut — check it against the [releases page](https://github.com/heavy-duty/ceremony/releases), or pass `--source` to preview an unreleased tree | — |
| **the move crosses a migration** | the interval between your pin and the target contains a tag whose note in this guide asks something of your tree | it depends on the first crossed tag. Where that tag carries an **applied step** — [`0.4.1`](#labels-automation)'s two-caller split, [`0.5.0`](#labels-automation)'s panel rows, [`0.6.0`](#doctrine-mirror)'s doctrine-mirror crossing, [`0.7.0`](#the-artifact-hook)'s rc release path, [`0.7.8`](#the-guarded-scaffold--ceremony-owns-a-block-you-own-the-rest)'s guarded scaffold, [`0.7.14`](#housekeeping-caller)'s housekeeping caller, and [`0.8.0`](#the-housekeeping-caller-under-drivercrew)'s `driver=crew` caller, the tags mechanised so far — the command performs that tag for you, the refs and whatever edits that tag needs in one pass, then stops there and names the pin it left you at and what still stands between that pin and the tag you asked for; run it again from the new pin for the next rung. Where the first crossed tag has no applied step, and where a step cannot anchor one of its edits in your tree, the crossing is hand-only: perform the first crossed tag's edits and move the ceremony refs to that tag in the same commit, because tree edits alone do not change the pinned interval. When a released tag exists between the current pin and that first crossing, the message emits that shorter runnable move; otherwise it says no shorter move exists |
| **the move is backwards** | a downgrade; this guide's notes are written forwards and none of them says how to undo a tag | undo the crossed migrations deliberately and move the refs by hand |

Every refusal names the tags it is refusing over and the section of this
guide that covers each, and says what it *would* have done — the ref
count and the files — so a refusal about migrations is never mistaken for
a refusal about the refs.
