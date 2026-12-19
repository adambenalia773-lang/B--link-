# Security policy

B-Link Nova (B-Link protocol) is an experimental local-network screen-streaming project. It is not yet
independently security-audited and has not completed physical-device validation.
Do not use it for sensitive or high-risk content until that work is complete.

## Reporting a vulnerability

Do not publish exploit details or pairing codes in public issues. Use GitHub's
private vulnerability reporting feature for this repository when enabled, or
contact the repository maintainer privately through their GitHub profile.
Include the affected commit, platform, reproducible steps, and relevant logs.
Redact pairing codes, session material, IP addresses, and personal screen data.

## Security expectations

- No plaintext fallback is allowed in production mode.
- Do not commit secrets, pairing codes, captures, private keys, or device logs.
- Changes to Noise, key derivation, AEAD, nonce counters, replay handling, or
  peer authentication require focused tests and an explicit security review.
- Distinguish loopback/simulated tests from physical wireless tests in every report.
