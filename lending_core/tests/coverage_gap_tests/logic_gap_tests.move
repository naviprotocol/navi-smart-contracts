#[test_only]
module lending_core::logic_gap_tests {
    use sui::clock;
    use sui::coin;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{PriceOracle};
    use lending_core::base;
    use lending_core::global;
    use lending_core::calculator;
    use lending_core::base_lending_tests;
    use lending_core::pool::{Pool};
    use lending_core::storage::{Self, Storage};
    use lending_core::sui_test::{SUI_TEST};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::usdt_test::{USDT_TEST};

    const OWNER: address = @0xA;
    const USER: address = @0xB;

    // base::initial_protocol: reserves SUI_TEST(0, $0.5), USDC_TEST(1, $1), USDT_TEST(2, $0.9999), ETH_TEST(3, $2048)
    const SUI_ASSET: u8 = 0;
    const USDC_ASSET: u8 = 1;
    const USDT_ASSET: u8 = 2;

    #[test_only]
    fun deposit<T>(scenario: &mut Scenario, clock: &clock::Clock, user: address, asset: u8, amount: u64) {
        test_scenario::next_tx(scenario, user);
        let pool = test_scenario::take_shared<Pool<T>>(scenario);
        let deposit_coin = coin::mint_for_testing<T>(amount, test_scenario::ctx(scenario));
        base_lending_tests::base_deposit_for_testing<T>(scenario, clock, &mut pool, deposit_coin, asset, amount);
        test_scenario::return_shared(pool);
    }

    #[test_only]
    fun borrow<T>(scenario: &mut Scenario, clock: &clock::Clock, user: address, asset: u8, amount: u64) {
        test_scenario::next_tx(scenario, user);
        let pool = test_scenario::take_shared<Pool<T>>(scenario);
        base_lending_tests::base_borrow_for_testing<T>(scenario, clock, &mut pool, asset, amount);
        test_scenario::return_shared(pool);
    }

    // ---------- logic::execute_withdraw ----------

    // withdrawing an asset the user never supplied -> user_have_no_collateral (first assert of execute_withdraw)
    #[test]
    #[expected_failure(abort_code = 1601, location = lending_core::logic)]
    public fun test_withdraw_without_collateral_aborts_user_have_no_collateral() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let (supply, _) = storage::get_user_balance(&mut stg, SUI_ASSET, USER);
            assert!(supply == 0, 0);
            test_scenario::return_shared(stg);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI_TEST>>(&scenario);
            base_lending_tests::base_withdraw_for_testing<SUI_TEST>(&mut scenario, &_clock, &mut sui_pool, SUI_ASSET, 1);
            test_scenario::return_shared(sui_pool);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // ---------- logic::execute_liquidate ----------

    // the user has the debt but never supplied the named collateral asset -> user_have_no_collateral
    #[test]
    #[expected_failure(abort_code = 1601, location = lending_core::logic)]
    public fun test_liquidate_user_without_collateral_asset_aborts_user_have_no_collateral() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        deposit<USDC_TEST>(&mut scenario, &_clock, OWNER, USDC_ASSET, 10000_000000);
        deposit<SUI_TEST>(&mut scenario, &_clock, USER, SUI_ASSET, 1000_000000000);
        borrow<USDC_TEST>(&mut scenario, &_clock, USER, USDC_ASSET, 100_000000);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let (collaterals, loans) = storage::get_user_assets(&stg, USER);
            assert!(collaterals == vector[SUI_ASSET], 0);
            assert!(loans == vector[USDC_ASSET], 1);
            test_scenario::return_shared(stg);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let usdt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let debt_coin = coin::mint_for_testing<USDC_TEST>(10_000000, test_scenario::ctx(&mut scenario));

            base_lending_tests::base_liquidation_for_testing<USDC_TEST, USDT_TEST>(&mut scenario, USDC_ASSET, &mut usdc_pool, debt_coin, USDT_ASSET, &mut usdt_pool, USER, 10_000000);

            test_scenario::return_shared(usdt_pool);
            test_scenario::return_shared(usdc_pool);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // ---------- calculator::calculate_amount ----------

    // global::init_protocol leaves the oracle update interval at the 30s default; a price registered at
    // t=0 is stale at t=30001ms -> invalid_price
    #[test]
    #[expected_failure(abort_code = 1502, location = lending_core::calculator)]
    public fun test_calculate_amount_with_stale_price_aborts_invalid_price() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            clock::set_for_testing(&mut clock, 30000);
            assert!(calculator::calculate_amount(&clock, &price_oracle, 18000, 1) == 10, 0);

            clock::set_for_testing(&mut clock, 30001);
            let _ = calculator::calculate_amount(&clock, &price_oracle, 18000, 1);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
    }
}
