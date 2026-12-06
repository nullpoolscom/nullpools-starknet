import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { execFileSync } from "node:child_process";
import { Account, Contract, RpcProvider } from "starknet";
import { abi as layerZeroAbi } from "@layerzerolabs/protocol-starknet-v2";

const MAINNET_CHAIN_ID = "0x534e5f4d41494e";
const ROBINHOOD_EID = 30416;
const STARKNET_EID = 30500;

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

function firstAddress(value, name) {
  const selected = Array.isArray(value) ? value[0] : value;
  if (typeof selected !== "string" || BigInt(selected) === 0n) {
    throw new Error(`${name} deployment did not return a valid address`);
  }
  return `0x${BigInt(selected).toString(16)}`;
}

async function loadArtifacts(name) {
  const directory = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../target/dev");
  const prefix = path.join(directory, `nullpools_crosschain_${name}`);
  const [contract, casm] = await Promise.all([
    fs.readFile(`${prefix}.contract_class.json`, "utf8"),
    fs.readFile(`${prefix}.compiled_contract_class.json`, "utf8"),
  ]);
  return { contract: JSON.parse(contract), casm: JSON.parse(casm) };
}

async function main() {
  if (required("NULLPOOLS_STARKNET_NETWORK").toLowerCase() !== "mainnet") {
    throw new Error("This deployer only permits Starknet mainnet");
  }
  if (required("NULLPOOLS_ROBINHOOD_CHAIN_ID") !== "4663") {
    throw new Error("Robinhood chain ID must be 4663");
  }

  const cairoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
  // Never deploy cached Sierra/CASM artifacts: rebuild from the current Cairo
  // sources before either preflight or a mainnet write can proceed.
  execFileSync("scarb", ["build"], { cwd: cairoRoot, stdio: "inherit" });

  const provider = new RpcProvider({ nodeUrl: required("STARKNET_RPC_URL") });
  const actualChainId = await provider.getChainId();
  if (!same(actualChainId, MAINNET_CHAIN_ID)) {
    throw new Error(`Starknet RPC chain ID mismatch: received ${actualChainId}`);
  }

  const operatorAddress = address(
    required("NULLPOOLS_STARKNET_OPERATOR_ACCOUNT"),
    "NULLPOOLS_STARKNET_OPERATOR_ACCOUNT",
  );
  const endpointAddress = address(
    required("NULLPOOLS_STARKNET_ENDPOINT"),
    "NULLPOOLS_STARKNET_ENDPOINT",
  );
  const nativeTokenAddress = address(
    required("NULLPOOLS_STARKNET_NATIVE_TOKEN"),
    "NULLPOOLS_STARKNET_NATIVE_TOKEN",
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
  const endpoint = new Contract({
    abi: layerZeroAbi.endpointV2,
    address: endpointAddress,
    providerOrAccount: provider,
  });
  if (!await endpoint.isDeployed()) throw new Error("LayerZero Starknet endpoint is not deployed");
  const endpointEid = await endpoint.call("get_eid");
  if (!same(endpointEid, STARKNET_EID)) {
    throw new Error(`LayerZero endpoint EID mismatch: expected ${STARKNET_EID}`);
  }
  await Promise.all([
    provider.getClassAt(creditAgent),
    provider.getClassAt(privacyPool),
    provider.getClassAt(nativeTokenAddress),
  ]);

  const [tokenArtifacts, factoryArtifacts, oappArtifacts] = await Promise.all([
    loadArtifacts("NullToken"),
    loadArtifacts("NullTokenFactory"),
    loadArtifacts("NullpoolsOApp"),
  ]);

  const apply = process.env.NULLPOOLS_ENABLE_STARKNET_DEPLOYMENT === "1";
  if (apply && process.env.NULLPOOLS_MAINNET_LIFECYCLE_VERIFIED !== "1") {
    throw new Error(
      "Refusing to deploy mainnet contracts until the full settlement lifecycle is verified",
    );
  }
  if (!apply) {
    console.info(
      JSON.stringify(
        {
          mode: "preflight-only",
          network: "mainnet",
          chainId: actualChainId,
          endpointEid,
          operator: operatorAddress,
          endpoint: endpointAddress,
          nativeToken: nativeTokenAddress,
          strk20PrivacyPool: privacyPool,
          creditAgent,
          artifacts: ["NullToken", "NullTokenFactory", "NullpoolsOApp"],
          transactionsSubmitted: false,
          message:
            "Set NULLPOOLS_ENABLE_STARKNET_DEPLOYMENT=1 and NULLPOOLS_MAINNET_LIFECYCLE_VERIFIED=1 only after end-to-end verification.",
        },
        null,
        2,
      ),
    );
    return;
  }

  const account = new Account({
    provider,
    address: operatorAddress,
    signer: required("NULLPOOLS_STARKNET_OPERATOR_PRIVATE_KEY"),
  });

  const tokenDeclaration = await account.declareIfNot({
    contract: tokenArtifacts.contract,
    casm: tokenArtifacts.casm,
  });
  if (tokenDeclaration.transaction_hash) {
    await provider.waitForTransaction(tokenDeclaration.transaction_hash);
  }

  const deployedOapp = await account.declareAndDeploy({
    contract: oappArtifacts.contract,
    casm: oappArtifacts.casm,
    constructorCalldata: [endpointAddress, operatorAddress, nativeTokenAddress],
  });
  const oappAddress = firstAddress(deployedOapp.deploy.contract_address, "OApp");

  const deployedFactory = await account.declareAndDeploy({
    contract: factoryArtifacts.contract,
    casm: factoryArtifacts.casm,
    constructorCalldata: [operatorAddress, operatorAddress, tokenDeclaration.class_hash],
  });
  const factoryAddress = firstAddress(deployedFactory.deploy.contract_address, "NullToken factory");

  const oapp = new Contract({
    abi: oappArtifacts.contract.abi,
    address: oappAddress,
    providerOrAccount: account,
  });
  const factory = new Contract({
    abi: factoryArtifacts.contract.abi,
    address: factoryAddress,
    providerOrAccount: account,
  });
  const configuration = [
    factory.populate("set_registrar", { registrar: oappAddress }),
    oapp.populate("set_null_token_factory", { factory: factoryAddress }),
    oapp.populate("set_asset_registrar", { registrar: assetRegistrar }),
    oapp.populate("set_private_credit_agent", { agent: creditAgent }),
    oapp.populate("set_strk20_privacy_pool", { privacy_pool: privacyPool }),
  ];
  const configured = await account.execute(configuration);
  await provider.waitForTransaction(configured.transaction_hash);

  const [configuredFactory, configuredRegistrar, configuredAgent, configuredPrivacyPool] =
    await Promise.all([
      oapp.call("null_token_factory"),
      factory.call("registrar"),
      oapp.call("private_credit_agent"),
      oapp.call("strk20_privacy_pool"),
    ]);
  if (
    !same(configuredFactory, factoryAddress)
      || !same(configuredRegistrar, oappAddress)
      || !same(configuredAgent, creditAgent)
      || !same(configuredPrivacyPool, privacyPool)
  ) {
    throw new Error("Post-deployment configuration read-back failed");
  }

  const projectRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
  const manifestPath = path.join(projectRoot, "deployments", "starknet-mainnet.json");
  await fs.mkdir(path.dirname(manifestPath), { recursive: true });
  await fs.writeFile(
    manifestPath,
    `${JSON.stringify({
      deploymentManifestVersion: 1,
      deploymentStatus: "configuration_verified",
      network: "starknet-mainnet",
      chainId: actualChainId,
      endpointEid: STARKNET_EID,
      robinhoodEid: ROBINHOOD_EID,
      endpoint: endpointAddress,
      operator: operatorAddress,
      serviceAccount,
      oapp: oappAddress,
      nullTokenFactory: factoryAddress,
      privacyPool,
      nullTokenClassHash: tokenDeclaration.class_hash,
      transactions: {
        nullTokenDeclaration: tokenDeclaration.transaction_hash || null,
        oappDeployment: deployedOapp.deploy.transaction_hash,
        factoryDeployment: deployedFactory.deploy.transaction_hash,
        configuration: configured.transaction_hash,
      },
      verifiedAt: new Date().toISOString(),
    }, null, 2)}\n`,
    { mode: 0o600 },
  );
  const configSync = execFileSync(
    process.execPath,
    [path.join(projectRoot, "scripts", "sync-mainnet-config.mjs")],
    { cwd: projectRoot, stdio: "inherit" },
  );
  void configSync;

  console.info(
    JSON.stringify(
      {
        mode: "deployed",
        network: "mainnet",
        chainId: actualChainId,
        nullTokenClassHash: tokenDeclaration.class_hash,
        nullTokenDeclarationTransaction: tokenDeclaration.transaction_hash || null,
        oappAddress,
        oappDeploymentTransaction: deployedOapp.deploy.transaction_hash,
        factoryAddress,
        strk20PrivacyPool: privacyPool,
        factoryDeploymentTransaction: deployedFactory.deploy.transaction_hash,
        configurationTransaction: configured.transaction_hash,
        transactionsSubmitted: true,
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
