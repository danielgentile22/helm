<script lang="ts">
  // The page the link from `serve.py --enroll` opens: it registers this device's passkey,
  // then goes to the dashboard signed in.
  import "../app.css";
  import { enroll } from "../lib/auth";

  const token = new URLSearchParams(location.search).get("token");

  // A guess for the label only; the passkey works the same whatever it is called. iPadOS
  // Safari says Macintosh, so a Mac with a touch screen is an iPad.
  const ua = navigator.userAgent;
  const ipad = /iPad/.test(ua) || (/Macintosh/.test(ua) && navigator.maxTouchPoints > 1);
  let label = $state(ipad ? "ipad" : /iPhone/.test(ua) ? "iphone" : "passkey");
  let busy = $state(false);
  let error = $state<string | null>(null);

  async function start(): Promise<void> {
    if (token === null) return;
    busy = true;
    error = await enroll(token, label.trim() || "passkey");
    busy = false;
    if (error === null) location.replace("/");
  }
</script>

<main class="enroll">
  <div class="card">
    <h1>Add this device</h1>
    {#if token === null}
      <p class="muted">This link has no enrollment token. On the Mac, run <code>python3 dashboard/serve.py --enroll</code> and open the link it prints.</p>
    {:else}
      <p class="muted">Make a passkey for helm on this device. The browser asks for Face ID, Touch ID or the passcode. The link works once, for ten minutes.</p>
      <label>
        <span class="small muted">Name for this passkey</span>
        <input bind:value={label} maxlength="40" autocomplete="off" autocapitalize="off" spellcheck="false" />
      </label>
      <button class="btn primary" onclick={start} disabled={busy}>{busy ? "Making the passkey…" : "Make a passkey"}</button>
      {#if error !== null}<p class="notice" role="alert">{error}</p>{/if}
      <p class="small faint">Already have a helm passkey here? <a href="/">Open helm</a> and sign in instead.</p>
    {/if}
  </div>
</main>

<style>
  .enroll {
    max-width: 440px;
    margin: 0 auto;
    padding: calc(env(safe-area-inset-top) + 32px) 16px 32px;
  }
  h1 {
    font-size: 20px;
    margin: 0 0 8px;
  }
  p {
    margin: 0 0 14px;
    line-height: 1.45;
  }
  label {
    display: grid;
    gap: 4px;
    margin-bottom: 14px;
  }
  input {
    min-height: 44px;
    padding: 0 10px;
    border: 1px solid var(--line);
    border-radius: 8px;
    background: var(--surface-2);
    color: var(--ink);
    font: inherit;
    font-size: 16px;
  }
  .btn {
    width: 100%;
    min-height: 44px;
    font-size: 14px;
  }
  .notice {
    margin-top: 10px;
  }
  .card > .small {
    margin: 14px 0 0;
  }
  a {
    color: var(--accent);
  }
  code {
    overflow-wrap: anywhere;
  }
</style>
