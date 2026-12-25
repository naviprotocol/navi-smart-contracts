// Verifies the economics of the liquidation flow with exact numbers:
// bonus / treasury split, the 35% liquidation-ratio cap, excess repayment
// refunds, full-debt clearing, and the health-factor == 1 boundary.
//
// Fixed parameters from global::init_protocol (USDT reserve, asset 0):
//   ltv 80%, liquidation_threshold 85%, liquidation_ratio 35%,
//   liquidation_bonus 5%, treasury_factor 10%
// USDT_TEST / USDC_TEST have 6 decimals; normalized protocol units use 9.
// All actions happen at timestamp 0 so indexes stay at RAY and the scaled
// storage balances equal the normalized amounts.
#[test_only]
module lending_core::liquidation_economics_tests {
    use std::vector;
    use sui::clock;
    use sui::coin::{Self, Coin};
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{Self, PriceOracle, OracleFeederCap};
    use lending_core::global;
    use lending_core::logic;
    use lending_core::pool::{Self, Pool};
    use lending_core::storage::{Self, Storage};
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::eth_test::{ETH_TEST};
    use lending_core::base_lending_tests::{Self};

    const OWNER: address = @0xA;
    const VICTIM: address = @0xB1;
    const LIQUIDATOR: address = @0xC1;

    const RAY: u256 = 1_000000000_000000000_000000000;

    const USDT_ASSET: u8 = 0;
    const ETH_ASSET: u8 = 1;
    const USDC_ASSET: u8 = 3;
    const USDC_ORACLE_ID: u8 = 3;
    const ETH_ORACLE_ID: u8 = 1;

    #[test_only]
    fun update_price(scenario: &mut Scenario, oracle_id: u8, price: u256) {
        test_scenario::next_tx(scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
            let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(scenario));

            oracle::update_token_price_for_testing(&feeder_cap, &clock, &mut price_oracle, oracle_id, price);

            clock::destroy_for_testing(clock);
            test_scenario::return_to_sender(scenario, feeder_cap);
            test_scenario::return_shared(price_oracle);
        };
    }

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
    fun borrow<T>(scenario: &mut Scenario, user: address, asset: u8, amount: u64) {
        test_scenario::next_tx(scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<T>>(scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(scenario));

            base_lending_tests::base_borrow_for_testing(scenario, &clock, &mut pool, asset, amount);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };
    }

    // VICTIM: 10000 USDT collateral, 8000 USDC debt. At the initial $1 USDC
    // price the position sits exactly at the borrow limit (HF = 1.0625).
    #[test_only]
    fun setup_victim_position(scenario: &mut Scenario) {
        global::init_protocol(scenario);
        deposit<USDC_TEST>(scenario, OWNER, USDC_ASSET, 20000_000000);
        deposit<USDT_TEST>(scenario, VICTIM, USDT_ASSET, 10000_000000);
        borrow<USDC_TEST>(scenario, VICTIM, USDC_ASSET, 8000_000000);
    }

    // Partial liquidation below the 35% cap: repay value 1250 USD.
    // liquidable_value = 1250, bonus = 1250 * 5% = 62.5,
    // treasury = 62.5 * 10% = 6.25, executor bonus = 56.25 (all in USDT)
    #[test]
    public fun test_calculate_liquidation_below_cap() {
        let scenario = test_scenario::begin(OWNER);
        setup_victim_position(&mut scenario);
        update_price(&mut scenario, USDC_ORACLE_ID, 1250000); // USDC -> $1.25, HF = 0.85

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            assert!(logic::user_health_factor(&clock, &mut storage, &price_oracle, VICTIM) == 850000000000000000000000000, 0);

            let (liquidable_collateral, liquidable_debt, executor_bonus, treasury, excess, is_max) =
                logic::calculate_liquidation_for_testing(&clock, &mut storage, &price_oracle, VICTIM, USDT_ASSET, USDC_ASSET, 1000_000000000);
            assert!(liquidable_collateral == 1250_000000000, 1); // 1250 USDT
            assert!(liquidable_debt == 1000_000000000, 2);       // 1000 USDC
            assert!(executor_bonus == 56_250000000, 3);          // 56.25 USDT
            assert!(treasury == 6_250000000, 4);                 // 6.25 USDT
            assert!(excess == 0, 5);
            assert!(!is_max, 6);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // Repayment above the cap: repay value 6250 USD > 35% * 10000 = 3500.
    // liquidable is capped at 3500 USD and the remaining 2750 USD (2200 USDC)
    // must come back as excess.
    #[test]
    public fun test_calculate_liquidation_capped_at_ratio() {
        let scenario = test_scenario::begin(OWNER);
        setup_victim_position(&mut scenario);
        update_price(&mut scenario, USDC_ORACLE_ID, 1250000);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let (liquidable_collateral, liquidable_debt, executor_bonus, treasury, excess, is_max) =
                logic::calculate_liquidation_for_testing(&clock, &mut storage, &price_oracle, VICTIM, USDT_ASSET, USDC_ASSET, 5000_000000000);
            assert!(liquidable_collateral == 3500_000000000, 0); // 35% of the collateral
            assert!(liquidable_debt == 2800_000000000, 1);       // 3500 USD / $1.25
            assert!(executor_bonus == 157_500000000, 2);         // 3500 * 5% * 90%
            assert!(treasury == 17_500000000, 3);                // 3500 * 5% * 10%
            assert!(excess == 2200_000000000, 4);                // (6250 - 3500) USD / $1.25
            assert!(!is_max, 5);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // Full end-to-end liquidation: every balance movement must match the
    // calculate_liquidation output exactly.
    #[test]
    public fun test_liquidation_end_state() {
        let scenario = test_scenario::begin(OWNER);
        setup_victim_position(&mut scenario);
        update_price(&mut scenario, USDC_ORACLE_ID, 1250000);

        test_scenario::next_tx(&mut scenario, LIQUIDATOR);
        {
            let usdt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);

            let debt_coin = coin::mint_for_testing<USDC_TEST>(5000_000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_liquidation_for_testing<USDC_TEST, USDT_TEST>(
                &mut scenario, USDC_ASSET, &mut usdc_pool, debt_coin, USDT_ASSET, &mut usdt_pool, VICTIM, 5000_000000);

            test_scenario::return_shared(usdt_pool);
            test_scenario::return_shared(usdc_pool);
        };

        test_scenario::next_tx(&mut scenario, LIQUIDATOR);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let usdt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Victim: 8000 - 2800 = 5200 USDC debt, 10000 - 3675 = 6325 USDT collateral
            let (victim_collateral, victim_debt) = storage::get_user_balance(&mut storage, USDC_ASSET, VICTIM);
            assert!(victim_collateral == 0 && victim_debt == 5200_000000000, 0);
            let (victim_collateral, _) = storage::get_user_balance(&mut storage, USDT_ASSET, VICTIM);
            assert!(victim_collateral == 6325_000000000, 1);

            // Debt is only partially repaid: the loan must stay registered
            let (_, loans) = storage::get_user_assets(&storage, VICTIM);
            assert!(vector::contains(&loans, &USDC_ASSET), 2);

            // HF after = (6325 / (5200 * 1.25)) * 0.85
            let hf = logic::user_health_factor(&clock, &mut storage, &price_oracle, VICTIM);
            assert!(hf == 827115384615384615384615385, 3);

            // Liquidator coins: 3500 + 157.5 = 3657.5 USDT collateral+bonus,
            // 2200 USDC excess refund
            let collateral_coin = test_scenario::take_from_sender<Coin<USDT_TEST>>(&scenario);
            assert!(coin::value(&collateral_coin) == 3657_500000, 4);
            let excess_coin = test_scenario::take_from_sender<Coin<USDC_TEST>>(&scenario);
            assert!(coin::value(&excess_coin) == 2200_000000, 5);

            // Pool-level accounting:
            // USDT: 10000 - 3657.5 (liquidator) - 17.5 (treasury) = 6325 cash
            let (usdt_cash, usdt_treasury, _) = pool::get_pool_info(&usdt_pool);
            assert!(usdt_cash == 6325_000000, 6);
            assert!(usdt_treasury == 17_500000, 7);
            // USDC: 20000 - 8000 borrowed + 5000 repaid - 2200 excess = 14800
            let (usdc_cash, usdc_treasury, _) = pool::get_pool_info(&usdc_pool);
            assert!(usdc_cash == 14800_000000, 8);
            assert!(usdc_treasury == 0, 9);

            clock::destroy_for_testing(clock);
            test_scenario::return_to_sender(&scenario, collateral_coin);
            test_scenario::return_to_sender(&scenario, excess_coin);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(usdt_pool);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // When the repayment covers the whole loan of one debt asset, that loan
    // is fully cleared and removed from the user's loan list while other
    // debts remain untouched.
    #[test]
    public fun test_liquidation_clears_smaller_debt_completely() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        deposit<USDC_TEST>(&mut scenario, OWNER, USDC_ASSET, 20000_000000);
        deposit<ETH_TEST>(&mut scenario, OWNER, ETH_ASSET, 10_000000000);
        deposit<USDT_TEST>(&mut scenario, VICTIM, USDT_ASSET, 10000_000000);
        borrow<ETH_TEST>(&mut scenario, VICTIM, ETH_ASSET, 4_000000000);   // 4 ETH = $7200
        borrow<USDC_TEST>(&mut scenario, VICTIM, USDC_ASSET, 500_000000);  // $500 -> total $7700

        // ETH $1800 -> $2100: debt value 8400 + 500 = 8900 > 8500 -> HF < 1
        update_price(&mut scenario, ETH_ORACLE_ID, 2100_000000000);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            assert!(logic::user_health_factor(&clock, &mut storage, &price_oracle, VICTIM) == 955056179775280898876404494, 0);

            // Repay 600 USDC against the 500 USDC loan: capped at the loan,
            // 100 USDC excess, is_max_loan_value = true
            let (liquidable_collateral, liquidable_debt, executor_bonus, treasury, excess, is_max) =
                logic::calculate_liquidation_for_testing(&clock, &mut storage, &price_oracle, VICTIM, USDT_ASSET, USDC_ASSET, 600_000000000);
            assert!(liquidable_collateral == 500_000000000, 1);
            assert!(liquidable_debt == 500_000000000, 2);
            assert!(executor_bonus == 22_500000000, 3);
            assert!(treasury == 2_500000000, 4);
            assert!(excess == 100_000000000, 5);
            assert!(is_max, 6);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::next_tx(&mut scenario, LIQUIDATOR);
        {
            let usdt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);

            let debt_coin = coin::mint_for_testing<USDC_TEST>(600_000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_liquidation_for_testing<USDC_TEST, USDT_TEST>(
                &mut scenario, USDC_ASSET, &mut usdc_pool, debt_coin, USDT_ASSET, &mut usdt_pool, VICTIM, 600_000000);

            test_scenario::return_shared(usdt_pool);
            test_scenario::return_shared(usdc_pool);
        };

        test_scenario::next_tx(&mut scenario, LIQUIDATOR);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // USDC debt is gone, the ETH debt remains
            let (_, victim_usdc_debt) = storage::get_user_balance(&mut storage, USDC_ASSET, VICTIM);
            assert!(victim_usdc_debt == 0, 0);
            let (_, loans) = storage::get_user_assets(&storage, VICTIM);
            assert!(!vector::contains(&loans, &USDC_ASSET), 1);
            assert!(vector::contains(&loans, &ETH_ASSET), 2);

            // Collateral: 10000 - (500 + 22.5 + 2.5) = 9475 USDT
            let (victim_collateral, _) = storage::get_user_balance(&mut storage, USDT_ASSET, VICTIM);
            assert!(victim_collateral == 9475_000000000, 3);

            let collateral_coin = test_scenario::take_from_sender<Coin<USDT_TEST>>(&scenario);
            assert!(coin::value(&collateral_coin) == 522_500000, 4);
            let excess_coin = test_scenario::take_from_sender<Coin<USDC_TEST>>(&scenario);
            assert!(coin::value(&excess_coin) == 100_000000, 5);

            test_scenario::return_to_sender(&scenario, collateral_coin);
            test_scenario::return_to_sender(&scenario, excess_coin);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // The health factor boundary is exact: at a USDC price of 1.0625 the
    // debt value is precisely 8500 = 10000 * 0.85 and HF == RAY (healthy);
    // one price tick above pushes it below RAY.
    #[test]
    public fun test_health_factor_boundary_is_exact() {
        let scenario = test_scenario::begin(OWNER);
        setup_victim_position(&mut scenario);

        update_price(&mut scenario, USDC_ORACLE_ID, 1062500);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            assert!(logic::user_health_factor(&clock, &mut storage, &price_oracle, VICTIM) == RAY, 0);
            assert!(logic::is_health(&clock, &price_oracle, &mut storage, VICTIM), 1);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };

        update_price(&mut scenario, USDC_ORACLE_ID, 1062501);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            assert!(logic::user_health_factor(&clock, &mut storage, &price_oracle, VICTIM) == 999999058824415224079789102, 2);
            assert!(!logic::is_health(&clock, &price_oracle, &mut storage, VICTIM), 3);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // Liquidating a user whose HF is exactly 1 must be rejected
    #[test]
    #[expected_failure(abort_code = 1606, location = lending_core::logic)]
    public fun test_liquidation_rejected_at_hf_exactly_one() {
        let scenario = test_scenario::begin(OWNER);
        setup_victim_position(&mut scenario);
        update_price(&mut scenario, USDC_ORACLE_ID, 1062500);

        test_scenario::next_tx(&mut scenario, LIQUIDATOR);
        {
            let usdt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);

            let debt_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_liquidation_for_testing<USDC_TEST, USDT_TEST>(
                &mut scenario, USDC_ASSET, &mut usdc_pool, debt_coin, USDT_ASSET, &mut usdt_pool, VICTIM, 100_000000);

            test_scenario::return_shared(usdt_pool);
            test_scenario::return_shared(usdc_pool);
        };

        test_scenario::end(scenario);
    }

    // One price tick below the boundary the same liquidation goes through
    #[test]
    public fun test_liquidation_succeeds_just_below_boundary() {
        let scenario = test_scenario::begin(OWNER);
        setup_victim_position(&mut scenario);
        update_price(&mut scenario, USDC_ORACLE_ID, 1062501);

        test_scenario::next_tx(&mut scenario, LIQUIDATOR);
        {
            let usdt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);

            let debt_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_liquidation_for_testing<USDC_TEST, USDT_TEST>(
                &mut scenario, USDC_ASSET, &mut usdc_pool, debt_coin, USDT_ASSET, &mut usdt_pool, VICTIM, 100_000000);

            test_scenario::return_shared(usdt_pool);
            test_scenario::return_shared(usdc_pool);
        };

        test_scenario::next_tx(&mut scenario, LIQUIDATOR);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // The 100 USDC repayment reduces the debt one-to-one
            let (_, victim_debt) = storage::get_user_balance(&mut storage, USDC_ASSET, VICTIM);
            assert!(victim_debt == 7900_000000000, 0);

            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }
}
