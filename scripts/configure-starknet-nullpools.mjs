import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Account, Contract, RpcProvider } from "starknet";

const MAINNET_CHAIN_ID = "0x534e5f4d41494e";

function required(name) {
  const value = process.env[name]?.trim();
  if (!value) throw new Error(`Missing required setting: ${name}`);
  return value;
}

function address(value, name) {
  if (!/^0x[0-9a-fA-F]+$/.test(value) || BigInt(value) === 0n) {
    throw new Error(`${name} must be a non-zero Starknet address`);
  }
  return `0x${BigInt(value).toString(16)}`;
}

function same(left, right) {
  return BigInt(left) === BigInt(right);
}

async function loadArtifact(name) {
  const artifactPath = path.resolve(
    path.dirname(fileURLToPath(import.meta.url)),
    `../target/dev/nullpools_crosschain_${name}.contract_class.json`,
  );
  return JSON.parse(await fs.readFile(artifactPath, "utf8"));
}

async function main() {
  if (required("NULLPOOLS_STARKNET_NETWORK").toLowerCase() !== "mainnet") {
    throw new Error("This configurator only permits Starknet mainnet");
  }
  if (required("NULLPOOLS_ROBINHOOD_CHAIN_ID") !== "4663") {
    throw new Error("Robinhood chain ID must be 4663");
  }

  const provider = new RpcProvider({ nodeUrl: required("STARKNET_RPC_URL") });
  const chainId = await provider.getChainId();
  if (!same(chainId, MAINNET_CHAIN_ID)) {
    throw new Error(`Starknet RPC chain ID mismatch: received ${chainId}`);
  }

  const operatorAddress = address(
    required("NULLPOOLS_STARKNET_OPERATOR_ACCOUNT"),
    "NULLPOOLS_STARKNET_OPERATOR_ACCOUNT",
  );
  const oappAddress = address(required("NULLPOOLS_STARKNET_OAPP"), "NULLPOOLS_STARKNET_OAPP");
  const factoryAddress = address(
    required("NULLPOOLS_STARKNET_NULLTOKEN_FACTORY"),
    "NULLPOOLS_STARKNET_NULLTOKEN_FACTORY",
  );
  const serviceAccount = address(
    required("NULLPOOLS_STARKNET_SERVICE_ACCOUNT"),
    "NULLPOOLS_STARKNET_SERVICE_ACCOUNT",
  );
  if (same(serviceAccount, operatorAddress)) {
    throw new Error(
      "Use a separate, restricted service account; the Starknet operator is the OApp owner and must not be exposed to the API worker.",
    );
  }
  const assetRegistrar = serviceAccount;
  const creditAgent = serviceAccount;
  const privacyPool = address(
    required("NULLPOOLS_STARKNET_PRIVACY_POOL_ADDRESS"),
    "NULLPOOLS_STARKNET_PRIVACY_POOL_ADDRESS",
  );
  await Promise.all([
    provider.getClassAt(oappAddress),
    provider.getClassAt(factoryAddress),
    provider.getClassAt(creditAgent),
    provider.getClassAt(privacyPool),
  ]);

  const oappArtifact = await loadArtifact("NullpoolsOApp");
  const factoryArtifact = await loadArtifact("NullTokenFactory");
  const oapp = new Contract({
    abi: oappArtifact.abi,
    address: oappAddress,
    providerOrAccount: provider,
  });
  const factory = new Contract({
    abi: factoryArtifact.abi,
    address: factoryAddress,
    providerOrAccount: provider,
  });

  const currentFactory = await oapp.call("null_token_factory");
  if (BigInt(currentFactory) !== 0n && !same(currentFactory, factoryAddress)) {
    throw new Error("OApp is already bound to a different NullToken factory");
  }

  const desiredOappSettings = [
    ["asset_registrar", "set_asset_registrar", "registrar", assetRegistrar],
    ["private_credit_agent", "set_private_credit_agent", "agent", creditAgent],
    ["strk20_privacy_pool", "set_strk20_privacy_pool", "privacy_pool", privacyPool],
  ];
  const calls = [];
  if (BigInt(currentFactory) === 0n) {
    calls.push(oapp.populate("set_null_token_factory", { factory: factoryAddress }));
  }
  const currentRegistrar = await factory.call("registrar");
  if (!same(currentRegistrar, oappAddress)) {
    calls.push(factory.populate("set_registrar", { registrar: oappAddress }));
  }
  for (const [getter, setter, argument, desired] of desiredOappSettings) {
    const current = await oapp.call(getter);
    if (!same(current, desired)) {
      calls.push(oapp.populate(setter, { [argument]: desired }));
    }
  }

  const apply = process.env.NULLPOOLS_STARKNET_CONFIG_APPLY === "1";
  if (apply && process.env.NULLPOOLS_MAINNET_LIFECYCLE_VERIFIED !== "1") {
    throw new Error(
      "Refusing to apply live Nullpools settings until the full mainnet settlement lifecycle is verified",
    );
  }
  if (!apply) {
    console.info(
      JSON.stringify(
        {
          mode: "dry-run",
          network: "mainnet",
          chainId,
          operator: operatorAddress,
          oapp: oappAddress,
          nullTokenFactory: factoryAddress,
          assetRegistrar,
          privateCreditAgent: creditAgent,
          strk20PrivacyPool: privacyPool,
          callsToApply: calls.length,
          transactionsSubmitted: false,
          message: "Set NULLPOOLS_STARKNET_CONFIG_APPLY=1 to submit these settings.",
        },
        null,
        2,
      ),
    );
    return;
  }

  if (calls.length === 0) {
    console.info(JSON.stringify({ mode: "already-configured", transactionsSubmitted: false }));
    return;
  }

  const account = new Account({
    provider,
    address: operatorAddress,
    signer: required("NULLPOOLS_STARKNET_OPERATOR_PRIVATE_KEY"),
  });
  const result = await account.execute(calls);
  await provider.waitForTransaction(result.transaction_hash);

  for (const [getter, , , desired] of desiredOappSettings) {
    const current = await oapp.call(getter);
    if (!same(current, desired)) throw new Error(`Read-back mismatch for ${getter}`);
  }
  const configuredFactory = await oapp.call("null_token_factory");
  const configuredRegistrar = await factory.call("registrar");
  if (!same(configuredFactory, factoryAddress) || !same(configuredRegistrar, oappAddress)) {
    throw new Error("Factory/OApp read-back verification failed");
  }

  console.info(
    JSON.stringify(
      {
        mode: "applied",
        network: "mainnet",
        transactionHash: result.transaction_hash,
        oapp: oappAddress,
        nullTokenFactory: factoryAddress,
        calls: calls.length,
      },
      null,
      2,
    ),
  );
}

main().catch((error) => {
  console.error(error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
});
