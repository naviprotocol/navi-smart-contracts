#[test_only]
module oracle::feeder_disabled_test {
    use std::vector;
    use sui::clock;
    use sui::test_scenario;

    use oracle::oracle::{Self, PriceOracle, OracleAdminCap, OracleFeederCap};

    const OWNER: address = @0xA;

    fun setup_with_registered_price(scenario: &mut test_scenario::Scenario): clock::Clock {
        oracle::init_for_testing(test_scenario::ctx(scenario));
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));

        test_scenario::next_tx(scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
            let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);
            oracle::register_token_price(&admin_cap, &clock, &mut price_oracle, 0, 9900000, 6);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(scenario, admin_cap);
        };
        clock
    }

    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    public fun test_update_token_price_is_disabled() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup_with_registered_price(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            oracle::update_token_price(&feeder_cap, &clock, &mut price_oracle, 0, 10000000);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, feeder_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    public fun test_update_token_price_batch_is_disabled() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup_with_registered_price(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            let ids = vector::empty<u8>();
            vector::push_back(&mut ids, 0);
            let prices = vector::empty<u256>();
            vector::push_back(&mut prices, 10000000);
            oracle::update_token_price_batch(&feeder_cap, &clock, &mut price_oracle, ids, prices);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, feeder_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    public fun test_create_feeder_is_disabled() {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle::create_feeder(&admin_cap, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, admin_cap);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_destroy_feeder_cap() {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            oracle::destroy_feeder_cap(feeder_cap);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            assert!(!test_scenario::has_most_recent_for_sender<OracleFeederCap>(&scenario), 0);
        };

        test_scenario::end(scenario);
    }

    // A price registered by the admin stays readable.
    #[test]
    public fun test_registered_price_is_readable() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup_with_registered_price(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let (valid, value, decimal) = oracle::get_token_price(&clock, &price_oracle, 0);
            assert!(valid, 0);
            assert!(value == 9900000, 0);
            assert!(decimal == 6, 0);
            test_scenario::return_shared(price_oracle);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
