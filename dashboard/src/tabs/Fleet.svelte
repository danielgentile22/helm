<script lang="ts">
  import {
    fetchJson,
    type CiState,
    type FleetDeploy,
    type FleetRepo,
    type FleetResponse,
    type FleetService,
    type FleetTone,
  } from "../lib/api";
  import { layout } from "../lib/layout.svelte";
  import { createPoll } from "../lib/poll.svelte";
  import { follow, href } from "../lib/route.svelte";
  import { ageOf } from "../lib/time";
  import Dot, { type Tone } from "../ui/Dot.svelte";
  import Icon from "../ui/Icon.svelte";
  import LoadState from "../ui/LoadState.svelte";
  import Pill from "../ui/Pill.svelte";

  let { at = $bindable() }: { at: number | null } = $props();

  const poll = createPoll(() => fetchJson<FleetResponse>("/api/fleet"));
  $effect(() => {
    poll.start();
    return () => poll.stop();
  });
  $effect(() => {
    at = poll.load.state === "ready" ? poll.load.at : null;
  });

  const back = { tab: "projects", slug: null } as const;

  const rowTone: Record<FleetTone, Tone> = { bad: "fail", warn: "pending", ok: "pass" };
  const rowLabel: Record<FleetTone, string> = { bad: "needs a fix", warn: "worth a look", ok: "all clear" };
  const ci: Record<CiState, { tone: "plain" | "warn" | "bad"; label: string }> = {
    ok: { tone: "plain", label: "passing" },
    failing: { tone: "bad", label: "failing" },
    "account-blocked": { tone: "warn", label: "account blocked" },
    unknown: { tone: "plain", label: "unknown" },
  };
  const kindName: Record<FleetDeploy["kind"], string> = { fly: "Fly", testflight: "TestFlight", unknown: "Deploy" };

  function behind(d: FleetDeploy): string {
    if (d.behind === null) return d.revision === null && d.at === null ? "" : "behind unknown";
    if (d.behind === 0) return "up to date";
    return `${d.approximate ? "about " : ""}${d.behind} behind`;
  }

  function deployShort(d: FleetDeploy): string {
    const version = d.version === null ? "" : d.kind === "fly" ? ` v${d.version}` : ` ${d.version}`;
    const lag = behind(d);
    return `${kindName[d.kind]}${version}${lag ? `, ${lag}` : ""}`;
  }

  function deployTone(d: FleetDeploy): "plain" | "warn" {
    return d.error !== null || (d.behind ?? 0) > 0 ? "warn" : "plain";
  }

  function deployTitle(d: FleetDeploy, now: number): string {
    const parts = [d.target ?? kindName[d.kind]];
    if (d.at !== null) parts.push(`${d.kind === "testflight" ? "shipped" : "released"} ${ageOf(d.at, now)}`);
    if (d.approximate) parts.push("counted by commits after the release time");
    if (d.error !== null) parts.push(d.error);
    return parts.join(", ");
  }

  /** Parts joined with a middle dot, the empty ones left out; `lead` starts with one. */
  function dotted(parts: (string | null)[], lead = false): string {
    const kept = parts.filter((p): p is string => p !== null && p !== "");
    if (kept.length === 0) return "";
    return (lead ? " · " : "") + kept.join(" · ");
  }

  function commitTail(repo: FleetRepo, now: number): string {
    const c = repo.commit;
    if (c === null) return "";
    return dotted([c.at === null ? null : ageOf(c.at, now), c.head_elsewhere && c.branch !== null ? `on ${c.branch}` : null], true);
  }

  function deployLine(d: FleetDeploy, now: number): string {
    return dotted([
      d.target,
      d.version === null ? null : d.kind === "fly" ? `release ${d.version}` : d.version,
      d.at === null ? null : `${d.kind === "testflight" ? "shipped" : "released"} ${ageOf(d.at, now)}`,
      d.revision === null ? null : d.revision.slice(0, 7),
    ]);
  }

  function lagLine(d: FleetDeploy): string {
    return d.approximate ? `${behind(d)}, counted by commits on the default branch after the release time` : behind(d);
  }

  function serviceLine(s: FleetService): string {
    const h = s.health;
    const health =
      h === null ? null : `health ${h.ok ? "ok" : (h.error ?? `status ${h.status ?? "none"}`)}${h.ms !== null ? ` in ${h.ms} ms` : ""}`;
    return dotted([s.state ?? "unknown", s.restarts_1h ? `${s.restarts_1h} restarts in the last hour` : null, health]);
  }

  function serviceLabel(s: FleetService): string {
    return `${s.name}: ${s.state ?? "unknown"}`;
  }

  function sick(services: FleetService[]): number {
    return services.filter((s) => !s.healthy).length;
  }

  /** What the page cannot see right now, in words. */
  function gaps(data: FleetResponse): string[] {
    const out: string[] = [];
    for (const [name, meta] of Object.entries(data.sources)) {
      if (meta === null) out.push(`${name}: not captured yet`);
      else if (!meta.ok) out.push(`${name}: ${meta.reason ?? "failing"}`);
    }
    if (data.inputs["ci-health"] === null) out.push("ci-health has not run, so CI is unknown");
    if (data.inputs["branch-hygiene"] === null) out.push("branch-hygiene has not run, so branches are unknown");
    if (data.inputs["service-health"] === null) out.push("service-health has not run, so services are unknown");
    return out;
  }

  function counts(repos: FleetRepo[]): string {
    const bad = repos.filter((r) => r.tone === "bad").length;
    const warn = repos.filter((r) => r.tone === "warn").length;
    const parts = [`${repos.length} repos`];
    if (bad > 0) parts.push(`${bad} need a fix`);
    if (warn > 0) parts.push(`${warn} worth a look`);
    return parts.join(" · ");
  }
</script>

{#snippet ciCell(repo: FleetRepo)}
  {@const c = ci[repo.ci.state]}
  {#if repo.ci.state === "unknown"}
    <span class="faint" title="CI unknown">-</span>
  {:else}
    <Pill tone={c.tone} title={repo.ci.lines.join("\n")}>CI {c.label}</Pill>
  {/if}
{/snippet}

{#snippet deployCell(repo: FleetRepo, now: number)}
  {#if repo.deploys.length === 0}
    <span class="faint" title="No deploy target found">-</span>
  {:else}
    <span class="pills">
      {#each repo.deploys as d, i (i)}
        <Pill tone={deployTone(d)} title={deployTitle(d, now)}>{d.error !== null ? `${kindName[d.kind]} error` : deployShort(d)}</Pill>
      {/each}
    </span>
  {/if}
{/snippet}

{#snippet branchCell(repo: FleetRepo)}
  {#if repo.branches === null}
    <span class="faint" title="branch-hygiene has not reported this repo">-</span>
  {:else if repo.branches.unmerged.length === 0 && repo.branches.worktrees.length === 0}
    <span class="faint">none</span>
  {:else}
    <span class="pills">
      {#if repo.branches.unmerged.length > 0}<Pill tone="warn">{repo.branches.unmerged.length} unmerged</Pill>{/if}
      {#if repo.branches.worktrees.length > 0}<Pill tone="warn">{repo.branches.worktrees.length} worktree{repo.branches.worktrees.length === 1 ? "" : "s"}</Pill>{/if}
    </span>
  {/if}
{/snippet}

{#snippet dirtyCell(repo: FleetRepo)}
  {#if repo.dirty === null}
    <span class="faint">-</span>
  {:else if repo.dirty === 0}
    <span class="faint">clean</span>
  {:else}
    <Pill tone="warn">{repo.dirty} changed</Pill>
  {/if}
{/snippet}

{#snippet serviceCell(repo: FleetRepo)}
  {#if repo.services.length === 0}
    <span class="faint">-</span>
  {:else}
    <span class="dots">
      {#each repo.services as s (s.name)}
        <Dot tone={s.healthy ? "pass" : "fail"} label={serviceLabel(s)} />
      {/each}
      {#if sick(repo.services) > 0}<span class="bad-text small">{sick(repo.services)} down</span>{/if}
    </span>
  {/if}
{/snippet}

{#snippet commitLine(repo: FleetRepo, now: number)}
  {#if repo.commit === null}
    <span class="faint">no commits</span>
  {:else}
    <span class="subject">{repo.commit.subject}</span>
    <span class="faint"><code>{repo.commit.short}</code>{commitTail(repo, now)}</span>
  {/if}
{/snippet}

{#snippet details(repo: FleetRepo, now: number)}
  <div class="more">
    {#if repo.commit !== null}
      <section>
        <h3>Last commit on {repo.commit.default_branch ?? "the default branch"}</h3>
        <p>{repo.commit.subject}</p>
        <p class="faint small">
          <code>{repo.commit.sha.slice(0, 12)}</code>{dotted([repo.commit.at === null ? null : ageOf(repo.commit.at, now), repo.remote], true)}
        </p>
        {#if repo.commit.head_elsewhere}
          <p class="faint small">The checkout is on {repo.commit.branch ?? "a detached commit"}, not the default branch.</p>
        {/if}
      </section>
    {/if}
    {#if repo.ci.lines.length > 0}
      <section>
        <h3>CI</h3>
        <ul class="lines">
          {#each repo.ci.lines as line, i (i)}<li>{line}</li>{/each}
        </ul>
      </section>
    {/if}
    {#if repo.deploys.length > 0}
      <section>
        <h3>Deployed</h3>
        <ul class="lines">
          {#each repo.deploys as d, i (i)}
            <li>
              <span class="strong">{kindName[d.kind]}</span>
              {deployLine(d, now)}
              {#if d.error !== null}<div class="warn-text small">{d.error}</div>
              {:else if behind(d)}<div class="faint small">{lagLine(d)}</div>{/if}
            </li>
          {/each}
        </ul>
      </section>
    {/if}
    {#if repo.branches !== null && (repo.branches.unmerged.length > 0 || repo.branches.worktrees.length > 0)}
      <section>
        <h3>Branches and worktrees</h3>
        <ul class="lines">
          {#each repo.branches.unmerged as b (b.branch)}
            <li>
              <span class="strong">{b.branch}</span>
              <span class="faint small">{dotted([b.ahead === null ? null : `${b.ahead} ahead`, b.age_days === null ? null : `${b.age_days} days old`, b.worktree === null ? null : `worktree ${b.worktree}`])}</span>
              {#if b.subject}<div class="faint small">{b.subject}</div>{/if}
            </li>
          {/each}
          {#each repo.branches.worktrees as w (w.path)}
            <li>worktree {w.path} <span class="faint small">{w.branch === null ? `kept: ${w.reason}` : `kept: ${w.reason}, ${w.branch}`}</span></li>
          {/each}
        </ul>
      </section>
    {/if}
    {#if repo.services.length > 0}
      <section>
        <h3>Services</h3>
        <ul class="lines">
          {#each repo.services as s (s.name)}
            <li class="row">
              <Dot tone={s.healthy ? "pass" : "fail"} label={serviceLabel(s)} />
              <span class="strong">{s.name}</span>
              <span class="faint small">{serviceLine(s)}</span>
            </li>
          {/each}
        </ul>
      </section>
    {/if}
  </div>
{/snippet}

<div class="fleet-page">
  <a class="back" href={href(back)} onclick={(e) => follow(e, back)}>
    <Icon name="chevron" size={18} />Projects
  </a>
  <LoadState
    load={poll.load}
    empty="No repos yet. Capture has not written the repos source."
    isEmpty={(d) => d.repos.length === 0}
    onretry={() => poll.refresh()}
  >
    {#snippet children(data, now)}
      <header class="head">
        <h2 class="first">Fleet</h2>
        <p class="faint small">
          {counts(data.repos)}{dotted([data.sources.repos?.produced ? `captured ${ageOf(data.sources.repos.produced, now)}` : null], true)}
        </p>
        {#each gaps(data) as gap (gap)}<p class="notice">{gap}</p>{/each}
      </header>

      {#if layout.wide}
        <div class="table">
          <div class="cols heading" aria-hidden="true">
            <span>Repo</span>
            <span>CI</span>
            <span>Deployed</span>
            <span>Issues</span>
            <span>Branches</span>
            <span>Tree</span>
            <span>Services</span>
          </div>
          {#each data.repos as repo (repo.name)}
            <details class="item">
              <summary class="cols">
                <span class="repo">
                  <span class="name"><Dot tone={rowTone[repo.tone]} label={rowLabel[repo.tone]} /><span class="title">{repo.name}</span></span>
                  <span class="commit small">{@render commitLine(repo, now)}</span>
                </span>
                <span>{@render ciCell(repo)}</span>
                <span>{@render deployCell(repo, now)}</span>
                <span>{#if repo.issues === null}<span class="faint">-</span>{:else}{repo.issues}{/if}</span>
                <span>{@render branchCell(repo)}</span>
                <span>{@render dirtyCell(repo)}</span>
                <span>{@render serviceCell(repo)}</span>
              </summary>
              {@render details(repo, now)}
            </details>
          {/each}
        </div>
      {:else}
        <ul class="stack">
          {#each data.repos as repo (repo.name)}
            <li>
              <details class="card item">
                <summary>
                  <span class="row">
                    <Dot tone={rowTone[repo.tone]} label={rowLabel[repo.tone]} />
                    <span class="grow title">{repo.name}</span>
                    {#if repo.issues !== null}<span class="faint small">{repo.issues} issue{repo.issues === 1 ? "" : "s"}</span>{/if}
                  </span>
                  <span class="commit small">{@render commitLine(repo, now)}</span>
                  <span class="pills facts">
                    {@render ciCell(repo)}
                    {@render deployCell(repo, now)}
                    {@render branchCell(repo)}
                    {@render dirtyCell(repo)}
                    {@render serviceCell(repo)}
                  </span>
                </summary>
                {@render details(repo, now)}
              </details>
            </li>
          {/each}
        </ul>
      {/if}

      {#if data.other_services.length > 0}
        <h2>Services in no repo</h2>
        <p class="dots">
          {#each data.other_services as s (s.name)}
            <span class="row"><Dot tone={s.healthy ? "pass" : "fail"} label={serviceLabel(s)} />{s.name}</span>
          {/each}
        </p>
      {/if}
    {/snippet}
  </LoadState>
</div>

<style>
  .fleet-page {
    max-width: 1280px;
  }
  .back {
    display: inline-flex;
    align-items: center;
    gap: 2px;
    min-height: 44px;
    margin-left: -6px;
    color: var(--accent);
    text-decoration: none;
  }
  .head p {
    margin: 0;
  }
  .first {
    margin-top: 4px;
  }
  .table {
    margin-top: 12px;
    border: 1px solid var(--line);
    border-radius: 10px;
    background: var(--surface);
    overflow: hidden;
  }
  .cols {
    display: grid;
    grid-template-columns: minmax(220px, 2.4fr) 120px minmax(150px, 1.6fr) 56px minmax(110px, 1fr) 90px minmax(80px, 0.8fr);
    gap: 12px;
    align-items: center;
    padding: 10px 14px;
  }
  .heading {
    font-size: 11px;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.08em;
    color: var(--faint);
    border-bottom: 1px solid var(--line);
  }
  .table .item + .item {
    border-top: 1px solid var(--line);
  }
  summary {
    cursor: pointer;
    list-style: none;
  }
  summary::-webkit-details-marker {
    display: none;
  }
  .table summary:hover {
    background: var(--surface-2);
  }
  .repo {
    display: grid;
    gap: 2px;
    min-width: 0;
  }
  .name {
    display: flex;
    align-items: center;
    gap: 8px;
    min-width: 0;
  }
  .commit {
    display: block;
    min-width: 0;
    overflow: hidden;
    text-overflow: ellipsis;
    white-space: nowrap;
    color: var(--dim);
  }
  .commit .subject {
    color: var(--dim);
  }
  .commit .faint {
    margin-left: 6px;
  }
  code {
    font: 11px ui-monospace, SFMono-Regular, Menlo, monospace;
  }
  .pills {
    display: flex;
    flex-wrap: wrap;
    gap: 4px;
    min-width: 0;
  }
  .dots {
    display: flex;
    flex-wrap: wrap;
    align-items: center;
    gap: 6px;
  }
  .bad-text {
    color: var(--bad);
  }
  .facts {
    margin-top: 8px;
    align-items: center;
  }
  .card.item summary {
    display: grid;
    gap: 4px;
  }
  .card .commit {
    white-space: normal;
  }
  .more {
    display: grid;
    gap: 12px;
    padding: 4px 14px 14px;
    font-size: 13px;
  }
  .card .more {
    padding: 12px 0 0;
  }
  .table .more {
    padding-left: 30px;
  }
  .more section {
    min-width: 0;
  }
  .more h3 {
    margin: 0 0 4px;
    font-size: 11px;
    font-weight: 600;
    text-transform: uppercase;
    letter-spacing: 0.08em;
    color: var(--faint);
  }
  .more p {
    margin: 0;
    overflow-wrap: anywhere;
  }
  .lines {
    list-style: none;
    margin: 0;
    padding: 0;
    display: grid;
    gap: 6px;
    overflow-wrap: anywhere;
  }
  .lines .row {
    flex-wrap: wrap;
    gap: 6px;
  }
  .strong {
    font-weight: 600;
  }
</style>
