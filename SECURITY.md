# Security Policy

## Local-First Privacy Guarantee

Aexus Reader is a **100% local-first** macOS application:
- Your library database (`margin.sqlite`), managed documents, mind-map workbooks, review logs, and backups stay strictly on your local disk.
- No telemetry, analytics, crash-upload beacons, or cloud accounts are built into the application.

## Supported Versions

| Version | Supported |
| --- | --- |
| `3.12.x` (latest) | Yes |
| `< 3.12.0` | No |

## Reporting a Vulnerability

If you discover a security vulnerability (for example, archive/path traversal in `.marginpkg` / `.aexusbackup` / `.xmind` / `.epub` import, local IPC socket permission issues, or code execution risks):

1. **Please do not open a public GitHub issue** for unpatched security bugs.
2. Report privately via [GitHub Security Advisories](https://github.com/Daijunfan/Aexus-Reader/security/advisories/new) on `Daijunfan/Aexus-Reader`.
3. Include a minimal reproduction sample (using synthetic data, never personal documents) and affected version/build number (`aexus-margin --version`).

We aim to acknowledge reports within 48 hours and provide a fix promptly.
