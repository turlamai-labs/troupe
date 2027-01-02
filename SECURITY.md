# Security

Troupe runs on your machine and holds your engine credentials and API keys.

- Report vulnerabilities privately: see the repository's Security tab ("Report a vulnerability"). Do not open a public issue.
- Updates are verified against an Ed25519-signed manifest; the signing key never ships with the app.
- The Core's programmatic entry points are open to the local user session only by default; writes and sensitive data need explicit authorization.
