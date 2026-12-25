// Price deviation thresholds in oracle/sources/config.move: feed creation and both threshold setters.
//
// Rules under test:
//   new_price_feed:            0 < threshold1 < threshold2 (after the effective-price check)
//   set_price_diff_threshold1: 0 < value < stored threshold2
//   set_price_diff_threshold2: value > stored threshold1
// The effective-price check in new_price_feed aborts with the same code (6014), so every
// fixture here keeps the price bounds valid (MIN_PRICE <= MAX_PRICE) and the 6014 can only come
// from the threshold check.
//
// Abort tests end with the aborting call; test_scenario cannot continue after an abort, so
// "nothing changed / no event committed" follows from the transaction rollback.
#[test_only]
module oracle::deviation_threshold_config_tests {
    use std::ascii::{Self, String};
    use std::vector;
    use sui::sui::SUI;
    use sui::test_scenario::{Self, Scenario};

    use oracle::config::{Self, OracleConfig, PriceFeedCreated, PriceFeedSetPriceDiffThreshold1, PriceFeedSetPriceDiffThreshold2};
    use oracle::oracle::{Self, OracleAdminCap};
    use oracle::oracle_manage;
    use oracle::oracle_provider::{Self, OracleProvider};
    use oracle::price_feed_test_helpers as helpers;

    // A second coin type, so an invalid feed can be attempted next to a valid SUI feed without
    // hitting price_feed_already_exists (6001).
    struct SECOND_COIN {}

    const OWNER: address = @0xA;
    const UNKNOWN_FEED: address = @0xBEEF;

    const ORACLE_ID: u8 = 0;
    const ORACLE_ID_B: u8 = 1;
    const MAX_TIMESTAMP_DIFF: u64 = 60_000;
    const MAX_DURATION: u64 = 10_000;
    const SPAN: u64 = 1_000;
    const MAX_PRICE: u256 = 2_000_000_000;
    const MIN_PRICE: u256 = 500_000_000;
    const HISTORY_TTL: u64 = 60_000;
    const PYTH_PAIR_ID: vector<u8> = x"1111111111111111111111111111111111111111111111111111111111111111";
    const SUPRA_PAIR: u32 = 90;

    fun setup(): Scenario {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle_manage::create_config(&cap, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        scenario
    }

    // Creates a SUI feed (ORACLE_ID) with the given thresholds and valid price bounds, adds an
    // enabled Pyth and Supra provider config and selects Pyth as primary, Supra as secondary.
    // Returns the feed id; the scenario is positioned at a new transaction.
    fun create_feed(scenario: &mut Scenario, threshold1: u64, threshold2: u64): address {
        let feed_id;
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(scenario);
            oracle_manage::create_price_feed<SUI>(
                &cap, &mut cfg, ORACLE_ID, MAX_TIMESTAMP_DIFF, threshold1, threshold2, MAX_DURATION,
                SPAN, MAX_PRICE, MIN_PRICE, HISTORY_TTL, test_scenario::ctx(scenario)
            );
            feed_id = *vector::borrow(&config::get_vec_feeds(&cfg), 0);
            oracle_manage::create_pyth_oracle_provider_config(&cap, &mut cfg, feed_id, PYTH_PAIR_ID, true);
            oracle_manage::create_supra_oracle_provider_config(&cap, &mut cfg, feed_id, SUPRA_PAIR, true);
            oracle_manage::set_primary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::pyth_provider());
            oracle_manage::set_secondary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::supra_provider());
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(scenario, cap);
        };
        test_scenario::next_tx(scenario, OWNER);
        feed_id
    }

    // Everything on a feed except the two thresholds.
    struct FeedSnapshot has copy, drop {
        enable: bool,
        max_timestamp_diff: u64,
        max_duration: u64,
        timer: u64,
        span: u64,
        max_price: u256,
        min_price: u256,
        oracle_id: u8,
        coin_type: String,
        primary: OracleProvider,
        secondary: OracleProvider,
        ttl: u64,
        history_price: u256,
        history_time: u64,
        pyth_pair_id: vector<u8>,
        pyth_enable: bool,
        supra_pair_id: vector<u8>,
        supra_enable: bool,
        vec_feeds: vector<address>,
    }

    fun snapshot(cfg: &OracleConfig, feed_id: address): FeedSnapshot {
        let feed = config::get_price_feed(cfg, feed_id);
        let (history_price, history_time) = config::get_history_price_data_from_feed(feed);
        let pyth_cfg = config::get_oracle_provider_config(cfg, feed_id, oracle_provider::pyth_provider());
        let supra_cfg = config::get_oracle_provider_config(cfg, feed_id, oracle_provider::supra_provider());
        FeedSnapshot {
            enable: config::is_price_feed_enable(feed),
            max_timestamp_diff: config::get_max_timestamp_diff(cfg, feed_id),
            max_duration: config::get_max_duration_within_thresholds(cfg, feed_id),
            timer: config::get_diff_threshold2_timer(cfg, feed_id),
            span: config::get_maximum_allowed_span_percentage(cfg, feed_id),
            max_price: config::get_maximum_effective_price(cfg, feed_id),
            min_price: config::get_minimum_effective_price(cfg, feed_id),
            oracle_id: config::get_oracle_id(cfg, feed_id),
            coin_type: config::get_coin_type(cfg, feed_id),
            primary: *config::get_primary_oracle_provider(feed),
            secondary: *config::get_secondary_oracle_provider(feed),
            ttl: config::get_historical_price_ttl(feed),
            history_price,
            history_time,
            pyth_pair_id: config::get_pair_id_from_oracle_provider_config(pyth_cfg),
            pyth_enable: config::is_oracle_provider_config_enable(pyth_cfg),
            supra_pair_id: config::get_pair_id_from_oracle_provider_config(supra_cfg),
            supra_enable: config::is_oracle_provider_config_enable(supra_cfg),
            vec_feeds: config::get_vec_feeds(cfg),
        }
    }

    // The values create_feed stores, written out independently of the contract.
    fun expected_fixture_snapshot(feed_id: address): FeedSnapshot {
        FeedSnapshot {
            enable: true,
            max_timestamp_diff: MAX_TIMESTAMP_DIFF,
            max_duration: MAX_DURATION,
            timer: 0,
            span: SPAN,
            max_price: MAX_PRICE,
            min_price: MIN_PRICE,
            oracle_id: ORACLE_ID,
            // type_name of sui::sui::SUI: full-width address without 0x, then module and name
            coin_type: ascii::string(b"0000000000000000000000000000000000000000000000000000000000000002::sui::SUI"),
            primary: oracle_provider::pyth_provider(),
            secondary: oracle_provider::supra_provider(),
            ttl: HISTORY_TTL,
            history_price: 0,
            history_time: 0,
            pyth_pair_id: PYTH_PAIR_ID,
            pyth_enable: true,
            // adaptor_supra::pair_id_to_vector(90): the u32 as a 32-byte big-endian address
            supra_pair_id: x"000000000000000000000000000000000000000000000000000000000000005a",
            supra_enable: true,
            vec_feeds: vector[feed_id],
        }
    }

    fun set_t1(scenario: &Scenario, feed_id: address, value: u64) {
        let cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        oracle_manage::set_price_diff_threshold1_to_price_feed(&cap, &mut cfg, feed_id, value);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(scenario, cap);
    }

    fun set_t2(scenario: &Scenario, feed_id: address, value: u64) {
        let cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        oracle_manage::set_price_diff_threshold2_to_price_feed(&cap, &mut cfg, feed_id, value);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(scenario, cap);
    }

    // Tries to create a second feed (coin SECOND_COIN, ORACLE_ID_B) with the given thresholds
    // next to the valid SUI feed. The pre-state (one feed, (100, 200)) is pinned first.
    fun try_create_second_feed(scenario: &mut Scenario, threshold1: u64, threshold2: u64) {
        let valid_feed = create_feed(scenario, 100, 200);
        let cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        assert!(config::get_vec_feeds(&cfg) == vector[valid_feed], 901);
        assert!(config::get_price_diff_threshold1(&cfg, valid_feed) == 100, 902);
        assert!(config::get_price_diff_threshold2(&cfg, valid_feed) == 200, 903);

        oracle_manage::create_price_feed<SECOND_COIN>(
            &cap, &mut cfg, ORACLE_ID_B, MAX_TIMESTAMP_DIFF, threshold1, threshold2, MAX_DURATION,
            SPAN, MAX_PRICE, MIN_PRICE, HISTORY_TTL, test_scenario::ctx(scenario)
        );

        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(scenario, cap);
    }

    // Exact stored pair, exactly one feed, the PriceFeedCreated payload, and every other field at
    // its creation value.
    #[test]
    fun test_create_feed_accepts_thresholds_100_200() {
        let scenario = setup();
        let feed_id;
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            assert!(vector::length(&config::get_vec_feeds(&cfg)) == 0, 1);
            oracle_manage::create_price_feed<SUI>(
                &cap, &mut cfg, ORACLE_ID, MAX_TIMESTAMP_DIFF, 100, 200, MAX_DURATION,
                SPAN, MAX_PRICE, MIN_PRICE, HISTORY_TTL, test_scenario::ctx(&mut scenario)
            );
            let feeds = config::get_vec_feeds(&cfg);
            assert!(vector::length(&feeds) == 1, 2);
            feed_id = *vector::borrow(&feeds, 0);
            assert!(config::get_price_diff_threshold1(&cfg, feed_id) == 100, 3);
            assert!(config::get_price_diff_threshold2(&cfg, feed_id) == 200, 4);
            helpers::assert_one_event<PriceFeedCreated>(
                helpers::price_feed_created_bytes(OWNER, config::get_config_id_to_address(&cfg), feed_id), 5);
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::end(scenario);
    }

    // Pair (0, 200).
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_create_feed_rejects_thresholds_0_200() {
        let scenario = setup();
        try_create_second_feed(&mut scenario, 0, 200);
        test_scenario::end(scenario);
    }

    // Pair (100, 100).
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_create_feed_rejects_thresholds_100_100() {
        let scenario = setup();
        try_create_second_feed(&mut scenario, 100, 100);
        test_scenario::end(scenario);
    }

    // Pair (200, 100).
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_create_feed_rejects_thresholds_200_100() {
        let scenario = setup();
        try_create_second_feed(&mut scenario, 200, 100);
        test_scenario::end(scenario);
    }

    // Pair (0, 0).
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_create_feed_rejects_thresholds_0_0() {
        let scenario = setup();
        try_create_second_feed(&mut scenario, 0, 0);
        test_scenario::end(scenario);
    }

    // Runs set_price_diff_threshold1 on a fresh (100, 200) feed and, when it succeeds, checks the
    // stored pair, the event payload and every other field.
    fun check_set_t1_success(value: u64) {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);

        oracle_manage::set_price_diff_threshold1_to_price_feed(&cap, &mut cfg, feed_id, value);

        assert!(config::get_price_diff_threshold1(&cfg, feed_id) == value, 1);
        assert!(config::get_price_diff_threshold2(&cfg, feed_id) == 200, 2);
        helpers::assert_one_event<PriceFeedSetPriceDiffThreshold1>(
            helpers::threshold1_set_bytes(config::get_config_id_to_address(&cfg), feed_id, value, 100), 3);
        helpers::assert_no_event<PriceFeedSetPriceDiffThreshold2>(5);
        assert!(snapshot(&cfg, feed_id) == expected_fixture_snapshot(feed_id), 6);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }

    // threshold1 = 0 with threshold2 = 200.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_set_threshold1_rejects_0_below_200() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        set_t1(&scenario, feed_id, 0);
        test_scenario::end(scenario);
    }

    // threshold1 = 1 is accepted, event 100 -> 1.
    #[test]
    fun test_set_threshold1_accepts_1_below_200() {
        check_set_t1_success(1);
    }

    // threshold1 = 199 is accepted, event 100 -> 199.
    #[test]
    fun test_set_threshold1_accepts_199_below_200() {
        check_set_t1_success(199);
    }

    // threshold1 = 200 == threshold2.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_set_threshold1_rejects_200_equal_to_threshold2() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        set_t1(&scenario, feed_id, 200);
        test_scenario::end(scenario);
    }

    // threshold1 = 201 > threshold2.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_set_threshold1_rejects_201_above_threshold2() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        set_t1(&scenario, feed_id, 201);
        test_scenario::end(scenario);
    }

    // threshold1 = 100, threshold2 = 99.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_set_threshold2_rejects_99_below_threshold1() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        set_t2(&scenario, feed_id, 99);
        test_scenario::end(scenario);
    }

    // threshold2 = 100 == threshold1.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_set_threshold2_rejects_100_equal_to_threshold1() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        set_t2(&scenario, feed_id, 100);
        test_scenario::end(scenario);
    }

    // threshold2 = 101 is accepted, event 200 -> 101.
    #[test]
    fun test_set_threshold2_accepts_101_above_threshold1() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);

        oracle_manage::set_price_diff_threshold2_to_price_feed(&cap, &mut cfg, feed_id, 101);

        assert!(config::get_price_diff_threshold1(&cfg, feed_id) == 100, 1);
        assert!(config::get_price_diff_threshold2(&cfg, feed_id) == 101, 2);
        helpers::assert_one_event<PriceFeedSetPriceDiffThreshold2>(
            helpers::threshold2_set_bytes(config::get_config_id_to_address(&cfg), feed_id, 101, 200), 3);
        helpers::assert_no_event<PriceFeedSetPriceDiffThreshold1>(5);
        assert!(snapshot(&cfg, feed_id) == expected_fixture_snapshot(feed_id), 6);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }

    // (100, 200) -> (300, 400): threshold2 first, then threshold1. Exact final pair, both events,
    // and every unrelated field (including both provider configs) unchanged.
    #[test]
    fun test_retune_up_raises_threshold2_first() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        let before = snapshot(&cfg, feed_id);
        assert!(before == expected_fixture_snapshot(feed_id), 1);

        oracle_manage::set_price_diff_threshold2_to_price_feed(&cap, &mut cfg, feed_id, 400);
        oracle_manage::set_price_diff_threshold1_to_price_feed(&cap, &mut cfg, feed_id, 300);

        assert!(config::get_price_diff_threshold1(&cfg, feed_id) == 300, 2);
        assert!(config::get_price_diff_threshold2(&cfg, feed_id) == 400, 3);
        let config_address = config::get_config_id_to_address(&cfg);
        helpers::assert_one_event<PriceFeedSetPriceDiffThreshold2>(
            helpers::threshold2_set_bytes(config_address, feed_id, 400, 200), 4);
        helpers::assert_one_event<PriceFeedSetPriceDiffThreshold1>(
            helpers::threshold1_set_bytes(config_address, feed_id, 300, 100), 6);
        assert!(snapshot(&cfg, feed_id) == before, 8);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }

    // From (100, 200), threshold1 = 300 first is not below the stored threshold2 = 200.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_retune_up_threshold1_first_aborts() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        set_t1(&scenario, feed_id, 300);
        test_scenario::end(scenario);
    }

    // (300, 400) -> (100, 200): threshold1 first, then threshold2. Exact final pair, both events,
    // unrelated fields unchanged.
    #[test]
    fun test_retune_down_lowers_threshold1_first() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 300, 400);
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        let before = snapshot(&cfg, feed_id);
        assert!(before == expected_fixture_snapshot(feed_id), 1);

        oracle_manage::set_price_diff_threshold1_to_price_feed(&cap, &mut cfg, feed_id, 100);
        oracle_manage::set_price_diff_threshold2_to_price_feed(&cap, &mut cfg, feed_id, 200);

        assert!(config::get_price_diff_threshold1(&cfg, feed_id) == 100, 2);
        assert!(config::get_price_diff_threshold2(&cfg, feed_id) == 200, 3);
        let config_address = config::get_config_id_to_address(&cfg);
        helpers::assert_one_event<PriceFeedSetPriceDiffThreshold1>(
            helpers::threshold1_set_bytes(config_address, feed_id, 100, 300), 4);
        helpers::assert_one_event<PriceFeedSetPriceDiffThreshold2>(
            helpers::threshold2_set_bytes(config_address, feed_id, 200, 400), 6);
        assert!(snapshot(&cfg, feed_id) == before, 8);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }

    // From (300, 400), threshold2 = 200 first is not above the stored threshold1 = 300.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    fun test_retune_down_threshold2_first_aborts() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 300, 400);
        set_t2(&scenario, feed_id, 200);
        test_scenario::end(scenario);
    }

    // A valid feed exists; a different address is not in the feeds table.
    #[test]
    #[expected_failure(abort_code = 6000, location = oracle::config)]
    fun test_set_threshold1_unknown_feed_aborts_6000() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        assert!(feed_id != UNKNOWN_FEED, 1);
        set_t1(&scenario, UNKNOWN_FEED, 150);
        test_scenario::end(scenario);
    }

    // The same for the threshold2 setter.
    #[test]
    #[expected_failure(abort_code = 6000, location = oracle::config)]
    fun test_set_threshold2_unknown_feed_aborts_6000() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        assert!(feed_id != UNKNOWN_FEED, 1);
        set_t2(&scenario, UNKNOWN_FEED, 300);
        test_scenario::end(scenario);
    }

    // On (100, 200), raise then lower in valid order within one transaction:
    //   t2 200 -> 400, t1 100 -> 300, t1 300 -> 150, t2 400 -> 250.
    // Each event carries config, feed id, value and before_value exactly, in emission order.
    #[test]
    fun test_threshold_setters_emit_exact_before_and_after_values() {
        let scenario = setup();
        let feed_id = create_feed(&mut scenario, 100, 200);
        let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        let config_address = config::get_config_id_to_address(&cfg);

        oracle_manage::set_price_diff_threshold2_to_price_feed(&cap, &mut cfg, feed_id, 400);
        oracle_manage::set_price_diff_threshold1_to_price_feed(&cap, &mut cfg, feed_id, 300);
        oracle_manage::set_price_diff_threshold1_to_price_feed(&cap, &mut cfg, feed_id, 150);
        oracle_manage::set_price_diff_threshold2_to_price_feed(&cap, &mut cfg, feed_id, 250);

        assert!(config::get_price_diff_threshold1(&cfg, feed_id) == 150, 1);
        assert!(config::get_price_diff_threshold2(&cfg, feed_id) == 250, 2);
        helpers::assert_events<PriceFeedSetPriceDiffThreshold1>(vector[
            helpers::threshold1_set_bytes(config_address, feed_id, 300, 100),
            helpers::threshold1_set_bytes(config_address, feed_id, 150, 300),
        ], 10);
        helpers::assert_events<PriceFeedSetPriceDiffThreshold2>(vector[
            helpers::threshold2_set_bytes(config_address, feed_id, 400, 200),
            helpers::threshold2_set_bytes(config_address, feed_id, 250, 400),
        ], 20);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(&scenario, cap);
        test_scenario::end(scenario);
    }
}
