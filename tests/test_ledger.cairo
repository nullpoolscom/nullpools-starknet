use nullpools_ledger::ledger::{INullpoolsLedgerDispatcher, INullpoolsLedgerDispatcherTrait};
use snforge_std::{
    CheatSpan, ContractClassTrait, DeclareResultTrait, EventSpyTrait, cheat_block_timestamp, declare,
    spy_events,
};
use starknet::ContractAddress;

const NOW: u64 = 1_800_000_000;
const VAULT: felt252 = 0x66BBc195e69B756B43994E7C968c65DcAe255D1a;

fn bytes_of(len: u32) -> ByteArray {
    let mut out: ByteArray = "";
    let mut i: u32 = 0;
    while i < len {
        out.append_byte(7);
        i += 1;
    }
    out
}

fn deploy() -> (INullpoolsLedgerDispatcher, ContractAddress) {
    let class = declare("NullpoolsLedger").unwrap().contract_class();
    let (address, _) = class.deploy(@array![]).unwrap();
    cheat_block_timestamp(address, NOW, CheatSpan::Indefinite);
    (INullpoolsLedgerDispatcher { contract_address: address }, address)
}

fn submit(ledger: INullpoolsLedgerDispatcher, kind: u8, deadline: u64, route_len: u32) {
    ledger
        .submit_order(
            0x1234_u256, 4663, VAULT, kind, 99_u256, deadline, bytes_of(300), bytes_of(route_len), bytes_of(1312), bytes_of(2420),
        );
}

#[test]
fn withdraw_order_emits_one_event() {
    let (ledger, _) = deploy();
    let mut spy = spy_events();
    submit(ledger, 0, NOW + 3600, 0);
    let events = spy.get_events().events;
    assert(events.span().len() == 1, 'expected one event');
}

#[test]
fn swap_order_with_route_is_accepted() {
    let (ledger, _) = deploy();
    submit(ledger, 1, NOW + 3600, 200);
}

#[test]
#[should_panic(expected: ('order expired',))]
fn expired_order_is_rejected() {
    let (ledger, _) = deploy();
    submit(ledger, 0, NOW - 1, 0);
}

#[test]
#[should_panic(expected: ('deadline too far',))]
fn deadline_beyond_a_week_is_rejected() {
    let (ledger, _) = deploy();
    submit(ledger, 0, NOW + 604_801, 0);
}

#[test]
#[should_panic(expected: ('swap needs a route',))]
fn swap_without_route_is_rejected() {
    let (ledger, _) = deploy();
    submit(ledger, 1, NOW + 3600, 0);
}

#[test]
#[should_panic(expected: ('order has no route',))]
fn withdraw_with_route_is_rejected() {
    let (ledger, _) = deploy();
    submit(ledger, 0, NOW + 3600, 50);
}

#[test]
#[should_panic(expected: ('bad signature length',))]
fn wrong_signature_length_is_rejected() {
    let (ledger, _) = deploy();
    ledger
        .submit_order(
            1_u256, 4663, VAULT, 0, 1_u256, NOW + 3600, bytes_of(300), bytes_of(0), bytes_of(1312), bytes_of(100),
        );
}

#[test]
#[should_panic(expected: ('vault is not an address',))]
fn oversized_vault_value_is_rejected() {
    let (ledger, _) = deploy();
    ledger
        .submit_order(
            1_u256, 4663, 0x10000000000000000000000000000000000000000, 0, 1_u256, NOW + 3600, bytes_of(300), bytes_of(0), bytes_of(1312), bytes_of(2420),
        );
}

#[test]
fn register_cancel_and_report_emit_events() {
    let (ledger, _) = deploy();
    let mut spy = spy_events();
    ledger.register_account(0x1234_u256, bytes_of(1312));
    ledger.cancel_order(0x1234_u256, 4663, 99_u256, bytes_of(2420));
    ledger.report_execution(0x1234_u256, 4663, 99_u256, 0xabc_u256);
    let events = spy.get_events().events;
    assert(events.span().len() == 3, 'expected three events');
}

#[test]
fn pool_order_kinds_are_accepted_without_a_route() {
    let (ledger, _) = deploy();
    submit(ledger, 2, NOW + 3600, 0);
    submit(ledger, 3, NOW + 3600, 0);
    submit(ledger, 4, NOW + 3600, 0);
    submit(ledger, 5, NOW + 3600, 0);
    submit(ledger, 6, NOW + 3600, 0);
}

#[test]
#[should_panic(expected: ('order has no route',))]
fn pool_order_with_route_is_rejected() {
    let (ledger, _) = deploy();
    submit(ledger, 3, NOW + 3600, 50);
}

#[test]
#[should_panic(expected: ('unknown order kind',))]
fn kind_above_claim_fees_is_rejected() {
    let (ledger, _) = deploy();
    submit(ledger, 7, NOW + 3600, 0);
}
