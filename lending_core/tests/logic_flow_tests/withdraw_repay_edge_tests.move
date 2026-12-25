// Edge behaviors of the deposit / withdraw / borrow / repay flows:
// withdraw-amount capping, the <=1000-unit dust sweep, the exact LTV
// borrow boundary, and repayment refunds. All at timestamp 0 so indexes
// are RAY and scaled storage balances equal normalized amounts.
#[test_only]
module lending_core::withdraw_repay_edge_tests {
    use std::vector;
    use sui::clock;
    use sui::coin::{Self, Coin};
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{PriceOracle};
    use lending_core::global;
    use lending_core::logic;
    use lending_core::pool::{Pool};
    use lending_core::storage::{Self, Storage};
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::base_lending_tests::{Self};

    const OWNER: address = @0xA;
    const USER: address = @0xE1;

    const USDT_ASSET: u8 = 0;
    const USDC_ASSET: u8 = 3;

    #[test_only]
    fun deposit<T>(scenario: &mut Scenario, user: address, asset: u8, amount: u64) {
        test_scenario::next_tx(scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<T>>(scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(scenario));
            let deposit_coin = coin::mint_for_testing<T>(amount, test_scenario::ctx(scenario));
            base_lending_tests::base_deposit_for_testing(scenario, &clock, &mut pool, deposit_coin, asset, amount);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };
    }

    #[test_only]
    fun withdraw<T>(scenario: &mut Scenario, user: address, asset: u8, amount: u64) {
        test_scenario::next_tx(scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<T>>(scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(scenario));
            base_lending_tests::base_withdraw_for_testing(scenario, &clock, &mut pool, asset, amount);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };
    }

    // Requesting more than the position holds withdraws exactly the position
    #[test]
    public fun test_withdraw_request_above_balance_caps_to_balance() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        deposit<USDT_TEST>(&mut scenario, OWNER, USDT_ASSET, 10000_000000);
        deposit<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 5000_000000);

        withdraw<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 8000_000000);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let withdrawn = test_scenario::take_from_sender<Coin<USDT_TEST>>(&scenario);
            assert!(coin::value(&withdrawn) == 5000_000000, 0);

            let (supply, _) = storage::get_user_balance(&mut storage, USDT_ASSET, USER);
            assert!(supply == 0, 1);
            let (collaterals, _) = storage::get_user_assets(&storage, USER);
            assert!(vector::length(&collaterals) == 0, 2);

            test_scenario::return_to_sender(&scenario, withdrawn);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // Withdrawing all but exactly 1000 normalized units (1e-6 USDT, below one
    // token unit) sweeps the remainder into the treasury and closes the
    // collateral position
    #[test]
    public fun test_withdraw_dust_swept_to_treasury() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        deposit<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 5000_000000);

        // 4999.999999 of 5000: leaves 1000 normalized units behind
        withdraw<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 4999_999999);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let withdrawn = test_scenario::take_from_sender<Coin<USDT_TEST>>(&scenario);
            assert!(coin::value(&withdrawn) == 4999_999999, 0);

            // Dust went to the treasury and the user left the collateral list
            assert!(storage::get_treasury_balance(&storage, USDT_ASSET) == 1000, 1);
            let (collaterals, _) = storage::get_user_assets(&storage, USER);
            assert!(vector::length(&collaterals) == 0, 2);

            // The dust leaves the user's balance entry, and total_supply equals
            // user (0) + treasury (1000)
            let (supply, _) = storage::get_user_balance(&mut storage, USDT_ASSET, USER);
            assert!(supply == 0, 3);
            let (total_supply, _) = storage::get_total_supply(&mut storage, USDT_ASSET);
            assert!(total_supply == 1000, 4);

            test_scenario::return_to_sender(&scenario, withdrawn);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // One token unit more left behind (2000 normalized units) is above the
    // dust threshold: nothing is swept and the position stays open
    #[test]
    public fun test_withdraw_leaving_above_dust_threshold_keeps_position() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        deposit<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 5000_000000);

        withdraw<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 4999_999998);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let withdrawn = test_scenario::take_from_sender<Coin<USDT_TEST>>(&scenario);
            assert!(coin::value(&withdrawn) == 4999_999998, 0);

            assert!(storage::get_treasury_balance(&storage, USDT_ASSET) == 0, 1);
            let (collaterals, _) = storage::get_user_assets(&storage, USER);
            assert!(vector::contains(&collaterals, &USDT_ASSET), 2);
            let (supply, _) = storage::get_user_balance(&mut storage, USDT_ASSET, USER);
            assert!(supply == 2000, 3);

            test_scenario::return_to_sender(&scenario, withdrawn);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // With 10000 USDT collateral at 80% LTV the borrow limit is exactly
    // 8000 USDC: borrowing it succeeds and lands the health factor at
    // precisely lt/ltv = 0.85/0.80 = 1.0625
    #[test]
    public fun test_borrow_at_exact_ltv_limit() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        deposit<USDC_TEST>(&mut scenario, OWNER, USDC_ASSET, 20000_000000);
        deposit<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 10000_000000);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            base_lending_tests::base_borrow_for_testing(&mut scenario, &clock, &mut pool, USDC_ASSET, 8000_000000);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            assert!(logic::user_loan_balance(&mut storage, USDC_ASSET, USER) == 8000_000000000, 0);
            assert!(logic::user_health_factor(&clock, &mut storage, &price_oracle, USER) == 1062500000000000000000000000, 1);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // One token unit above the limit must be rejected as unhealthy
    #[test]
    #[expected_failure(abort_code = 1600, location = lending_core::logic)]
    public fun test_borrow_one_unit_above_ltv_limit_rejected() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        deposit<USDC_TEST>(&mut scenario, OWNER, USDC_ASSET, 20000_000000);
        deposit<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 10000_000000);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            base_lending_tests::base_borrow_for_testing(&mut scenario, &clock, &mut pool, USDC_ASSET, 8000_000001);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::end(scenario);
    }

    // A user with no collateral at all cannot borrow (zero average LTV)
    #[test]
    #[expected_failure(abort_code = 1603, location = lending_core::logic)]
    public fun test_borrow_without_collateral_rejected() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        deposit<USDC_TEST>(&mut scenario, OWNER, USDC_ASSET, 20000_000000);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            base_lending_tests::base_borrow_for_testing(&mut scenario, &clock, &mut pool, USDC_ASSET, 100_000000);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::end(scenario);
    }

    // Overpaying a debt refunds the difference exactly and closes the loan
    #[test]
    public fun test_repay_excess_refunded_exactly() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        deposit<USDC_TEST>(&mut scenario, OWNER, USDC_ASSET, 20000_000000);
        deposit<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 10000_000000);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            base_lending_tests::base_borrow_for_testing(&mut scenario, &clock, &mut pool, USDC_ASSET, 4000_000000);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let repay_coin = coin::mint_for_testing<USDC_TEST>(5000_000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_repay_for_testing(&mut scenario, &clock, &mut pool, repay_coin, USDC_ASSET, 5000_000000);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // The borrowed 4000 came in one coin, the refund in another:
            // the most recent USDC coin is the 1000 refund
            let refund = test_scenario::take_from_sender<Coin<USDC_TEST>>(&scenario);
            assert!(coin::value(&refund) == 1000_000000, 0);

            assert!(logic::user_loan_balance(&mut storage, USDC_ASSET, USER) == 0, 1);
            let (_, loans) = storage::get_user_assets(&storage, USER);
            assert!(vector::length(&loans) == 0, 2);

            test_scenario::return_to_sender(&scenario, refund);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // A partial repayment reduces the debt one-to-one and keeps the loan open
    #[test]
    public fun test_partial_repay_keeps_loan_open() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        deposit<USDC_TEST>(&mut scenario, OWNER, USDC_ASSET, 20000_000000);
        deposit<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 10000_000000);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            base_lending_tests::base_borrow_for_testing(&mut scenario, &clock, &mut pool, USDC_ASSET, 4000_000000);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let repay_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_repay_for_testing(&mut scenario, &clock, &mut pool, repay_coin, USDC_ASSET, 1000_000000);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            assert!(logic::user_loan_balance(&mut storage, USDC_ASSET, USER) == 3000_000000000, 0);
            let (_, loans) = storage::get_user_assets(&storage, USER);
            assert!(vector::contains(&loans, &USDC_ASSET), 1);

            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // A withdrawal of less than one coin unit is rejected
    #[test]
    #[expected_failure(abort_code = 1601, location = lending_core::lending)]
    public fun test_withdraw_below_one_coin_unit_rejected() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        deposit<USDT_TEST>(&mut scenario, OWNER, USDT_ASSET, 1000_000000);
        deposit<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 5000_000000);

        // The position holds half of one USDT unit
        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            logic::decrease_supply_balance_for_testing(&mut storage, USDT_ASSET, USER, 5000_000000_000 - 500);
            let (supply, _) = storage::get_user_balance(&mut storage, USDT_ASSET, USER);
            assert!(supply == 500, 0);
            test_scenario::return_shared(storage);
        };

        withdraw<USDT_TEST>(&mut scenario, USER, USDT_ASSET, 1);

        test_scenario::end(scenario);
    }
}
