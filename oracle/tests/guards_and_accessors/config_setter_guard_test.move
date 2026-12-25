// Abort branches of the price feed setters, reached through the oracle_manage entry points: the feed
// lookup of set_enable, set_max_timestamp_diff, set_max_duration_within_thresholds and
// set_maximum_allowed_span_percentage, and the lower bound of
// set_maximum_effective_price_to_price_feed.
//
// Fixture: oracle_global::init_protocol (one ORACLE_SUI_TEST feed, oracle id 0, decimal 6,
// maximum_effective_price 10^7, minimum_effective_price 10^5).
#[test_only]
module oracle::config_setter_guard_test {
    use std::vector;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{OracleAdminCap};
    use oracle::oracle_manage;
    use oracle::config::{Self, OracleConfig};
    use oracle::oracle_global as global;

    const OWNER: address = @0xA;
    // No PriceFeed is ever created at this address.
    const UNKNOWN_FEED: address = @0xDEAD;

    // oracle_error::price_feed_not_found / invalid_value (oracle_error.move:2, 16).
    const E_PRICE_FEED_NOT_FOUND: u64 = 6000;
    const E_INVALID_VALUE: u64 = 6014;

    // oracle_global::create_price_feed for decimal 6: max = 10^6 * 10, min = 10^6 / 10.
    const FEED_MAX_PRICE: u256 = 10_000_000;
    const FEED_MIN_PRICE: u256 = 100_000;

    fun setup(): Scenario {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        scenario
    }

    fun first_feed(cfg: &OracleConfig): address {
        *vector::borrow(&config::get_vec_feeds(cfg), 0)
    }

    // config::set_enable_to_price_feed: `assert!(table::contains(&cfg.feeds, feed_id))` fails.
    #[test]
    #[expected_failure(abort_code = E_PRICE_FEED_NOT_FOUND, location = oracle::config)]
    fun test_set_enable_unknown_feed_aborts_price_feed_not_found() {
        let scenario = setup();
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        oracle_manage::set_enable_to_price_feed(&cap, &mut cfg, UNKNOWN_FEED, false);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }

    // config::set_max_timestamp_diff_to_price_feed: feed-lookup assert fails.
    #[test]
    #[expected_failure(abort_code = E_PRICE_FEED_NOT_FOUND, location = oracle::config)]
    fun test_set_max_timestamp_diff_unknown_feed_aborts_price_feed_not_found() {
        let scenario = setup();
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        oracle_manage::set_max_timestamp_diff_to_price_feed(&cap, &mut cfg, UNKNOWN_FEED, 30_000);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }

    // config::set_max_duration_within_thresholds_to_price_feed: feed-lookup assert fails.
    #[test]
    #[expected_failure(abort_code = E_PRICE_FEED_NOT_FOUND, location = oracle::config)]
    fun test_set_max_duration_within_thresholds_unknown_feed_aborts_price_feed_not_found() {
        let scenario = setup();
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        oracle_manage::set_max_duration_within_thresholds_to_price_feed(&cap, &mut cfg, UNKNOWN_FEED, 5_000);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }

    // config::set_maximum_allowed_span_percentage_to_price_feed: feed-lookup assert fails.
    #[test]
    #[expected_failure(abort_code = E_PRICE_FEED_NOT_FOUND, location = oracle::config)]
    fun test_set_maximum_allowed_span_percentage_unknown_feed_aborts_price_feed_not_found() {
        let scenario = setup();
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        oracle_manage::set_maximum_allowed_span_percentage_to_price_feed(&cap, &mut cfg, UNKNOWN_FEED, 1_000);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }

    // config::set_maximum_effective_price_to_price_feed: `assert!(value >= minimum_effective_price)`
    // fails for minimum - 1.
    #[test]
    #[expected_failure(abort_code = E_INVALID_VALUE, location = oracle::config)]
    fun test_set_maximum_effective_price_below_minimum_aborts_invalid_value() {
        let scenario = setup();
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        let feed_id = first_feed(&cfg);
        assert!(config::get_minimum_effective_price(&cfg, feed_id) == FEED_MIN_PRICE, 1);
        assert!(config::get_maximum_effective_price(&cfg, feed_id) == FEED_MAX_PRICE, 2);
        oracle_manage::set_maximum_effective_price_to_price_feed(&cap, &mut cfg, feed_id, FEED_MIN_PRICE - 1);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }

    // Boundary of the same assert: a maximum equal to the minimum is accepted and stored.
    #[test]
    fun test_set_maximum_effective_price_equal_to_minimum_is_stored() {
        let scenario = setup();
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        let feed_id = first_feed(&cfg);
        oracle_manage::set_maximum_effective_price_to_price_feed(&cap, &mut cfg, feed_id, FEED_MIN_PRICE);
        assert!(config::get_maximum_effective_price(&cfg, feed_id) == FEED_MIN_PRICE, 1);
        assert!(config::get_minimum_effective_price(&cfg, feed_id) == FEED_MIN_PRICE, 2);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }
}
