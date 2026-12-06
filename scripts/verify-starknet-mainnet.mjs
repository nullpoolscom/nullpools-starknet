import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { Contract, RpcProvider } from "starknet";
import { abi as layerZeroAbi } from "@layerzerolabs/protocol-starknet-v2";

const NETWORK = {
  chainId: "0x534e5f4d41494e",
  robinhoodChainId: "4663",
  robinhoodEid: 30416,
  starknetEid: 30500,
};

function required(name) {
  const value = process.env[name]?.trim();
  if (!value) throw new Error(`Missing required setting: ${name}`);
  return value;
}

function felt(value, name) {
  if (!/^0x[0-9a-fA-F]+$/.test(value) || BigInt(value) === 0n) {
    throw new Error(`${name} must be a non-zero 0x-prefixed Starknet address`);
  }
  return value.toLowerCase();
}

function sameFelt(left, right) {
  return BigInt(left) === BigInt(right);
}

async function deployedClass(provider, address, name) {
  const classHash = await provider.getClassHashAt(address);
  if (BigInt(classHash) === 0n) throw new Error(`${name} is not deployed at ${address}`);
  return classHash;
}

async function main() {
  const networkName = required("NULLPOOLS_STARKNET_NETWORK").toLowerCase();
  if (networkName !== "mainnet") {
    throw new Error("This verifier only permits Starknet mainnet");
  }
  if (required("NULLPOOLS_ROBINHOOD_CHAIN_ID") !== NETWORK.robinhoodChainId) {
    throw new Error("Robinhood chain ID must be 4663");
  }

  const provider = new RpcProvider({ nodeUrl: required("STARKNET_RPC_URL") });
  const actualChainId = await provider.getChainId();
  if (!sameFelt(actualChainId, NETWORK.chainId)) {
    throw new Error(
      `Starknet RPC chain ID mismatch: expected ${NETWORK.chainId}, received ${actualChainId}`,
    );
  }

  const oappAddress = felt(required("NULLPOOLS_STARKNET_OAPP"), "NULLPOOLS_STARKNET_OAPP");
  const endpointAddress = felt(
    required("NULLPOOLS_STARKNET_ENDPOINT"),
    "NULLPOOLS_STARKNET_ENDPOINT",
  );
  const factoryAddress = felt(
    required("NULLPOOLS_STARKNET_NULLTOKEN_FACTORY"),
    "NULLPOOLS_STARKNET_NULLTOKEN_FACTORY",
  );
  const serviceAccountAddress = felt(
    required("NULLPOOLS_STARKNET_SERVICE_ACCOUNT"),
    "NULLPOOLS_STARKNET_SERVICE_ACCOUNT",
  );
  const operatorAddress = felt(
    required("NULLPOOLS_STARKNET_OPERATOR_ACCOUNT"),
    "NULLPOOLS_STARKNET_OPERATOR_ACCOUNT",
  );
  if (sameFelt(serviceAccountAddress, operatorAddress)) {
    throw new Error("The restricted service account must be separate from the Starknet OApp owner/operator.");
  }
  const privacyPoolAddress = felt(
    required("NULLPOOLS_STARKNET_PRIVACY_POOL_ADDRESS"),
    "NULLPOOLS_STARKNET_PRIVACY_POOL_ADDRESS",
  );
  const assetRegistrarAddress = serviceAccountAddress;
  const creditAgentAddress = serviceAccountAddress;
  const robinhoodVault = required("NULLPOOLS_VAULT");
  if (!/^0x[0-9a-fA-F]{40}$/.test(robinhoodVault)) {
    throw new Error("NULLPOOLS_VAULT must be a 20-byte EVM address");
  }

  await Promise.all([
    deployedClass(provider, oappAddress, "Starknet OApp"),
    deployedClass(provider, endpointAddress, "LayerZero Endpoint"),
    deployedClass(provider, factoryAddress, "NullToken factory"),
    deployedClass(provider, privacyPoolAddress, "STRK20 privacy pool"),
    deployedClass(provider, creditAgentAddress, "STRK20 private-credit agent"),
  ]);

  const endpoint = new Contract({
    abi: layerZeroAbi.endpointV2,
    address: endpointAddress,
    providerOrAccount: provider,
  });
  const oappArtifactPath = path.resolve(
    path.dirname(fileURLToPath(import.meta.url)),
    "../target/dev/nullpools_crosschain_NullpoolsOApp.contract_class.json",
  );
  const oappArtifact = JSON.parse(await fs.readFile(oappArtifactPath, "utf8"));
  const oapp = new Contract({
    abi: oappArtifact.abi,
    address: oappAddress,
    providerOrAccount: provider,
  });

  const endpointEid = await endpoint.call("get_eid");
  if (!sameFelt(endpointEid, NETWORK.starknetEid)) {
    throw new Error(`LayerZero Starknet EID mismatch: expected ${NETWORK.starknetEid}`);
  }
  const configuredEndpoint = await oapp.call("get_endpoint");
  if (!sameFelt(configuredEndpoint, endpointAddress)) {
    throw new Error("Starknet OApp is connected to a different LayerZero endpoint");
  }
  const configuredFactory = await oapp.call("null_token_factory");
  if (!sameFelt(configuredFactory, factoryAddress)) {
    throw new Error("Starknet OApp is connected to a different NullToken factory");
  }
  const factoryArtifactPath = path.resolve(
    path.dirname(fileURLToPath(import.meta.url)),
    "../target/dev/nullpools_crosschain_NullTokenFactory.contract_class.json",
  );
  const factoryArtifact = JSON.parse(await fs.readFile(factoryArtifactPath, "utf8"));
  const factory = new Contract({
    abi: factoryArtifact.abi,
    address: factoryAddress,
    providerOrAccount: provider,
  });
  const configuredRegistrar = await factory.call("registrar");
  if (!sameFelt(configuredRegistrar, oappAddress)) {
    throw new Error("NullToken factory registrar is not the Starknet OApp");
  }
  const configuredAssetRegistrar = await oapp.call("asset_registrar");
  if (!sameFelt(configuredAssetRegistrar, assetRegistrarAddress)) {
    throw new Error("OApp asset registrar does not match the configured admin");
  }

  const expectedPeer = BigInt(robinhoodVault);
  const configuredPeer = await oapp.call("get_peer", { eid: NETWORK.robinhoodEid });
  if (BigInt(configuredPeer.value) !== expectedPeer) {
    throw new Error("Starknet OApp peer does not match the supplied Robinhood vault");
  }
  const configuredPrivacyPool = await oapp.call("strk20_privacy_pool");
  if (!sameFelt(configuredPrivacyPool, privacyPoolAddress)) {
    throw new Error("OApp STRK20 privacy pool does not match the configured pool");
  }
  const configuredCreditAgent = await oapp.call("private_credit_agent");
  if (!sameFelt(configuredCreditAgent, creditAgentAddress)) {
    throw new Error("OApp private-credit agent does not match the configured agent");
  }

  console.info(
    JSON.stringify(
      {
        mode: "read-only-verification",
        network: networkName,
        chainId: actualChainId,
        endpointEid: NETWORK.starknetEid,
        robinhoodEid: NETWORK.robinhoodEid,
        oapp: oappAddress,
        endpoint: endpointAddress,
        nullTokenFactory: factoryAddress,
        assetRegistrar: assetRegistrarAddress,
        strk20PrivacyPool: privacyPoolAddress,
        privateCreditAgent: creditAgentAddress,
        robinhoodVault,
        verified: true,
        transactionsSubmitted: false,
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
