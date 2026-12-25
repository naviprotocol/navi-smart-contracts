#[test_only]
module lending_core::dynamic_calculator_preview_tests {
    use sui::clock::{Self, Clock};
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{PriceOracle};
    use lending_core::global;
    use lending_core::logic;
    use lending_core::dynamic_calculator;
    use lending_core::eth_test::{ETH_TEST};
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::storage::{Self, Storage};

    const OWNER: address = @0xA;
    const ALICE: address = @0xA1;
    const BOB: address = @0xB0;
    const NOBODY: address = @0xE0;

    const USDT: u8 = 0;                       // $1, 9 decimals
    const ETH: u8 = 1;
    const ONE: u256 = 1_000_000_000;
    const RAY: u256 = 1_000_000_000_000_000_000_000_000_000;

    // Alice supplies 800 USDT and Bob borrows 400 USDT (against 1 ETH) at index 1.0; both USDT
    // indices are then set to 1.25, so Alice holds 1000, Bob owes 500 and utilization is 50%.
    // Clock stays at 0, so no interest accrues on top.
    fun setup(scenario: &mut Scenario): Clock {
        global::init_protocol(scenario);
        test_scenario::next_tx(scenario, OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
            logic::execute_deposit_for_testing<USDT_TEST>(&clock, &mut storage, USDT, ALICE, 800 * ONE);
            logic::execute_deposit_for_testing<ETH_TEST>(&clock, &mut storage, ETH, BOB, ONE);
            logic::execute_borrow_for_testing<USDT_TEST>(&clock, &price_oracle, &mut storage, USDT, BOB, 400 * ONE);
            storage::update_state_for_testing(&mut storage, USDT, RAY * 5 / 4, RAY * 5 / 4, 0, 0);
            assert!(logic::user_collateral_balance(&mut storage, USDT, ALICE) == 1000 * ONE, 0);
            assert!(logic::user_loan_balance(&mut storage, USDT, BOB) == 500 * ONE, 1);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };
        clock
    }

    // ---- the estimate is a token amount at the current index

    #[test]
    public fun test_collateral_preview_deposit_adds_the_token_amount() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            // 1000 + 100
            assert!(dynamic_calculator::dynamic_user_collateral_balance(&clock, &mut storage, USDT, ALICE, 100 * ONE, true) == 1100 * ONE, 0);
            // withdrawing everything previews 0
            assert!(dynamic_calculator::dynamic_user_collateral_balance(&clock, &mut storage, USDT, ALICE, 1000 * ONE, false) == 0, 1);
            test_scenario::return_shared(storage);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_loan_preview_borrow_adds_the_token_amount() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            // 500 + 100
            assert!(dynamic_calculator::dynamic_user_loan_balance(&clock, &mut storage, USDT, BOB, 100 * ONE, true) == 600 * ONE, 0);
            // repaying everything previews 0
            assert!(dynamic_calculator::dynamic_user_loan_balance(&clock, &mut storage, USDT, BOB, 500 * ONE, false) == 0, 1);
            test_scenario::return_shared(storage);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_utilization_preview_uses_token_amounts() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(dynamic_calculator::dynamic_caculate_utilization(&clock, &mut storage, USDT, 0, 0, true) == RAY / 2, 0);
            // supply 1000 more: 500 / 2000
            assert!(dynamic_calculator::dynamic_caculate_utilization(&clock, &mut storage, USDT, 1000 * ONE, 0, true) == RAY / 4, 1);
            // borrow 500 more: 1000 / 1000
            assert!(dynamic_calculator::dynamic_caculate_utilization(&clock, &mut storage, USDT, 0, 500 * ONE, true) == RAY, 2);
            test_scenario::return_shared(storage);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ---- full withdraw below index 1.0 (possible after a bad-debt cut)
    // At index 0.95 a scaled balance of 1_000_000_000_010 shows as 950_000_000_010.
    const S_095: u256 = 1_000_000_000_010;
    const BALANCE_095: u256 = 950_000_000_010;

    fun setup_at_index_095(scenario: &mut Scenario): Clock {
        global::init_protocol(scenario);
        test_scenario::next_tx(scenario, OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            logic::execute_deposit_for_testing<USDT_TEST>(&clock, &mut storage, USDT, ALICE, S_095);
            storage::update_state_for_testing(&mut storage, USDT, RAY, RAY * 95 / 100, 0, 0);
            assert!(logic::user_collateral_balance(&mut storage, USDT, ALICE) == BALANCE_095, 0);
            test_scenario::return_shared(storage);
        };
        clock
    }

    #[test]
    public fun test_collateral_preview_full_withdraw_below_index_one() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup_at_index_095(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            // the whole balance previews 0
            assert!(dynamic_calculator::dynamic_user_collateral_balance(&clock, &mut storage, USDT, ALICE, BALANCE_095, false) == 0, 0);
            // more than the balance is capped at the balance, as execute_withdraw does
            assert!(dynamic_calculator::dynamic_user_collateral_balance(&clock, &mut storage, USDT, ALICE, BALANCE_095 + 1000, false) == 0, 1);
            // one unit less still leaves one unit
            assert!(dynamic_calculator::dynamic_user_collateral_balance(&clock, &mut storage, USDT, ALICE, BALANCE_095 - 1, false) == 1, 2);
            test_scenario::return_shared(storage);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ---- a decrease of an asset the user does not hold leaves the collateral set unchanged

    #[test]
    public fun test_threshold_preview_ignores_decrease_of_unheld_asset() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let (_, _, usdt_threshold) = storage::get_liquidation_factors(&mut storage, USDT);
            // Alice holds only USDT, so a withdraw preview of ETH returns the USDT threshold
            let threshold = dynamic_calculator::dynamic_liquidation_threshold(&clock, &mut storage, &price_oracle, ALICE, ETH, ONE, false);
            assert!(threshold == usdt_threshold, 0);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_threshold_preview_is_zero_without_collateral() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            // no collateral at all: 0, as logic::dynamic_liquidation_threshold returns
            let threshold = dynamic_calculator::dynamic_liquidation_threshold(&clock, &mut storage, &price_oracle, NOBODY, USDT, 0, true);
            assert!(threshold == 0, 0);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
