# syntax=docker/dockerfile:1.7

ARG UBUNTU_VERSION=26.04
ARG DOTNET_LTS_CHANNEL=10.0
ARG DOTNET_STS_CHANNEL=11.0

FROM mcr.microsoft.com/dotnet/sdk:${DOTNET_LTS_CHANNEL}-resolute AS dotnet-sdk-lts
FROM mcr.microsoft.com/dotnet/sdk:${DOTNET_STS_CHANNEL}-resolute AS dotnet-sdk-sts

FROM ubuntu:${UBUNTU_VERSION} AS final

ARG TARGETARCH
ARG UBUNTU_VERSION
ARG DOTNET_LTS_CHANNEL
ARG DOTNET_STS_CHANNEL
ARG SOVERAIGN_VERSION=0.0.0-dev
ARG SOVERAIGN_REVISION=unknown
ARG SOVERAIGN_CREATED=1970-01-01T00:00:00Z

# Declarative, pinned upstream toolchain versions (all verified native linux/amd64 and linux/arm64)
ARG PWSH_VERSION=7.7.0
ARG NODE_VERSION=26.13.1
ARG UV_VERSION=0.13.10
ARG GO_VERSION=1.27.4
ARG GH_VERSION=2.106.0
ARG YQ_VERSION=4.54.3
ARG LAZYGIT_VERSION=0.66.3
ARG STARSHIP_VERSION=1.27.0
ARG KUBECTL_VERSION=1.37.3
ARG HELM_VERSION=4.3.2
ARG SKILLS_CLI_VERSION=1.5.26

# Official AI agent runtimes are intentionally excluded from the reusable OCI image
# and provisioned post-deployment into persistent user-controlled locations via
# soveraign-install-runtime.

ARG AGENT_USER=agent
ARG AGENT_UID=1000
ARG AGENT_GID=1000

ENV DEBIAN_FRONTEND=noninteractive \
    LANG=en_US.UTF-8 \
    LC_ALL=en_US.UTF-8 \
    LANGUAGE=en_US:en \
    TZ=UTC \
    TERM=xterm-256color \
    COLORTERM=truecolor \
    DOTNET_ROOT=/usr/share/dotnet \
    DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1 \
    GOROOT=/usr/local/go \
    POWERSHELL_TELEMETRY_OPTOUT=1 \
    POWERSHELL_UPDATECHECK=Off \
    SOVERAIGN_VERSION=${SOVERAIGN_VERSION}

# 1. Base OS packages, UTF-8 locale, .NET runtime libraries, Python 3, and curated developer tools
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        bash-completion \
        bat \
        btop \
        build-essential \
        ca-certificates \
        cmake \
        curl \
        eza \
        fd-find \
        fzf \
        git \
        gnupg \
        iproute2 \
        jq \
        less \
        libgcc-s1 \
        libgssapi-krb5-2 \
        libicu78 \
        libssl3t64 \
        libstdc++6 \
        libunwind8 \
        locales \
        make \
        neovim \
        ninja-build \
        openssh-client \
        openssh-server \
        pkg-config \
        python3 \
        python3-pip \
        python3-venv \
        ripgrep \
        sudo \
        tini \
        tmux \
        tree \
        tzdata \
        unzip \
        wget \
        xz-utils \
        zip \
        zlib1g \
    && sed -i '/en_US.UTF-8/s/^# //g' /etc/locale.gen \
    && locale-gen en_US.UTF-8 \
    && update-locale LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 \
    && ln -sf /usr/bin/fdfind /usr/local/bin/fd \
    && ln -sf /usr/bin/batcat /usr/local/bin/bat \
    && rm -f /etc/ssh/ssh_host_* \
    && install -d -m 0755 /run/sshd \
    && rm -rf /var/lib/apt/lists/*

# 2. Official Docker CLI, Buildx, and Compose plugins (CLI only; no daemon installed)
RUN set -eux; \
    install -m 0755 -d /etc/apt/keyrings; \
    curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc; \
    chmod a+r /etc/apt/keyrings/docker.asc; \
    . /etc/os-release; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${VERSION_CODENAME} stable" \
        > /etc/apt/sources.list.d/docker.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        docker-ce-cli \
        docker-buildx-plugin \
        docker-compose-plugin; \
    rm -rf /var/lib/apt/lists/*

# 3. Primary stack: .NET 10 LTS SDK and .NET 11 STS SDK (official Microsoft Resolute images)
COPY --from=dotnet-sdk-lts /usr/share/dotnet /usr/share/dotnet
COPY --from=dotnet-sdk-sts /usr/share/dotnet /usr/share/dotnet
RUN ln -sf /usr/share/dotnet/dotnet /usr/local/bin/dotnet

# 4. Primary stack: PowerShell 7 (official GitHub release)
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) PWSH_ARCH="x64" ;; \
        arm64) PWSH_ARCH="arm64" ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    mkdir -p /opt/microsoft/powershell/7; \
    curl -fsSL "https://github.com/PowerShell/PowerShell/releases/download/v${PWSH_VERSION}/powershell-${PWSH_VERSION}-linux-${PWSH_ARCH}.tar.gz" \
        | tar -xz -C /opt/microsoft/powershell/7; \
    chmod +x /opt/microsoft/powershell/7/pwsh; \
    ln -sf /opt/microsoft/powershell/7/pwsh /usr/local/bin/pwsh

# 5. Complementary stacks: Node.js LTS, uv, Go
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) NODE_ARCH="x64"; UV_ARCH="x86_64-unknown-linux-gnu" ;; \
        arm64) NODE_ARCH="arm64"; UV_ARCH="aarch64-unknown-linux-gnu" ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-${NODE_ARCH}.tar.xz" \
        | tar -xJ --strip-components=1 -C /usr/local; \
    npm install -g --no-audit --no-fund "skills@${SKILLS_CLI_VERSION}"; \
    npm cache clean --force; \
    curl -fsSL "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-${UV_ARCH}.tar.gz" \
        | tar -xz --strip-components=1 -C /usr/local/bin "uv-${UV_ARCH}/uv" "uv-${UV_ARCH}/uvx"; \
    curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-${TARGETARCH}.tar.gz" \
        | tar -xz -C /usr/local

# 6. Curated developer & infrastructure binaries: gh, yq, lazygit, starship, kubectl, helm
RUN set -eux; \
    case "${TARGETARCH}" in \
        amd64) LAZYGIT_ARCH="x86_64"; STARSHIP_TARGET="x86_64-unknown-linux-gnu" ;; \
        arm64) LAZYGIT_ARCH="arm64"; STARSHIP_TARGET="aarch64-unknown-linux-musl" ;; \
        *) echo "Unsupported architecture: ${TARGETARCH}" >&2; exit 1 ;; \
    esac; \
    curl -fsSL "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_${TARGETARCH}.tar.gz" \
        | tar -xz --strip-components=2 -C /usr/local/bin "gh_${GH_VERSION}_linux_${TARGETARCH}/bin/gh"; \
    curl -fsSL "https://github.com/mikefarah/yq/releases/download/v${YQ_VERSION}/yq_linux_${TARGETARCH}" \
        -o /usr/local/bin/yq; \
    chmod 0755 /usr/local/bin/yq; \
    curl -fsSL "https://github.com/jesseduffield/lazygit/releases/download/v${LAZYGIT_VERSION}/lazygit_${LAZYGIT_VERSION}_linux_${LAZYGIT_ARCH}.tar.gz" \
        | tar -xz -C /usr/local/bin lazygit; \
    curl -fsSL "https://github.com/starship/starship/releases/download/v${STARSHIP_VERSION}/starship-${STARSHIP_TARGET}.tar.gz" \
        | tar -xz -C /usr/local/bin starship; \
    curl -fsSL "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl" -o /usr/local/bin/kubectl; \
    curl -fsSL "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl.sha256" -o /tmp/kubectl.sha256; \
    echo "$(cat /tmp/kubectl.sha256)  /usr/local/bin/kubectl" | sha256sum -c -; \
    chmod 0755 /usr/local/bin/kubectl; \
    rm -f /tmp/kubectl.sha256; \
    curl -fsSL "https://get.helm.sh/helm-v${HELM_VERSION}-linux-${TARGETARCH}.tar.gz" -o /tmp/helm.tar.gz; \
    curl -fsSL "https://get.helm.sh/helm-v${HELM_VERSION}-linux-${TARGETARCH}.tar.gz.sha256sum" -o /tmp/helm.sha256; \
    echo "$(awk '{print $1}' /tmp/helm.sha256)  /tmp/helm.tar.gz" | sha256sum -c -; \
    tar -xzf /tmp/helm.tar.gz --strip-components=1 -C /usr/local/bin "linux-${TARGETARCH}/helm"; \
    rm -f /tmp/helm.tar.gz /tmp/helm.sha256

# 7. Dedicated non-root runtime user (predictable UID 1000 / GID 1000),
#    passwordless in-container sudo for administrative autonomy, and persistent directories
RUN set -eux; \
    if id -u ubuntu >/dev/null 2>&1; then \
        userdel -r ubuntu; \
    fi; \
    if getent group "${AGENT_GID}" >/dev/null 2>&1; then \
        EXISTING_GROUP="$(getent group "${AGENT_GID}" | cut -d: -f1)"; \
        groupmod -n "${AGENT_USER}" "${EXISTING_GROUP}"; \
    else \
        groupadd --gid "${AGENT_GID}" "${AGENT_USER}"; \
    fi; \
    useradd --uid "${AGENT_UID}" --gid "${AGENT_GID}" --groups sudo --create-home --home-dir "/home/${AGENT_USER}" --shell /bin/bash "${AGENT_USER}"; \
    usermod -p '*' "${AGENT_USER}"; \
    printf '%s ALL=(ALL) NOPASSWD:ALL\n' "${AGENT_USER}" > "/etc/sudoers.d/${AGENT_USER}"; \
    chmod 0440 "/etc/sudoers.d/${AGENT_USER}"; \
    visudo -cf "/etc/sudoers.d/${AGENT_USER}"; \
    mkdir -p \
        "/home/${AGENT_USER}/.local/bin" \
        "/home/${AGENT_USER}/.local/npm-global/bin" \
        "/home/${AGENT_USER}/.config" \
        "/home/${AGENT_USER}/.cache" \
        "/home/${AGENT_USER}/.agent" \
        "/home/${AGENT_USER}/.agents/skills" \
        /workspace \
        /etc/soveraign/skel \
        /etc/soveraign/identity; \
    chown -R "${AGENT_UID}:${AGENT_GID}" "/home/${AGENT_USER}" /workspace

# 8. Entrypoint, post-deployment runtime installer, Codebelt skills sync, SSH environment, and default user skeleton
COPY docker/entrypoint.sh /usr/local/bin/soveraign-entrypoint
COPY docker/scripts/soveraign-install-runtime /usr/local/bin/soveraign-install-runtime
COPY docker/scripts/soveraign-sync-skills /usr/local/bin/soveraign-sync-skills
COPY docker/skel /etc/soveraign/skel

RUN set -eux; \
    sed -i 's/\r$//' \
        /usr/local/bin/soveraign-entrypoint \
        /usr/local/bin/soveraign-install-runtime \
        /usr/local/bin/soveraign-sync-skills; \
    find /etc/soveraign/skel -type f -exec sed -i 's/\r$//' {} +; \
    chmod 0755 \
        /usr/local/bin/soveraign-entrypoint \
        /usr/local/bin/soveraign-install-runtime \
        /usr/local/bin/soveraign-sync-skills; \
    printf '%s\n' \
        'LANG="en_US.UTF-8"' \
        'LC_ALL="en_US.UTF-8"' \
        'LANGUAGE="en_US:en"' \
        'DOTNET_ROOT="/usr/share/dotnet"' \
        'DOTNET_CLI_TELEMETRY_OPTOUT="1"' \
        'DOTNET_NOLOGO="1"' \
        'GOROOT="/usr/local/go"' \
        'POWERSHELL_TELEMETRY_OPTOUT="1"' \
        'POWERSHELL_UPDATECHECK="Off"' \
        "NPM_CONFIG_PREFIX=\"/home/${AGENT_USER}/.local/npm-global\"" \
        "GOPATH=\"/home/${AGENT_USER}/.local/share/go\"" \
        "PATH=\"/home/${AGENT_USER}/.local/bin:/home/${AGENT_USER}/.local/npm-global/bin:/home/${AGENT_USER}/.dotnet/tools:/home/${AGENT_USER}/.local/share/go/bin:/usr/local/go/bin:/usr/share/dotnet:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\"" \
        > /etc/environment; \
    printf '%s\n' \
        '# Soveraign login shell environment' \
        'export DOTNET_ROOT=/usr/share/dotnet' \
        'export DOTNET_CLI_TELEMETRY_OPTOUT=1' \
        'export DOTNET_NOLOGO=1' \
        'export GOROOT=/usr/local/go' \
        'export POWERSHELL_TELEMETRY_OPTOUT=1' \
        'export POWERSHELL_UPDATECHECK=Off' \
        'export NPM_CONFIG_PREFIX="${HOME}/.local/npm-global"' \
        'export GOPATH="${HOME}/.local/share/go"' \
        'export PATH="${HOME}/.local/bin:${HOME}/.local/npm-global/bin:${HOME}/.dotnet/tools:${HOME}/.local/share/go/bin:/usr/local/go/bin:/usr/share/dotnet:${PATH}"' \
        'if [ -f "${HOME}/.config/soveraign/identity.env" ]; then set -a; . "${HOME}/.config/soveraign/identity.env"; set +a; fi' \
        > /etc/profile.d/soveraign.sh; \
    printf '%s\n' \
        '' \
        '# Soveraign: non-blocking Codebelt Agentic skills refresh for every interactive shell,' \
        '# independent of (possibly pre-existing) user ~/.bashrc files. Opt-out, interval' \
        '# validation, and staleness gating are owned by soveraign-sync-skills itself.' \
        'case $- in *i*)' \
        '    if [ "$(id -u)" -ne 0 ] && [ -f "${HOME}/.config/soveraign/skills-state.json" ] && command -v soveraign-sync-skills >/dev/null 2>&1; then' \
        '        ( soveraign-sync-skills sync --if-stale --non-blocking >>"${HOME}/.config/soveraign/skills-refresh.log" 2>&1 & )' \
        '    fi' \
        '    ;;' \
        'esac' \
        >> /etc/bash.bashrc; \
    chmod 0644 /etc/environment /etc/profile.d/soveraign.sh /etc/bash.bashrc

ENV HOME=/home/${AGENT_USER} \
    USER=${AGENT_USER} \
    SOVERAIGN_WORKSPACE_DIR=/workspace \
    SOVERAIGN_PERSONALITY_DIR=/etc/soveraign/identity \
    NPM_CONFIG_PREFIX=/home/${AGENT_USER}/.local/npm-global \
    GOPATH=/home/${AGENT_USER}/.local/share/go \
    PATH="/home/${AGENT_USER}/.local/bin:/home/${AGENT_USER}/.local/npm-global/bin:/home/${AGENT_USER}/.dotnet/tools:/home/${AGENT_USER}/.local/share/go/bin:/usr/local/go/bin:/usr/share/dotnet:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

LABEL org.opencontainers.image.title="Soveraign" \
      org.opencontainers.image.description="Sovereign, self-hosted, identity-first Linux development environment for persistent digital colleagues." \
      org.opencontainers.image.url="https://github.com/codebeltnet/soveraign" \
      org.opencontainers.image.source="https://github.com/codebeltnet/soveraign" \
      org.opencontainers.image.vendor="Codebelt" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.version="${SOVERAIGN_VERSION}" \
      org.opencontainers.image.revision="${SOVERAIGN_REVISION}" \
      org.opencontainers.image.created="${SOVERAIGN_CREATED}" \
      net.codebelt.soveraign.version="${SOVERAIGN_VERSION}" \
      net.codebelt.soveraign.ubuntu.version="${UBUNTU_VERSION}" \
      net.codebelt.soveraign.dotnet.channels="${DOTNET_LTS_CHANNEL},${DOTNET_STS_CHANNEL}"

USER ${AGENT_UID}:${AGENT_GID}
WORKDIR /workspace

ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/soveraign-entrypoint"]
CMD ["sleep", "infinity"]
