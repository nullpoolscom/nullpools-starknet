use lz_utils::bytes::Bytes32;
use starknet::{ClassHash, ContractAddress};

#[starknet::interface]
pub trait INullTokenFactory<TContractState> {
    fn register_or_deploy(
        ref self: TContractState,
        asset_id: Bytes32,
        source_chain_id: u256,
        source_token: Bytes32,
        name: ByteArray,
        symbol: ByteArray,
        decimals: u8,
    ) -> ContractAddress;
    fn set_registrar(ref self: TContractState, registrar: ContractAddress);
    fn registrar(self: @TContractState) -> ContractAddress;
    fn set_asset_active(ref self: TContractState, asset_id: Bytes32, active: bool);
    fn upgrade(ref self: TContractState, new_class_hash: ClassHash);
    fn get_asset(
        self: @TContractState, asset_id: Bytes32,
    ) -> (ContractAddress, Bytes32, u256, u8, bool);
}

#[starknet::contract]
pub mod NullTokenFactory {
    use super::{ClassHash, ContractAddress, INullTokenFactory};
    use core::serde::Serde;
    use core::num::traits::Zero;
    use lz_utils::bytes::Bytes32;
    use starknet::storage::{
        Map, StoragePathEntry, StoragePointerReadAccess, StoragePointerWriteAccess,
    };
    use starknet::SyscallResultTrait;
    use starknet::syscalls::replace_class_syscall;
    use starknet::syscalls::deploy_syscall;
    use starknet::get_caller_address;

    const ROBINHOOD_CHAIN_ID: u256 = 4663;

    #[storage]
    struct Storage {
        owner: ContractAddress,
        registrar: ContractAddress,
        null_token_class_hash: ClassHash,
        next_deployment_salt: felt252,
        representations: Map<Bytes32, ContractAddress>,
        source_tokens: Map<Bytes32, Bytes32>,
        source_chains: Map<Bytes32, u256>,
        asset_decimals: Map<Bytes32, u8>,
        asset_active: Map<Bytes32, bool>,
        asset_ids_by_source: Map<(u256, Bytes32), Bytes32>,
    }

    #[event]
    #[derive(Drop, starknet::Event)]
    pub enum Event {
        RepresentationCreated: RepresentationCreated,
        AssetStatusChanged: AssetStatusChanged,
        RegistrarChanged: RegistrarChanged,
        Upgraded: Upgraded,
    }

    #[derive(Drop, starknet::Event)]
    pub struct RepresentationCreated {
        #[key]
        pub asset_id: Bytes32,
        pub source_chain_id: u256,
        pub source_token: Bytes32,
        pub representation: ContractAddress,
        pub decimals: u8,
    }

    #[derive(Drop, starknet::Event)]
    pub struct AssetStatusChanged {
        #[key]
        pub asset_id: Bytes32,
        pub active: bool,
    }

    #[derive(Drop, starknet::Event)]
    pub struct RegistrarChanged {
        pub previous_registrar: ContractAddress,
        pub new_registrar: ContractAddress,
    }

    #[derive(Drop, starknet::Event)]
    pub struct Upgraded {
        pub class_hash: ClassHash,
    }

    #[constructor]
    fn constructor(
        ref self: ContractState,
        owner: ContractAddress,
        registrar: ContractAddress,
        null_token_class_hash: ClassHash,
    ) {
        assert(owner.into() != 0, 'zero owner');
        assert(registrar.into() != 0, 'zero registrar');
        self.owner.write(owner);
        self.registrar.write(registrar);
        self.null_token_class_hash.write(null_token_class_hash);
        self.next_deployment_salt.write(1);
    }

    #[abi(embed_v0)]
    impl NullTokenFactoryImpl of INullTokenFactory<ContractState> {
        fn register_or_deploy(
            ref self: ContractState,
            asset_id: Bytes32,
            source_chain_id: u256,
            source_token: Bytes32,
            name: ByteArray,
            symbol: ByteArray,
            decimals: u8,
        ) -> ContractAddress {
            assert(get_caller_address() == self.registrar.read(), 'only registrar');
            assert(asset_id.value != 0, 'zero asset id');
            assert(source_chain_id == ROBINHOOD_CHAIN_ID, 'wrong source chain');
            assert(decimals <= 77, 'invalid decimals');

            let source_key = (source_chain_id, source_token);
            let source_asset_id = self.asset_ids_by_source.entry(source_key).read();
            assert(source_asset_id.value == 0 || source_asset_id == asset_id, 'source already mapped');

            let existing_representation = self.representations.entry(asset_id).read();
            if existing_representation.into() != 0 {
                assert(self.source_tokens.entry(asset_id).read() == source_token, 'source mismatch');
                assert(self.source_chains.entry(asset_id).read() == source_chain_id, 'chain mismatch');
                assert(self.asset_decimals.entry(asset_id).read() == decimals, 'decimals mismatch');
                assert(self.asset_active.entry(asset_id).read(), 'asset inactive');
                return existing_representation;
            }

            let mut calldata = ArrayTrait::new();
            Serde::<ContractAddress>::serialize(@self.owner.read(), ref calldata);
            Serde::<ContractAddress>::serialize(@self.registrar.read(), ref calldata);
            Serde::<ByteArray>::serialize(@name, ref calldata);
            Serde::<ByteArray>::serialize(@symbol, ref calldata);
            Serde::<u8>::serialize(@decimals, ref calldata);

            let salt = self.next_deployment_salt.read();
            let (representation, _) = deploy_syscall(
                self.null_token_class_hash.read(), salt, calldata.span(), false,
            )
                .unwrap_syscall();
            self.next_deployment_salt.write(salt + 1);
            self.representations.entry(asset_id).write(representation);
            self.source_tokens.entry(asset_id).write(source_token);
            self.source_chains.entry(asset_id).write(source_chain_id);
            self.asset_decimals.entry(asset_id).write(decimals);
            self.asset_active.entry(asset_id).write(true);
            self.asset_ids_by_source.entry(source_key).write(asset_id);
            self.emit(RepresentationCreated {
                asset_id,
                source_chain_id,
                source_token,
                representation,
                decimals,
            });
            representation
        }

        fn set_registrar(ref self: ContractState, registrar: ContractAddress) {
            assert(get_caller_address() == self.owner.read(), 'only owner');
            assert(registrar.into() != 0, 'zero registrar');
            let previous_registrar = self.registrar.read();
            self.registrar.write(registrar);
            self.emit(RegistrarChanged { previous_registrar, new_registrar: registrar });
        }

        fn registrar(self: @ContractState) -> ContractAddress {
            self.registrar.read()
        }

        fn set_asset_active(ref self: ContractState, asset_id: Bytes32, active: bool) {
            assert(get_caller_address() == self.owner.read(), 'only owner');
            assert(self.representations.entry(asset_id).read().into() != 0, 'unknown asset');
            self.asset_active.entry(asset_id).write(active);
            self.emit(AssetStatusChanged { asset_id, active });
        }

        fn upgrade(ref self: ContractState, new_class_hash: ClassHash) {
            assert(get_caller_address() == self.owner.read(), 'only owner');
            assert(new_class_hash.is_non_zero(), 'zero class hash');
            replace_class_syscall(new_class_hash).unwrap_syscall();
            self.emit(Upgraded { class_hash: new_class_hash });
        }

        fn get_asset(
            self: @ContractState, asset_id: Bytes32,
        ) -> (ContractAddress, Bytes32, u256, u8, bool) {
            (
                self.representations.entry(asset_id).read(),
                self.source_tokens.entry(asset_id).read(),
                self.source_chains.entry(asset_id).read(),
                self.asset_decimals.entry(asset_id).read(),
                self.asset_active.entry(asset_id).read(),
            )
        }
    }
}
