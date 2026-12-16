//! Nullpools ledger: a mailbox on Starknet for signed orders.
//!
//! It holds no funds and no balances, has no owner and no upgrade path, and stores nothing.
//! Every call checks its inputs for sanity and emits an event. The ML-DSA signatures inside the
//! events are verified by relayers off chain and, in the end, by the EVM vault itself, so nothing
//! here can move funds or change what a user signed.

pub const KIND_WITHDRAW: u8 = 0;
pub const KIND_SWAP: u8 = 1;
pub const KIND_POOL_SWAP: u8 = 2;
pub const KIND_CREATE_MARKET: u8 = 3;
pub const KIND_ADD_LIQUIDITY: u8 = 4;
pub const KIND_REMOVE_LIQUIDITY: u8 = 5;
pub const KIND_CLAIM_FEES: u8 = 6;

pub const PUBLIC_KEY_LEN: u32 = 1312;
pub const SIGNATURE_LEN: u32 = 2420;
/// Compact JSON of the order, the same object the HTTP feed carries.
pub const MAX_ORDER_LEN: u32 = 900;
/// Raw bytes: 20-byte target followed by call data. Keeps one event under Starknet's event size limit.
pub const MAX_ROUTE_LEN: u32 = 3000;
pub const MAX_LIFETIME_SECONDS: u64 = 604_800;

#[starknet::interface]
pub trait INullpoolsLedger<TContractState> {
    /// Announces an account and its ML-DSA-44 public key. Optional: every order also carries the key.
    fn register_account(ref self: TContractState, account_id: u256, public_key: ByteArray);

    /// Publishes a signed order for relayers. `vault` is the EVM vault address (160 bits).
    fn submit_order(
        ref self: TContractState,
        account_id: u256,
        chain_id: u64,
        vault: felt252,
        kind: u8,
        nonce: u256,
        deadline: u64,
        order: ByteArray,
        route: ByteArray,
        public_key: ByteArray,
        signature: ByteArray,
    );

    /// Publishes a signed cancel so relayers stop picking the order up. The vault's `cancelNonce` is final.
    fn cancel_order(
        ref self: TContractState, account_id: u256, chain_id: u64, nonce: u256, signature: ByteArray,
    );

    /// Relayer hint that an order ran on `chain_id`. Informational: clients must check the vault.
    fn report_execution(
        ref self: TContractState, account_id: u256, chain_id: u64, nonce: u256, tx_hash: u256,
    );
}

#[starknet::contract]
pub mod NullpoolsLedger {
    use starknet::get_block_timestamp;
    use super::{
        INullpoolsLedger, KIND_CLAIM_FEES, KIND_SWAP, MAX_LIFETIME_SECONDS, MAX_ORDER_LEN,
        MAX_ROUTE_LEN, PUBLIC_KEY_LEN, SIGNATURE_LEN,
    };

    #[storage]
    struct Storage {}

    #[event]
    #[derive(Drop, starknet::Event)]
    pub enum Event {
        AccountRegistered: AccountRegistered,
        OrderSubmitted: OrderSubmitted,
        OrderCancelled: OrderCancelled,
        ExecutionReported: ExecutionReported,
    }

    #[derive(Drop, starknet::Event)]
    pub struct AccountRegistered {
        #[key]
        pub account_id: u256,
        pub public_key: ByteArray,
    }

    #[derive(Drop, starknet::Event)]
    pub struct OrderSubmitted {
        #[key]
        pub account_id: u256,
        #[key]
        pub chain_id: u64,
        pub vault: felt252,
        pub kind: u8,
        pub nonce: u256,
        pub deadline: u64,
        pub order: ByteArray,
        pub route: ByteArray,
        pub public_key: ByteArray,
        pub signature: ByteArray,
    }

    #[derive(Drop, starknet::Event)]
    pub struct OrderCancelled {
        #[key]
        pub account_id: u256,
        #[key]
        pub chain_id: u64,
        pub nonce: u256,
        pub signature: ByteArray,
    }

    #[derive(Drop, starknet::Event)]
    pub struct ExecutionReported {
        #[key]
        pub account_id: u256,
        #[key]
        pub chain_id: u64,
        pub nonce: u256,
        pub tx_hash: u256,
    }

    fn assert_evm_address(value: felt252) {
        let v: u256 = value.into();
        assert(v != 0, 'vault is zero');
        // An EVM address is 160 bits: the high 128-bit limb holds at most 32 of them.
        assert(v.high < 0x100000000, 'vault is not an address');
    }

    #[abi(embed_v0)]
    impl NullpoolsLedgerImpl of INullpoolsLedger<ContractState> {
        fn register_account(ref self: ContractState, account_id: u256, public_key: ByteArray) {
            assert(public_key.len() == PUBLIC_KEY_LEN, 'bad public key length');
            self.emit(AccountRegistered { account_id, public_key });
        }

        fn submit_order(
            ref self: ContractState,
            account_id: u256,
            chain_id: u64,
            vault: felt252,
            kind: u8,
            nonce: u256,
            deadline: u64,
            order: ByteArray,
            route: ByteArray,
            public_key: ByteArray,
            signature: ByteArray,
        ) {
            assert(chain_id != 0, 'chain id is zero');
            assert_evm_address(vault);
            assert(kind <= KIND_CLAIM_FEES, 'unknown order kind');
            let now = get_block_timestamp();
            assert(deadline > now, 'order expired');
            assert(deadline - now <= MAX_LIFETIME_SECONDS, 'deadline too far');
            assert(order.len() > 0 && order.len() <= MAX_ORDER_LEN, 'bad order length');
            assert(route.len() <= MAX_ROUTE_LEN, 'route too long');
            if kind == KIND_SWAP {
                assert(route.len() > 20, 'swap needs a route');
            } else {
                assert(route.len() == 0, 'order has no route');
            }
            assert(public_key.len() == PUBLIC_KEY_LEN, 'bad public key length');
            assert(signature.len() == SIGNATURE_LEN, 'bad signature length');
            self
                .emit(
                    OrderSubmitted {
                        account_id, chain_id, vault, kind, nonce, deadline, order, route, public_key, signature,
                    },
                );
        }

        fn cancel_order(
            ref self: ContractState, account_id: u256, chain_id: u64, nonce: u256, signature: ByteArray,
        ) {
            assert(chain_id != 0, 'chain id is zero');
            assert(signature.len() == SIGNATURE_LEN, 'bad signature length');
            self.emit(OrderCancelled { account_id, chain_id, nonce, signature });
        }

        fn report_execution(
            ref self: ContractState, account_id: u256, chain_id: u64, nonce: u256, tx_hash: u256,
        ) {
            assert(chain_id != 0, 'chain id is zero');
            self.emit(ExecutionReported { account_id, chain_id, nonce, tx_hash });
        }
    }
}
