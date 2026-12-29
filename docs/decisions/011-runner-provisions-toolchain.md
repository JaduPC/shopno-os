# ADR-011: The Runner Provisions the Pinned Toolchain; CI Only Checks It

**Status:** Accepted
**Date:** 2026-12-30
**Supersedes:** ADR-004

## Context

ADR-004 installed pinned Debian `live-build` and `debian-archive-keyring` `.deb`s with `dpkg -i` in every ISO build, because GitHub-hosted Ubuntu runners had no usable live-build and an old keyring. ISO builds have since moved to the self-hosted Debian trixie runner (T5), where that step causes trouble (#162, #181):

- cloud-init installed whatever live-build trixie had on the day the VM was built, not the pinned version.
- `unattended-upgrades` runs on the runner, so a trixie point release can upgrade live-build. The next build then downgraded it again with `dpkg -i`. The toolchain kept flipping, and every build downloaded and reinstalled packages the runner already had.
- The workflow fetched the `.deb`s from deb.debian.org's pool, which drops superseded stable versions after a point release. The pinned URL would have started returning 404.

## Decision

1. **The pin lives in one file,** `infra/terraform/toolchain.json`: the live-build version (with its `1:` epoch), a snapshot.debian.org URL, the sha256, and the keyring's minimum version.
2. **The runner provides it.** cloud-init (`infra/terraform/cloud-init.yaml`) downloads that exact `.deb` from snapshot.debian.org, verifies the sha256, installs it, and runs `apt-mark hold live-build`, all before the runner registers with GitHub. snapshot.debian.org keeps every version, so a rebuild months later gets the same bytes.
3. **CI only checks.** `build-iso.yml`'s "Check pinned toolchain" step reads the same file and fails before the build when live-build isn't the pinned version, isn't on hold, or the keyring is older than the minimum. It installs nothing.
4. **The keyring is checked, not pinned or held.** Holding `debian-archive-keyring` would block Debian's archive-key rotations, and debootstrap would then fail once a key changes. A minimum version is all the build needs.

## Consequences

- The toolchain changes only when someone edits `toolchain.json` and re-provisions the runner, never through a point release or a CI run. ADR-004's principle (re-pin deliberately, never by accident) is kept; only where the pin is applied has moved.
- Moving the pin: edit `toolchain.json` (version, snapshot URL, sha256), rebuild the runner with `infra/terraform/create-runner.sh`, or on a live runner install the new `.deb` and re-hold it, then merge. Until the runner matches, the check fails every ISO build loudly. That is intended. Steps: `infra/terraform/README.md`, "Move the pin".
- Reverting `runs-on` to a GitHub-hosted runner now fails the check step, by design. Going back means restoring a pinned install step for that runner (ADR-004's approach), not deleting the check.
- Runner VMs are created per host by `create-runner.sh` (host-aware CPU, memory, disk and storage pool), one terraform workspace per VM, so a new runner can be proven next to the current one before it takes production jobs.
