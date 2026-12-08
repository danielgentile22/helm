<script lang="ts">
  import { fetchJson, type BackgroundResponse, type Service } from "../lib/api";
  import { createPoll } from "../lib/poll.svelte";
  import { byProject, launchdLine } from "../lib/jobs";
  import Dot from "../ui/Dot.svelte";
  import Facts from "../ui/Facts.svelte";
  import LoadState from "../ui/LoadState.svelte";
  import LogTail from "../ui/LogTail.svelte";
  import Pill from "../ui/Pill.svelte";
  import RoutineCard from "./RoutineCard.svelte";

  let { at = $bindable() }: { at: number | null } = $props();

  const poll = createPoll(() => fetchJson<BackgroundResponse>("/api/background"));
  $effect(() => {
    poll.start();
    return () => poll.stop();
  });
  $effect(() => {
    at = poll.load.state === "ready" ? poll.load.at : null;
  });

  // launchd's answer now, sharpened by the service-health routine's last probe: running is
  // not the same as answering, and a per-connection or timed service is idle between starts.
  function state(service: Service): { tone: "pass" | "pending" | "off" | "fail"; label: string } {
    const h = service.health;
    if (!service.loaded) return { tone: service.listed ? "fail" : "off", label: "not loaded" };
    if (h?.state === "unhealthy") return { tone: "fail", label: "running but not answering" };
    if (h?.state === "starting") return { tone: "pending", label: "starting, not answering yet" };
    if (h?.state === "failed") return { tone: "fail", label: "its last run failed" };
    if (service.running) return { tone: "pass", label: h?.ok ? "running and answering" : "running" };
    if (service.runs === "socket") return { tone: "pass", label: "waiting for a connection" };
    if (service.runs === "timed") return { tone: "pass", label: "waiting for its next run" };
    return { tone: "fail", label: "loaded but not running" };
  }

  function lifecycle(service: Service): string {
    if (!service.listed) return "installed outside helm: no service spec declares it";
    if (service.runs === "socket") return "started for each connection";
    if (service.runs === "timed") return `runs ${service.schedule}`;
    return "starts at login, restarted if it exits";
  }

  function ports(service: Service): string | null {
    const listed = service.ports.join(", ");
    const tail = service.tailscale
      ? `tailscale serve ${service.tailscale.https} to ${service.tailscale.to}` +
        (service.health?.tailscale_mapped === false ? " (not mapped)" : "")
      : "";
    return [listed, tail].filter(Boolean).join(" · ") || null;
  }
</script>

<LoadState
  load={poll.load}
  empty="No routines or services are set up."
  isEmpty={(d) => d.routines.length === 0 && d.services.length === 0}
  onretry={() => poll.refresh()}
>
  {#snippet children(data, now)}
    {#each byProject(data.routines, data.services) as group, i (group.project)}
      <h2 class:first={i === 0}>{group.project === "" ? "Not declared anywhere" : group.project}</h2>
      <ul class="stack">
        {#each group.routines as routine (routine.name)}
          <RoutineCard
            {routine}
            {now}
            onchanged={() => poll.refresh()}
            onsignedout={(failure) => poll.signedOut(failure)}
          />
        {/each}
        {#each group.services as service (service.label)}
          {@const s = state(service)}
          <li class="card">
            <div class="row">
              <Dot tone={s.tone} label={s.label} />
              <span class="grow title">{service.name}</span>
              <Pill>service</Pill>
              {#if service.last_exit !== null && service.last_exit !== 0}
                <Pill tone="warn">last exit {service.last_exit}</Pill>
              {/if}
              {#if (service.health?.restarts_1h ?? 0) >= 3}
                <Pill tone="bad">{service.health?.restarts_1h} restarts this hour</Pill>
              {/if}
            </div>
            {#if service.does !== null}<p class="does">{service.does}</p>{/if}
            <Facts
              rows={[
                ["State", s.label],
                ["Health", service.health?.url ? `${service.health.url}${service.health.error ? ` (${service.health.error})` : ""}` : null],
                ["Lifecycle", lifecycle(service)],
                ["Ports", ports(service)],
                ["Writes", service.writes],
                ["Runs", service.command],
                ["Spec", service.source],
                ["launchd", launchdLine(service)],
                ["Why", service.why],
              ]}
            />
            <LogTail lines={service.log_tail} updated={service.log_updated} {now} />
          </li>
        {/each}
      </ul>
    {/each}
  {/snippet}
</LoadState>

<style>
  .first {
    margin-top: 0;
  }
</style>
