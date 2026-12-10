# Deploy and wire a PolicyClient

Use only after local compile + required tests pass, and only with explicit
user approval for live transactions.

## RPC

Reuse `RPC_URL` from the process environment or `~/.newton/.env`. If it is
unset and the chain is Ethereum Sepolia (`11155111`), use
`https://ethereum-sepolia-rpc.publicnode.com`. Do not invent other RPC hosts
or credential-bearing URLs. If that public endpoint rate-limits, ask the
user to inject their own `RPC_URL` outside chat.

## Protocol addresses

Do not invent TaskManager or registry addresses.

```bash
newton-cli --chain-id <id> deployments show
```

Record:

- `newtonProverTaskManager`
- `policyClientRegistry` (needed for identity linking; optional for a local
  demo that never uses IdentityRegistry)

Policy addresses come from each policy's
`<policy-dir>/dist/policy-handoff.json` after a completed `newton-policy`
deploy. A set is those addresses in the order the user wants evaluated.
Do not reconstruct them from chat when those files exist. See
[handoff.md](handoff.md).

## Foundry dependency

Install the Solidity package, not an operator or gateway checkout:

```bash
forge install newt-foundation/newton-contracts
git -C lib/newton-contracts submodule update --init --recursive
```

`newton-contracts` currently has no version tags, so install from `main`.
Copy [templates/foundry.toml](../templates/foundry.toml) and
[templates/remappings.txt](../templates/remappings.txt) into the app project.

That clone includes EigenLayer / OpenZeppelin as submodules under
`lib/newton-contracts/lib/`. If `forge build` cannot find them after the
install command above, re-run the submodule update.

Do **not** forge-install an operator, gateway, or CLI source tree.
Application clients only need [`newton-contracts`](https://github.com/newt-foundation/newton-contracts).

Import path used by this skill:

```solidity
import {NewtonPolicyClient} from "newton-contracts/src/mixins/NewtonPolicyClient.sol";
import {NewtonMessage} from "newton-contracts/src/core/NewtonMessage.sol";
import {INewtonProverTaskManager} from "newton-contracts/src/interfaces/INewtonProverTaskManager.sol";
import {INewtonPolicy} from "newton-contracts/src/interfaces/INewtonPolicy.sol";
```

The mixin uses `@openzeppelin/...` (and transitively `@eigenlayer/...`).
The app project does not inherit `newton-contracts/foundry.toml`. The copied
`foundry.toml` / `remappings.txt` already include:

```
newton-contracts/=lib/newton-contracts/
forge-std/=lib/forge-std/src/
@openzeppelin/=lib/newton-contracts/lib/eigenlayer-middleware/lib/openzeppelin-contracts/
@openzeppelin-upgrades/=lib/newton-contracts/lib/eigenlayer-middleware/lib/openzeppelin-contracts-upgradeable/
@eigenlayer/=lib/newton-contracts/lib/eigenlayer-middleware/lib/eigenlayer-contracts/src/
@eigenlayer-middleware/=lib/newton-contracts/lib/eigenlayer-middleware/
```

If `newton-contracts/foundry.toml` lists further remappings the mixin needs,
copy those the same way. Do not vendor-edit mixin source.

## Who signs what

The gateway takes no API keys. Every gateway call carries an `X-Newton-Auth`
header: a wallet signature over that request
([evaluate-intent-direct.md](evaluate-intent-direct.md#auth-x-newton-auth)).
The gateway then checks that signer against the PolicyClient:

| Gateway call | Admitted signer |
|---|---|
| Secrets upload (`newt_storeEncryptedSecrets`) | `getOwner()` only, read from chain |
| Live evaluate (`newt_createTask`) | `getOwner()`, or an approved delegator (`isDelegator`) when the request carries the user's intent signature |

A session key counts as the wallet that granted it
(`newton-cli session create`, or `createNewtonSession` in `@newton-xyz/sdk`).

| Role | Who | What it signs |
|---|---|---|
| Local deploy key | `PRIVATE_KEY` (Foundry / `cast` / `newton-cli`) | Deploy, `setPolicies`, `approveDelegator`, `setPolicyClientOwner`, and gateway calls while it is `getOwner()` |
| Final owner (optional) | A wallet the user controls, such as the `newton-cli login` wallet | After a transfer: `setPolicies`, secrets uploads, and its own gateway calls (its key, or a session it grants) |
| Approved delegator (optional) | A server key the owner approved | `newt_createTask` only. Not secrets upload or `setPolicies` |

The simplest path keeps the local key as owner. It then signs `setPolicies`,
secrets upload, and live evaluate with no transfer.

Transfer only when the user wants their own wallet to own the client. Do
every gateway call the local key must make (secrets upload, first evaluate)
and approve any server key that must keep evaluating **before** the transfer.
After it, the new owner must sign. This skill cannot sign as a dashboard
Turnkey or browser wallet.

Do **not** pass the user's wallet as constructor `owner`. Then `setPolicies`
would need a signature this skill cannot produce, and must not attempt in the
browser.

Record the user's wallet from a prior `newton-cli login` printout, or ask the
user for that **address** only. Never invent it. Never ask for that wallet's
private key.

## Deploy the client

Constructor args for the golden wrapper: token, TaskManager, owner.
`owner` must be the local key's address, for example:

```bash
cast wallet address --private-key "$PRIVATE_KEY"
```

Never print the key. Prefer the copied
[templates/DeployPolicyClient.s.sol](../templates/DeployPolicyClient.s.sol):

```bash
export TOKEN=<token>
export TASK_MANAGER=<taskManager>
export POLICY_CLIENT_OWNER=<localKeyAddress>
forge script script/DeployPolicyClient.s.sol:DeployPolicyClient \
  --rpc-url "$RPC_URL" \
  --private-key "$PRIVATE_KEY" \
  --broadcast
```

`forge create` with the same constructor args is equivalent if the user already
uses that flow.

### Gas: take the node's estimate, then verify the deploy

On current Ethereum Sepolia, forge's local simulation badly underestimates
contract creation. A client estimated at ~1.6M gas used ~11.5M, so the
broadcast ran out of gas, even with `--gas-estimate-multiplier 200`. Forge
still printed the would-be address. Ask the node and set the limit explicitly:

```bash
cast estimate --from "$(cast wallet address --private-key "$PRIVATE_KEY")" \
  --rpc-url "$RPC_URL" \
  --create "$(jq -r .bytecode.object out/<Client>.sol/<Client>.json)" \
  "constructor(address,address)" "$TASK_MANAGER" "$POLICY_CLIENT_OWNER"
forge create src/<Client>.sol:<Client> --broadcast --gas-limit <estimate + ~15%> \
  --constructor-args "$TASK_MANAGER" "$POLICY_CLIENT_OWNER" \
  --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY"
```

Sepolia caps a transaction at 16,777,216 gas (2^24). A ~9 KB client
estimated 14.54M and used 14.43M, so estimate + 15% can exceed the cap: clamp
the limit to ~16M. A client that would need more must shrink.

The cause is code size. As of Nov 2026 Sepolia charges about 1,600 gas per
byte of deployed runtime code (mainnet charges 200), and forge's local
simulation still prices it at 200. Measured with `cast estimate --create`:

| Runtime code | Sepolia estimate |
|---|---|
| 1.9 KB | 3.2M |
| 5.5 KB | 8.7M |
| 9.2 KB | 14.7M |
| 14.8 KB | 23.2M (cannot deploy) |

So about 10 KB is the most one Sepolia transaction can deploy. A
`--gas-estimate-multiplier` on `forge script` doesn't help: forge multiplies
its own low estimate, and a large enough multiplier pushes small transactions
over the cap instead. Deploy each large contract with `forge create
--gas-limit` (or `cast send --create <bytecode>`) and the node's estimate,
and use `forge script` only for small transactions such as proxies and calls,
after checking its dry run's largest `gas` stays under the cap.

A third-party contract over ~10 KB (for example an ERC-3643 / T-REX token,
14.8 KB) cannot be deployed whole. Check whether its maintainer already
deployed implementations on Sepolia, and deploy only proxies over them. For
T-REX, Tokeny's `TREXFactory` 0x7F1fD450a5c4d91286f00F3297dCD5C12767f17f
exposes `getImplementationAuthority()`, which serves T-REX 4.1.3; each
`*Proxy` contract initialises through `delegatecall` in its constructor, so
the deployer becomes owner.

Never trust a printed address alone. Before `setPolicies`, confirm the
receipt succeeded and code exists:

```bash
cast receipt <deployTx> status --rpc-url "$RPC_URL"   # 1 (success)
cast code 0xCLIENT --rpc-url "$RPC_URL"               # not 0x
```

Record `cast receipt <deployTx> blockNumber`; it is where a history scan
starts ([reading-results.md](reading-results.md)).

Then the **current** owner (still the local key) replaces the client's
policy set with one `newton-cli policy-client set-policies` call. Do not
call `setPolicyAddress` or `setPolicy`.

Write `policies.json`, one entry per policy in evaluation order. `params` is
the policy's `configs/params.json` object, inlined:

```json
[
  { "policy": "0xPOLICY_0", "params": { "max_amount": "10000000000" }, "expire_after": 25 },
  { "policy": "0xPOLICY_1", "params": {}, "expire_after": 25 }
]
```

```bash
newton-cli policy-client set-policies --client "$POLICY_CLIENT" --policies policies.json
newton-cli policy-client show --client "$POLICY_CLIENT" --format json
```

`set-policies` signs with `PRIVATE_KEY` from the environment, encodes each
`params` as UTF-8 JSON bytes, and prints the tx hash and new `policyId`.
Keys are exactly `policy`, `params`, `expire_after` (snake_case). `show`
reads `getPolicySetSnapshot()` (`--format table` for humans).

On a CLI older than 0.7.6 (no `set-policies`), the `cast` equivalent is:

```bash
PARAMS_0=$(cast from-utf8 "$(cat policies/first/configs/params.json)")
cast send "$POLICY_CLIENT" \
  'setPolicies((address,(bytes,uint32))[])' \
  "[($POLICY_0,($PARAMS_0,<blocks>))]" \
  --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY"
```

One policy uses a one-element array. The set is ordered, length 1–8.
Each `expire_after` is in blocks and must be greater than 0. Ask for the
window if the user has not supplied one. Params bytes must match that
policy's schema and stay at or under 65,536 bytes. Each address must be a
policy the TaskManager's factory returns from `isPolicy`. Do not sort or
deduplicate; a repeated address is a separate entry.

`setPolicies` writes the whole set and the set's `policyId` in that one
transaction. A second call replaces the set again and bumps
`policyRevision` even when the specs are unchanged. Old attestations stop
matching `getPolicyId()`.

Finish **all** owner-only work before transferring ownership:
`setPolicies`, secrets uploads, and any `approveDelegator`. After transfer, the
local key can no longer do them. The new owner can.

Before you transfer, run every allow and deny case through `newton-cli policy
simulate` against the policy you just bound. After the transfer, only the new
owner can rebind. A Rego fix found later needs either a signature from that
wallet (often a browser wallet the agent can't use) or a new client. If other
contracts hold the client's address immutably, they need redeploying too.

## Register

`registerClient` does **not** deploy a client. It registers an existing
`INewtonPolicyClient` in PolicyClientRegistry.

Register when identity linking is in scope, or when the user asks for
registry presence. If ownership moves to the login wallet: after
`setPolicyClientOwner(loginWallet)`, let the login wallet register it, so the
registry record matches `getOwner()` with no second transfer:

```bash
newton-cli login
newton-cli --chain-id "$CHAIN_ID" policy-client register --client 0xCLIENT
```

The CLI opens the dashboard; the **user** signs `registerClient` with the
login wallet in the browser. The CLI polls `isRegisteredClient` for up to 5
minutes and prints the link if no browser opens. Never sign for the user.
The registry defaults to the embedded deployment for `--chain-id`
(`--registry` overrides).

If the local key stays owner, or before the ownership transfer, register with
the local key:

```bash
cast send 0xREGISTRY "registerClient(address)" 0xCLIENT \
  --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY"
```

That record names the local key; move it with registry `setClientOwner`
when you transfer contract ownership (below).

Verify:

```bash
cast call 0xREGISTRY "getClientRecord(address)" 0xCLIENT --rpc-url "$RPC_URL"
```

## Two owners (do not mix these up)

| Call | What it changes | Used by |
|---|---|---|
| `cast send … setPolicyClientOwner(loginWallet)` | PolicyClient `getOwner()` | Who must sign secrets uploads, `setPolicies`, later `setPolicyClientOwner`, `approveDelegator`, and (with delegators) gateway `newt_createTask` |
| `cast send … setClientOwner(client, loginWallet)` on the registry | PolicyClientRegistry record owner | Identity linking directory |

Do not use registry `setClientOwner` as a substitute for
`setPolicyClientOwner`. `newton-cli policy-client transfer-ownership` is the
registry call, so it is not a substitute either.

The two owners can diverge if you transfer one and not the other. After
`setPolicyClientOwner`, `getOwner()` is the login wallet but the registry
record still names the local key until you also `setClientOwner` on the
registry. After registry `setClientOwner` alone, the registry names the
login wallet but secrets, evaluate, and `setPolicies` still need the local
key's signature because `getOwner()` did not move.

If the client is registered and you move contract ownership, update both.
If it was never registered, skip registry `setClientOwner`.

## Approve a delegator (optional)

A server that must keep calling `newt_createTask` after the transfer (for
example a demo app's Route Handler) needs its own key approved as a
delegator. Approval takes both signatures: the delegator key signs
`DelegatorApproval(nonce, deadline)` under the PolicyClient's EIP-712 domain,
then the owner submits `approveDelegator(delegator, deadline, signature)`.
Use `signDelegatorApproval` and `approveDelegator` from `@newton-xyz/sdk`
(see its Delegated Intents guide). Check with `isDelegator(address)`.

A delegator cannot upload secrets or call `setPolicies`.

## Transfer PolicyClient owner to the user's wallet (optional)

Only when the user wants their own wallet (often the `newton-cli login`
wallet) to own the client. After bind, secrets upload, and any delegator
approval, transfer contract ownership while the local key can still sign:

```bash
cast send 0xCLIENT "setPolicyClientOwner(address)" 0xLOGIN_WALLET \
  --rpc-url "$RPC_URL" \
  --private-key "$PRIVATE_KEY"
```

Then verify `getOwner()` is `0xLOGIN_WALLET`.

Do not confuse this with registry `setClientOwner` (registry record only).
See [Two owners](#two-owners-do-not-mix-these-up).

This transfer is one-way for the local key. From then on the new owner signs
`setPolicies`, secrets uploads, and gateway calls: with its key in
`newton-cli` (`--private-key`, or a `newton-cli session create` file), or with
`@newton-xyz/sdk` 1.5 from a browser app. This skill cannot sign as a dashboard
Turnkey / MetaMask wallet. Replacing the set on this client is still the
configuration path.

## Replace the set on the same client

Params, membership, and order change with another `setPolicies` by the
current `getOwner()`. Deploying a new client is not the way to edit the set.

Pass the entire desired list, including unchanged entries. Every successful
replacement increments `policyRevision` and changes `policyId`, so previous
attestations no longer validate. Read the new id, revision, and specs back
with `getPolicySetSnapshot()` in one call. Separate getter calls can straddle
an update.

After ownership transfer, tell the user the new owner must sign that
transaction. Do not work around it by deploying another client. Secrets for
a policy that stays in the set do not need a new upload just because the
revision changed. A newly added policy whose WASM calls `getSecrets()` still
needs its own upload, scoped to this client and that policy.

## Verify configuration

After wiring, run
[templates/verify-policy-client.sh](../templates/verify-policy-client.sh):

```bash
RPC_URL="$RPC_URL" POLICY_CLIENT=0xCLIENT \
  EXPECTED_POLICIES=0xPOLICY_0,0xPOLICY_1 \
  EXPECTED_TASK_MANAGER=0xTASK_MANAGER \
  EXPECTED_OWNER=0xOWNER \
  ./script/verify-policy-client.sh
```

The client must report:

- `getNewtonPolicyTaskManager()` = intended TaskManager
- `getPolicySetSnapshot()` nonzero `policyId`, `policyRevision >= 1`, and
  the ordered specs (1–8)
- `getOwner()` = the intended owner: the local key, or the user's wallet
  after a transfer

Then write `client-handoff.json` ([handoff.md](handoff.md)).

## Live evaluate

After wiring, if the user asked for a gateway round-trip, sign the intent
(EIP-712) and POST `newt_createTask` to the chain's gateway, signed by the
owner or an approved delegator. Procedure:
[evaluate-intent-direct.md](evaluate-intent-direct.md). Do not use
`newton-cli task` or `newton-cli policy-client` for evaluation.

## Credentials

Same rules as `newton-policy`:

- Never ask the user to paste `PRIVATE_KEY`, a session file, RPC credentials,
  or JWTs in chat
- Inject secrets through the process environment or `~/.newton/.env`
- Never commit a project-local `.env`
- Summarize chain, addresses, and transactions, then wait for explicit
  confirmation before sending
