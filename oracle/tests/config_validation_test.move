// Price feed configuration checks: 0 < price_diff_threshold1 < price_diff_threshold2 holds at
// creation and in both setters, and the effective-price bounds satisfy min <= max, where
// maximum_effective_price == 0 means no ceiling.

#[test_only]
module oracle::config_validation_test {
    use std::vector;
    use sui::sui::SUI;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{Self, OracleAdminCap};
    use oracle::oracle_manage;
    use oracle::config::{Self, OracleConfig};

    const OWNER: address = @0xA;

    const ORACLE_ID: u8 = 0;
    const MAX_TIMESTAMP_DIFF: u64 = 60_000;
    const THRESHOLD1: u64 = 100;
    const THRESHOLD2: u64 = 200;
    const MAX_DURATION: u64 = 60_000;
    const SPAN_PERCENTAGE: u64 = 1_000;
    const MAX_PRICE: u256 = 2_000000000;
    const MIN_PRICE: u256 = 500000000;
    const HISTORY_TTL: u64 = 60_000;

    #[test_only]
    fun setup(): Scenario {
        let scenario = test_scenario::begin(OWNER);
        {
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle_manage::create_config(&cap, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, cap);
        };
        scenario
    }

    #[test_only]
    fun create_feed(scenario: &mut Scenario, threshold1: u64, threshold2: u64, max_price: u256, min_price: u256): address {
        test_scenario::next_tx(scenario, OWNER);
        let feed_id;
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(scenario);
            oracle_manage::create_price_feed<SUI>(
                &cap, &mut cfg, ORACLE_ID, MAX_TIMESTAMP_DIFF, threshold1, threshold2,
                MAX_DURATION, SPAN_PERCENTAGE, max_price, min_price, HISTORY_TTL,
                test_scenario::ctx(scenario)
            );
            let feeds = config::get_vec_feeds(&cfg);
            feed_id = *vector::borrow(&feeds, vector::length(&feeds) - 1);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(scenario, cap);
        };
        feed_id
    }

    #[test]
    public fun test_create_feed_with_ordered_bounds() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, THRESHOLD1, THRESHOLD2, MAX_PRICE, MIN_PRICE);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            assert!(config::get_price_diff_threshold1(&cfg, feed_id) == THRESHOLD1, 0);
            assert!(config::get_price_diff_threshold2(&cfg, feed_id) == THRESHOLD2, 1);
            assert!(config::get_maximum_effective_price(&cfg, feed_id) == MAX_PRICE, 2);
            assert!(config::get_minimum_effective_price(&cfg, feed_id) == MIN_PRICE, 3);
            test_scenario::return_shared(cfg);
        };
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    public fun test_create_feed_rejects_equal_thresholds() {
        let scenario = setup();
        create_feed(&mut scenario, THRESHOLD2, THRESHOLD2, MAX_PRICE, MIN_PRICE);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    public fun test_create_feed_rejects_threshold1_above_threshold2() {
        let scenario = setup();
        create_feed(&mut scenario, THRESHOLD2, THRESHOLD1, MAX_PRICE, MIN_PRICE);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    public fun test_create_feed_rejects_zero_threshold1() {
        let scenario = setup();
        create_feed(&mut scenario, 0, THRESHOLD2, MAX_PRICE, MIN_PRICE);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_threshold1_of_one_is_the_lowest_accepted() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 1, THRESHOLD2, MAX_PRICE, MIN_PRICE);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            assert!(config::get_price_diff_threshold1(&cfg, feed_id) == 1, 0);
            oracle_manage::set_price_diff_threshold1_to_price_feed(&cap, &mut cfg, feed_id, 1);
            assert!(config::get_price_diff_threshold1(&cfg, feed_id) == 1, 1);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    public fun test_set_threshold1_rejects_zero() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, THRESHOLD1, THRESHOLD2, MAX_PRICE, MIN_PRICE);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            oracle_manage::set_price_diff_threshold1_to_price_feed(&cap, &mut cfg, feed_id, 0);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_setters_accept_values_strictly_inside_the_bounds() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, THRESHOLD1, THRESHOLD2, MAX_PRICE, MIN_PRICE);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            oracle_manage::set_price_diff_threshold1_to_price_feed(&cap, &mut cfg, feed_id, THRESHOLD2 - 1);
            oracle_manage::set_price_diff_threshold2_to_price_feed(&cap, &mut cfg, feed_id, THRESHOLD2);
            oracle_manage::set_maximum_effective_price_to_price_feed(&cap, &mut cfg, feed_id, MIN_PRICE + 1);
            oracle_manage::set_minimum_effective_price_to_price_feed(&cap, &mut cfg, feed_id, MIN_PRICE);
            assert!(config::get_price_diff_threshold1(&cfg, feed_id) == THRESHOLD2 - 1, 0);
            assert!(config::get_price_diff_threshold2(&cfg, feed_id) == THRESHOLD2, 1);
            assert!(config::get_maximum_effective_price(&cfg, feed_id) == MIN_PRICE + 1, 2);
            assert!(config::get_minimum_effective_price(&cfg, feed_id) == MIN_PRICE, 3);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    public fun test_set_threshold1_rejects_equal_to_threshold2() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, THRESHOLD1, THRESHOLD2, MAX_PRICE, MIN_PRICE);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            oracle_manage::set_price_diff_threshold1_to_price_feed(&cap, &mut cfg, feed_id, THRESHOLD2);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    public fun test_set_threshold2_rejects_equal_to_threshold1() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, THRESHOLD1, THRESHOLD2, MAX_PRICE, MIN_PRICE);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            oracle_manage::set_price_diff_threshold2_to_price_feed(&cap, &mut cfg, feed_id, THRESHOLD1);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::end(scenario);
    }

    // Effective-price bounds: max == 0 means no ceiling and skips the min <= max check at creation
    // and in set_minimum; equal bounds are accepted.
    #[test]
    public fun test_zero_maximum_price_means_no_ceiling() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, THRESHOLD1, THRESHOLD2, 0, MIN_PRICE);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            assert!(config::get_maximum_effective_price(&cfg, feed_id) == 0, 0);
            // min can be raised freely while there is no ceiling
            oracle_manage::set_minimum_effective_price_to_price_feed(&cap, &mut cfg, feed_id, MAX_PRICE * 10);
            assert!(config::get_minimum_effective_price(&cfg, feed_id) == MAX_PRICE * 10, 1);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_effective_price_bounds_accept_equal_values() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, THRESHOLD1, THRESHOLD2, MIN_PRICE, MIN_PRICE);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            oracle_manage::set_maximum_effective_price_to_price_feed(&cap, &mut cfg, feed_id, MIN_PRICE);
            oracle_manage::set_minimum_effective_price_to_price_feed(&cap, &mut cfg, feed_id, MIN_PRICE);
            assert!(config::get_maximum_effective_price(&cfg, feed_id) == MIN_PRICE, 0);
            assert!(config::get_minimum_effective_price(&cfg, feed_id) == MIN_PRICE, 1);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    public fun test_create_feed_rejects_min_above_nonzero_max() {
        let scenario = setup();
        create_feed(&mut scenario, THRESHOLD1, THRESHOLD2, MIN_PRICE, MIN_PRICE + 1);
        test_scenario::end(scenario);
    }
}
