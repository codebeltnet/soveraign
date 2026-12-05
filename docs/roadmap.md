# Roadmap, Staged Evolution, and Explicit Non-Goals

*Start small. Learn hands-on. Evolve on merit.*

## 1. Staged Operational Progression

Soveraign evolves strictly from demonstrated operational experience:

1. **Stage 1 — Manual task execution (v0.1.x pilot):** Sovereign container workspace, instance-scoped persistent volumes, post-deployment official runtimes, default Codebelt Agentic skills provisioning, optional deterministic native SSH, declarative Docker Compose and Kubernetes deployment manifests, `tmux`, and operator-controlled lifecycle/kill switches.
2. **Stage 2 — Scheduled deterministic execution (future):** Simple deterministic PowerShell 7 / .NET scripts triggered by host-level timers (`systemd` timers or cron) that invoke official runtimes only when reasoning is needed.
3. **Stage 3 — Event-driven execution on durable files (future):** File-based task queues and durable state transitions without introducing premature databases or brokers.
4. **Stage 4 — Distributed delegation and orchestration (future, on merit only):** Introduced only when hands-on practice proves that simpler file-based and host-level workflows are insufficient.

## 2. Native Windows Strategy (Future Scope)

Native Windows development is part of Soveraign's long-term vision but is intentionally outside the v0.1.x pilot:

- **Dedicated Windows Virtual Machine:** Run each Windows agent instance inside a dedicated Windows VM rather than sharing the operator's workstation.
- **Independent OS account:** Provision a dedicated Windows user account for the agent.
- **Deterministic PowerShell 7 / .NET provisioning:** Provision SDKs, tooling, and configuration reproducibly via PowerShell 7 scripts and WinGet/official packages.
- **Official native Windows runtimes:** Provision official Windows builds of supported agent CLIs.
- **Verification boundary:** WSL2 Linux containers verify Linux behavior and **do not** constitute native Windows verification (Win32, MSBuild, Windows filesystem semantics).

## 3. Future Ecosystem Integrations

Soveraign's lightweight SSH + Docker + `tmux` foundation allows future collaboration, review, and desktop workspace tools (for example Orca, Herdr, Rex, T3 Code, and Buzz) to integrate cleanly without becoming mandatory dependencies.

Projects such as **OpenBot**, **OpenClaw**, **Hermes Agent**, and similar efforts may serve as architectural inspiration, but must **never** become dependencies of Soveraign.

## 4. Explicit Non-Goals for v0.1.x

The following remain strictly outside the scope of the v0.1.x pilot and must not be introduced without explicit approval:

- Custom AI harnesses or inference gateways.
- Authentication brokers or cross-provider orchestration layers.
- Distributed orchestration platforms.
- Centralized scheduling services.
- Custom REST or gRPC APIs.
- Databases and message brokers.
- Mandatory Kubernetes infrastructure, Helm charts, Kustomize overlays, operators, or CRDs (ordinary declarative `.yml` manifests are supported alongside Docker Compose).
- ACP, AG-UI, or A2A protocol implementations.
- Custom memory engines or distributed memory synchronization.
- Custom permission engines, approval proxies, or command allowlists.
- Web dashboards or management UIs.
- Browser automation infrastructure (Playwright/Chromium) bundled by default.
- Native Windows VM provisioning.
- Commercial platform dependencies.
- Multiple specialized OCI image variants (slim, full, or language-specific variants).
