# Project Development Rules (`hp-printer`)

## 1. Release Policy (Mandatory)

Whenever the user asks to release or publish a new version (e.g., "发布新版本", "发版", "release", "push 并发布"):

1. **Bump the version** consistently across every package and installer manifest:
   - `pyproject.toml` (`version`)
   - `src/hp_printer/__init__.py` (`__version__`)
   - `macos/Info.plist` (`CFBundleVersion` and `CFBundleShortVersionString`)
   - `windows/ICTHubPrinter.Setup/ICTHubPrinter.Setup.csproj` (`Version`, `AssemblyVersion`, `FileVersion`)
   - `README.md` (download link tag)
   - `docs/release-notes.md` (release notes for the new version)
   - `uv.lock` (regenerated via `uv lock`)
2. **Always ship BOTH macOS and Windows installers** (`ICTHubPrinter-macos-arm64.dmg` + `ICTHubPrinterSetup.exe` + both `SHA256SUMS*.txt`) with feature parity across platforms. Never publish a single-platform release unless the user explicitly asks to skip a platform.
3. **Verify before publishing**:
   - Run `uv sync --locked`, `uv run --locked ruff check .`, `uv run --locked pytest`, and `uv build`.
   - Push `main` and verify `.github/workflows/release.yml` (`windows` and `macos` jobs) succeeds cleanly, then tag `vX.Y.Z`, attach both installers, and publish the GitHub Release as `Latest`.
   - Sync the Raspberry Pi gateway (`pi4`) to the same release commit.

## 2. Printer & Security Invariants

- **Default color mode**: Keep Color (`RGB` on Pi CUPS & macOS, `-Color $true` on Windows) as the default. Monochrome (`print-color-mode=monochrome`) must map to `KGray` (pure black ink, zero CMY waste).
- **Power management**: Keep the printer's sleep mode enabled (do not disable sleep); optimize wake-on-job latency instead.
- **Secrets**: Never commit passwords, admin PINs, device serial numbers, or private keys into git or echo them in user-facing output.
