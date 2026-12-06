use core::serde::Serde;
use layerzero::common::structs::messaging::MessagingFee;
use layerzero::common::structs::packet::Origin;
use layerzero::endpoint::interfaces::layerzero_receiver::{
    ILayerZeroReceiverDispatcher, ILayerZeroReceiverDispatcherTrait,
};
use layerzero::oapps::oapp::interface::{IOAppDispatcher, IOAppDispatcherTrait};
use lz_utils::byte_array_ext::byte_array_ext::ByteArrayTraitExt;
use lz_utils::bytes::Bytes32;
use openzeppelin::token::erc20::interface::{IERC20Dispatcher, IERC20DispatcherTrait};
use nullpools_crosschain::nullpools_oapp::NullpoolsOApp::{
    INullpoolsOAppDispatcher, INullpoolsOAppDispatcherTrait,
};
use snforge_std::{
    ContractClassTrait, DeclareResultTrait, declare, mock_call, start_cheat_caller_address,
    stop_cheat_caller_address,
};
use starknet::{ClassHash, ContractAddress, SyscallResultTrait};

const OWNER: ContractAddress = 'nullpools_admin'.try_into().unwrap();
const REGISTRAR: ContractAddress = 'nullpools_registrar'.try_into().unwrap();
const OUTSIDER: ContractAddress = 'untrusted_caller'.try_into().unwrap();
const ENDPOINT: ContractAddress = 'layerzero_endpoint'.try_into().unwrap();
const NATIVE_TOKEN: ContractAddress = 'native_token'.try_into().unwrap();
const USER: ContractAddress = 'private_note_owner'.try_into().unwrap();
const EXECUTOR: ContractAddress = 'message_executor'.try_into().unwrap();
const CREDIT_AGENT: ContractAddress = 'strk20_credit_agent'.try_into().unwrap();
const STRK20_PRIVACY_POOL: ContractAddress = 'strk20_privacy_pool'.try_into().unwrap();
const REMOTE_PEER: Bytes32 = Bytes32 { value: 0xabcdef };
const ASSET_ID: Bytes32 = Bytes32 { value: 0xabc1 };
const SOURCE_TOKEN: Bytes32 = Bytes32 { value: 0xabc2 };
const DEPOSIT_ID: Bytes32 = Bytes32 { value: 0xabc3 };
const SWAP_OPERATION_ID: Bytes32 = Bytes32 { value: 0xabc7 };
const OUTPUT_ASSET_ID: Bytes32 = Bytes32 { value: 0xabd1 };
const OUTPUT_SOURCE_TOKEN: Bytes32 = Bytes32 { value: 0xabd2 };

#[starknet::interface]
trait ITestEndpoint<TContractState> {
    fn deliver(
        ref self: TContractState,
        receiver: ContractAddress,
        origin: Origin,
        guid: Bytes32,
        message: ByteArray,
        executor: ContractAddress,
        extra_data: ByteArray,
        value: u256,
    );
}

#[starknet::contract]
mod TestEndpoint {
    use layerzero::common::structs::messaging::{MessageReceipt, MessagingParams};
    use layerzero::common::structs::packet::Origin;
    use lz_utils::bytes::Bytes32;
    use layerzero::endpoint::interfaces::layerzero_receiver::{
        ILayerZeroReceiverDispatcher, ILayerZeroReceiverDispatcherTrait,
    };
    use starknet::ContractAddress;

    #[storage]
    struct Storage {}

    #[external(v0)]
    fn set_delegate(ref self: ContractState, _delegate: ContractAddress) {}

    #[external(v0)]
    fn send(
        ref self: ContractState,
        _params: MessagingParams,
        _refund_address: ContractAddress,
    ) -> MessageReceipt {
        MessageReceipt {
            guid: Bytes32 { value: 1 },
            nonce: 1,
            payees: array![],
        }
    }

    #[external(v0)]
    fn deliver(
        ref self: ContractState,
        receiver: ContractAddress,
        origin: Origin,
        guid: Bytes32,
        message: ByteArray,
        executor: ContractAddress,
        extra_data: ByteArray,
        value: u256,
    ) {
        let receiver_dispatcher =
            ILayerZeroReceiverDispatcher { contract_address: receiver };
        receiver_dispatcher.lz_receive(origin, guid, message, executor, extra_data, value);
    }
}

#[starknet::contract]
mod TestNativeToken {
    use starknet::ContractAddress;

    #[storage]
    struct Storage {}

    #[external(v0)]
    fn balance_of(self: @ContractState, _account: ContractAddress) -> u256 {
        0
    }

    #[external(v0)]
    fn allowance(
        self: @ContractState,
        _owner: ContractAddress,
        _spender: ContractAddress,
    ) -> u256 {
        0
    }

    #[external(v0)]
    fn transfer_from(
        ref self: ContractState,
        _sender: ContractAddress,
        _recipient: ContractAddress,
        _amount: u256,
    ) -> bool {
        true
    }

    #[external(v0)]
    fn approve(
        ref self: ContractState,
        _spender: ContractAddress,
        _amount: u256,
    ) -> bool {
        true
    }
}

fn deploy_oapp(endpoint: ContractAddress) -> (
    ContractAddress, INullpoolsOAppDispatcher, ClassHash,
) {
    deploy_oapp_with_native_token(endpoint, NATIVE_TOKEN)
}

fn deploy_oapp_with_native_token(
    endpoint: ContractAddress, native_token: ContractAddress,
) -> (ContractAddress, INullpoolsOAppDispatcher, ClassHash) {
    let oapp_class = declare("NullpoolsOApp").unwrap_syscall().contract_class();
    let class_hash = *oapp_class.class_hash;
    let mut calldata = array![];
    Serde::<ContractAddress>::serialize(@endpoint, ref calldata);
    Serde::<ContractAddress>::serialize(@OWNER, ref calldata);
    Serde::<ContractAddress>::serialize(@native_token, ref calldata);
    let (address, _) = oapp_class.deploy(@calldata).unwrap_syscall();
    (address, INullpoolsOAppDispatcher { contract_address: address }, class_hash)
}

fn deploy_test_endpoint() -> ContractAddress {
    let class = declare("TestEndpoint").unwrap_syscall().contract_class();
    let calldata = array![];
    let (address, _) = class.deploy(@calldata).unwrap_syscall();
    address
}

fn deploy_test_native_token() -> ContractAddress {
    let class = declare("TestNativeToken").unwrap_syscall().contract_class();
    let calldata = array![];
    let (address, _) = class.deploy(@calldata).unwrap_syscall();
    address
}

fn deploy_factory(registrar: ContractAddress) -> ContractAddress {
    let token_declaration = declare("NullToken").unwrap_syscall();
    let token_class_hash: ClassHash = *token_declaration.contract_class().class_hash;
    let factory_class = declare("NullTokenFactory").unwrap_syscall().contract_class();
    let mut calldata = array![];
    Serde::<ContractAddress>::serialize(@OWNER, ref calldata);
    Serde::<ContractAddress>::serialize(@registrar, ref calldata);
    Serde::<ClassHash>::serialize(@token_class_hash, ref calldata);
    let (address, _) = factory_class.deploy(@calldata).unwrap_syscall();
    address
}

fn valid_cross_chain_message(
    kind: u8,
    operation_id: u256,
    representation: Bytes32,
    amount: u128,
) -> ByteArray {
    let mut message: ByteArray = "";
    message.append_u256(1);
    message.append_u256(kind.into());
    message.append_u256(operation_id);
    message.append_u256(4663);
    message.append_u256(30416);
    message.append_u256(30500);
    message.append_u256(ASSET_ID.value);
    message.append_u256(SOURCE_TOKEN.value);
    message.append_u256(representation.value);
    message.append_u256(amount.into());
    let recipient_felt: felt252 = USER.into();
    let recipient_word: u256 = recipient_felt.into();
    message.append_u256(recipient_word);
    message
}

fn valid_deposit_message(representation: Bytes32) -> ByteArray {
    valid_cross_chain_message(1, 0xabc3, representation, 2_500_000)
}

fn valid_swap_settlement_message(representation: Bytes32) -> ByteArray {
    let mut message: ByteArray = "";
    message.append_u256(1);
    message.append_u256(2);
    message.append_u256(SWAP_OPERATION_ID.value);
    message.append_u256(4663);
    message.append_u256(30416);
    message.append_u256(30500);
    message.append_u256(OUTPUT_ASSET_ID.value);
    message.append_u256(OUTPUT_SOURCE_TOKEN.value);
    message.append_u256(representation.value);
    message.append_u256(1_500_000);
    let recipient_felt: felt252 = USER.into();
    let recipient_word: u256 = recipient_felt.into();
    message.append_u256(recipient_word);
    message
}

fn setup_pending_deposit() -> (
    ContractAddress, INullpoolsOAppDispatcher, Bytes32,
) {
    mock_call(ENDPOINT, selector!("set_delegate"), (), 1);
    setup_pending_deposit_with_endpoint(ENDPOINT, NATIVE_TOKEN, false)
}

fn setup_pending_deposit_with_endpoint(
    endpoint: ContractAddress, native_token: ContractAddress, use_endpoint_dispatcher: bool,
) -> (ContractAddress, INullpoolsOAppDispatcher, Bytes32) {
    let (oapp_address, oapp, class_hash) =
        deploy_oapp_with_native_token(endpoint, native_token);
    let factory_address = deploy_factory(oapp_address);
    start_cheat_caller_address(oapp_address, OWNER);

    oapp.upgrade(class_hash);
    oapp.set_null_token_factory(factory_address);
    let representation = oapp.register_asset(
        ASSET_ID, SOURCE_TOKEN, "Nullpools ETH", "nullETH", 18,
    );
    let repeated_representation = oapp.register_asset(
        ASSET_ID, SOURCE_TOKEN, "Nullpools ETH", "nullETH", 18,
    );
    assert(representation == repeated_representation, 'representation not reused');

    let oapp_core = IOAppDispatcher { contract_address: oapp_address };
    oapp_core.set_peer(30416, REMOTE_PEER);
    stop_cheat_caller_address(oapp_address);

    let origin = Origin { src_eid: 30416, sender: REMOTE_PEER, nonce: 1 };
    let guid = Bytes32 { value: 0xabc4 };
    let message = valid_deposit_message(representation);
    if use_endpoint_dispatcher {
        let endpoint_dispatcher = ITestEndpointDispatcher { contract_address: endpoint };
        endpoint_dispatcher
            .deliver(oapp_address, origin, guid, message, EXECUTOR, "", 0);
    } else {
        let receiver = ILayerZeroReceiverDispatcher { contract_address: oapp_address };
        start_cheat_caller_address(oapp_address, endpoint);
        receiver.lz_receive(origin, guid, message, EXECUTOR, "", 0);
        stop_cheat_caller_address(oapp_address);
    }
    (oapp_address, oapp, representation)
}

fn setup_pending_private_swap() -> (
    ContractAddress, INullpoolsOAppDispatcher, Bytes32, Bytes32, ContractAddress,
) {
    let endpoint = deploy_test_endpoint();
    let native_token = deploy_test_native_token();
    let (oapp_address, oapp, input_representation) =
        setup_pending_deposit_with_endpoint(endpoint, native_token, true);
    start_cheat_caller_address(oapp_address, OWNER);
    let output_representation = oapp.register_asset(
        OUTPUT_ASSET_ID, OUTPUT_SOURCE_TOKEN, "Nullpools USD", "nullUSD", 6,
    );
    oapp.set_strk20_privacy_pool(STRK20_PRIVACY_POOL);
    stop_cheat_caller_address(oapp_address);

    let input_token_address: ContractAddress = input_representation.try_into().unwrap();
    let input_token = IERC20Dispatcher { contract_address: input_token_address };
    start_cheat_caller_address(input_token_address, USER);
    input_token.transfer(oapp_address, 1_000_000);
    stop_cheat_caller_address(input_token_address);

    start_cheat_caller_address(oapp_address, STRK20_PRIVACY_POOL);
    let _ = oapp.privacy_invoke(
        SWAP_OPERATION_ID,
        ASSET_ID,
        OUTPUT_ASSET_ID,
        1_000_000,
        1_000_000,
        Bytes32 { value: 0xabc8 },
        Bytes32 { value: 0 },
        1_000_000_000,
        USER,
        "",
        MessagingFee { native_fee: 0, lz_token_fee: 0 },
        USER,
    );
    stop_cheat_caller_address(oapp_address);
    (oapp_address, oapp, input_representation, output_representation, endpoint)
}

#[test]
fn owner_can_configure_the_official_strk20_privacy_pool() {
    mock_call(ENDPOINT, selector!("set_delegate"), (), 1);
    let (oapp_address, oapp, _) = deploy_oapp(ENDPOINT);
    start_cheat_caller_address(oapp_address, OWNER);
    oapp.set_strk20_privacy_pool(STRK20_PRIVACY_POOL);
    assert(
        oapp.strk20_privacy_pool() == STRK20_PRIVACY_POOL,
        'STRK20 privacy pool not stored',
    );
    stop_cheat_caller_address(oapp_address);
}

#[test]
#[should_panic]
fn only_the_configured_strk20_pool_can_call_the_private_swap_callback() {
    mock_call(ENDPOINT, selector!("set_delegate"), (), 1);
    let (oapp_address, oapp, _) = deploy_oapp(ENDPOINT);
    start_cheat_caller_address(oapp_address, OWNER);
    oapp.set_strk20_privacy_pool(STRK20_PRIVACY_POOL);
    stop_cheat_caller_address(oapp_address);

    start_cheat_caller_address(oapp_address, OUTSIDER);
    let _ = oapp.privacy_invoke(
        Bytes32 { value: 0x1 },
        ASSET_ID,
        Bytes32 { value: 0x2 },
        1,
        1,
        Bytes32 { value: 0x3 },
        Bytes32 { value: 0x0 },
        1,
        USER,
        "",
        MessagingFee { native_fee: 0, lz_token_fee: 0 },
        USER,
    );
}

#[test]
fn authenticated_swap_settlement_mints_output_nulltoken_pending_private_credit() {
    let (oapp_address, oapp, input_representation, representation, endpoint) =
        setup_pending_private_swap();
    assert(oapp.private_swap_status(SWAP_OPERATION_ID) == 1, 'swap not pending');
    let input_token_address: ContractAddress = input_representation.try_into().unwrap();
    let input_token = IERC20Dispatcher { contract_address: input_token_address };
    assert(input_token.balance_of(oapp_address) == 0, 'spent input remains in adapter');
    assert(input_token.balance_of(USER) == 1_500_000, 'user input was not consumed');

    let endpoint_dispatcher = ITestEndpointDispatcher { contract_address: endpoint };
    endpoint_dispatcher.deliver(
        oapp_address,
        Origin { src_eid: 30416, sender: REMOTE_PEER, nonce: 2 },
        Bytes32 { value: 0xabc8 },
        valid_swap_settlement_message(representation),
        EXECUTOR,
        "",
        0,
    );

    let operation_id = SWAP_OPERATION_ID;
    assert(oapp.is_swap_settlement_processed(operation_id), 'swap not recorded');
    assert(oapp.settlement_status(operation_id) == 1, 'private credit not pending');
    let (status, asset_id, mapped_representation, mapped_recipient, amount) =
        oapp.get_settlement(operation_id);
    assert(status == 1, 'wrong swap stage');
    assert(asset_id == OUTPUT_ASSET_ID, 'wrong swap asset');
    assert(mapped_representation == representation, 'wrong swap token');
    assert(mapped_recipient == USER, 'wrong swap recipient');
    assert(amount == 1_500_000, 'wrong swap output');

    let token_address: ContractAddress = representation.try_into().unwrap();
    let token = IERC20Dispatcher { contract_address: token_address };
    assert(token.balance_of(USER) == 1_500_000, 'swap NullToken mint missing');
}

#[test]
fn owner_registration_uses_factory_and_is_idempotent() {
    let (oapp_address, oapp, first) = setup_pending_deposit();
    assert(first.value != 0, 'representation missing');
    assert(oapp.is_asset_active(ASSET_ID), 'asset not active');
    let (source_token, representation, decimals) = oapp.get_asset(ASSET_ID);
    assert(source_token == SOURCE_TOKEN, 'source token mismatch');
    assert(representation == first, 'representation mismatch');
    assert(decimals == 18, 'decimals mismatch');

    assert(oapp.is_deposit_processed(Bytes32 { value: 0xabc3 }), 'deposit not recorded');
    assert(oapp.settlement_status(Bytes32 { value: 0xabc3 }) == 1, 'mint stage missing');
    let (status, asset_id, mapped_representation, mapped_recipient, amount) =
        oapp.get_settlement(Bytes32 { value: 0xabc3 });
    assert(status == 1, 'wrong settlement stage');
    assert(asset_id == ASSET_ID, 'settlement asset mismatch');
    assert(mapped_representation == first, 'representation mismatch');
    assert(mapped_recipient == USER, 'wrong mapped recipient');
    assert(amount == 2_500_000, 'settlement amount mismatch');

    let representation_address: ContractAddress = first.try_into().unwrap();
    let representation_token = IERC20Dispatcher {
        contract_address: representation_address,
    };
    assert(
        representation_token.balance_of(USER) == 2_500_000,
        'deposit mint mismatch',
    );

    start_cheat_caller_address(oapp_address, OWNER);
    oapp.set_private_credit_agent(CREDIT_AGENT);
    stop_cheat_caller_address(oapp_address);
    assert(oapp.private_credit_agent() == CREDIT_AGENT, 'credit agent not configured');

    start_cheat_caller_address(oapp_address, CREDIT_AGENT);
    oapp.confirm_private_credit(DEPOSIT_ID, Bytes32 { value: 0xcafe });
    stop_cheat_caller_address(oapp_address);
    assert(
        oapp.settlement_status(DEPOSIT_ID) == 2,
        'credit did not complete',
    );
    assert(
        oapp.private_credit_transaction(DEPOSIT_ID) == Bytes32 { value: 0xcafe },
        'credit tx missing',
    );
}

#[test]
#[should_panic]
fn private_credit_confirmation_rejects_non_agent() {
    let (oapp_address, oapp, _) = setup_pending_deposit();
    start_cheat_caller_address(oapp_address, OWNER);
    oapp.set_private_credit_agent(CREDIT_AGENT);
    stop_cheat_caller_address(oapp_address);

    start_cheat_caller_address(oapp_address, OUTSIDER);
    oapp.confirm_private_credit(DEPOSIT_ID, Bytes32 { value: 0xcafe });
    stop_cheat_caller_address(oapp_address);
}

#[test]
#[should_panic]
fn private_credit_confirmation_rejects_zero_transaction_hash() {
    let (oapp_address, oapp, _) = setup_pending_deposit();
    start_cheat_caller_address(oapp_address, OWNER);
    oapp.set_private_credit_agent(CREDIT_AGENT);
    stop_cheat_caller_address(oapp_address);

    start_cheat_caller_address(oapp_address, CREDIT_AGENT);
    oapp.confirm_private_credit(DEPOSIT_ID, Bytes32 { value: 0 });
    stop_cheat_caller_address(oapp_address);
}

#[test]
#[should_panic]
fn private_credit_confirmation_rejects_non_pending_settlement() {
    let (oapp_address, oapp, _) = setup_pending_deposit();
    start_cheat_caller_address(oapp_address, OWNER);
    oapp.set_private_credit_agent(CREDIT_AGENT);
    stop_cheat_caller_address(oapp_address);

    start_cheat_caller_address(oapp_address, CREDIT_AGENT);
    oapp.confirm_private_credit(Bytes32 { value: 0xffff }, Bytes32 { value: 0xcafe });
    stop_cheat_caller_address(oapp_address);
}

#[test]
#[should_panic]
fn private_credit_confirmation_cannot_be_replayed() {
    let (oapp_address, oapp, _) = setup_pending_deposit();
    start_cheat_caller_address(oapp_address, OWNER);
    oapp.set_private_credit_agent(CREDIT_AGENT);
    stop_cheat_caller_address(oapp_address);

    start_cheat_caller_address(oapp_address, CREDIT_AGENT);
    oapp.confirm_private_credit(DEPOSIT_ID, Bytes32 { value: 0xcafe });
    oapp.confirm_private_credit(DEPOSIT_ID, Bytes32 { value: 0xfade });
    stop_cheat_caller_address(oapp_address);
}

#[test]
#[should_panic]
fn duplicate_deposit_id_with_a_new_message_guid_is_rejected() {
    mock_call(ENDPOINT, selector!("set_delegate"), (), 1);
    let (oapp_address, oapp, _) = deploy_oapp(ENDPOINT);
    let factory_address = deploy_factory(oapp_address);
    start_cheat_caller_address(oapp_address, OWNER);
    oapp.set_null_token_factory(factory_address);
    let representation = oapp.register_asset(
        ASSET_ID, SOURCE_TOKEN, "Nullpools ETH", "nullETH", 18,
    );
    let oapp_core = IOAppDispatcher { contract_address: oapp_address };
    oapp_core.set_peer(30416, REMOTE_PEER);
    stop_cheat_caller_address(oapp_address);

    let receiver = ILayerZeroReceiverDispatcher { contract_address: oapp_address };
    start_cheat_caller_address(oapp_address, ENDPOINT);
    receiver.lz_receive(
        Origin { src_eid: 30416, sender: REMOTE_PEER, nonce: 1 },
        Bytes32 { value: 0xabc4 },
        valid_deposit_message(representation),
        EXECUTOR,
        "",
        0,
    );
    receiver.lz_receive(
        Origin { src_eid: 30416, sender: REMOTE_PEER, nonce: 2 },
        Bytes32 { value: 0xabc6 },
        valid_deposit_message(representation),
        EXECUTOR,
        "",
        0,
    );
    stop_cheat_caller_address(oapp_address);
}

#[test]
#[should_panic]
fn swap_settlement_cannot_reuse_a_deposit_operation_id() {
    let (oapp_address, _, representation) = setup_pending_deposit();
    let receiver = ILayerZeroReceiverDispatcher { contract_address: oapp_address };

    start_cheat_caller_address(oapp_address, ENDPOINT);
    receiver.lz_receive(
        Origin { src_eid: 30416, sender: REMOTE_PEER, nonce: 2 },
        Bytes32 { value: 0xabcd },
        valid_cross_chain_message(2, 0xabc3, representation, 1_000_000),
        EXECUTOR,
        "",
        0,
    );
    stop_cheat_caller_address(oapp_address);
}

#[test]
#[should_panic]
fn untrusted_layerzero_peer_cannot_reach_deposit_handler() {
    mock_call(ENDPOINT, selector!("set_delegate"), (), 1);
    let (oapp_address, _oapp, _) = deploy_oapp(ENDPOINT);
    let oapp_core = IOAppDispatcher { contract_address: oapp_address };

    start_cheat_caller_address(oapp_address, OWNER);
    oapp_core.set_peer(30416, REMOTE_PEER);
    stop_cheat_caller_address(oapp_address);

    let receiver = ILayerZeroReceiverDispatcher { contract_address: oapp_address };
    let message: ByteArray = "";
    start_cheat_caller_address(oapp_address, ENDPOINT);
    receiver.lz_receive(
        Origin {
            src_eid: 30416,
            sender: Bytes32 { value: 0xdead },
            nonce: 1,
        },
        Bytes32 { value: 0xabc5 },
        message,
        EXECUTOR,
        "",
        0,
    );
    stop_cheat_caller_address(oapp_address);
}

#[test]
#[should_panic]
fn limited_registrar_can_register_but_cannot_change_protocol_controls() {
    mock_call(ENDPOINT, selector!("set_delegate"), (), 1);
    let (oapp_address, oapp, _) = deploy_oapp(ENDPOINT);
    let factory_address = deploy_factory(oapp_address);

    start_cheat_caller_address(oapp_address, OWNER);
    oapp.set_null_token_factory(factory_address);
    oapp.set_asset_registrar(REGISTRAR);
    stop_cheat_caller_address(oapp_address);
    assert(oapp.asset_registrar() == REGISTRAR, 'registrar not updated');

    start_cheat_caller_address(oapp_address, REGISTRAR);
    let representation = oapp.register_asset(
        ASSET_ID, SOURCE_TOKEN, "Nullpools Ether", "nullETH", 18,
    );
    stop_cheat_caller_address(oapp_address);
    assert(representation.value != 0, 'representation missing');

    start_cheat_caller_address(oapp_address, OUTSIDER);
    oapp.register_asset(ASSET_ID, SOURCE_TOKEN, "Nullpools Ether", "nullETH", 18);
    stop_cheat_caller_address(oapp_address);
}

#[test]
#[should_panic]
fn outsider_cannot_upgrade_oapp() {
    mock_call(ENDPOINT, selector!("set_delegate"), (), 1);
    let (oapp_address, oapp, class_hash) = deploy_oapp(ENDPOINT);
    start_cheat_caller_address(oapp_address, OUTSIDER);
    oapp.upgrade(class_hash);
}
