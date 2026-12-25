#[test_only]
module lending_core::validation_gap_tests {
    use sui::clock;
    use sui::test_scenario::{Self};

    use lending_core::base;
    use lending_core::validation;
    use lending_core::storage::{Storage};
    use lending_core::sui_test::{SUI_TEST};
    use lending_core::usdt_test::{USDT_TEST};

    const OWNER: address = @0xA;

    // base::initial_protocol: reserves SUI_TEST(0), USDC_TEST(1), USDT_TEST(2), ETH_TEST(3)
    const SUI_ASSET: u8 = 0;
    const USDT_ASSET: u8 = 2;

    // ---------- validate_deposit ----------

    #[test]
    #[expected_failure(abort_code = 1503, location = lending_core::validation)]
    public fun test_validate_deposit_zero_amount_aborts_invalid_amount() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            validation::validate_deposit<SUI_TEST>(&mut stg, SUI_ASSET, 0);

            test_scenario::return_shared(stg);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // ---------- validate_withdraw ----------

    #[test]
    #[expected_failure(abort_code = 1505, location = lending_core::validation)]
    public fun test_validate_withdraw_coin_type_mismatch_aborts_invalid_coin_type() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            validation::validate_withdraw<USDT_TEST>(&mut stg, SUI_ASSET, 1);

            test_scenario::return_shared(stg);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1503, location = lending_core::validation)]
    public fun test_validate_withdraw_zero_amount_aborts_invalid_amount() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            validation::validate_withdraw<SUI_TEST>(&mut stg, SUI_ASSET, 0);

            test_scenario::return_shared(stg);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // ---------- validate_borrow ----------

    #[test]
    #[expected_failure(abort_code = 1505, location = lending_core::validation)]
    public fun test_validate_borrow_coin_type_mismatch_aborts_invalid_coin_type() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            validation::validate_borrow<USDT_TEST>(&mut stg, SUI_ASSET, 1);

            test_scenario::return_shared(stg);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1503, location = lending_core::validation)]
    public fun test_validate_borrow_zero_amount_aborts_invalid_amount() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            validation::validate_borrow<SUI_TEST>(&mut stg, SUI_ASSET, 0);

            test_scenario::return_shared(stg);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // ---------- validate_liquidate ----------

    // LoanCoinType (USDT_TEST) is not the coin type of debt_asset 0 (SUI_TEST): first assert
    #[test]
    #[expected_failure(abort_code = 1505, location = lending_core::validation)]
    public fun test_validate_liquidate_debt_coin_type_mismatch_aborts_invalid_coin_type() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            validation::validate_liquidate<USDT_TEST, USDT_TEST>(&mut stg, SUI_ASSET, USDT_ASSET, 1);

            test_scenario::return_shared(stg);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // CollateralCoinType (SUI_TEST) is not the coin type of collateral_asset 2 (USDT_TEST): second assert
    #[test]
    #[expected_failure(abort_code = 1505, location = lending_core::validation)]
    public fun test_validate_liquidate_collateral_coin_type_mismatch_aborts_invalid_coin_type() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            validation::validate_liquidate<SUI_TEST, SUI_TEST>(&mut stg, SUI_ASSET, USDT_ASSET, 1);

            test_scenario::return_shared(stg);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }
}
