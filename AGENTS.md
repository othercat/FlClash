# AGENTS.md

This file is the entry point for AI coding agents working in this repository. Keep it small: detailed guidance lives under
`.agents/`, and discoverable repo skills live under `.agents/skills/*/SKILL.md`.

## Start Here

Read these files before making changes:

- [.agents/project.md](.agents/project.md): project overview, versions, and build dependencies.
- [.agents/commands.md](.agents/commands.md): build, development, code generation, and test commands.
- [.agents/rules.md](.agents/rules.md): lint, testing, generated-code, and workflow rules.

Read these only when the task touches their area:

- [.agents/architecture.md](.agents/architecture.md): core integration, providers, database, managers, build system, and
  local plugins.
- [.agents/agent-config.md](.agents/agent-config.md): how to choose between `AGENTS.md`, `.agents`, skills, Codex config,
  command rules, and hooks.
- [.agents/skills.md](.agents/skills.md): index of repo-scoped skills in `.agents/skills/`.

## Highest Priority Rules

- Use `flutter test`, not `dart test`, because models pull in Flutter types.
- Run code generation after modifying models, providers, or database schema.
- Do not manually edit generated files.
- Follow `analysis_options.yaml`, especially single quotes, trailing commas, `child:` last, no `print()`, const/final
  preferences, and declared return types.
- For CI parity, verify with `flutter pub get`, `flutter analyze --no-fatal-infos`, and
  `flutter test --reporter expanded` when practical.

## Shared Flutter UI and performance acceptance

Use one Flutter widget tree, navigation model and Riverpod state layer for Android, Windows, macOS and Linux.
Adapt layout to the available width and input devices. Keep platform capabilities behind the existing managers and
`CoreController`. Preserve Android VPN/FFI and desktop IPC, tray, proxy and power handling. Keep device provisioning
out of shared startup. Load expensive views on demand and keep diagnostic capture opt-in.

For changes to shared UI or core behavior, protect MBP14 as the primary daily-use machine. Compare the last accepted
build with the candidate on the same isolated host (MBP16 for Mac comparisons), with matching release settings,
synthetic profiles, traffic, window state, warm-up and sampling time. Alternate run order and report the median of
repeated runs. Measure the UI, core and helpers together, using the same memory metric and one logical CPU as 100%.
Test normal use with capture off and report diagnostic overhead separately.

| Metric | Acceptance relative to baseline |
| --- | --- |
| Resident memory | Increase of at most 20 MB |
| Background CPU | Increase of at most 0.5 percentage points |
| Sustained proxy throughput | Decrease of at most 3% |
| Hidden window | No continuous frame rendering once settled |
| Sleep, wake and network recovery | No regression in proxy, DNS, connectivity or restoration behavior |

Record revisions, environment, workload, measurements and untested cases. A component benchmark cannot certify
the full app. Keep office networking and the running daily client untouched. Test real sleep and network changes
only in an authorized isolated environment.

## Repo Skills

Use repo skills from `.agents/skills/` when a task matches their descriptions. Current skills cover localization,
provider tests, UI work, and core/platform changes.
