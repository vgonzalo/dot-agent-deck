# The toolchain every Pipemesh CI job in .pipemesh/ci.yaml runs in.
#
# Built by the `ci_image` job and kept in Pipemesh's registry, tagged by this
# directory's fingerprint, so it is rebuilt only when this file changes. It
# replaces the per-job setup steps of .github/workflows/ci.yml:
# dtolnay/rust-toolchain, taiki-e/install-action (cargo-nextest),
# actions/setup-node, pnpm/action-setup, arduino/setup-task and the
# `apt-get install` of the Tauri/WebKitGTK build dependencies.
#
# The pins below are the ones ci.yml uses; when they move there, move them
# here too.
#
# Ubuntu 24.04, as GitHub's ubuntu-latest, so apt package names and the
# WebKitGTK version match what the old CI built against. amd64 only: the
# jobs that use it run on linux-amd64-* runners.
FROM ubuntu:24.04
# GitHub's runners set a UTF-8 locale. Without one the desktop app's
# window title (it has an em dash) can't be read by xdotool, and the
# driver tier's terminal_003 finds no window.
ENV LANG=C.UTF-8

ENV DEBIAN_FRONTEND=noninteractive

# Build essentials, the Tauri/WebKitGTK -dev set (ci.yml `clippy`), the
# desktop-driver tier's runtime (ci.yml `desktop-driver`), and the tools the
# scripts call. `sudo` is kept so scripts written for GitHub's runner
# (`sudo apt-get …`) work unchanged as root.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      bash build-essential ca-certificates curl file git jq pkg-config \
      sudo tar unzip xz-utils zstd \
      libwebkit2gtk-4.1-dev libgtk-3-dev libayatana-appindicator3-dev \
      librsvg2-dev libxdo-dev libasound2-dev libssl-dev \
      webkit2gtk-driver xvfb xauth xclip xdotool openssh-server libnss-wrapper \
      bubblewrap \
 && rm -rf /var/lib/apt/lists/*

# Rust 1.99.1, with the components and targets the CI jobs add
# (rustfmt/clippy; windows-cross-check; aarch64 crossbuild).
ENV RUSTUP_HOME=/usr/local/rustup \
    CARGO_HOME=/usr/local/cargo \
    PATH=/usr/local/cargo/bin:$PATH
ARG RUSTUP_VERSION=1.29.3
ARG RUSTUP_SHA256=b1c8cb14e30889e7e2999e6b69e62d9e9b9ffc0f4df8180564d306d9680e6c55
ARG RUST_VERSION=1.99.1
RUN curl -fsSL --retry 5 -o /tmp/rustup-init \
      "https://static.rust-lang.org/rustup/archive/${RUSTUP_VERSION}/x86_64-unknown-linux-gnu/rustup-init" \
 && echo "${RUSTUP_SHA256}  /tmp/rustup-init" | sha256sum -c - \
 && chmod +x /tmp/rustup-init \
 && /tmp/rustup-init -y --no-modify-path --profile minimal \
      --default-toolchain "${RUST_VERSION}" \
      --component rustfmt --component clippy --component rust-src \
      --target x86_64-pc-windows-msvc --target aarch64-unknown-linux-gnu \
 && rm /tmp/rustup-init \
 && chmod -R a+w "$RUSTUP_HOME" "$CARGO_HOME"

# cargo-nextest 0.9.151 (the version ci.yml installs); the checksum is the
# release asset's digest on GitHub.
ARG NEXTEST_RELEASE=cargo-nextest-0.9.151
ARG NEXTEST_SHA256=1d4ce302b820c41f4b89c5fb9bce45f0f0c94882c1cf08fc360caf08be6e7df4
RUN curl -fsSL --retry 5 -o /tmp/nextest.tar.gz \
      "https://github.com/nextest-rs/nextest/releases/download/${NEXTEST_RELEASE}/${NEXTEST_RELEASE}-x86_64-unknown-linux-gnu.tar.gz" \
 && echo "${NEXTEST_SHA256}  /tmp/nextest.tar.gz" | sha256sum -c - \
 && tar -xzf /tmp/nextest.tar.gz -C "$CARGO_HOME/bin" cargo-nextest \
 && rm /tmp/nextest.tar.gz

# Node 26 (ci.yml `node-version: 26`, here 26.13.1) and pnpm
# 12.9.0 (exact, in lockstep with devbox.json — scripts/check-pin-lockstep.sh).
ARG NODE_VERSION=26.13.1
ARG PNPM_VERSION=12.9.0
RUN curl -fsSL --retry 5 "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" \
      | tar -xJ -C /usr/local --strip-components=1 \
 && npm install -g "pnpm@${PNPM_VERSION}" \
 && node --version && pnpm --version

# go-task (the `test` job runs with DAD_REQUIRE_GO_TASK=1).
ARG TASK_VERSION=3.53.1
RUN curl -fsSL --retry 5 "https://github.com/go-task/task/releases/download/v${TASK_VERSION}/task_linux_amd64.tar.gz" \
      | tar -xz -C /usr/local/bin task \
 && task --version

# cargo-audit for the `security` job, built here once instead of by
# `cargo install` in every run of it (47 s each). --locked builds the
# release's own Cargo.lock; crates.io checks the crate's checksum.
ARG CARGO_AUDIT_VERSION=0.23.0
RUN cargo install cargo-audit --locked --version "${CARGO_AUDIT_VERSION}" \
 && rm -rf "$CARGO_HOME/registry" "$CARGO_HOME/git" \
 && cargo audit --version

# The `ci` user the test jobs run as (as-ci, beside this file): an ordinary
# account, as GitHub's `runner` was. Ubuntu's image already has `ubuntu`
# at uid 1000.
RUN useradd --create-home --uid 1001 --shell /bin/bash ci
COPY as-ci /usr/local/bin/as-ci
