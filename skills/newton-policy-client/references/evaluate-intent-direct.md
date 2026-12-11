# Evaluate an intent (gateway, not CLI)

Do **not** use `newton-cli policy-client` or `newton-cli task` for evaluation.
This path is what `@newton-xyz/sdk` `evaluateIntentDirect` does: sign the
intent with EIP-712, then POST `newt_createTask` to the gateway for the
intent's chain.

Source of truth: [`@newton-xyz/sdk`](https://www.npmjs.com/package/@newton-xyz/sdk)
1.5 or newer (`evaluateIntentDirect` → `newt_createTask`). Agents may call the
HTTP endpoint directly; installing the SDK is optional.

Only run this when the user asked for a live gateway round-trip, the client
is wired (`getPolicyId() != bytes32(0)`), and you can sign the request as the
client's `getOwner()` or an approved delegator (see [Auth](#auth-x-newton-auth)).

## Pick the gateway by chain

SDK `GATEWAY_API_URLS` (wallet-client `chain.id`):

| Chain | ID | Gateway |
|---|---|---|
| Ethereum Sepolia | `11155111` | `https://gateway.testnet.newton.xyz/rpc` |
| Base Sepolia | `84532` | `https://gateway.testnet.newton.xyz/rpc` |
| Ethereum | `1` | `https://gateway.newton.xyz/rpc` |
| Base | `8453` | `https://gateway.newton.xyz/rpc` |

Use the URL for `intent.chainId`. Do not invent other gateway hosts.

## Auth (`X-Newton-Auth`)

The gateway issues no API keys and reads no `Authorization` header. Every
`/rpc` call carries `X-Newton-Auth`, a wallet signature over that exact
request. Send it with `Content-Type: application/json`. A request without it
gets `401 {"AuthenticationFailed":{"message":"missing X-Newton-Auth header"}}`.

**Who must sign `newt_createTask`:** the PolicyClient's on-chain `getOwner()`,
a session key that owner granted, or an approved delegator of the client
(`isDelegator`). A delegator's request must carry the user's
`intent_signature`. Any other signer gets `AuthorizationFailed`. The request
signer is separate from `intent.from`: the user signs the intent (step 2), and
the owner or delegator signs the HTTP request.

**Normal path:** `@newton-xyz/sdk` 1.5 signs every call with the wallet
client's account:

```js
import { newtonWalletClientActions } from "@newton-xyz/sdk";

const newton = createWalletClient({ account, chain, transport: http(rpcUrl) })
  .extend(newtonWalletClientActions());
// or, with a session: newtonWalletClientActions({ session }),
// where session = await createNewtonSession(walletClient, { expiresInSecs })
```

Keep the signing key in the process environment or `~/.newton/.env` (or, for
a Next.js demo, the server-only `.env.local`; never `NEXT_PUBLIC_*`). Never
print it. With `newton-cli`, `newton-cli session create` mints a session file
so the owner key can stay offline.

**Header format** (for a raw HTTP call):

- EIP-712 domain `{ name: "Newton Gateway", version: "1", chainId }`, no
  `verifyingContract`. `chainId` is the chain the params name (`chain_id`,
  `chainId`, or `intent.chainId`). A method that names no chain signs under
  the network's source chain: `1` on mainnet, `11155111` on testnet.
- Type `NewtonRequest(string method, bytes32 bodyHash, address signer,
  uint64 timestamp, bytes32 sessionHash)`.
- `bodyHash` = keccak256 of the exact HTTP body bytes. Do not re-serialize the
  body after signing.
- `timestamp` is Unix **milliseconds**. The gateway refuses requests more than
  120 s old or 30 s ahead, so keep the clock in sync. There is no nonce.
- `sessionHash` is zero bytes32 when the wallet signs directly.
- Header value = unpadded base64url of
  `{"request":{method,bodyHash,signer,timestamp,sessionHash},"signature":"0x…"}`
  (`timestamp` as a JSON number). A session-key request adds `"session"` with
  the grant; use the SDK for that.

```js
import { keccak256, stringToBytes, zeroHash } from "viem";

const body = JSON.stringify(rpcRequest); // send exactly these bytes
const request = {
  method: "newt_createTask",
  bodyHash: keccak256(stringToBytes(body)),
  signer: account.address, // getOwner() or an approved delegator
  timestamp: Date.now(),
  sessionHash: zeroHash,
};
const signature = await account.signTypedData({
  domain: { name: "Newton Gateway", version: "1", chainId: Number(intent.chainId) },
  types: {
    NewtonRequest: [
      { name: "method", type: "string" },
      { name: "bodyHash", type: "bytes32" },
      { name: "signer", type: "address" },
      { name: "timestamp", type: "uint64" },
      { name: "sessionHash", type: "bytes32" },
    ],
  },
  primaryType: "NewtonRequest",
  message: { ...request, timestamp: BigInt(request.timestamp) },
});
const auth = Buffer.from(JSON.stringify({ request, signature })).toString("base64url");

const res = await fetch(GATEWAY_URL, {
  method: "POST",
  headers: { "Content-Type": "application/json", "X-Newton-Auth": auth },
  body,
});
```

`signNewtonRequest(account, { method, body, chainId })` from
`@newton-xyz/sdk` returns the same header value.

## 1. Form the intent

Same six fields as on-chain `NewtonMessage.Intent`. Keep one encoding across
Rego simulation, this POST, and Solidity:

| Field | Meaning |
|---|---|
| `from` | Signer / later `msg.sender` (`0x` address) |
| `to` | Downstream target the policy evaluates (`0x` address) |
| `value` | ETH attached to that target call |
| `data` | Selector + ABI arguments (`0x` hex) |
| `chainId` | Destination chain |
| `functionSignature` | UTF-8 ABI description as bytes, not a 4-byte selector |

`from` must be the address that will sign and later call the protected
entrypoint. Addresses are `0x`-prefixed hex strings, never JSON objects.

`functionSignature` in the HTTP body is **hex-encoded UTF-8** of the exact
string the client hashes (for the template,
`function transfer(address recipient, uint256 amount)` — the same named
form `policy scaffold` puts in `intent.json`). Hex-encode that whole
string; do not swap in a 4-byte selector or drop parameter names. Use the
same bytes the Solidity `keccak256` check uses, including the `function `
prefix.

For the POST, convert `value` and `chainId` to hex quantities (`0x0`,
`0xaa36a7` for Sepolia). The SDK's `sanitizeIntentForRequest` does that and
renames to snake_case (`chain_id`, `function_signature`).

## 2. Sign the intent (EIP-712)

`evaluateIntentDirect` does **not** sign. The app signs first and passes
`intentSignature`. Omit it or send `"0x"` and the gateway can fail with
`Failed to encode intent signature: 0x reason: expected exactly 65 bytes`.

Typed data:

```text
primaryType: Intent
Intent: from address, to address, value uint256, data bytes,
        chainId uint256, functionSignature bytes
```

In the message, `value` and `chainId` must be `BigInt`. `functionSignature`
is the raw ABI-description bytes (hex in viem). `intent.from` is the signer.

### Domain

The gateway verifies every `intent_signature` under one fixed domain. Sign
with exactly this:

| Field | Value |
|---|---|
| `name` | `"NewtonPolicyClient"` |
| `version` | `"1"` |
| `chainId` | Intent chain id |
| `verifyingContract` | The PolicyClient address |

Do not read the client's `eip712Domain()` (EIP-5267) and sign with that. The
gateway ignores it, so a client whose own `EIP712(name, version)` differs
(for example a hook or app that names its domain after itself) gets
`intent_signature does not verify` from the gateway. If such a client also
checks the signature on-chain, its constructor must use `"NewtonPolicyClient"`
/ `"1"` too, or the two checks can never both pass.

Do not invent a verifying contract.

viem shape (same as the SDK docs):

```js
const intentSignature = await walletClient.signTypedData({
  account,
  domain: {
    name: "NewtonPolicyClient",
    version: "1",
    chainId: Number(intent.chainId),
    verifyingContract: policyClient,
  },
  types: {
    Intent: [
      { name: "from", type: "address" },
      { name: "to", type: "address" },
      { name: "value", type: "uint256" },
      { name: "data", type: "bytes" },
      { name: "chainId", type: "uint256" },
      { name: "functionSignature", type: "bytes" },
    ],
  },
  primaryType: "Intent",
  message: {
    from: intent.from,
    to: intent.to,
    value: BigInt(intent.value),
    data: intent.data,
    chainId: BigInt(intent.chainId),
    functionSignature: intent.functionSignature,
  },
});
```

The result is a 65-byte secp256k1 signature (`0x` + 130 hex chars). Never
print the private key. `cast wallet sign` without typed-data hashing is not a
substitute unless you build the same EIP-712 digest.

## 3. POST `newt_createTask`

JSON-RPC `id` must be a **UUID string**, not integer `1` (gateway `422`).

`timeout` is **seconds** (gateway default if omitted is 10). Do not send
milliseconds. The published SDK page sometimes labels this field ms; the SDK
type and the gateway struct are seconds.

The SDK always sets `direct_broadcast: true` and strips the `0x` prefix from
`intent_signature` / `wasm_args` / `quorum_number`. The gateway accepts
signatures with or without `0x`. Extra unknown fields are ignored.

The body (`rpcRequest` in the [Auth](#auth-x-newton-auth) snippet; sign it
and send it as is):

```json
{
  "jsonrpc": "2.0",
  "id": "<uuid string>",
  "method": "newt_createTask",
  "params": {
    "policy_client": "0xPOLICY_CLIENT",
    "intent": {
      "from": "0xFROM",
      "to": "0xTO",
      "value": "0x0",
      "data": "0xCALLDATA",
      "chain_id": "0xaa36a7",
      "function_signature": "0xHEX_UTF8_ABI"
    },
    "intent_signature": "0x65_BYTE_SIG",
    "timeout": 30
  }
}
```

Optional params the SDK forwards when present: `quorum_number` (hex bytes,
e.g. `"00"`), `quorum_threshold_percentage` (0–100), `wasm_args`,
`proof_cid`, `include_validate_calldata`.

The admitted task freezes the client's ordered policy set. `wasmArgs` is one
slot per policy, in that same order. A pure-Rego policy still takes an empty
slot. Do not merge oracle JSON across policies.

On the wire, `wasm_args` is an **array of hex strings** (the gateway type is
`Vec<String>`). Each entry is the hex-encoded UTF-8 of the string that
policy's `run(wasm_args)` receives, usually a JSON document. This one is
`{"chainId":"11155111"}`:

```json
"wasm_args": ["0x7b22636861696e4964223a223131313535313131227d"]
```

`wasm_args` is caller-controlled and lands in public task data. Use it to
select or anchor what the oracle fetches, never for secrets or authorization.

Do not echo the `X-Newton-Auth` header, or the signed JSON if it contains
secrets in `wasm_args`.

## 4. Read the result

On JSON-RPC `error`, stop and report the message. On `result.error` / failed
`status`, same.

Success (`status: "success"`) includes:

| Field | Use |
|---|---|
| `task_id` | Correlate logs; later replay tests |
| `task` | First argument to `_validateAttestationDirect` |
| `task_response` | Second argument (intent, `policy_id`, `allowed`, …) |
| `signature_data` | Third argument (`blsSignature` in the SDK return) |

On chain, allow is `taskResponse.allowed == true`, which is true only when
every policy in the set allowed. A deny is still a completed evaluation; do
not retry as if the POST failed. If the JSON still names
`evaluation_result`, map a non-zero result to `allowed` before you describe
the verdict, and submit the gateway's `task` / `task_response` bytes
unchanged.

`allowed: true` is not on-chain execution. The user still submits
`task`, `taskResponse`, and `signatureData` to the PolicyClient.

Submitting right after the gateway answers can revert with
`TaskCreatedBlockInFuture()` (selector `0x499118a5`). The gateway stamps
`task.taskCreatedBlock` from its own node, and that node can be a block or two
ahead of the RPC the submission is estimated and sent through. Before
submitting, poll that RPC (`getBlockNumber({ cacheTime: 0 })` in viem) until
it is past `taskCreatedBlock`. That usually takes a few seconds. The
attestation is still valid for the policy's `expireAfter` blocks.

### Oracle output and Rego in the response

`task_response.policy_task_data[i]` (one per policy, in set order) holds what
operators signed for that policy:

| Field | Contents |
|---|---|
| `policyAddress` | The Policy that evaluated |
| `policyData[0].data` | Hex of the JSON the policy's `run()` returned |
| `policyData[0].wasmArgs` | Hex of that policy's `wasm_args` entry |
| `policy` | Hex of the Rego source operators evaluated |

Decode `data` to show users the measured values behind a verdict. A denied
task (`allowed: false`) is still a signed, completed evaluation.

A failed `status` whose error contains `failed to instantiate wasm component`
and an import such as `newton:provider/tlsn@0.2.0` means the policy WASM was
built against an outdated WIT. Fix it in `newton-policy` (policy-loop.md,
Build) and deploy a new Policy.

A failed `status` with `per-task attestation failed: Enclave error: remote:
NSM attestation not yet implemented` comes from a Policy in the set whose
Rego text contains `identity` (`newton-policy`, policy-loop.md, `policy.rego`).
Rename it, deploy a new Policy, and bind the new set. Other policies in the
set are unaffected.

Auth errors:

| Error | Likely cause |
|---|---|
| `401` `AuthenticationFailed` `missing_header` | No `X-Newton-Auth` (SDK before 1.5, CLI before 0.7.7, or an API-key client) |
| `401` `stale_timestamp` / `future_timestamp` | Clock off, or a header reused after 120 s |
| `401` `body_hash_mismatch` | Body changed after signing (re-serialized JSON) |
| `401` `signature_invalid` | Wrong domain `chainId` or field types |
| `403` `AuthorizationFailed` | Signer is neither `getOwner()` nor an approved delegator |

Right after `setPolicyClientOwner`, the gateway can still read the old owner
and answer `AuthorizationFailed: policy client … is owned by <deployer>`.
Wait a few blocks and retry.

To list past verdicts for a client without an indexer, read the TaskManager's
logs: [reading-results.md](reading-results.md).

## Do not

- Call `newton-cli task submit-evaluation-request`
- Call `newton-cli policy-client` for submit or status (it wires; it does
  not evaluate)
- Invent chain IDs, gateway URLs, contract addresses, or a signer
- Ask the user to paste a private key or session file into chat
- Send an `Authorization: Bearer` API key (the gateway ignores it)
