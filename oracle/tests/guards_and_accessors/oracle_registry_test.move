// Abort branches of the PriceOracle registry:
//   register_token_price                  -> oracle_already_exist   (6012) on a duplicate oracle id
//   price_object (through decimal)        -> price_oracle_not_found (6008) on an unknown oracle id
//   update_token_price_batch_for_testing  -> price_length_not_match (6010) on mismatched vectors
#[test_only]
module oracle::oracle_registry_test {
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{Self, OracleAdminCap, OracleFeederCap, PriceOracle};
    use oracle::test_coin1::{TEST_COIN1};
    use oracle::oracle_global as global;
    use oracle::config::{Self, OracleConfig};
    use oracle::oracle_provider;
    use oracle::oracle_pro;
    use oracle::oracle_manage;

    const OWNER: address = @0xA;

    // oracle_error codes.
    const E_NON_EXISTENT_ORACLE: u64 = 6011;
    const E_PRICE_ORACLE_NOT_FOUND: u64 = 6008;
    const E_PRICE_LENGTH_NOT_MATCH: u64 = 6010;
    const E_ORACLE_ALREADY_EXIST: u64 = 6012;

    const ORACLE_ID: u8 = 0;
    const DECIMAL: u8 = 6;
    const PRICE: u256 = 1_000_000;
    // Never registered in PriceOracle by any fixture used here.
    const UNREGISTERED_ORACLE_ID: u8 = 9;

    // PriceOracle with ORACLE_ID registered (PRICE, DECIMAL) at clock 0; no OracleConfig.
    fun setup_registry(): (Scenario, Clock) {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            oracle::register_token_price(&cap, &clock, &mut price_oracle, ORACLE_ID, PRICE, DECIMAL);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        (scenario, clock)
    }

    // oracle::register_token_price: `assert!(!table::contains(price_oracles, oracle_id))` fails on
    // the second registration of ORACLE_ID, whatever price and decimal it carries.
    #[test]
    #[expected_failure(abort_code = E_ORACLE_ALREADY_EXIST, location = oracle::oracle)]
    fun test_register_token_price_same_oracle_id_twice_aborts_oracle_already_exist() {
        let (scenario, clock) = setup_registry();
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        oracle::register_token_price(&cap, &clock, &mut price_oracle, ORACLE_ID, 2_000_000, 9);
        test_scenario::return_shared(price_oracle);
        test_scenario::return_to_sender(&scenario, cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // oracle::price_object: `assert!(table::contains(&price_oracle.price_oracles, oracle_id))` fails;
    // reached through oracle::decimal.
    #[test]
    #[expected_failure(abort_code = E_PRICE_ORACLE_NOT_FOUND, location = oracle::oracle)]
    fun test_decimal_of_unknown_oracle_id_aborts_price_oracle_not_found() {
        let (scenario, clock) = setup_registry();
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        assert!(oracle::decimal(&mut price_oracle, ORACLE_ID) == DECIMAL, 1);
        oracle::decimal(&mut price_oracle, UNREGISTERED_ORACLE_ID);
        test_scenario::return_shared(price_oracle);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // oracle::update_token_price_batch_for_testing: `assert!(len == vector::length(&token_prices))`
    // fails for two ids and one price, before any id is looked up.
    #[test]
    #[expected_failure(abort_code = E_PRICE_LENGTH_NOT_MATCH, location = oracle::oracle)]
    fun test_update_token_price_batch_for_testing_two_ids_one_price_aborts_price_length_not_match() {
        let (scenario, clock) = setup_registry();
        let feeder = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        oracle::update_token_price_batch_for_testing(
            &feeder, &clock, &mut price_oracle, vector[ORACLE_ID, UNREGISTERED_ORACLE_ID], vector[PRICE]
        );
        test_scenario::return_shared(price_oracle);
        test_scenario::return_to_sender(&scenario, feeder);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // A price is only written for an oracle id that is registered in PriceOracle
    #[test]
    #[expected_failure(abort_code = E_NON_EXISTENT_ORACLE, location = oracle::oracle)]
    fun test_update_price_requires_a_registered_oracle_id() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);

        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        let feed_id;
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            oracle_manage::create_price_feed<TEST_COIN1>(
                &cap, &mut cfg, UNREGISTERED_ORACLE_ID, 60_000, 1_000, 2_000, 10_000, 2_000,
                10_000_000, 100_000, 60_000, test_scenario::ctx(&mut scenario)
            );
            feed_id = *vector::borrow(&config::get_vec_feeds(&cfg), 1);
            assert!(config::get_oracle_id(&cfg, feed_id) == UNREGISTERED_ORACLE_ID, 1);
            oracle_manage::create_pyth_oracle_provider_config(&cap, &mut cfg, feed_id, b"00", true);
            oracle_manage::set_primary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::pyth_provider());
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);

        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        clock::set_for_testing(&mut clock, 86_400_000);
        oracle_pro::update_single_price_for_testing_non_abort(
            &clock, &mut cfg, &mut price_oracle, PRICE, 86_400_000, 0, 0, feed_id
        );
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(cfg);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
