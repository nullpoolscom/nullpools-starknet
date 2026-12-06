use starknet::ContractAddress;

/// ABI-compatible with the STRK20 privacy pool's official external-invoke return type.
#[derive(Serde, Copy, Drop, PartialEq, Debug)]
pub struct OpenNoteDeposit {
    pub note_id: felt252,
    pub token: ContractAddress,
    pub amount: u128,
}

#[starknet::interface]
pub trait INullToken<TContractState> {
    fn mint(ref self: TContractState, recipient: ContractAddress, amount: u256);
    fn burn_adapter_balance(ref self: TContractState, amount: u256);
    fn upgrade(ref self: TContractState, new_class_hash: starknet::ClassHash);
}

#[starknet::contract]
pub mod NullpoolsOApp {
    use super::{
        INullTokenDispatcher, INullTokenDispatcherTrait, OpenNoteDeposit,
    };
    use core::num::traits::Zero;
    use lz_utils::bytes::Bytes32;
    use lz_utils::byte_array_ext::byte_array_ext::ByteArrayTraitExt;
    use openzeppelin::access::ownable::OwnableComponent;
    use openzeppelin::token::erc20::interface::{
        IERC20Dispatcher, IERC20DispatcherTrait,
    };
    use starknet::storage::{
        Map, StoragePathEntry, StoragePointerReadAccess, StoragePointerWriteAccess,
    };
    use starknet::{
        ClassHash, ContractAddress, SyscallResultTrait, get_block_timestamp, get_caller_address,
    };
    use starknet::syscalls::replace_class_syscall;
    use layerzero::common::structs::messaging::{MessageReceipt, MessagingFee};
    use layerzero::common::structs::packet::Origin;
    use layerzero::oapps::oapp::oapp_core::OAppCoreComponent;
    use layerzero::oapps::oapp::oapp_core::OAppCoreComponent::OAppSender;
    use crate::nulltoken_factory::{INullTokenFactoryDispatcher, INullTokenFactoryDispatcherTrait};

    const ROBINHOOD_EID: u32 = 30416;
    const ROBINHOOD_CHAIN_ID: u256 = 4663;
    const STARKNET_MAINNET_CHAIN_ID: u256 = 0x534e5f4d41494e;
    const STARKNET_EID: u32 = 30500;
    const DEPOSIT_MESSAGE_VERSION: u8 = 1;
    const DEPOSIT_MESSAGE_KIND: u8 = 1;
    const SWAP_SETTLEMENT_MESSAGE_KIND: u8 = 2;
    const SWAP_REFUND_MESSAGE_KIND: u8 = 3;
    const SWAP_REQUEST_MESSAGE_KIND: u8 = 3;
    const SWAP_CANCEL_MESSAGE_KIND: u8 = 4;
    const SWAP_STATUS_REQUESTED: u8 = 1;
    const SWAP_STATUS_CANCEL_SENT: u8 = 2;
    const SWAP_STATUS_OUTPUT_PENDING_CREDIT: u8 = 3;
    const SWAP_STATUS_REFUND_PENDING_CREDIT: u8 = 4;
    const SWAP_STATUS_COMPLETED: u8 = 5;
    const SWAP_STATUS_REFUNDED: u8 = 6;
    const KYBER_ROUTE_ID: u256 =
        0x9123b225a9c15898491525ffa5a4e0b61922bd9e22b79047b51266cc44db3b6a;
    const MATCHA_ROUTE_ID: u256 =
        0xe52062f4ec3cdd0c3ae7f2922605321e6d33bf646a36bff968b97395d9f366b0;
    const MESSAGE_LENGTH: usize = 352;
    // 0 = unseen, 1 = NullToken minted / STRK20 credit pending,
    // 2 = the configured credit agent confirmed the verified STRK20 private credit.
    const SETTLEMENT_STATUS_NULLTOKEN_MINTED_PENDING_STRK20: u8 = 1;
    const SETTLEMENT_STATUS_STRK20_PRIVATE_CREDIT_CONFIRMED: u8 = 2;

    component!(path: OAppCoreComponent, storage: oapp_core, event: OAppCoreEvent);
    component!(path: OwnableComponent, storage: ownable, event: OwnableEvent);

    #[abi(embed_v0)]
    impl OAppCoreImpl = OAppCoreComponent::OAppCoreImpl<ContractState>;
    impl OAppCoreInternalImpl = OAppCoreComponent::InternalImpl<ContractState>;
    impl OAppCoreSenderImpl = OAppCoreComponent::OAppSenderImpl<ContractState>;
    #[abi(embed_v0)]
    impl OAppCoreReceiverImpl = OAppCoreComponent::OAppReceiverImpl<ContractState>;
    #[abi(embed_v0)]
    impl ILayerZeroReceiverImpl = OAppCoreComponent::LayerZeroReceiverImpl<ContractState>;

    #[abi(embed_v0)]
    impl OwnableImpl = OwnableComponent::OwnableImpl<ContractState>;
    impl OwnableInternalImpl = OwnableComponent::InternalImpl<ContractState>;

    #[storage]
    struct Storage {
        #[substorage(v0)]
        oapp_core: OAppCoreComponent::Storage,
        #[substorage(v0)]
        ownable: OwnableComponent::Storage,
        representations: Map<Bytes32, Bytes32>,
        source_tokens: Map<Bytes32, Bytes32>,
        asset_decimals: Map<Bytes32, u8>,
        asset_active: Map<Bytes32, bool>,
        processed_deposits: Map<Bytes32, bool>,
        processed_guids: Map<Bytes32, bool>,
        settlement_statuses: Map<Bytes32, u8>,
        settlement_assets: Map<Bytes32, Bytes32>,
        settlement_representations: Map<Bytes32, Bytes32>,
        settlement_recipients: Map<Bytes32, ContractAddress>,
        settlement_amounts: Map<Bytes32, u128>,
        null_token_factory: ContractAddress,
        asset_registrar: ContractAddress,
        paused: bool,
        processed_swap_settlements: Map<Bytes32, bool>,
        settlement_credit_transactions: Map<Bytes32, Bytes32>,
        private_credit_agent: ContractAddress,
        // Deprecated reserved slot: keep its name for upgrade storage compatibility.
        private_spend_verifier: ContractAddress,
        // Deprecated reserved map: STRK20 itself owns the spend nullifier lifecycle.
        consumed_private_nullifiers: Map<Bytes32, bool>,
        outbound_swap_statuses: Map<Bytes32, u8>,
        outbound_swap_input_assets: Map<Bytes32, Bytes32>,
        outbound_swap_output_assets: Map<Bytes32, Bytes32>,
        outbound_swap_input_amounts: Map<Bytes32, u128>,
        outbound_swap_min_outputs: Map<Bytes32, u128>,
        outbound_swap_recipients: Map<Bytes32, ContractAddress>,
        outbound_swap_pool_ids: Map<Bytes32, Bytes32>,
        outbound_swap_route_ids: Map<Bytes32, Bytes32>,
        outbound_swap_deadlines: Map<Bytes32, u64>,
        settlement_message_kinds: Map<Bytes32, u8>,
        // Append new storage to preserve the existing OApp layout.
        strk20_privacy_pool: ContractAddress,
    }

    #[event]
    #[derive(Drop, starknet::Event)]
    pub enum Event {
        #[flat]
        OAppCoreEvent: OAppCoreComponent::Event,
        #[flat]
        OwnableEvent: OwnableComponent::Event,
        AssetConfigured: AssetConfigured,
        AssetRegistrarChanged: AssetRegistrarChanged,
        PrivateCreditAgentChanged: PrivateCreditAgentChanged,
        Strk20PrivacyPoolChanged: Strk20PrivacyPoolChanged,
        PrivateSwapRequested: PrivateSwapRequested,
        PrivateSwapCancellationSent: PrivateSwapCancellationSent,
        NullTokenMinted: NullTokenMinted,
        PrivateCreditPending: PrivateCreditPending,
        PrivateCreditConfirmed: PrivateCreditConfirmed,
        PausedChanged: PausedChanged,
        Upgraded: Upgraded,
    }

    #[derive(Drop, starknet::Event)]
    pub struct AssetConfigured {
        #[key]
        pub asset_id: Bytes32,
        pub original_token: Bytes32,
        pub representation: Bytes32,
        pub decimals: u8,
    }

    #[derive(Drop, starknet::Event)]
    pub struct AssetRegistrarChanged {
        pub previous_registrar: ContractAddress,
        pub new_registrar: ContractAddress,
    }

    #[derive(Drop, starknet::Event)]
    pub struct PrivateCreditAgentChanged {
        pub previous_agent: ContractAddress,
        pub new_agent: ContractAddress,
    }

    #[derive(Drop, starknet::Event)]
    pub struct Strk20PrivacyPoolChanged {
        pub previous_pool: ContractAddress,
        pub new_pool: ContractAddress,
    }

    #[derive(Drop, starknet::Event)]
    pub struct PrivateSwapRequested {
        #[key]
        pub operation_id: Bytes32,
        #[key]
        pub account: ContractAddress,
        pub input_asset_id: Bytes32,
        pub output_asset_id: Bytes32,
        pub amount_in: u128,
        pub min_amount_out: u128,
        pub pool_id: Bytes32,
        pub route_id: Bytes32,
        pub deadline: u64,
        pub layerzero_guid: Bytes32,
    }

    #[derive(Drop, starknet::Event)]
    pub struct PrivateSwapCancellationSent {
        #[key]
        pub operation_id: Bytes32,
        #[key]
        pub account: ContractAddress,
        pub layerzero_guid: Bytes32,
    }

    #[derive(Drop, starknet::Event)]
    pub struct NullTokenMinted {
        #[key]
        pub operation_id: Bytes32,
        #[key]
        pub asset_id: Bytes32,
        pub representation: Bytes32,
        pub recipient: ContractAddress,
        pub amount: u128,
        pub guid: Bytes32,
    }

    #[derive(Drop, starknet::Event)]
    pub struct PrivateCreditPending {
        #[key]
        pub operation_id: Bytes32,
        pub recipient: ContractAddress,
        pub representation: Bytes32,
        pub amount: u128,
    }

    #[derive(Drop, starknet::Event)]
    pub struct PrivateCreditConfirmed {
        #[key]
        pub operation_id: Bytes32,
        pub recipient: ContractAddress,
        pub representation: Bytes32,
        pub amount: u128,
        pub credit_transaction: Bytes32,
    }

    #[derive(Drop, starknet::Event)]
    pub struct PausedChanged {
        pub paused: bool,
    }

    #[derive(Drop, starknet::Event)]
    pub struct Upgraded {
        pub class_hash: ClassHash,
    }

    #[constructor]
    fn constructor(
        ref self: ContractState,
        endpoint: ContractAddress,
        owner: ContractAddress,
        native_token: ContractAddress,
    ) {
        self.oapp_core.initializer(endpoint, owner, native_token);
        self.ownable.initializer(owner);
        self.asset_registrar.write(owner);
    }

    #[abi(embed_v0)]
    impl NullpoolsOAppImpl of INullpoolsOApp<ContractState> {
        fn set_null_token_factory(ref self: ContractState, factory: ContractAddress) {
            self.oapp_core._assert_only_owner();
            assert(factory.into() != 0, 'zero factory');
            assert(self.null_token_factory.read().into() == 0, 'factory already set');
            self.null_token_factory.write(factory);
        }

        fn null_token_factory(self: @ContractState) -> ContractAddress {
            self.null_token_factory.read()
        }

        fn set_asset_registrar(ref self: ContractState, registrar: ContractAddress) {
            self.oapp_core._assert_only_owner();
            assert(registrar.into() != 0, 'zero registrar');
            let previous_registrar = self.asset_registrar.read();
            self.asset_registrar.write(registrar);
            self.emit(AssetRegistrarChanged { previous_registrar, new_registrar: registrar });
        }

        fn set_private_credit_agent(ref self: ContractState, agent: ContractAddress) {
            self.oapp_core._assert_only_owner();
            // Setting zero revokes credit confirmations until the owner configures a new agent.
            let previous_agent = self.private_credit_agent.read();
            self.private_credit_agent.write(agent);
            self.emit(PrivateCreditAgentChanged { previous_agent, new_agent: agent });
        }

        fn private_credit_agent(self: @ContractState) -> ContractAddress {
            self.private_credit_agent.read()
        }

        fn set_strk20_privacy_pool(
            ref self: ContractState,
            privacy_pool: ContractAddress,
        ) {
            self.oapp_core._assert_only_owner();
            assert(privacy_pool.into() != 0, 'zero privacy pool');
            let previous_pool = self.strk20_privacy_pool.read();
            self.strk20_privacy_pool.write(privacy_pool);
            self.emit(Strk20PrivacyPoolChanged { previous_pool, new_pool: privacy_pool });
        }

        fn strk20_privacy_pool(self: @ContractState) -> ContractAddress {
            self.strk20_privacy_pool.read()
        }

        /// Quote the callback path used by the official STRK20 Wallet API.
        /// The recipient is explicit because the STRK20 pool, not the user wallet,
        /// is the caller during `privacy_invoke`.
        fn quote_strk20_private_swap(
            self: @ContractState,
            operation_id: Bytes32,
            input_asset_id: Bytes32,
            output_asset_id: Bytes32,
            amount_in: u128,
            min_amount_out: u128,
            pool_id: Bytes32,
            route_id: Bytes32,
            deadline: u64,
            recipient: ContractAddress,
            options: ByteArray,
        ) -> MessagingFee {
            let input_representation = self.representations.entry(input_asset_id).read();
            let output_representation = self.representations.entry(output_asset_id).read();
            let recipient_felt: felt252 = recipient.into();
            let recipient_word: u256 = recipient_felt.into();
            let message = private_swap_message(
                SWAP_REQUEST_MESSAGE_KIND,
                operation_id,
                input_asset_id,
                output_asset_id,
                input_representation,
                output_representation,
                amount_in,
                min_amount_out,
                recipient_word,
                pool_id,
                route_id,
                deadline,
            );
            self.oapp_core._quote(ROBINHOOD_EID, message, options, false)
        }

        /// Called only by the configured STRK20 privacy pool as the final action
        /// in a proof-validated STRK20 transaction. The pool consumes the private
        /// note/nullifier and withdraws NullToken A to this OApp before invoking
        /// this callback. Nullpools therefore does not parse or invent STRK20
        /// proof data; the official privacy pool is the proof verifier.
        fn privacy_invoke(
            ref self: ContractState,
            operation_id: Bytes32,
            input_asset_id: Bytes32,
            output_asset_id: Bytes32,
            amount_in: u128,
            min_amount_out: u128,
            pool_id: Bytes32,
            route_id: Bytes32,
            deadline: u64,
            recipient: ContractAddress,
            options: ByteArray,
            fee: MessagingFee,
            refund_address: ContractAddress,
        ) -> Span<OpenNoteDeposit> {
            assert(get_caller_address() == self.strk20_privacy_pool.read(), 'only STRK20 pool');
            assert(!self.paused.read(), 'paused');
            assert(operation_id.value != 0, 'zero operation');
            assert(input_asset_id != output_asset_id, 'same asset');
            assert(amount_in > 0 && min_amount_out > 0, 'zero amount');
            assert(pool_id.value != 0, 'zero pool');
            assert(deadline > get_block_timestamp(), 'expired request');
            assert(recipient.into() != 0, 'zero recipient');
            assert(refund_address == recipient, 'refund recipient mismatch');
            assert(
                route_id.value == 0 || route_id.value == KYBER_ROUTE_ID
                    || route_id.value == MATCHA_ROUTE_ID,
                'unsupported route',
            );
            assert(
                self.outbound_swap_statuses.entry(operation_id).read() == 0
                    && !self.processed_deposits.entry(operation_id).read()
                    && !self.processed_swap_settlements.entry(operation_id).read(),
                'operation replay',
            );
            assert(self.asset_active.entry(input_asset_id).read(), 'input asset inactive');
            assert(self.asset_active.entry(output_asset_id).read(), 'output asset inactive');
            assert(fee.lz_token_fee == 0, 'lz token fee unsupported');

            let input_representation = self.representations.entry(input_asset_id).read();
            let output_representation = self.representations.entry(output_asset_id).read();
            assert(input_representation.value != 0, 'unknown input asset');
            assert(output_representation.value != 0, 'unknown output asset');
            let input_token_address: ContractAddress =
                representation_address(input_representation.value).expect('invalid input token');
            let input_token = IERC20Dispatcher { contract_address: input_token_address };
            let oapp_address = starknet::get_contract_address();

            // The STRK20 pool has already withdrawn the proof-validated token amount.
            // The NullToken minter burns only the amount held by this adapter, so
            // an LZ send failure reverts the burn and the entire STRK20 transaction.
            assert(
                input_token.balance_of(oapp_address) >= amount_in.into(),
                'STRK20 input not received',
            );

            self.outbound_swap_statuses
                .entry(operation_id)
                .write(SWAP_STATUS_REQUESTED);
            self.outbound_swap_input_assets.entry(operation_id).write(input_asset_id);
            self.outbound_swap_output_assets.entry(operation_id).write(output_asset_id);
            self.outbound_swap_input_amounts.entry(operation_id).write(amount_in);
            self.outbound_swap_min_outputs.entry(operation_id).write(min_amount_out);
            self.outbound_swap_recipients.entry(operation_id).write(recipient);
            self.outbound_swap_pool_ids.entry(operation_id).write(pool_id);
            self.outbound_swap_route_ids.entry(operation_id).write(route_id);
            self.outbound_swap_deadlines.entry(operation_id).write(deadline);

            let null_token = INullTokenDispatcher { contract_address: input_token_address };
            null_token.burn_adapter_balance(amount_in.into());

            let recipient_felt: felt252 = recipient.into();
            let recipient_word: u256 = recipient_felt.into();
            let message = private_swap_message(
                SWAP_REQUEST_MESSAGE_KIND,
                operation_id,
                input_asset_id,
                output_asset_id,
                input_representation,
                output_representation,
                amount_in,
                min_amount_out,
                recipient_word,
                pool_id,
                route_id,
                deadline,
            );
            let receipt = self.oapp_core._lz_send(
                oapp_address, ROBINHOOD_EID, message, options, fee, refund_address,
            );
            self.emit(PrivateSwapRequested {
                operation_id,
                account: recipient,
                input_asset_id,
                output_asset_id,
                amount_in,
                min_amount_out,
                pool_id,
                route_id,
                deadline,
                layerzero_guid: receipt.guid,
            });
            array![].span()
        }

        fn private_swap_status(self: @ContractState, operation_id: Bytes32) -> u8 {
            self.outbound_swap_statuses.entry(operation_id).read()
        }

        fn quote_private_swap(
            self: @ContractState,
            operation_id: Bytes32,
            input_asset_id: Bytes32,
            output_asset_id: Bytes32,
            amount_in: u128,
            min_amount_out: u128,
            pool_id: Bytes32,
            route_id: Bytes32,
            deadline: u64,
            options: ByteArray,
        ) -> MessagingFee {
            let input_representation = self.representations.entry(input_asset_id).read();
            let output_representation = self.representations.entry(output_asset_id).read();
            let caller = get_caller_address();
            let caller_felt: felt252 = caller.into();
            let recipient_word: u256 = caller_felt.into();
            let message = private_swap_message(
                SWAP_REQUEST_MESSAGE_KIND,
                operation_id,
                input_asset_id,
                output_asset_id,
                input_representation,
                output_representation,
                amount_in,
                min_amount_out,
                recipient_word,
                pool_id,
                route_id,
                deadline,
            );
            self.oapp_core._quote(ROBINHOOD_EID, message, options, false)
        }

        fn quote_private_swap_cancel(
            self: @ContractState,
            operation_id: Bytes32,
            options: ByteArray,
        ) -> MessagingFee {
            assert(
                self.outbound_swap_statuses.entry(operation_id).read() == SWAP_STATUS_REQUESTED,
                'swap not cancellable',
            );
            assert(
                self.outbound_swap_recipients.entry(operation_id).read() == get_caller_address(),
                'wrong swap account',
            );
            let input_asset_id = self.outbound_swap_input_assets.entry(operation_id).read();
            let output_asset_id = self.outbound_swap_output_assets.entry(operation_id).read();
            let recipient = self.outbound_swap_recipients.entry(operation_id).read();
            let recipient_felt: felt252 = recipient.into();
            let recipient_word: u256 = recipient_felt.into();
            let message = private_swap_message(
                SWAP_CANCEL_MESSAGE_KIND,
                operation_id,
                input_asset_id,
                output_asset_id,
                self.representations.entry(input_asset_id).read(),
                self.representations.entry(output_asset_id).read(),
                self.outbound_swap_input_amounts.entry(operation_id).read(),
                self.outbound_swap_min_outputs.entry(operation_id).read(),
                recipient_word,
                self.outbound_swap_pool_ids.entry(operation_id).read(),
                self.outbound_swap_route_ids.entry(operation_id).read(),
                self.outbound_swap_deadlines.entry(operation_id).read(),
            );
            self.oapp_core._quote(ROBINHOOD_EID, message, options, false)
        }

        fn cancel_private_swap(
            ref self: ContractState,
            operation_id: Bytes32,
            options: ByteArray,
            fee: MessagingFee,
            refund_address: ContractAddress,
        ) -> MessageReceipt {
            let caller = get_caller_address();
            assert(
                self.outbound_swap_statuses.entry(operation_id).read() == SWAP_STATUS_REQUESTED,
                'swap not cancellable',
            );
            assert(
                self.outbound_swap_recipients.entry(operation_id).read() == caller,
                'wrong swap account',
            );
            let deadline = self.outbound_swap_deadlines.entry(operation_id).read();
            assert(get_block_timestamp() >= deadline, 'swap not expired');
            assert(refund_address.into() != 0, 'zero refund address');

            let input_asset_id = self.outbound_swap_input_assets.entry(operation_id).read();
            let output_asset_id = self.outbound_swap_output_assets.entry(operation_id).read();
            let caller_felt: felt252 = caller.into();
            let recipient_word: u256 = caller_felt.into();
            let message = private_swap_message(
                SWAP_CANCEL_MESSAGE_KIND,
                operation_id,
                input_asset_id,
                output_asset_id,
                self.representations.entry(input_asset_id).read(),
                self.representations.entry(output_asset_id).read(),
                self.outbound_swap_input_amounts.entry(operation_id).read(),
                self.outbound_swap_min_outputs.entry(operation_id).read(),
                recipient_word,
                self.outbound_swap_pool_ids.entry(operation_id).read(),
                self.outbound_swap_route_ids.entry(operation_id).read(),
                deadline,
            );
            assert(fee.lz_token_fee == 0, 'lz token fee unsupported');
            self.outbound_swap_statuses
                .entry(operation_id)
                .write(SWAP_STATUS_CANCEL_SENT);
            let receipt = self.oapp_core._lz_send(
                caller, ROBINHOOD_EID, message, options, fee, refund_address,
            );
            self.emit(PrivateSwapCancellationSent {
                operation_id,
                account: caller,
                layerzero_guid: receipt.guid,
            });
            receipt
        }

        fn confirm_private_credit(
            ref self: ContractState,
            operation_id: Bytes32,
            credit_transaction: Bytes32,
        ) {
            // The STRK20 wallet owns the proof and note lifecycle. Its Wallet API
            // does not expose a note commitment. The configured credit agent must
            // verify the accepted-L1 Starknet receipt and exact STRK20 Deposit
            // event off-chain before calling this function.
            assert(
                get_caller_address() == self.private_credit_agent.read(),
                'only credit agent',
            );
            assert(credit_transaction.value != 0, 'zero credit transaction');
            assert(
                self.settlement_statuses.entry(operation_id).read()
                    == SETTLEMENT_STATUS_NULLTOKEN_MINTED_PENDING_STRK20,
                'private credit not pending',
            );

            let recipient = self.settlement_recipients.entry(operation_id).read();
            let representation = self.settlement_representations.entry(operation_id).read();
            let amount = self.settlement_amounts.entry(operation_id).read();
            assert(recipient.into() != 0, 'missing settlement recipient');
            assert(representation.value != 0, 'missing settlement token');
            assert(amount > 0, 'missing settlement amount');

            let settlement_kind = self.settlement_message_kinds.entry(operation_id).read();
            if settlement_kind == SWAP_SETTLEMENT_MESSAGE_KIND {
                assert(
                    self.outbound_swap_statuses.entry(operation_id).read()
                        == SWAP_STATUS_OUTPUT_PENDING_CREDIT,
                    'swap output not pending',
                );
                self.outbound_swap_statuses
                    .entry(operation_id)
                    .write(SWAP_STATUS_COMPLETED);
            } else if settlement_kind == SWAP_REFUND_MESSAGE_KIND {
                assert(
                    self.outbound_swap_statuses.entry(operation_id).read()
                        == SWAP_STATUS_REFUND_PENDING_CREDIT,
                    'swap refund not pending',
                );
                self.outbound_swap_statuses
                    .entry(operation_id)
                    .write(SWAP_STATUS_REFUNDED);
            }

            self.settlement_credit_transactions.entry(operation_id).write(credit_transaction);
            self.settlement_statuses
                .entry(operation_id)
                .write(SETTLEMENT_STATUS_STRK20_PRIVATE_CREDIT_CONFIRMED);
            self.emit(PrivateCreditConfirmed {
                operation_id,
                recipient,
                representation,
                amount,
                credit_transaction,
            });
        }

        fn private_credit_transaction(self: @ContractState, operation_id: Bytes32) -> Bytes32 {
            self.settlement_credit_transactions.entry(operation_id).read()
        }

        fn asset_registrar(self: @ContractState) -> ContractAddress {
            self.asset_registrar.read()
        }

        fn register_asset(
            ref self: ContractState,
            asset_id: Bytes32,
            original_token: Bytes32,
            name: ByteArray,
            symbol: ByteArray,
            decimals: u8,
        ) -> Bytes32 {
            assert(get_caller_address() == self.asset_registrar.read(), 'only registrar');
            assert(asset_id.value != 0, 'zero asset id');
            assert(self.null_token_factory.read().into() != 0, 'factory not configured');
            assert(decimals <= 77, 'invalid decimals');

            let existing_representation = self.representations.entry(asset_id).read();
            if existing_representation.value != 0 {
                assert(
                    self.source_tokens.entry(asset_id).read() == original_token,
                    'source mismatch',
                );
                assert(self.asset_decimals.entry(asset_id).read() == decimals, 'decimals mismatch');
                return existing_representation;
            }

            let factory = INullTokenFactoryDispatcher {
                contract_address: self.null_token_factory.read(),
            };
            let token_address = factory.register_or_deploy(
                asset_id, ROBINHOOD_CHAIN_ID, original_token, name, symbol, decimals,
            );
            let token_address_felt: felt252 = token_address.into();
            let representation = Bytes32 { value: token_address_felt.into() };
            self.representations.entry(asset_id).write(representation);
            self.source_tokens.entry(asset_id).write(original_token);
            self.asset_decimals.entry(asset_id).write(decimals);
            self.asset_active.entry(asset_id).write(true);
            self.emit(AssetConfigured { asset_id, original_token, representation, decimals });
            representation
        }

        fn set_asset_active(ref self: ContractState, asset_id: Bytes32, active: bool) {
            self.oapp_core._assert_only_owner();
            assert(self.representations.entry(asset_id).read().value != 0, 'unknown asset');
            self.asset_active.entry(asset_id).write(active);
        }

        fn set_paused(ref self: ContractState, paused: bool) {
            self.oapp_core._assert_only_owner();
            self.paused.write(paused);
            self.emit(PausedChanged { paused });
        }

        fn upgrade(ref self: ContractState, new_class_hash: ClassHash) {
            self.ownable.assert_only_owner();
            assert(new_class_hash.is_non_zero(), 'zero class hash');
            replace_class_syscall(new_class_hash).unwrap_syscall();
            self.emit(Upgraded { class_hash: new_class_hash });
        }

        fn get_asset(self: @ContractState, asset_id: Bytes32) -> (Bytes32, Bytes32, u8) {
            (
                self.source_tokens.entry(asset_id).read(),
                self.representations.entry(asset_id).read(),
                self.asset_decimals.entry(asset_id).read(),
            )
        }

        fn is_deposit_processed(self: @ContractState, deposit_id: Bytes32) -> bool {
            self.processed_deposits.entry(deposit_id).read()
        }

        fn is_swap_settlement_processed(self: @ContractState, operation_id: Bytes32) -> bool {
            self.processed_swap_settlements.entry(operation_id).read()
        }

        fn settlement_status(self: @ContractState, operation_id: Bytes32) -> u8 {
            self.settlement_statuses.entry(operation_id).read()
        }

        fn get_settlement(self: @ContractState, operation_id: Bytes32) -> (
            u8, Bytes32, Bytes32, ContractAddress, u128,
        ) {
            (
                self.settlement_statuses.entry(operation_id).read(),
                self.settlement_assets.entry(operation_id).read(),
                self.settlement_representations.entry(operation_id).read(),
                self.settlement_recipients.entry(operation_id).read(),
                self.settlement_amounts.entry(operation_id).read(),
            )
        }

        fn is_guid_processed(self: @ContractState, guid: Bytes32) -> bool {
            self.processed_guids.entry(guid).read()
        }

        fn is_paused(self: @ContractState) -> bool {
            self.paused.read()
        }

        fn is_asset_active(self: @ContractState, asset_id: Bytes32) -> bool {
            self.asset_active.entry(asset_id).read()
        }
    }

    #[starknet::interface]
    pub trait INullpoolsOApp<TContractState> {
        fn set_null_token_factory(ref self: TContractState, factory: ContractAddress);
        fn null_token_factory(self: @TContractState) -> ContractAddress;
        fn set_asset_registrar(ref self: TContractState, registrar: ContractAddress);
        fn set_private_credit_agent(ref self: TContractState, agent: ContractAddress);
        fn asset_registrar(self: @TContractState) -> ContractAddress;
        fn private_credit_agent(self: @TContractState) -> ContractAddress;
        fn set_strk20_privacy_pool(ref self: TContractState, privacy_pool: ContractAddress);
        fn strk20_privacy_pool(self: @TContractState) -> ContractAddress;
        fn quote_strk20_private_swap(
            self: @TContractState,
            operation_id: Bytes32,
            input_asset_id: Bytes32,
            output_asset_id: Bytes32,
            amount_in: u128,
            min_amount_out: u128,
            pool_id: Bytes32,
            route_id: Bytes32,
            deadline: u64,
            recipient: ContractAddress,
            options: ByteArray,
        ) -> MessagingFee;
        fn privacy_invoke(
            ref self: TContractState,
            operation_id: Bytes32,
            input_asset_id: Bytes32,
            output_asset_id: Bytes32,
            amount_in: u128,
            min_amount_out: u128,
            pool_id: Bytes32,
            route_id: Bytes32,
            deadline: u64,
            recipient: ContractAddress,
            options: ByteArray,
            fee: MessagingFee,
            refund_address: ContractAddress,
        ) -> Span<OpenNoteDeposit>;
        fn private_swap_status(self: @TContractState, operation_id: Bytes32) -> u8;
        fn quote_private_swap(
            self: @TContractState,
            operation_id: Bytes32,
            input_asset_id: Bytes32,
            output_asset_id: Bytes32,
            amount_in: u128,
            min_amount_out: u128,
            pool_id: Bytes32,
            route_id: Bytes32,
            deadline: u64,
            options: ByteArray,
        ) -> MessagingFee;
        fn quote_private_swap_cancel(
            self: @TContractState,
            operation_id: Bytes32,
            options: ByteArray,
        ) -> MessagingFee;
        fn cancel_private_swap(
            ref self: TContractState,
            operation_id: Bytes32,
            options: ByteArray,
            fee: MessagingFee,
            refund_address: ContractAddress,
        ) -> MessageReceipt;
        fn confirm_private_credit(
            ref self: TContractState,
            operation_id: Bytes32,
            credit_transaction: Bytes32,
        );
        fn private_credit_transaction(self: @TContractState, operation_id: Bytes32) -> Bytes32;
        fn register_asset(
            ref self: TContractState,
            asset_id: Bytes32,
            original_token: Bytes32,
            name: ByteArray,
            symbol: ByteArray,
            decimals: u8,
        ) -> Bytes32;
        fn set_asset_active(ref self: TContractState, asset_id: Bytes32, active: bool);
        fn set_paused(ref self: TContractState, paused: bool);
        fn upgrade(ref self: TContractState, new_class_hash: ClassHash);
        fn get_asset(self: @TContractState, asset_id: Bytes32) -> (Bytes32, Bytes32, u8);
        fn is_deposit_processed(self: @TContractState, deposit_id: Bytes32) -> bool;
        fn is_swap_settlement_processed(self: @TContractState, operation_id: Bytes32) -> bool;
        fn settlement_status(self: @TContractState, operation_id: Bytes32) -> u8;
        fn get_settlement(self: @TContractState, operation_id: Bytes32) -> (
            u8, Bytes32, Bytes32, ContractAddress, u128,
        );
        fn is_guid_processed(self: @TContractState, guid: Bytes32) -> bool;
        fn is_paused(self: @TContractState) -> bool;
        fn is_asset_active(self: @TContractState, asset_id: Bytes32) -> bool;
    }

    impl OAppHooks of OAppCoreComponent::OAppHooks<ContractState> {
        fn _lz_receive(
            ref self: OAppCoreComponent::ComponentState<ContractState>,
            origin: Origin,
            guid: Bytes32,
            message: ByteArray,
            executor: ContractAddress,
            extra_data: ByteArray,
            value: u256,
        ) {
            let mut contract = self.get_contract_mut();
            assert(!contract.paused.read(), 'paused');
            assert(origin.src_eid == ROBINHOOD_EID, 'wrong source eid');
            assert(message.len() == MESSAGE_LENGTH, 'wrong message length');

            let (_, version) = message.read_u8(31);
            let (_, kind) = message.read_u8(63);
            let (_, deposit_id_value) = message.read_u256(64);
            let (_, source_chain_id) = message.read_u256(96);
            let (_, source_eid) = message.read_u32(156);
            let (_, destination_eid) = message.read_u32(188);
            let (_, asset_id_value) = message.read_u256(192);
            let (_, source_token_value) = message.read_u256(224);
            let (_, representation_value) = message.read_u256(256);
            let (_, amount) = message.read_u128(304);
            let (_, recipient_value) = message.read_u256(320);

            assert(version == DEPOSIT_MESSAGE_VERSION, 'wrong version');
            assert(
                kind == DEPOSIT_MESSAGE_KIND || kind == SWAP_SETTLEMENT_MESSAGE_KIND
                    || kind == SWAP_REFUND_MESSAGE_KIND,
                'wrong message kind',
            );
            assert(source_chain_id == ROBINHOOD_CHAIN_ID, 'wrong source chain');
            assert(source_eid == ROBINHOOD_EID, 'wrong source eid');
            assert(destination_eid == STARKNET_EID, 'wrong destination eid');
            assert(amount > 0, 'zero amount');
            assert(recipient_value != 0, 'invalid recipient');

            let deposit_id = Bytes32 { value: deposit_id_value };
            let asset_id = Bytes32 { value: asset_id_value };
            let representation = Bytes32 { value: representation_value };
            let source_token = Bytes32 { value: source_token_value };
            let recipient: ContractAddress = representation_address(recipient_value)
                .expect('invalid recipient');
            let configured_representation = contract.representations.entry(asset_id).read();
            assert(configured_representation.value != 0, 'unregistered asset');
            assert(contract.asset_active.entry(asset_id).read(), 'asset inactive');
            assert(configured_representation == representation, 'representation mismatch');
            assert(
                contract.source_tokens.entry(asset_id).read() == source_token,
                'source token mismatch',
            );
            assert(
                !contract.processed_deposits.entry(deposit_id).read()
                    && !contract.processed_swap_settlements.entry(deposit_id).read(),
                'operation replay',
            );
            assert(!contract.processed_guids.entry(guid).read(), 'guid replay');

            if kind == DEPOSIT_MESSAGE_KIND {
                assert(
                    contract.outbound_swap_statuses.entry(deposit_id).read() == 0,
                    'operation replay',
                );
            } else {
                let swap_status = contract.outbound_swap_statuses.entry(deposit_id).read();
                assert(
                    swap_status == SWAP_STATUS_REQUESTED
                        || swap_status == SWAP_STATUS_CANCEL_SENT,
                    'unknown private swap',
                );
                let expected_recipient =
                    contract.outbound_swap_recipients.entry(deposit_id).read();
                assert(recipient == expected_recipient, 'swap recipient mismatch');
                if kind == SWAP_SETTLEMENT_MESSAGE_KIND {
                    assert(
                        asset_id == contract.outbound_swap_output_assets.entry(deposit_id).read(),
                        'swap output asset mismatch',
                    );
                    assert(
                        amount >= contract.outbound_swap_min_outputs.entry(deposit_id).read(),
                        'swap output below minimum',
                    );
                    contract.outbound_swap_statuses
                        .entry(deposit_id)
                        .write(SWAP_STATUS_OUTPUT_PENDING_CREDIT);
                } else {
                    assert(
                        asset_id == contract.outbound_swap_input_assets.entry(deposit_id).read(),
                        'swap refund asset mismatch',
                    );
                    assert(
                        amount == contract.outbound_swap_input_amounts.entry(deposit_id).read(),
                        'swap refund amount mismatch',
                    );
                    contract.outbound_swap_statuses
                        .entry(deposit_id)
                        .write(SWAP_STATUS_REFUND_PENDING_CREDIT);
                };
            };

            let token_address: ContractAddress =
                representation_address(configured_representation.value).expect('invalid token');
            if kind == DEPOSIT_MESSAGE_KIND {
                contract.processed_deposits.entry(deposit_id).write(true);
            } else {
                contract.processed_swap_settlements.entry(deposit_id).write(true);
            }
            contract.processed_guids.entry(guid).write(true);
            contract.settlement_message_kinds.entry(deposit_id).write(kind);
            contract.settlement_statuses
                .entry(deposit_id)
                .write(SETTLEMENT_STATUS_NULLTOKEN_MINTED_PENDING_STRK20);
            contract.settlement_assets.entry(deposit_id).write(asset_id);
            contract.settlement_representations.entry(deposit_id).write(representation);
            contract.settlement_recipients.entry(deposit_id).write(recipient);
            contract.settlement_amounts.entry(deposit_id).write(amount);
            let token = INullTokenDispatcher { contract_address: token_address };
            token.mint(recipient, amount.into());
            contract.emit(NullTokenMinted {
                operation_id: deposit_id,
                asset_id,
                representation,
                recipient,
                amount,
                guid,
            });
            contract.emit(PrivateCreditPending {
                operation_id: deposit_id,
                recipient,
                representation,
                amount,
            });
        }
    }

    fn private_swap_message(
        message_kind: u8,
        operation_id: Bytes32,
        input_asset_id: Bytes32,
        output_asset_id: Bytes32,
        input_representation: Bytes32,
        output_representation: Bytes32,
        amount_in: u128,
        min_amount_out: u128,
        recipient_word: u256,
        pool_id: Bytes32,
        route_id: Bytes32,
        deadline: u64,
    ) -> ByteArray {
        let mut message: ByteArray = "";
        message.append_u256(1);
        message.append_u256(message_kind.into());
        message.append_u256(operation_id.value);
        message.append_u256(STARKNET_EID.into());
        message.append_u256(ROBINHOOD_EID.into());
        message.append_u256(STARKNET_MAINNET_CHAIN_ID);
        message.append_u256(input_asset_id.value);
        message.append_u256(output_asset_id.value);
        message.append_u256(input_representation.value);
        message.append_u256(output_representation.value);
        message.append_u256(amount_in.into());
        message.append_u256(min_amount_out.into());
        message.append_u256(recipient_word);
        message.append_u256(pool_id.value);
        message.append_u256(route_id.value);
        message.append_u256(deadline.into());
        message
    }

    fn representation_address(value: u256) -> Option<ContractAddress> {
        let bytes32 = Bytes32 { value };
        bytes32.try_into()
    }
}
