import { newtonWalletClientActions } from "@newton-xyz/sdk";
import { NextResponse } from "next/server";
import { createWalletClient, http, type Address, type Hex } from "viem";
import { privateKeyToAccount } from "viem/accounts";
import { chainFromId, rpcUrl } from "@/lib/chains";
import { normalizeGatewayValue } from "@/lib/normalize";

export const runtime = "nodejs";

type EvaluateBody = {
  policyClient?: Address;
  intent?: {
    from: Address;
    to: Address;
    value: string;
    data: Hex;
    chainId: number | string;
    functionSignature: Hex;
  };
  intentSignature?: Hex;
  // One hex entry per policy, in set order. A single hex is one policy.
  wasmArgs?: Hex | Hex[];
};

export async function POST(request: Request) {
  // Signs every gateway call (X-Newton-Auth). Must be the PolicyClient's
  // getOwner() or an approved delegator (approveDelegator). Server-only.
  const signerKey = process.env.NEWTON_SIGNER_KEY?.trim() as Hex | undefined;
  if (!signerKey) {
    return NextResponse.json(
      { error: "NEWTON_SIGNER_KEY is not set on the server" },
      { status: 500 },
    );
  }

  const body = (await request.json()) as EvaluateBody;
  if (!body.policyClient || !body.intent || !body.intentSignature) {
    return NextResponse.json(
      { error: "policyClient, intent, and intentSignature are required" },
      { status: 400 },
    );
  }

  const chainId = Number(body.intent.chainId);
  const chain = chainFromId(chainId);
  // The SDK signs the gateway request with this account. It is not
  // intent.from: the user's EIP-712 intent signature is in the request body.
  const account = privateKeyToAccount(signerKey);
  const walletClient = createWalletClient({
    account,
    chain,
    transport: http(rpcUrl(chainId)),
  }).extend(newtonWalletClientActions());
  const wasmArgs = Array.isArray(body.wasmArgs)
    ? body.wasmArgs
    : [body.wasmArgs ?? "0x"];

  try {
    const { result } = await walletClient.evaluateIntentDirect({
      policyClient: body.policyClient,
      intent: {
        from: body.intent.from,
        to: body.intent.to,
        value: body.intent.value,
        data: body.intent.data,
        chainId,
        functionSignature: body.intent.functionSignature,
      },
      intentSignature: body.intentSignature,
      wasmArgs,
      // Gateway timeout is seconds. The published SDK page sometimes labels ms.
      timeout: 30,
    });

    const evaluationResult = result.allowed === true;
    const task = normalizeGatewayValue(result.task);
    const taskResponse = normalizeGatewayValue(result.taskResponse);
    const signatureData = normalizeGatewayValue(
      result.blsSignature ?? (result as { signatureData?: unknown }).signatureData,
      "blsSignature",
    );

    return NextResponse.json({
      evaluationResult,
      task,
      taskResponse,
      signatureData,
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : "evaluateIntentDirect failed";
    return NextResponse.json({ error: message }, { status: 502 });
  }
}
