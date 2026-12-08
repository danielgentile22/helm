// The tabs' JSON, as dashboard/README.md "The tabs' JSON" names it. Times are ISO 8601 strings.

export type Tracker = "github" | "scratch" | "none";
export type Checks = "pass" | "fail" | "pending" | "none";
export type Scope = "all" | "mine";

export interface Repo {
  name: string;
  path: string;
  github: string | null;
}

export interface IssueCounts {
  open: number;
  by_status: Record<string, number>;
}

export interface PullRequest {
  repo: string;
  number: number;
  title: string;
  url: string;
  draft: boolean;
  ci: Checks;
  author: string;
  branch: string;
}

export interface Branch {
  repo: string;
  name: string;
  ahead: number;
  at: string;
}

export interface Commit {
  at: string;
  repo: string;
  subject: string;
}

export interface Project {
  slug: string;
  title: string;
  note: string | null;
  status: string | null;
  pinned: boolean;
  tracker: Tracker;
  pull_requests_scope: Scope;
  repos: Repo[];
  issues: IssueCounts | null;
  pull_requests: PullRequest[];
  branches: Branch[];
  last_commit: Commit | null;
  ideas_open: number;
  problems: string[];
}

export interface ProjectsResponse {
  produced: string;
  error: string | null;
  /** Capture's project sources are being reread now; ask again shortly. */
  refreshing: boolean;
  projects: Project[];
}

export interface Issue {
  id: string;
  title: string;
  status: string;
  url: string | null;
  path: string | null;
  repo: string | null;
  updated: string | null;
}

export type IdeaStatus = "open" | "done" | "dropped" | "promoted";
export type Department = "Work" | "Projects" | "Chess" | "Life";

export interface Idea {
  id: string;
  path: string;
  title: string;
  created: string;
  status: IdeaStatus;
  department: Department;
  project: string | null;
  due: string | null;
  // A URL for a GitHub tracker, a file path for a local one.
  issue: string | null;
  /** Everything after the title line, or null. */
  notes: string | null;
}

/** An edit to what an idea says. A field left out stays; null clears notes or project. */
export interface IdeaChange {
  title?: string;
  notes?: string | null;
  project?: string | null;
}

/** What the capture box sends. The server derives the department from the project. */
export interface IdeaDraft {
  title: string;
  project: string | null;
  due: string | null;
}

/** The answer to every idea write. `changed` is false when the value was already set. */
export interface IdeaWrite {
  idea: Idea;
  changed: boolean;
}

/** What a promote sends: the repo when the project has several GitHub repos, and the
 *  owner's yes for a repo someone else owns. */
export interface PromoteBody {
  repo?: string;
  confirm?: boolean;
}

/** `issue` is a GitHub URL, or a scratch file's path in tilde form. */
export interface PromoteWrite extends IdeaWrite {
  issue: string;
}

export interface ProjectDetail extends Project {
  produced: string;
  error: string | null;
  refreshing: boolean;
  issues_list: Issue[];
  ideas: Idea[];
}

export interface IdeasResponse {
  ideas: Idea[];
  errors: string[];
}

export type RoutineResult = "pass" | "fail" | "paused" | "unknown";

export interface Routine {
  name: string;
  kind: "routine";
  schedule: string;
  model: string | null;
  effort: string | null;
  why: string | null;
  project: string | null;
  does: string | null;
  writes: string | null;
  command: string | null;
  label: string;
  loaded: boolean;
  running: boolean;
  pid: number | null;
  last_exit: number | null;
  paused: boolean;
  last_run: string | null;
  result: RoutineResult;
  result_text: string | null;
  failures: number | null;
  /** One line per problem the last run found or hit, newest run only. Empty when none. */
  problems: string[];
  last_success: string | null;
  next_run: string | null;
  log_tail: string[];
  log_updated: string | null;
}

export interface Service {
  name: string;
  kind: "service";
  why: string | null;
  listed: boolean;
  project: string | null;
  does: string | null;
  writes: string | null;
  command: string | null;
  /** How launchd starts it, from its service spec; null when no spec declares it. */
  runs: "keep-alive" | "timed" | "socket" | null;
  schedule: string | null;
  /** The spec file, home-relative. */
  source: string | null;
  ports: number[];
  tailscale: { https: number; to: number } | null;
  /** The service-health routine's last probe; null before its first run. */
  health: ServiceHealth | null;
  label: string;
  loaded: boolean;
  running: boolean;
  pid: number | null;
  last_exit: number | null;
  log_tail: string[];
  log_updated: string | null;
}

export interface ServiceHealth {
  state: "up" | "starting" | "unhealthy" | "down" | "not loaded" | "idle" | "failed";
  /** Whether the health address answered; null when the spec names none. */
  ok: boolean | null;
  url: string | null;
  error: string | null;
  restarts_1h: number;
  tailscale_mapped: boolean | null;
  checked: string | null;
}

export type RoutineAction = "run" | "pause" | "resume";

export interface RoutineWrite {
  routine: Routine;
  changed: boolean;
}

export interface BackgroundResponse {
  routines: Routine[];
  services: Service[];
}

/** GET /api/fleet: one row per git repo under ~/Projects (dashboard/README.md, Fleet). */
export type FleetTone = "bad" | "warn" | "ok";
export type CiState = "ok" | "failing" | "account-blocked" | "unknown";

export interface FleetCommit {
  sha: string;
  short: string;
  subject: string;
  at: string | null;
  default_branch: string | null;
  branch: string | null;
  head_elsewhere: boolean;
}

export interface FleetDeploy {
  kind: "fly" | "testflight" | "unknown";
  target: string | null;
  name: string | null;
  version: string | null;
  at: string | null;
  revision: string | null;
  behind: number | null;
  approximate: boolean;
  error: string | null;
}

export interface FleetBranches {
  unmerged: { branch: string; age_days: number | null; ahead: number | null; subject: string | null; worktree: string | null }[];
  worktrees: { path: string; branch: string | null; reason: "unmerged" | "dirty" | "locked" | "recent" }[];
}

export interface FleetService {
  name: string;
  kind: string | null;
  state: string | null;
  healthy: boolean;
  restarts_1h: number | null;
  health: { ok: boolean; status: number | null; ms: number | null; error: string | null } | null;
}

export interface FleetRepo {
  name: string;
  path: string | null;
  remote: string | null;
  tone: FleetTone;
  commit: FleetCommit | null;
  ci: { state: CiState; lines: string[] };
  deploys: FleetDeploy[];
  issues: number | null;
  branches: FleetBranches | null;
  dirty: number | null;
  services: FleetService[];
}

export interface FleetSourceMeta {
  produced: string | null;
  attempted: string;
  ok: boolean;
  reason: string | null;
}

export interface FleetInput {
  last_run: string | null;
  result: string | null;
}

export interface FleetResponse {
  sources: { repos: FleetSourceMeta | null; deploys: FleetSourceMeta | null; issues: FleetSourceMeta | null };
  inputs: { "ci-health": FleetInput | null; "branch-hygiene": FleetInput | null; "service-health": FleetInput | null };
  repos: FleetRepo[];
  other_services: FleetService[];
}

export type DeviceKind =
  | "desktop" | "laptop" | "phone" | "tablet" | "watch" | "display"
  | "dock" | "storage" | "network" | "audio" | "camera" | "home";
export type DeviceStatus = "ordered" | "in service" | "spare" | "retired" | "sold";
export type T3 = "host" | "client" | "none";

export interface Presence {
  online: boolean;
  last_seen: string | null;
}

// How hard the machine the dashboard runs on is working. Each part is null when its probe failed.
export interface Usage {
  memory: { used: number; total: number; pressure: "normal" | "warn" | "critical" | null } | null;
  disk: { used: number; total: number } | null;
  load: { one: number; cpus: number | null } | null;
  booted: string | null;
  // The last hour, one point every 10 seconds, oldest first. Empty right after a restart.
  history: UsagePoint[];
}

export interface UsagePoint {
  at: string;
  cpu: number | null; // share busy since the point before, 0 to 1
  gpu: number | null; // GPU share busy as its driver reports it, 0 to 1
  memory: number | null; // bytes in use
}

export interface Device {
  slug: string;
  title: string;
  // The server keeps a value outside these sets as written and names it in `problems`.
  kind: DeviceKind;
  status: DeviceStatus;
  role: string | null;
  t3: T3;
  tailnet: string | null;
  specs: Record<string, string> | null;
  purchased: string | null;
  warranty_until: string | null;
  path: string;
  presence: Presence | null;
  // Only the device the dashboard runs on has one.
  usage: Usage | null;
  problems: string[];
}

export interface DevicesResponse {
  devices: Device[];
  tailnet_error: string | null;
}

// The desk's fast feed: GET /api/machine/usage. Points every interval_s, oldest first.
export interface PulsePoint {
  at: string;
  cpu: number | null; // share busy, 0 to 1
  gpu: number | null;
  memory: number | null; // share of memory in use, 0 to 1
}

export interface PulseResponse {
  interval_s: number;
  window_s: number;
  memory_total: number | null;
  points: PulsePoint[];
}

// GET /api/t3/threads (ADR 0042).
export type T3State = "ok" | "not_running" | "unreachable" | "error";
export type Outcome = "done" | "failed" | "stopped";

export interface T3Thread {
  id: string;
  title: string;
  project: string | null;
  status: string;
  started: string | null;
  updated: string | null;
  created: string | null;
  /** T3 still holds the thread in Working: its run ended waiting on background work, and
   *  `started` is when that wait began. */
  background: boolean;
}

export interface T3Finished extends T3Thread {
  outcome: Outcome;
  finished: string | null;
}

export interface T3Response {
  state: T3State;
  detail: string | null;
  checked: string;
  running: T3Thread[];
  waiting: T3Thread[];
  finished: T3Finished[];
}

export type Load<T> =
  | { state: "loading" }
  | { state: "ready"; data: T; at: number }
  | { state: "error"; kind: "unauthorized" | "network" | "http"; detail: string; status?: number; body?: unknown };

/** What a fetch settles to: everything but loading. */
export type Answer<T> = Exclude<Load<T>, { state: "loading" }>;
export type Failure = Extract<Load<never>, { state: "error" }>;

async function errorOf(res: Response): Promise<{ detail: string; body?: unknown }> {
  try {
    const body: unknown = await res.json();
    const error = (body as { error?: { detail?: unknown } }).error;
    if (typeof error?.detail === "string") return { detail: error.detail, body };
  } catch {
    // Not JSON; fall through to the status line.
  }
  return { detail: `helm answered ${res.status} ${res.statusText}`.trim() };
}

/** A GET, or a POST of `body` as JSON. Never throws. */
/** `timeoutMs` gives up on a request that never answers, which a phone can leave hanging after
 *  a sleep or a network change; without it a poll waiting on that request never runs again. */
export async function fetchJson<T>(path: string, body?: unknown, timeoutMs?: number): Promise<Answer<T>> {
  const init: RequestInit = { credentials: "same-origin", headers: { accept: "application/json" } };
  if (timeoutMs !== undefined) {
    const abort = new AbortController();
    setTimeout(() => abort.abort(new Error(`no answer in ${Math.round(timeoutMs / 1000)}s`)), timeoutMs);
    init.signal = abort.signal;
  }
  if (body !== undefined) {
    init.method = "POST";
    init.headers = { accept: "application/json", "content-type": "application/json" };
    init.body = JSON.stringify(body);
  }
  let res: Response;
  try {
    res = await fetch(path, init);
  } catch (e) {
    const why = e instanceof Error ? e.message : String(e);
    return { state: "error", kind: "network", detail: `Could not reach helm (${why}). Check the connection and try again.` };
  }
  if (res.status === 401) return { state: "error", kind: "unauthorized", detail: (await errorOf(res)).detail };
  if (!res.ok) return { state: "error", kind: "http", status: res.status, ...(await errorOf(res)) };
  try {
    return { state: "ready", data: (await res.json()) as T, at: Date.now() };
  } catch {
    return { state: "error", kind: "http", detail: `helm answered ${path} with something that is not JSON` };
  }
}
