use core::serde::Serde;
use nullpools_crosschain::nullpools_oapp::{
    INullTokenDispatcher, INullTokenDispatcherTrait,
};
use openzeppelin::token::erc20::interface::{IERC20Dispatcher, IERC20DispatcherTrait};
use snforge_std::{
    ContractClassTrait, DeclareResultTrait, declare, start_cheat_caller_address,
    stop_cheat_caller_address,
};
use starknet::{ClassHash, ContractAddress, SyscallResultTrait};

#[starknet::interface]
trait INullTokenMetadata<TContractState> {
    fn decimals(self: @TContractState) -> u8;
}

const OWNER: ContractAddress = 'nullpools_owner'.try_into().unwrap();
const MINTER: ContractAddress = 'nullpools_oapp'.try_into().unwrap();
const USER: ContractAddress = 'private_note_owner'.try_into().unwrap();

fn deploy_nulltoken() -> (
    ContractAddress,
    INullTokenDispatcher,
    IERC20Dispatcher,
    INullTokenMetadataDispatcher,
    ClassHash,
) {
    let contract = declare("NullToken").unwrap_syscall().contract_class();
    let class_hash = *contract.class_hash;
    let mut calldata = array![];
    Serde::<ContractAddress>::serialize(@OWNER, ref calldata);
    Serde::<ContractAddress>::serialize(@MINTER, ref calldata);
    Serde::<ByteArray>::serialize(@"Null ETH", ref calldata);
    Serde::<ByteArray>::serialize(@"nullETH", ref calldata);
    Serde::<u8>::serialize(@6, ref calldata);
    let (address, _) = contract.deploy(@calldata).unwrap_syscall();
    (
        address,
        INullTokenDispatcher { contract_address: address },
        IERC20Dispatcher { contract_address: address },
        INullTokenMetadataDispatcher { contract_address: address },
        class_hash,
    )
}

#[test]
fn configured_minter_can_issue_representation_at_source_decimals() {
    let (address, token, erc20, metadata, class_hash) = deploy_nulltoken();

    start_cheat_caller_address(address, OWNER);
    token.upgrade(class_hash);
    stop_cheat_caller_address(address);

    start_cheat_caller_address(address, MINTER);
    token.mint(USER, 2_500_000);
    stop_cheat_caller_address(address);

    assert(erc20.balance_of(USER) == 2_500_000, 'minted balance mismatch');
    assert(metadata.decimals() == 6, 'source decimals not retained');
}

#[test]
#[should_panic]
fn untrusted_caller_cannot_mint() {
    let (address, token, _, _, _) = deploy_nulltoken();

    start_cheat_caller_address(address, USER);
    token.mint(USER, 1);
}

#[test]
#[should_panic]
fn non_owner_cannot_upgrade_representation() {
    let (address, token, _, _, class_hash) = deploy_nulltoken();
    start_cheat_caller_address(address, USER);
    token.upgrade(class_hash);
}
