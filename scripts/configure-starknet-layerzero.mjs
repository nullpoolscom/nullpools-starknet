import { Account, Contract, RpcProvider } from "starknet";
import { abi } from "@layerzerolabs/protocol-starknet-v2";

const MAINNET = {
  chainId: "0x534e5f4d41494e",
  robinhoodChainId: "4663",
  robinhoodEid: 30416,
  starknetEid: 30500,
};

const CONFIG_TYPE_EXECUTOR = 1;
const CONFIG_TYPE_ULN = 2;

function required(name) {
  const value = process.env[name]?.trim();
  if (!value) throw new Error(`Missing required setting: ${name}`);
  return value;
}

function normalizeFelt(value) {
  return BigInt(value).toString(16).replace(/^/, "0x").toLowerCase();
}

function sameFelt(left, right) {
  return BigInt(left) === BigInt(right);
}

function validateAddress(value, name) {
  if (!/^0x[0-9a-fA-F]+$/.test(value) || BigInt(value) === 0n) {
    throw new Error(`${name} must be a non-zero 0x-prefixed address`);
  }
  return normalizeFelt(value);
}

function ulnConfig(confirmations, dvnAddress) {
  // Serde field order from LayerZero's pinned Starknet UlnConfig:
  // confirmations, has_confirmations, required_dvns, has_required_dvns,
  // optional_dvns, optional_dvn_threshold, has_optional_dvns.
  return [
    confirmations,
    1,
    1,
    dvnAddress,
    1,
    0,
    0,
    1,
  ];
}

function executorConfig(maxMessageSize, executorAddress) {
  // Serde field order from LayerZero's pinned Starknet ExecutorConfig.
  return [maxMessageSize, executorAddress];
}

async function main() {
  const networkName = required("NULLPOOLS_STARKNET_NETWORK").toLowerCase();
  if (networkName !== "mainnet") {
    throw new Error("This configuration runner only permits Starknet mainnet");
  }
  const network = MAINNET;

  const robinhoodChainId = required("NULLPOOLS_ROBINHOOD_CHAIN_ID");
  if (robinhoodChainId !== network.robinhoodChainId) {
    throw new Error(
      `Robinhood chain ${robinhoodChainId} does not match ${networkName} LayerZero EIDs`,
    );
  }

  const rpcUrl = required("STARKNET_RPC_URL");
  const operatorAddress = validateAddress(
    required("NULLPOOLS_STARKNET_OPERATOR_ACCOUNT"),
    "NULLPOOLS_STARKNET_OPERATOR_ACCOUNT",
  );
  const endpointAddress = validateAddress(
    required("NULLPOOLS_STARKNET_ENDPOINT"),
    "NULLPOOLS_STARKNET_ENDPOINT",
  );
  const oappAddress = validateAddress(
    required("NULLPOOLS_STARKNET_OAPP"),
    "NULLPOOLS_STARKNET_OAPP",
  );
  const dvnAddress = validateAddress(
    required("NULLPOOLS_STARKNET_DVN"),
    "NULLPOOLS_STARKNET_DVN",
  );
  const executorAddress = validateAddress(
    required("NULLPOOLS_STARKNET_EXECUTOR"),
    "NULLPOOLS_STARKNET_EXECUTOR",
  );
  const robinhoodVault = required("NULLPOOLS_VAULT");
  if (!/^0x[0-9a-fA-F]{40}$/.test(robinhoodVault)) {
    throw new Error("NULLPOOLS_VAULT must be a 20-byte EVM address");
  }

  const confirmations = Number(required("NULLPOOLS_STARKNET_CONFIRMATIONS"));
  const robinhoodConfirmations = Number(required("NULLPOOLS_RH_CONFIRMATIONS"));
  const maxMessageSize = Number(required("NULLPOOLS_LZ_MAX_MESSAGE_SIZE"));
  if (
    !Number.isSafeInteger(confirmations) ||
    confirmations <= 0 ||
    !Number.isSafeInteger(robinhoodConfirmations) ||
    robinhoodConfirmations <= 0 ||
    !Number.isSafeInteger(maxMessageSize) ||
    maxMessageSize <= 0 ||
    maxMessageSize > 0xffff_ffff
  ) {
    throw new Error("Confirmations and max message size must be positive safe integers");
  }

  const provider = new RpcProvider({ nodeUrl: rpcUrl });
  const actualChainId = await provider.getChainId();
  if (!sameFelt(actualChainId, network.chainId)) {
    throw new Error(
      `Starknet RPC chain ID mismatch: expected ${network.chainId}, received ${actualChainId}`,
    );
  }

  const endpoint = new Contract({
    abi: abi.endpointV2,
    address: endpointAddress,
    providerOrAccount: provider,
  });
  const oapp = new Contract({
    abi: abi.oApp,
    address: oappAddress,
    providerOrAccount: provider,
  });

  await Promise.all([
    endpoint.isDeployed(),
    oapp.isDeployed(),
    provider.getClassAt(dvnAddress),
    provider.getClassAt(executorAddress),
  ]);

  const localEid = await endpoint.call("get_eid");
  if (!sameFelt(localEid, network.starknetEid)) {
    throw new Error(
      `LayerZero Starknet endpoint EID mismatch: expected ${network.starknetEid}, received ${localEid}`,
    );
  }

  const oappEndpoint = await oapp.call("get_endpoint");
  if (!sameFelt(oappEndpoint, endpointAddress)) {
    throw new Error("Configured Starknet OApp does not use the supplied Endpoint address");
  }

  const remoteEid = network.robinhoodEid;
  const sendLibraryResponse = await endpoint.call("get_send_library", {
    oapp: oappAddress,
    dst_eid: remoteEid,
  });
  const receiveLibraryResponse = await endpoint.call("get_receive_library", {
    oapp: oappAddress,
    src_eid: remoteEid,
  });
  const sendLibrary = validateAddress(
    String(sendLibraryResponse.lib),
    "resolved Starknet send library",
  );
  const receiveLibrary = validateAddress(
    String(receiveLibraryResponse.lib),
    "resolved Starknet receive library",
  );
  await Promise.all([
    provider.getClassAt(sendLibrary),
    provider.getClassAt(receiveLibrary),
  ]);

  const apply = process.env.NULLPOOLS_LZ_APPLY === "1";
  if (apply && process.env.NULLPOOLS_MAINNET_LIFECYCLE_VERIFIED !== "1") {
    throw new Error(
      "Refusing to apply live LayerZero settings until the full mainnet settlement lifecycle is verified",
    );
  }
  const openPeer = process.env.NULLPOOLS_LZ_OPEN_PEER === "1";
  const remotePeer = `0x${robinhoodVault.slice(2).padStart(64, "0")}`;
  const currentPeerResponse = await oapp.call("get_peer", { eid: remoteEid });
  const currentPeer = BigInt(currentPeerResponse.value);
  if (
    (!openPeer && currentPeer !== 0n) ||
    (currentPeer !== 0n && currentPeer !== BigInt(remotePeer))
  ) {
    throw new Error(
      "Starknet OApp already has a different/open peer; stop traffic and resolve it before reconfiguration",
    );
  }

  const calls = [
    oapp.populate("set_delegate", { delegate: operatorAddress }),
    endpoint.populate("set_send_configs", {
      oapp: oappAddress,
      lib: sendLibrary,
      params: [
        {
          eid: remoteEid,
          config_type: CONFIG_TYPE_EXECUTOR,
          config: executorConfig(maxMessageSize, executorAddress),
        },
        {
          eid: remoteEid,
          config_type: CONFIG_TYPE_ULN,
          config: ulnConfig(
            confirmations,
            dvnAddress,
          ),
        },
      ],
    }),
    endpoint.populate("set_receive_configs", {
      oapp: oappAddress,
      lib: receiveLibrary,
      params: [
        {
          eid: remoteEid,
          config_type: CONFIG_TYPE_ULN,
          config: ulnConfig(
              robinhoodConfirmations,
              dvnAddress,
            ),
        },
      ],
    }),
    // Open this OApp path only after its local send/receive settings are included.
    oapp.populate("set_peer", {
      eid: remoteEid,
      peer: { value: BigInt(remotePeer) },
    }),
  ];

  if (!openPeer) calls.pop();

  if (!apply) {
    console.info(
      JSON.stringify(
        {
          mode: "dry-run",
          network: networkName,
          chainId: actualChainId,
          localEid: network.starknetEid,
          remoteEid,
          oapp: oappAddress,
          endpoint: endpointAddress,
          sendLibrary,
          receiveLibrary,
          requiredDvn: dvnAddress,
          executor: executorAddress,
          peer: remotePeer,
          opensPeer: openPeer,
          callCount: calls.length,
          message: "No Starknet transaction submitted. Set NULLPOOLS_LZ_APPLY=1 to apply.",
        },
        null,
        2,
      ),
    );
    return;
  }

  const signer = required("NULLPOOLS_STARKNET_OPERATOR_PRIVATE_KEY");
  const account = new Account({
    provider,
    address: operatorAddress,
    signer,
  });
  const result = await account.execute(calls);
  await provider.waitForTransaction(result.transaction_hash);

  if (openPeer) {
    const configuredPeer = await oapp.call("get_peer", { eid: remoteEid });
    if (!sameFelt(configuredPeer.value, BigInt(remotePeer))) {
      throw new Error(`Starknet peer read-back did not match the requested value`);
    }
  }

  console.info(
    JSON.stringify(
      {
        mode: "applied",
        network: networkName,
        transactionHash: result.transaction_hash,
        oapp: oappAddress,
        peer: openPeer ? remotePeer : null,
        sendLibrary,
        receiveLibrary,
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
