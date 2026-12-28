# Security notes

## Credentials

- No credential is hardcoded. The Surge MCP X-Key and any server token
  live only in the iOS Keychain (`AfterFirstUnlockThisDeviceOnly`).
- Public `http` never carries credentials; redirects keep credential
  headers only on the same origin (scheme + host + port).
- LAN `http` with a token filled in sends it in cleartext on that
  segment; the edit page warns about this. The home Agent needs no
  token from LAN/tailnet, so leave the field empty.
- Agent: private sources are token-free only inside
  `PULSE_ALLOW_CIDRS` (home LAN /24, tailnet CGNAT, loopback in the
  shipped systemd drop-in). Public sources always need the token;
  with no token configured they are rejected unless
  `PULSE_ALLOW_PUBLIC=1`. `X-Forwarded-For` is never trusted.
  Behind a reverse proxy / Funnel set `PULSE_REQUIRE_TOKEN=1`,
  because proxied requests look local.

## Hardcoded home addresses (known trade-off)

`App/HomeNetwork.swift` hardcodes the home LAN/tailnet addresses and
the Surge MCP MagicDNS name so the app connects with zero setup.
This repository is public, so that network fingerprint is public.
It is not a credential and nothing is reachable from the internet,
but the topology is visible. Options, in order of strength:

1. Make the repository private. Hides current code and history from
   the public; also then the X-Key could be hardcoded (still not
   recommended). Note private macOS Actions minutes are limited.
2. Keep public, remove the hardcoded addresses, first-launch setup
   form. Loses the zero-setup requirement.
3. Keep as is (current). Obfuscating the strings in code is not
   security and is not done.

History already contains the addresses, so option 2 alone does not
unpublish them; that needs a history rewrite or a fresh repository.

## CI supply chain (workflow changes pending)

The workflow file cannot be pushed through the GitHub App, so these
are recorded here to apply via the web UI:

- Pin actions to full commit SHAs instead of floating tags
  (`actions/checkout`, `actions/upload-artifact`,
  `softprops/action-gh-release`).
- Verify the XcodeGen download before running it. For 2.42.0
  `xcodegen.zip` sha256 is
  `a760b4bf97460341316a2c00d8c87b2946c6c2729eb57e9a72abb3ef7bc0ef82`:

  ```sh
  curl -fsSL https://github.com/yonaskolb/XcodeGen/releases/download/2.42.0/xcodegen.zip -o /tmp/xcodegen.zip
  echo "a760b4bf97460341316a2c00d8c87b2946c6c2729eb57e9a72abb3ef7bc0ef82  /tmp/xcodegen.zip" | shasum -a 256 -c -
  ```

- Split permissions: default `permissions: contents: read` for the
  build job; only the tag release step/job gets `contents: write`.
