// update_single_price_for_testing_non_abort on a paused OracleConfig aborts with paused (6006).
//
// Fixture: oracle_global::init_protocol (ORACLE_SUI_TEST feed, oracle id 0, decimal 6, registered
// price 10^6 at clock 0, Pyth primary and Supra secondary).
#[test_only]
module oracle::oracle_pro_pause_test {
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{OracleAdminCap, PriceOracle};
    use oracle::oracle_manage;
    use oracle::oracle_pro;
    use oracle::config::{Self, OracleConfig};
    use oracle::oracle_global as global;

    const OWNER: address = @0xA;

    // oracle_error::paused.
    const E_PAUSED: u64 = 6006;
    const UPDATE_TIME: u64 = 86_400_000;
    // Fresh, in range and equal on both sources.
    const PRICE: u256 = 1_000_001;

    fun setup(): (Scenario, Clock, address) {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, UPDATE_TIME);
        let feed_id;
        {
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            feed_id = *vector::borrow(&config::get_vec_feeds(&cfg), 0);
            test_scenario::return_shared(cfg);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        (scenario, clock, feed_id)
    }

    // A paused config aborts with oracle_error::paused before the feed is read.
    #[test]
    #[expected_failure(abort_code = E_PAUSED, location = oracle::oracle_pro)]
    fun test_non_abort_on_paused_config_aborts_paused() {
        let (scenario, clock, feed_id) = setup();
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        oracle_manage::set_pause(&cap, &mut cfg, true);
        assert!(config::is_paused(&cfg) == true, 1);
        oracle_pro::update_single_price_for_testing_non_abort(
            &clock, &mut cfg, &mut price_oracle, PRICE, UPDATE_TIME, PRICE, UPDATE_TIME, feed_id
        );
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

}
