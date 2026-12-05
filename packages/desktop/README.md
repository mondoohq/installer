# Desktop MSI

This package consumes a signed Electron app archive through the reusable
`.github/workflows/pkg_desktop_msi.yaml` workflow. The archive is an artifact
from an earlier job in the caller's current workflow run, with the contents
of the packaged app at its root (`mondoo-desktop.exe`, `resources/app.asar`, etc.).

WiX Toolset 3.14.1 builds x64 and arm64 packages. The workflow reuses the
Azure login and Trusted Signing settings from the existing MSI pipeline,
verifies signatures before and after packaging, and tests x64 install/uninstall.
arm64 is built on x64; native arm64 MSI installation testing remains separate.

The product installs under Program Files/Mondoo Desktop and registers the
Start menu shortcut and `mondoo://` protocol. It does not configure a service.
Its upgrade code is independent of the CLI installer and stays fixed across
architectures and versions. MSI uses the numeric semver core; a same-core
preview replaces the earlier installation. Full versions remain in filenames.

Required secret: `TSIGN_AZURE_CLIENT_ID`. Existing `TSIGN_*` tenant,
subscription, endpoint, account and production profile variables are resolved
from the caller's repository/environment by GitHub's reusable-workflow rules.
The caller must grant `contents: read`, `actions: read` and `id-token: write`.

For local builds on Windows, first sign the app and then run:

```powershell
./packages/desktop/build.ps1 -Version 0.1.0 -Arch x64 -AppPath ./payload
```

The resulting MSI still needs Azure signing. Keep the existing CLI product's
WiX files and product identity unchanged.
