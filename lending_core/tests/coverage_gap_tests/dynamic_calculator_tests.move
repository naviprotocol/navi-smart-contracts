#[test_only]
module lending_core::dynamic_calculator_gap_tests {
    use sui::clock;
    use sui::coin;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{PriceOracle};
    use lending_core::global;
    use lending_core::pool::{Pool};
    use lending_core::storage::{Storage};
    use lending_core::dynamic_calculator;
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::base_lending_tests::{Self};

    const OWNER: address = @0xA;

    const RAY: u256 = 1_000000000_000000000_000000000;

    // Reserve parameters of USDT (asset 0) in global::init_protocol:
    // base_rate: 0%, optimal_utilization: 80%, multiplier: 5%,
    // jump_rate_multiplier: 109%, reserve_factor: 7%, liquidation_threshold: 85%
    const USDT_ASSET: u8 = 0;
    const USDC_ASSET: u8 = 3;

    // USDT_TEST / USDC_TEST have 6 decimals; the protocol normalizes balances to 9 decimals.
    const DEPOSIT_AMOUNT: u64 = 10000_000000;    // 10000 USDT in token units (6 decimals)
    const BORROW_AMOUNT: u64 = 4000_000000;      // 4000 USDT -> utilization 40%
    const DEPOSIT_NORMAL: u256 = 10000_000000000; // 10000 USDT in normalized units (9 decimals)
    const BORROW_NORMAL: u256 = 4000_000000000;   // 4000 USDT in normalized units

    // OWNER deposits 10000 USDT and borrows 4000 USDT, all at timestamp 0
    #[test_only]
    fun setup_with_position(scenario: &mut Scenario) {
        global::init_protocol(scenario);

        test_scenario::next_tx(scenario, OWNER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(scenario));

            let deposit_coin = coin::mint_for_testing<USDT_TEST>(DEPOSIT_AMOUNT, test_scenario::ctx(scenario));
            base_lending_tests::base_deposit_for_testing(scenario, &clock, &mut pool, deposit_coin, USDT_ASSET, DEPOSIT_AMOUNT);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(scenario, OWNER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(scenario));

            base_lending_tests::base_borrow_for_testing(scenario, &clock, &mut pool, USDT_ASSET, BORROW_AMOUNT);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };
    }

    #[test]
    public fun test_dynamic_utilization_all_branches() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // No estimate: 4000 / 10000 = 40%
            let util = dynamic_calculator::dynamic_caculate_utilization(&clock, &mut storage, USDT_ASSET, 0, 0, true);
            assert!(util == 400000000000000000000000000, 0);

            // Estimate supply +10000: 4000 / 20000 = 20%
            let util = dynamic_calculator::dynamic_caculate_utilization(&clock, &mut storage, USDT_ASSET, DEPOSIT_NORMAL, 0, true);
            assert!(util == 200000000000000000000000000, 1);

            // Estimate supply -5000: 4000 / 5000 = 80%
            let util = dynamic_calculator::dynamic_caculate_utilization(&clock, &mut storage, USDT_ASSET, 5000_000000000, 0, false);
            assert!(util == 800000000000000000000000000, 2);

            // Estimate borrow +4000: 8000 / 10000 = 80%
            let util = dynamic_calculator::dynamic_caculate_utilization(&clock, &mut storage, USDT_ASSET, 0, BORROW_NORMAL, true);
            assert!(util == 800000000000000000000000000, 3);

            // Estimate borrow -4000: 0 / 10000 -> zero-borrow branch
            let util = dynamic_calculator::dynamic_caculate_utilization(&clock, &mut storage, USDT_ASSET, 0, BORROW_NORMAL, false);
            assert!(util == 0, 4);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_dynamic_borrow_rate_below_and_above_optimal() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // utilization 40% < optimal 80%: rate = 0 + 0.4 * 5% = 2%
            let borrow_rate = dynamic_calculator::dynamic_calculate_borrow_rate(&clock, &mut storage, USDT_ASSET, 0, 0, true);
            assert!(borrow_rate == 20000000000000000000000000, 0);

            // estimate borrow +5000 -> utilization 90% > optimal 80%, as calculator::calculate_borrow_rate:
            // rate = 0 + 0.8 * 5% + 0.1 * 109% = 4% + 10.9% = 14.9%
            let borrow_rate = dynamic_calculator::dynamic_calculate_borrow_rate(&clock, &mut storage, USDT_ASSET, 0, 5000_000000000, true);
            assert!(borrow_rate == 149000000000000000000000000, 1);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_dynamic_supply_rate() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // supply_rate = borrow_rate * utilization * (1 - reserve_factor)
            //             = 2% * 0.4 * 0.93 = 0.744%
            let borrow_rate = dynamic_calculator::dynamic_calculate_borrow_rate(&clock, &mut storage, USDT_ASSET, 0, 0, true);
            let supply_rate = dynamic_calculator::dynamic_calculate_supply_rate(&clock, &mut storage, USDT_ASSET, borrow_rate, 0, 0, true);
            assert!(supply_rate == 7440000000000000000000000, 0);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_dynamic_calculate_apy_supply_increase() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // deposit estimate +10000 -> utilization 20%:
            // borrow_rate = 0.2 * 5% = 1%, supply_rate = 1% * 0.2 * 0.93 = 0.186%
            let (borrow_rate, supply_rate) = dynamic_calculator::dynamic_calculate_apy(&clock, &mut storage, &mut pool, USDT_ASSET, DEPOSIT_AMOUNT, 0, true);
            assert!(borrow_rate == 10000000000000000000000000, 0);
            assert!(supply_rate == 1860000000000000000000000, 1);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_dynamic_calculate_apy_borrow_increase() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // borrow estimate +4000 -> utilization 80% (== optimal, jump branch with zero excess):
            // borrow_rate = 0.8 * 5% = 4%, supply_rate = 4% * 0.8 * 0.93 = 2.976%
            let (borrow_rate, supply_rate) = dynamic_calculator::dynamic_calculate_apy(&clock, &mut storage, &mut pool, USDT_ASSET, 0, BORROW_AMOUNT, true);
            assert!(borrow_rate == 40000000000000000000000000, 0);
            assert!(supply_rate == 29760000000000000000000000, 1);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1801, location = lending_core::dynamic_calculator)]
    public fun test_dynamic_calculate_apy_both_estimates_rejected() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let (_, _) = dynamic_calculator::dynamic_calculate_apy(&clock, &mut storage, &mut pool, USDT_ASSET, 1, 1, true);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_dynamic_health_factor_estimates() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Current position: 10000 collateral / 4000 debt, threshold 85%
            // HF = (10000 / 4000) * 0.85 = 2.125
            let hf = dynamic_calculator::dynamic_health_factor(&clock, &mut storage, &oracle, &mut pool, OWNER, USDT_ASSET, 0, 0, true);
            assert!(hf == 2125000000000000000000000000, 0);

            // Borrow 4000 more: HF = (10000 / 8000) * 0.85 = 1.0625
            let hf = dynamic_calculator::dynamic_health_factor(&clock, &mut storage, &oracle, &mut pool, OWNER, USDT_ASSET, 0, BORROW_AMOUNT, true);
            assert!(hf == 1062500000000000000000000000, 1);

            // Repay 2000: HF = (10000 / 2000) * 0.85 = 4.25
            let hf = dynamic_calculator::dynamic_health_factor(&clock, &mut storage, &oracle, &mut pool, OWNER, USDT_ASSET, 0, 2000_000000, false);
            assert!(hf == 4250000000000000000000000000, 2);

            // Deposit 10000 more: HF = (20000 / 4000) * 0.85 = 4.25
            let hf = dynamic_calculator::dynamic_health_factor(&clock, &mut storage, &oracle, &mut pool, OWNER, USDT_ASSET, DEPOSIT_AMOUNT, 0, true);
            assert!(hf == 4250000000000000000000000000, 3);

            // Withdraw 5000: HF = (5000 / 4000) * 0.85 = 1.0625
            let hf = dynamic_calculator::dynamic_health_factor(&clock, &mut storage, &oracle, &mut pool, OWNER, USDT_ASSET, 5000_000000, 0, false);
            assert!(hf == 1062500000000000000000000000, 4);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_dynamic_health_factor_borrow_new_asset_with_decimal_conversion() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Borrow 1000 USDC (6 decimals, price $1) on top of the 4000 USDT debt:
            // HF = (10000 / (4000 + 1000)) * 0.85 = 1.7
            let hf = dynamic_calculator::dynamic_health_factor(&clock, &mut storage, &oracle, &mut pool, OWNER, USDC_ASSET, 0, 1000_000000, true);
            assert!(hf == 1700000000000000000000000000, 0);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_dynamic_health_factor_without_loan_is_max() {
        let user_b = @0xB;
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        // user B only deposits, never borrows
        test_scenario::next_tx(&mut scenario, user_b);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let deposit_coin = coin::mint_for_testing<USDT_TEST>(DEPOSIT_AMOUNT, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_deposit_for_testing(&mut scenario, &clock, &mut pool, deposit_coin, USDT_ASSET, DEPOSIT_AMOUNT);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, user_b);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let hf = dynamic_calculator::dynamic_health_factor(&clock, &mut storage, &oracle, &mut pool, user_b, USDT_ASSET, DEPOSIT_AMOUNT, 0, true);
            assert!(hf == sui::address::max(), 0);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1801, location = lending_core::dynamic_calculator)]
    public fun test_dynamic_health_factor_both_estimates_rejected() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let _hf = dynamic_calculator::dynamic_health_factor(&clock, &mut storage, &oracle, &mut pool, OWNER, USDT_ASSET, 1, 1, true);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_calculate_current_index_no_elapsed_time() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // No time elapsed since last update -> indexes unchanged (RAY)
            let (supply_index, borrow_index) = dynamic_calculator::calculate_current_index(&clock, &mut storage, USDT_ASSET);
            assert!(supply_index == RAY, 0);
            assert!(borrow_index == RAY, 1);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }
}
