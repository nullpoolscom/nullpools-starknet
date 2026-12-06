use core::serde::Serde;
use lz_utils::bytes::Bytes32;
use nullpools_crosschain::nulltoken_factory::{
    INullTokenFactoryDispatcher, INullTokenFactoryDispatcherTrait,
};
use snforge_std::{
    ContractClassTrait, DeclareResultTrait, declare, start_cheat_caller_address,
    stop_cheat_caller_address,
};
use starknet::{ClassHash, ContractAddress, SyscallResultTrait};

const OWNER: ContractAddress = 'factory_owner'.try_into().unwrap();
const REGISTRAR: ContractAddress = 'oapp_registrar'.try_into().unwrap();
const OUTSIDER: ContractAddress = 'untrusted_caller'.try_into().unwrap();
const SOURCE_CHAIN: u256 = 4663;
const ASSET_ID: Bytes32 = Bytes32 { value: 0x1111 };
const SOURCE_TOKEN: Bytes32 = Bytes32 { value: 0x2222 };

fn deploy_factory() -> (ContractAddress, INullTokenFactoryDispatcher, ClassHash) {
    let token_declaration = declare("NullToken").unwrap_syscall();
    let token_class_hash: ClassHash = *token_declaration.contract_class().class_hash;
    let factory_class = declare("NullTokenFactory").unwrap_syscall().contract_class();
    let factory_class_hash = *factory_class.class_hash;
    let mut calldata = array![];
    Serde::<ContractAddress>::serialize(@OWNER, ref calldata);
    Serde::<ContractAddress>::serialize(@REGISTRAR, ref calldata);
    Serde::<ClassHash>::serialize(@token_class_hash, ref calldata);
    let (address, _) = factory_class.deploy(@calldata).unwrap_syscall();
    (address, INullTokenFactoryDispatcher { contract_address: address }, factory_class_hash)
}

#[test]
fn registrar_deploys_once_and_repeat_registration_reuses_token() {
    let (factory_address, factory, class_hash) = deploy_factory();
    start_cheat_caller_address(factory_address, OWNER);
    factory.upgrade(class_hash);
    stop_cheat_caller_address(factory_address);
    start_cheat_caller_address(factory_address, REGISTRAR);

    let first = factory.register_or_deploy(
        ASSET_ID, SOURCE_CHAIN, SOURCE_TOKEN, "Nullpools ETH", "nullETH", 18,
    );
    let second = factory.register_or_deploy(
        ASSET_ID, SOURCE_CHAIN, SOURCE_TOKEN, "Nullpools ETH", "nullETH", 18,
    );
    assert(first == second, 'representation not reused');

    let (representation, source_token, source_chain, decimals, active) = factory.get_asset(ASSET_ID);
    assert(representation == first, 'representation mismatch');
    assert(source_token == SOURCE_TOKEN, 'source token mismatch');
    assert(source_chain == SOURCE_CHAIN, 'source chain mismatch');
    assert(decimals == 18, 'source decimals mismatch');
    assert(active, 'asset should be active');
}

#[test]
#[should_panic]
fn outsider_cannot_register_representation() {
    let (factory_address, factory, _) = deploy_factory();
    start_cheat_caller_address(factory_address, OUTSIDER);
    factory.register_or_deploy(
        ASSET_ID, SOURCE_CHAIN, SOURCE_TOKEN, "Nullpools ETH", "nullETH", 18,
    );
}

#[test]
#[should_panic]
fn source_asset_cannot_be_remapped_to_another_identity() {
    let (factory_address, factory, _) = deploy_factory();
    start_cheat_caller_address(factory_address, REGISTRAR);
    factory.register_or_deploy(
        ASSET_ID, SOURCE_CHAIN, SOURCE_TOKEN, "Nullpools ETH", "nullETH", 18,
    );
    factory.register_or_deploy(
        Bytes32 { value: 0x3333 },
        SOURCE_CHAIN,
        SOURCE_TOKEN,
        "Nullpools ETH",
        "nullETH",
        18,
    );
}

#[test]
#[should_panic]
fn outsider_cannot_upgrade_factory() {
    let (factory_address, factory, class_hash) = deploy_factory();
    start_cheat_caller_address(factory_address, OUTSIDER);
    factory.upgrade(class_hash);
}
