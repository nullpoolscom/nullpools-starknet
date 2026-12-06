#[starknet::contract]
pub mod NullToken {
    use core::num::traits::Zero;
    use openzeppelin::access::ownable::OwnableComponent;
    use openzeppelin::token::erc20::ERC20Component;
    use openzeppelin::token::erc20::ERC20Component::InternalTrait as ERC20InternalTrait;
    use starknet::storage::{
        StoragePointerReadAccess, StoragePointerWriteAccess,
    };
    use starknet::{
        ClassHash, ContractAddress, SyscallResultTrait, get_caller_address,
    };
    use starknet::syscalls::replace_class_syscall;

    component!(path: ERC20Component, storage: erc20, event: ERC20Event);
    component!(path: OwnableComponent, storage: ownable, event: OwnableEvent);

    #[abi(embed_v0)]
    impl ERC20Impl = ERC20Component::ERC20Impl<ContractState>;
    #[abi(embed_v0)]
    impl ERC20CamelOnlyImpl = ERC20Component::ERC20CamelOnlyImpl<ContractState>;
    impl ERC20InternalImpl = ERC20Component::InternalImpl<ContractState>;
    impl ERC20HooksImpl of ERC20Component::ERC20HooksTrait<ContractState> {}

    #[abi(embed_v0)]
    impl OwnableImpl = OwnableComponent::OwnableImpl<ContractState>;
    impl OwnableInternalImpl = OwnableComponent::InternalImpl<ContractState>;

    #[storage]
    struct Storage {
        #[substorage(v0)]
        erc20: ERC20Component::Storage,
        #[substorage(v0)]
        ownable: OwnableComponent::Storage,
        minter: ContractAddress,
        token_name: ByteArray,
        token_symbol: ByteArray,
        token_decimals: u8,
    }

    #[event]
    #[derive(Drop, starknet::Event)]
    pub enum Event {
        #[flat]
        ERC20Event: ERC20Component::Event,
        #[flat]
        OwnableEvent: OwnableComponent::Event,
        MinterChanged: MinterChanged,
        Upgraded: Upgraded,
    }

    #[derive(Drop, starknet::Event)]
    pub struct MinterChanged {
        pub previous_minter: ContractAddress,
        pub new_minter: ContractAddress,
    }

    #[derive(Drop, starknet::Event)]
    pub struct Upgraded {
        pub class_hash: ClassHash,
    }

    #[constructor]
    fn constructor(
        ref self: ContractState,
        owner: ContractAddress,
        minter: ContractAddress,
        name: ByteArray,
        symbol: ByteArray,
        decimals: u8,
    ) {
        let minter_felt: felt252 = minter.into();
        assert(minter_felt != 0, 'zero minter');
        assert(decimals <= 77, 'invalid decimals');
        self.erc20.initializer(name.clone(), symbol.clone());
        self.ownable.initializer(owner);
        self.minter.write(minter);
        self.token_name.write(name);
        self.token_symbol.write(symbol);
        self.token_decimals.write(decimals);
    }

    #[external(v0)]
    fn name(self: @ContractState) -> ByteArray {
        self.token_name.read()
    }

    #[external(v0)]
    fn symbol(self: @ContractState) -> ByteArray {
        self.token_symbol.read()
    }

    #[external(v0)]
    fn decimals(self: @ContractState) -> u8 {
        self.token_decimals.read()
    }

    #[external(v0)]
    fn minter(self: @ContractState) -> ContractAddress {
        self.minter.read()
    }

    #[external(v0)]
    fn mint(ref self: ContractState, recipient: ContractAddress, amount: u256) {
        assert(get_caller_address() == self.minter.read(), 'only minter');
        self.erc20.mint(recipient, amount);
    }

    #[external(v0)]
    fn burn_adapter_balance(ref self: ContractState, amount: u256) {
        assert(get_caller_address() == self.minter.read(), 'only minter');
        self.erc20.burn(get_caller_address(), amount);
    }

    #[external(v0)]
    fn set_minter(ref self: ContractState, new_minter: ContractAddress) {
        self.ownable.assert_only_owner();
        let new_minter_felt: felt252 = new_minter.into();
        assert(new_minter_felt != 0, 'zero minter');
        let previous_minter = self.minter.read();
        self.minter.write(new_minter);
        self.emit(MinterChanged { previous_minter, new_minter });
    }

    #[external(v0)]
    fn upgrade(ref self: ContractState, new_class_hash: ClassHash) {
        self.ownable.assert_only_owner();
        assert(new_class_hash.is_non_zero(), 'zero class hash');
        replace_class_syscall(new_class_hash).unwrap_syscall();
        self.emit(Upgraded { class_hash: new_class_hash });
    }
}
