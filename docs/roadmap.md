# Roadmap, Windows Strategy, and Non-Goals

## 1. Native Windows Strategy (Future Scope)

Native Windows development is part of Soveraign's long-term vision but is intentionally outside the initial Linux container release.

### Preferred Future Architecture

- **Dedicated Windows Virtual Machine:** Run each Windows agent instance inside a dedicated Windows VM rather than sharing the supervisor's workstation.
- **Independent OS account:** Provision a dedicated non-administrator Windows user account for the agent.
- **PowerShell-based reproducible provisioning:** Provision SDKs, tooling, and configuration declaratively via PowerShell 7 scripts and WinGet/official packages.
- **Equivalent official agent runtimes:** Support official native Windows distributions of supported agent CLIs.
- **Native Windows SDKs and persistent state:** Install native Windows .NET LTS/STS SDKs, C++/MSBuild tooling, and isolated persistent workspace/profile storage.

### Verification Boundary

- **WSL2 Linux containers do not constitute native Windows verification.** Linux containers running under WSL2 verify Linux behavior, not Win32/MSBuild/Windows filesystem semantics.
- Windows containers may complement targeted CI verification scenarios later, but do not replace a native Windows development environment.

## 2. Future Ecosystem Integrations

Soveraign's simple SSH + Docker + `tmux` foundation is intentionally designed so future collaboration, review, and desktop/workspace environments — including Orca, Herdr, Rex, T3 Code, and Buzz — can integrate cleanly without becoming mandatory dependencies of Soveraign itself.

## 3. Explicitly Out of Scope (Initial Release)

To preserve pragmatism and focus, the following capabilities are intentionally excluded from the initial release and may only be introduced later when justified by demonstrated operational requirements:

- Distributed orchestration platforms.
- Agent-to-agent communication protocols or message buses.
- Centralized task scheduling or cron orchestrators.
- Custom authorization services or policy engines.
- Identity federation or custom identity providers.
- Shared distributed memory synchronization.
- Web dashboards or management UIs.
- REST or gRPC APIs.
- A custom Soveraign control-plane CLI.
- Proprietary or wrapped agent runtimes.
- Browser automation infrastructure (Playwright/Chromium) bundled by default.
- Kubernetes operators or custom controllers.
- Native Windows VM provisioning.
- Multiple OCI image variants (slim, full, or language-specific variants).
