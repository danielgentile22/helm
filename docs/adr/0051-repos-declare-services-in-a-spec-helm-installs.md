# Repos declare services in a spec helm installs

By December the owner's Mac ran a dozen long-running jobs for five repos under three label
prefixes, with ports picked by hand and no list of them, and plist copies kept in whichever
folder each repo chose. Only helm's own jobs were generated and could be uninstalled, and
one of those, a `caffeinate` agent made by hand in September, survived every `--uninstall`.
A service that exited with a signal said so to nobody. helm already supervises every job on
the machine for its own routines (ADR 0040), so it takes over the services too. Decided
2026-12-07.

## Decision

A repo declares each service in a `helm-services.toml` at its root, committed with its code:
program, arguments, working folder, an env file, plain environment values, the ports it
listens on, an optional health address (HTTP or a TCP connect), an optional `tailscale serve`
mapping, and what starts it: kept alive (the default), a schedule, or a socket launchd
accepts on and hands to a fresh process per connection. A spec that cannot be committed (a
public repo, a private port) is registered in `~/.helm/services/` instead. The format is in
`runner/README.md`, Services.

- `runner/services.py` finds the specs every time it looks, from helm, each folder under
  `~/Projects` and the registered folder, so there is no list to keep. It builds one catalog
  labelled `com.helm.<name>`, one port registry, and refuses in words any name two specs
  declare or a routine has, and any port two services claim. Everything involved in a
  collision is left out; the rest install.
- The plists are generated at install, as the routines' are, so they stay host-portable. An
  env file is read at every start by `runner/service_run.py`, which then execs the program,
  so secrets never sit in `~/Library/LaunchAgents`.
- `services.py install` removes the hand-made agents a spec names in `replaces`, maps
  `tailscale serve`, and, run for everything, removes any `com.helm.*` agent no routine or
  spec declares. `--uninstall` removes services too.
- The `service-health` routine probes every five minutes. A service that is not loaded, not
  running, not answering or restarting three times an hour is a `service:<name>` alert,
  pushed and badged like any other, and can start a fix session (ADR 0041) in its own repo.
- `services` leaves `models.json`, which keeps models and schedules. `services.registry()`
  gives every reader the old shape, filled from the specs.

## Considered options

- **Keep services in `models.json`, as the dashboard's was.** Rejected: helm is public, so a
  private repo's ports and paths would land in it, and the code that owns a service would not
  own its description.
- **Each repo installs its own agents with a shared script.** Rejected: that is the state this
  replaces. Nothing would check ports across repos, alert on a dead service or uninstall one.
- **One spec file per service.** Rejected for repos: one file with `[service.<name>]` tables
  keeps a repo's five agents side by side. A registered spec may still hold just one.

## Consequences

- A service name is unique across every repo, since it is the label.
- A program named by a bare word is resolved on the job's PATH at install, so a plist names
  the binary it will start; a moved binary needs a reinstall.
- helm's own `dashboard` and `caffeinate` are specs in `helm-services.toml`. Doorbook's two
  doors were registered in `~/.helm/services/` until the doorbook repo carries its own spec.
