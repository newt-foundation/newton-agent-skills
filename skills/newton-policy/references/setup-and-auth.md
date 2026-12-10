# Setup and authentication reference

Read this when installing `newton-cli`, checking its policy toolchain, or when
an operation signs gateway requests or needs a dashboard login.

## Install

Check first:

```bash
newton-cli --version
```

If missing, install `newtup`, then the latest stable CLI:

```bash
curl -L cli.newton.xyz | sh
newtup
newton-cli --version
```

The default binary location is `~/.newton/bin/`. If the shell cannot find it:

```bash
source ~/.zshrc   # or ~/.bashrc
export PATH="$HOME/.newton/bin:$PATH"
```

Useful alternatives:

```bash
newtup -v <version>
newtup -v nightly
```

`newtup` does not update itself or the CLI. Compare the installed version
with the latest release, and rerun `newtup` when it is behind:

```bash
newton-cli --version
curl -fsSL https://cli.newton.xyz/version   # latest release tag
```

`newtup --list` returns HTTP 404 outside the Newton GitHub org: it reads the
releases API of an internal repo without auth. Use the `version` URL above.

Policy deploys need CLI 0.7 or newer. A 0.5.x CLI deploys a pre-0.7 Policy
(plus a PolicyData contract) that the TaskManager rejects:
`version()` is below `minCompatiblePolicyVersion()`.

Gateway work needs CLI **0.7.7 or newer**. Since 0.7.7 every gateway call is
signed by a wallet (an `X-Newton-Auth` header). The gateway no longer reads API
keys, so an older CLI gets `401 missing X-Newton-Auth header` on CID uploads,
`secrets upload`, and `task` calls. Upgrade with `newtup` first.

macOS/Linux have prebuilt binaries. Use WSL on Windows. Prefer `newtup`
over a source build unless the user already has CLI source and asks for it.

## Policy toolchain

Put the npm-global binary directory and `~/.newton/bin` on `PATH` **before**
`doctor` and **before every** `policy build` in this session. `newton-cli
doctor` can report `jco` as found while `policy build` still fails, because
doctor may resolve the binary through the npm prefix while the build
subprocess only searches `PATH`. The CLI README documents this: add the
npm-global binary directory to `PATH`.

```bash
export PATH="$(npm config get prefix)/bin:$HOME/.newton/bin:$PATH"
command -v jco
newton-cli doctor
```

Install missing WASM build dependencies as appropriate:

```bash
brew install node   # macOS example
npm install -g @bytecodealliance/jco @bytecodealliance/componentize-js @bytecodealliance/preview2-shim
export PATH="$(npm config get prefix)/bin:$PATH"
```

Rerun `doctor` until clean, then confirm `command -v jco` succeeds in the
**same** shell that will run `policy build`. A green `doctor` is not proof
that `jco` is on `PATH`.

If the user's interactive shell will run builds later, tell them they can
persist the npm-global `bin` on `PATH` in their shell profile. Do not edit
their rc files without asking.

### `--help` prints secret values

Do not run `newton-cli <command> --help` while `PRIVATE_KEY`, `RPC_URL`, or
other secrets are set in the process environment or `~/.newton/.env` (the CLI
loads that file itself). Args declared with `env = ...` show their current
value in help output, so the key and any credential-bearing RPC URL land in
the terminal and the transcript. Read flags from this skill or the CLI README
instead, or run help in a shell where those variables are unset and
`~/.newton/.env` is absent. If you must run help with them set, redact it:

```bash
newton-cli <command> --help | sed -E 's/\[env: ([A-Z_]+)=[^]]*\]/[env: \1=<redacted>]/g'
```

Tracked as NEWT-3419.

## Decide what auth is needed

Nothing is needed for scaffold, author, build, local policy logic, or
`newton-cli policy packs list` / `show` (catalog lookup is config-free).

Two separate things exist:

- **Gateway signing.** Every gateway call (CID upload in `policy deploy`,
  `policy-files upload-cids`, `secrets upload`, `task …`) is signed by
  `--private-key` / `PRIVATE_KEY`, or by a session key with `--session <file>` /
  `NEWTON_SESSION`. There are no gateway API keys and no `newton-cli keys`
  command. See [Gateway signing](#gateway-signing).
- **Dashboard login.** Only `policy-client register` needs it: it opens the
  dashboard so the logged-in wallet signs `registerClient`. Gateway calls do
  not use the login.

Do not use `newton-cli auth token` as a status check because it prints the JWT.

## Gateway signing

The gateway authenticates each request by the wallet that signed it. Most
methods also check that signer against the policy client: `secrets upload` and
`newt_createTask` are admitted only when the signer is the client's on-chain
`getOwner()` or an approved delegator of that client. Sign with that key, not
with whatever key deployed the Policy.

Uploading content-addressed policy files during `policy deploy` needs a
signature too. `PRIVATE_KEY` (the deployer) covers it.

`PRIVATE_KEY` comes from the process environment or `~/.newton/.env`, as for
deploys. Never ask the user to paste it.

To keep the owner key offline, mint a session once and sign with that:

```bash
newton-cli session create --private-key "$PRIVATE_KEY" --hours 24 --out session.json
newton-cli secrets upload --session session.json ...
```

- `--hours` is 1 to 168 (one week, the gateway's limit). Default 24.
- `NEWTON_SESSION=<file>` works in place of `--session`.
- The session file holds a private key that can act as the owner until it
  expires. Keep it outside the repo (for example under `~/.newton/`), never
  commit it, and never print it.

## Browser login (human checkpoint)

Only for `policy-client register`:

```bash
newton-cli login
```

The CLI opens or prints a dashboard `/cli-login?session_id=…` URL and waits up
to five minutes.

Agent procedure:

1. Give the displayed URL to the user.
2. Pause while the user signs up/signs in and completes wallet actions.
3. Do not operate the browser, link a wallet, or sign for the user.
4. Resume only after `Login successful.` and a wallet address are printed.
5. Retry the operation that needed login.

If no wallet is linked, ask the user to link it in the dashboard and rerun
login. If the session expires/times out, rerun login and present the new URL.

Production defaults:

- Dashboard: `https://dashboard.newton.xyz`
- API: `https://dashboard.api.newton.xyz`

For a user-specified non-production environment:

```bash
newton-cli login \
  --dashboard-url https://… \
  --api-url https://…
```

## Headless / CI login

Only use a JWT the user has securely injected into the real process
environment or `~/.newton/.env`:

```bash
newton-cli login
```

`NEWTON_ACCESS_TOKEN` is intentionally not read from a project-local `.env`.
Do not ask the user to paste the token into chat and do not pass
`--access-token "…"` because it can leak through command history/process
inspection.

## Setup completion

- `newton-cli --version` works and is 0.7.7 or newer.
- npm-global `bin` is on `PATH` and `command -v jco` succeeds in this shell.
- `newton-cli doctor` is clean for policy build.
- For local-only work: stop; no key or login required.
- For gateway work: `PRIVATE_KEY` (the client owner's or an approved
  delegator's key) or a session file is available, checked by presence only.
