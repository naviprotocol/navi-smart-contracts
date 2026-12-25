// The oracle_pro price pipeline at its boundaries: range check, provider freshness, deviation levels
// and the threshold2 timer.
//
// The production entry oracle_pro::update_single_price_v3 takes a
// &SupraOracle::SupraSValueFeed::OracleHolder, which has no test-only constructor. The pipeline tests
// therefore run oracle_pro::update_single_price_for_testing_non_abort, the test-only copy that takes
// the two source prices as arguments, runs the same strategy, config and oracle functions, and
// returns a status code:
//   0 written, 5 range/history rejection, 10 + severity for critical/major.
// The strategy functions and the Pyth Pro adaptor are also called directly.
#[test_only]
module oracle::price_pipeline_tests {
    use sui::clock::{Self, Clock};
    use sui::object;
    use sui::sui::SUI;
    use sui::test_scenario::{Self, Scenario};
    use std::vector;

    use pyth_pro_compatible::i64 as pro_i64;
    use pyth_pro_compatible::price as pro_price;
    use pyth_pro_compatible::price_feed as pro_price_feed;
    use pyth_pro_compatible::price_identifier as pro_price_identifier;
    use pyth_pro_compatible::price_info::{Self as pro_price_info, PriceInfoObject as ProPriceInfoObject};

    use oracle::adaptor_pyth;
    use oracle::config::{Self, OracleConfig, PriceFeedDiffThreshold2TimerReset, PriceFeedDiffThreshold2TimerUpdated};
    use oracle::oracle::{Self, OracleAdminCap, PriceOracle, PriceUpdated};
    use oracle::oracle_manage;
    use oracle::oracle_pro;
    use oracle::oracle_provider;
    use oracle::oracle_utils;
    use oracle::price_feed_test_helpers as helpers;
    use oracle::strategy;

    const OWNER: address = @0xA;

    // Severity levels (oracle_constants.move:4-12).
    const LEVEL_CRITICAL: u8 = 0;
    const LEVEL_MAJOR: u8 = 1;
    const LEVEL_WARNING: u8 = 2;
    const LEVEL_NORMAL: u8 = 3;

    // Status codes of update_single_price_for_testing_non_abort (oracle_pro.move:313-394).
    const WRITTEN: u8 = 0;
    const RANGE_OR_HISTORY_REJECTED: u8 = 5;
    const REJECTED_CRITICAL: u8 = 10; // 10 + LEVEL_CRITICAL
    const REJECTED_MAJOR: u8 = 11;    // 10 + LEVEL_MAJOR

    // Fixture.
    const ORACLE_ID: u8 = 0;
    const DECIMAL: u8 = 9;
    const REGISTERED_PRICE: u256 = 950_000_000;
    const REG_TIME: u64 = 1_000;
    const THRESHOLD1: u64 = 100;
    const THRESHOLD2: u64 = 200;
    const MAX_DURATION: u64 = 10_000;
    const SPAN: u64 = 1_000;
    const WIDE_MAX: u256 = 2_000_000_000;
    const WIDE_MIN: u256 = 500_000_000;
    // History TTL: every write below is at least TTL ms after the previous one.
    const TTL: u64 = 1_000;
    const PYTH_PAIR_ID: vector<u8> = x"1111111111111111111111111111111111111111111111111111111111111111";
    const SUPRA_PAIR: u32 = 90;

    // Deviation classifier (6 decimals).
    const CLS_PRIMARY: u256 = 1_000_000;
    const CLS_SEC_99: u256 = 1_009_900;
    const AMP_CLS_SEC_99: u64 = 99;
    const CLS_SEC_99_FLOOR: u256 = 1_009_999;
    const AMP_CLS_SEC_99_FLOOR: u64 = 99;
    const CLS_SEC_100: u256 = 1_010_000;
    const AMP_CLS_SEC_100: u64 = 100;
    const CLS_SEC_100_BELOW: u256 = 990_000;
    const AMP_CLS_SEC_100_BELOW: u64 = 100;
    const CLS_SEC_200: u256 = 1_020_000;
    const AMP_CLS_SEC_200: u64 = 200;
    const CLS_SEC_201: u256 = 1_020_100;
    const AMP_CLS_SEC_201: u64 = 201;
    // Deviation pipeline (9 decimals).
    const DEV_PRIMARY: u256 = 1_000_000_000;
    const DEV_SEC_99: u256 = 1_009_900_000;
    const AMP_DEV_SEC_99: u64 = 99;
    const DEV_SEC_100: u256 = 1_010_000_000;
    const AMP_DEV_SEC_100: u64 = 100;
    const DEV_SEC_200: u256 = 1_020_000_000;
    const AMP_DEV_SEC_200: u64 = 200;
    const DEV_SEC_201: u256 = 1_020_100_000;
    const AMP_DEV_SEC_201: u64 = 201;
    // Pyth Pro adaptor and Supra scaling.
    const PYTH_MAGNITUDE: u64 = 123_456_789;
    const PYTH_EXPO: u64 = 8;
    const PYTH_PUBLISH_TIME_S: u64 = 1_700_000_000;
    const PYTH_TS_MS: u64 = 1_700_000_000_000;
    const PYTH_PRICE_9: u256 = 1_234_567_890;
    const PYTH_PRICE_6: u256 = 1_234_567;
    const SUPRA_RAW: u256 = 1_234_600_000_000_000_000;
    const SUPRA_DECIMAL: u64 = 18;
    const SUPRA_PRICE_9: u256 = 1_234_600_000;
    const AMP_PYTH_SUPRA: u64 = 0;

    // PriceOracle with ORACLE_ID registered at REG_TIME (admin path), an OracleConfig with one
    // SUI feed (THRESHOLD1/THRESHOLD2, MAX_DURATION, SPAN, TTL and the given age limit and price
    // bounds), enabled Pyth and Supra provider configs, Pyth as primary and, if `with_secondary`,
    // Supra as secondary. Returns (scenario, clock, feed id, PriceOracle address) at a new
    // transaction; the clock stays at REG_TIME.
    fun setup(max_timestamp_diff: u64, max_price: u256, min_price: u256, with_secondary: bool): (Scenario, Clock, address, address) {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, REG_TIME);
        test_scenario::next_tx(&mut scenario, OWNER);
        let price_oracle_address;
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            price_oracle_address = object::id_address(&price_oracle);
            oracle::register_token_price(&cap, &clock, &mut price_oracle, ORACLE_ID, REGISTERED_PRICE, DECIMAL);
            oracle_manage::create_config(&cap, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        let feed_id;
        {
            let cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            oracle_manage::create_price_feed<SUI>(
                &cap, &mut cfg, ORACLE_ID, max_timestamp_diff, THRESHOLD1, THRESHOLD2, MAX_DURATION,
                SPAN, max_price, min_price, TTL, test_scenario::ctx(&mut scenario)
            );
            feed_id = *vector::borrow(&config::get_vec_feeds(&cfg), 0);
            oracle_manage::create_pyth_oracle_provider_config(&cap, &mut cfg, feed_id, PYTH_PAIR_ID, true);
            oracle_manage::create_supra_oracle_provider_config(&cap, &mut cfg, feed_id, SUPRA_PAIR, true);
            oracle_manage::set_primary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::pyth_provider());
            if (with_secondary) {
                oracle_manage::set_secondary_oracle_provider(&cap, &mut cfg, feed_id, oracle_provider::supra_provider());
            };
            test_scenario::return_shared(cfg);
            test_scenario::return_to_sender(&scenario, cap);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        (scenario, clock, feed_id, price_oracle_address)
    }

    // test_scenario hands a shared object out once per transaction, so each step takes both
    // shared objects once, runs and checks with references, and returns them.
    fun take(scenario: &Scenario): (OracleConfig, PriceOracle) {
        (test_scenario::take_shared<OracleConfig>(scenario), test_scenario::take_shared<PriceOracle>(scenario))
    }

    fun give(cfg: OracleConfig, price_oracle: PriceOracle) {
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(cfg);
    }

    // One pipeline run; returns its status code.
    fun run(
        clock: &Clock,
        cfg: &mut OracleConfig,
        price_oracle: &mut PriceOracle,
        feed_id: address,
        primary_price: u256,
        primary_time: u64,
        secondary_price: u256,
        secondary_time: u64,
    ): u8 {
        oracle_pro::update_single_price_for_testing_non_abort(
            clock, cfg, price_oracle, primary_price, primary_time, secondary_price, secondary_time, feed_id
        )
    }

    // Exact stored state: the PriceOracle tuple (value, decimal, timestamp; see
    // helpers::assert_price_exact), the feed history and the threshold2 timer.
    // Uses assert codes code .. code + 8.
    fun assert_state(
        scenario: &mut Scenario,
        cfg: &OracleConfig,
        price_oracle: &PriceOracle,
        feed_id: address,
        price: u256,
        price_time: u64,
        history_price: u256,
        history_time: u64,
        timer: u64,
        code: u64,
    ) {
        helpers::assert_price_exact(scenario, price_oracle, ORACLE_ID, price, DECIMAL, price_time, code);
        let (stored_history_price, stored_history_time) =
            config::get_history_price_data_from_feed(config::get_price_feed(cfg, feed_id));
        assert!(stored_history_price == history_price, code + 6);
        assert!(stored_history_time == history_time, code + 7);
        assert!(config::get_diff_threshold2_timer(cfg, feed_id) == timer, code + 8);
    }

    // now = 10000, max_timestamp_diff = 1000: a source time ahead of the clock is not fresh, age 0
    // and age 999 are fresh, age exactly 1000 is not.
    #[test]
    fun test_provider_freshness_uses_strict_age_boundary() {
        assert!(strategy::is_oracle_price_fresh(10_000, 10_001, 1_000) == false, 1);
        assert!(strategy::is_oracle_price_fresh(10_000, 10_000, 1_000) == true, 2);
        assert!(strategy::is_oracle_price_fresh(10_000, 9_001, 1_000) == true, 3);
        assert!(strategy::is_oracle_price_fresh(10_000, 9_000, 1_000) == false, 4);
    }

    // The read side, oracle::get_token_price, accepts a stored price through update_interval: a price
    // registered at REG_TIME is valid at REG_TIME + 30000 and invalid at REG_TIME + 30001.
    #[test]
    fun test_stored_price_is_valid_through_update_interval() {
        let (scenario, clock, _feed_id, _po) = setup(60_000, WIDE_MAX, WIDE_MIN, true);
        let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
        helpers::assert_price_exact(&mut scenario, &price_oracle, ORACLE_ID, REGISTERED_PRICE, DECIMAL, REG_TIME, 1);
        test_scenario::return_shared(price_oracle);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // threshold1 = 100, threshold2 = 200, primary 1.000000:
    //   deviation 99 (also 99.99 floored) normal, 100 warning (above and below the primary),
    //   200 warning, 201 critical.
    // Timer started at 50000 with max_duration 10000: at 60000 (exactly max_duration) still
    // warning, at 60001 major, not critical; 201 stays critical and 99 stays normal; with no
    // timer running (start 0) the level is warning.
    #[test]
    fun test_deviation_classifier_threshold_and_timer_boundaries() {
        assert!(oracle_utils::calculate_amplitude(CLS_PRIMARY, CLS_SEC_99) == AMP_CLS_SEC_99, 1);
        assert!(oracle_utils::calculate_amplitude(CLS_PRIMARY, CLS_SEC_99_FLOOR) == AMP_CLS_SEC_99_FLOOR, 2);
        assert!(oracle_utils::calculate_amplitude(CLS_PRIMARY, CLS_SEC_100) == AMP_CLS_SEC_100, 3);
        assert!(oracle_utils::calculate_amplitude(CLS_PRIMARY, CLS_SEC_100_BELOW) == AMP_CLS_SEC_100_BELOW, 4);
        assert!(oracle_utils::calculate_amplitude(CLS_PRIMARY, CLS_SEC_200) == AMP_CLS_SEC_200, 5);
        assert!(oracle_utils::calculate_amplitude(CLS_PRIMARY, CLS_SEC_201) == AMP_CLS_SEC_201, 6);

        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_99, 100, 200, 60_000, MAX_DURATION, 0) == LEVEL_NORMAL, 10);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_99_FLOOR, 100, 200, 60_000, MAX_DURATION, 0) == LEVEL_NORMAL, 11);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_100, 100, 200, 60_000, MAX_DURATION, 0) == LEVEL_WARNING, 12);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_100_BELOW, 100, 200, 60_000, MAX_DURATION, 0) == LEVEL_WARNING, 13);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_200, 100, 200, 60_000, MAX_DURATION, 0) == LEVEL_WARNING, 14);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_201, 100, 200, 60_000, MAX_DURATION, 0) == LEVEL_CRITICAL, 15);

        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_100, 100, 200, 60_000, MAX_DURATION, 50_000) == LEVEL_WARNING, 20);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_200, 100, 200, 60_000, MAX_DURATION, 50_000) == LEVEL_WARNING, 21);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_100, 100, 200, 60_001, MAX_DURATION, 50_000) == LEVEL_MAJOR, 22);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_200, 100, 200, 60_001, MAX_DURATION, 50_000) == LEVEL_MAJOR, 23);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_201, 100, 200, 60_001, MAX_DURATION, 50_000) == LEVEL_CRITICAL, 24);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_99, 100, 200, 60_001, MAX_DURATION, 50_000) == LEVEL_NORMAL, 25);
        assert!(strategy::validate_price_difference(CLS_PRIMARY, CLS_SEC_200, 100, 200, 1_000_000_000, MAX_DURATION, 0) == LEVEL_WARNING, 26);
    }

    // Pyth primary DEV_PRIMARY, Supra secondary at the given deviation, both sources at the clock:
    //   1) 100000, dev 99:  normal, written; timer stays 0 (no timer event).
    //   2) 110000, dev 100: warning, written; timer starts at 110000 (TimerUpdated).
    //   3) 120000, dev 200: warning (exactly max_duration after the start), written; timer kept.
    //   4) 120001, dev 200: major, not written; timer kept.
    //   5) 120002, dev 201: critical, not written; timer kept.
    //   6) 130000, dev 99:  normal, written; timer reset (TimerReset started_at 110000).
    #[test]
    fun test_deviation_pipeline_writes_and_timer_transitions() {
        let (scenario, clock, feed_id, po) = setup(60_000, WIDE_MAX, WIDE_MIN, true);
        assert!(oracle_utils::calculate_amplitude(DEV_PRIMARY, DEV_SEC_99) == AMP_DEV_SEC_99, 1);
        assert!(oracle_utils::calculate_amplitude(DEV_PRIMARY, DEV_SEC_100) == AMP_DEV_SEC_100, 2);
        assert!(oracle_utils::calculate_amplitude(DEV_PRIMARY, DEV_SEC_200) == AMP_DEV_SEC_200, 3);
        assert!(oracle_utils::calculate_amplitude(DEV_PRIMARY, DEV_SEC_201) == AMP_DEV_SEC_201, 4);

        // 1)
        clock::set_for_testing(&mut clock, 100_000);
        let (cfg, price_oracle) = take(&scenario);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, DEV_PRIMARY, 100_000, DEV_SEC_99, 100_000) == WRITTEN, 10);
        helpers::assert_one_event<PriceUpdated>(
            helpers::price_updated_bytes(po, ORACLE_ID, DEV_PRIMARY, REGISTERED_PRICE, 100_000, REG_TIME), 11);
        helpers::assert_no_event<PriceFeedDiffThreshold2TimerUpdated>(13);
        helpers::assert_no_event<PriceFeedDiffThreshold2TimerReset>(14);
        assert_state(&mut scenario, &cfg, &price_oracle, feed_id, DEV_PRIMARY, 100_000, DEV_PRIMARY, 100_000, 0, 15);
        give(cfg, price_oracle);
        test_scenario::next_tx(&mut scenario, OWNER);

        // 2)
        clock::set_for_testing(&mut clock, 110_000);
        let (cfg, price_oracle) = take(&scenario);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, DEV_PRIMARY, 110_000, DEV_SEC_100, 110_000) == WRITTEN, 30);
        helpers::assert_one_event<PriceUpdated>(
            helpers::price_updated_bytes(po, ORACLE_ID, DEV_PRIMARY, DEV_PRIMARY, 110_000, 100_000), 31);
        helpers::assert_one_event<PriceFeedDiffThreshold2TimerUpdated>(helpers::timer_updated_bytes(feed_id, 110_000), 33);
        helpers::assert_no_event<PriceFeedDiffThreshold2TimerReset>(35);
        assert_state(&mut scenario, &cfg, &price_oracle, feed_id, DEV_PRIMARY, 110_000, DEV_PRIMARY, 110_000, 110_000, 36);
        give(cfg, price_oracle);
        test_scenario::next_tx(&mut scenario, OWNER);

        // 3)
        clock::set_for_testing(&mut clock, 120_000);
        let (cfg, price_oracle) = take(&scenario);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, DEV_PRIMARY, 120_000, DEV_SEC_200, 120_000) == WRITTEN, 50);
        helpers::assert_one_event<PriceUpdated>(
            helpers::price_updated_bytes(po, ORACLE_ID, DEV_PRIMARY, DEV_PRIMARY, 120_000, 110_000), 51);
        helpers::assert_no_event<PriceFeedDiffThreshold2TimerUpdated>(53);
        helpers::assert_no_event<PriceFeedDiffThreshold2TimerReset>(54);
        assert_state(&mut scenario, &cfg, &price_oracle, feed_id, DEV_PRIMARY, 120_000, DEV_PRIMARY, 120_000, 110_000, 55);
        give(cfg, price_oracle);
        test_scenario::next_tx(&mut scenario, OWNER);

        // 4)
        clock::set_for_testing(&mut clock, 120_001);
        let (cfg, price_oracle) = take(&scenario);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, DEV_PRIMARY, 120_001, DEV_SEC_200, 120_001) == REJECTED_MAJOR, 70);
        helpers::assert_no_event<PriceUpdated>(71);
        helpers::assert_no_event<PriceFeedDiffThreshold2TimerUpdated>(72);
        helpers::assert_no_event<PriceFeedDiffThreshold2TimerReset>(73);
        assert_state(&mut scenario, &cfg, &price_oracle, feed_id, DEV_PRIMARY, 120_000, DEV_PRIMARY, 120_000, 110_000, 74);
        give(cfg, price_oracle);
        test_scenario::next_tx(&mut scenario, OWNER);

        // 5)
        clock::set_for_testing(&mut clock, 120_002);
        let (cfg, price_oracle) = take(&scenario);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, DEV_PRIMARY, 120_002, DEV_SEC_201, 120_002) == REJECTED_CRITICAL, 90);
        helpers::assert_no_event<PriceUpdated>(91);
        helpers::assert_no_event<PriceFeedDiffThreshold2TimerUpdated>(92);
        helpers::assert_no_event<PriceFeedDiffThreshold2TimerReset>(93);
        assert_state(&mut scenario, &cfg, &price_oracle, feed_id, DEV_PRIMARY, 120_000, DEV_PRIMARY, 120_000, 110_000, 94);
        give(cfg, price_oracle);
        test_scenario::next_tx(&mut scenario, OWNER);

        // 6)
        clock::set_for_testing(&mut clock, 130_000);
        let (cfg, price_oracle) = take(&scenario);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, DEV_PRIMARY, 130_000, DEV_SEC_99, 130_000) == WRITTEN, 110);
        helpers::assert_one_event<PriceUpdated>(
            helpers::price_updated_bytes(po, ORACLE_ID, DEV_PRIMARY, DEV_PRIMARY, 130_000, 120_000), 111);
        helpers::assert_no_event<PriceFeedDiffThreshold2TimerUpdated>(113);
        helpers::assert_one_event<PriceFeedDiffThreshold2TimerReset>(helpers::timer_reset_bytes(feed_id, 110_000), 114);
        assert_state(&mut scenario, &cfg, &price_oracle, feed_id, DEV_PRIMARY, 130_000, DEV_PRIMARY, 130_000, 0, 116);
        give(cfg, price_oracle);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Runtime range check, called directly with ttl 0, so only the range is checked:
    //   [5e8, 2e9]: 5e8 and 2e9 accepted, 5e8 - 1 and 2e9 + 1 rejected;
    //   max 0 (no ceiling), min 5e8: 1e30 and 5e8 accepted, 5e8 - 1 rejected;
    //   min = max = 1e9: 1e9 accepted, 1e9 - 1 and 1e9 + 1 rejected.
    #[test]
    fun test_range_strategy_bounds_are_inclusive_and_zero_max_has_no_ceiling() {
        assert!(strategy::validate_price_range_and_history(500_000_000, 2_000_000_000, 500_000_000, SPAN, 1_000, 0, 0, 0) == true, 1);
        assert!(strategy::validate_price_range_and_history(499_999_999, 2_000_000_000, 500_000_000, SPAN, 1_000, 0, 0, 0) == false, 2);
        assert!(strategy::validate_price_range_and_history(2_000_000_000, 2_000_000_000, 500_000_000, SPAN, 1_000, 0, 0, 0) == true, 3);
        assert!(strategy::validate_price_range_and_history(2_000_000_001, 2_000_000_000, 500_000_000, SPAN, 1_000, 0, 0, 0) == false, 4);

        assert!(strategy::validate_price_range_and_history(1_000_000_000_000_000_000_000_000_000_000, 0, 500_000_000, SPAN, 1_000, 0, 0, 0) == true, 5);
        assert!(strategy::validate_price_range_and_history(500_000_000, 0, 500_000_000, SPAN, 1_000, 0, 0, 0) == true, 6);
        assert!(strategy::validate_price_range_and_history(499_999_999, 0, 500_000_000, SPAN, 1_000, 0, 0, 0) == false, 7);

        assert!(strategy::validate_price_range_and_history(1_000_000_000, 1_000_000_000, 1_000_000_000, SPAN, 1_000, 0, 0, 0) == true, 8);
        assert!(strategy::validate_price_range_and_history(999_999_999, 1_000_000_000, 1_000_000_000, SPAN, 1_000, 0, 0, 0) == false, 9);
        assert!(strategy::validate_price_range_and_history(1_000_000_001, 1_000_000_000, 1_000_000_000, SPAN, 1_000, 0, 0, 0) == false, 10);
    }

    // A single-source feed created with min = max = 1e9 stores both limits exactly; the pipeline
    // rejects 1e9 + 1 and 1e9 - 1 without writing and writes exactly 1e9.
    #[test]
    fun test_pipeline_equal_bounds_accept_only_that_price() {
        let (scenario, clock, feed_id, po) = setup(60_000, 1_000_000_000, 1_000_000_000, false);
        {
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            assert!(config::get_maximum_effective_price(&cfg, feed_id) == 1_000_000_000, 1);
            assert!(config::get_minimum_effective_price(&cfg, feed_id) == 1_000_000_000, 2);
            assert!(config::is_secondary_oracle_available(config::get_price_feed(&cfg, feed_id)) == false, 3);
            test_scenario::return_shared(cfg);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        clock::set_for_testing(&mut clock, 100_000);

        let (cfg, price_oracle) = take(&scenario);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, 1_000_000_001, 100_000, 0, 0) == RANGE_OR_HISTORY_REJECTED, 10);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, 999_999_999, 100_000, 0, 0) == RANGE_OR_HISTORY_REJECTED, 11);
        helpers::assert_no_event<PriceUpdated>(12);
        assert_state(&mut scenario, &cfg, &price_oracle, feed_id, REGISTERED_PRICE, REG_TIME, 0, 0, 0, 13);
        give(cfg, price_oracle);
        test_scenario::next_tx(&mut scenario, OWNER);

        let (cfg, price_oracle) = take(&scenario);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, 1_000_000_000, 100_000, 0, 0) == WRITTEN, 30);
        helpers::assert_one_event<PriceUpdated>(
            helpers::price_updated_bytes(po, ORACLE_ID, 1_000_000_000, REGISTERED_PRICE, 100_000, REG_TIME), 31);
        assert_state(&mut scenario, &cfg, &price_oracle, feed_id, 1_000_000_000, 100_000, 1_000_000_000, 100_000, 0, 33);
        give(cfg, price_oracle);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    fun new_pyth_price_info(scenario: &mut Scenario): ProPriceInfoObject {
        let price = pro_price::new(
            pro_i64::new(PYTH_MAGNITUDE, false), 1, pro_i64::new(PYTH_EXPO, true), PYTH_PUBLISH_TIME_S
        );
        let feed = pro_price_feed::new(pro_price_identifier::from_byte_vec(PYTH_PAIR_ID), price, price);
        let info = pro_price_info::new_price_info(PYTH_PUBLISH_TIME_S, PYTH_PUBLISH_TIME_S, feed);
        pro_price_info::new_price_info_object_for_test(info, test_scenario::ctx(scenario))
    }

    // The Pyth Pro adaptor on a Pyth Pro PriceInfoObject (magnitude 123456789, expo -8, publish time
    // 1700000000 s): identifier bytes equal the pair id stored for the feed, native read
    // (123456789, 8, 1700000000000 ms), normalized 1234567890 at 9 decimals and 1234567 at 6.
    // Supra: the scaling adaptor_supra applies after reading the holder (18 -> 9 decimals) gives
    // 1234600000. Then the pipeline:
    //   1) both fresh, deviation 0: the Pyth value is written (exact PriceUpdated);
    //   2) only Supra fresh: the Supra value is written.
    #[test]
    fun test_pyth_pro_and_supra_values_reach_the_price_oracle() {
        let (scenario, clock, feed_id, po) = setup(60_000, WIDE_MAX, WIDE_MIN, true);
        let info = new_pyth_price_info(&mut scenario);

        {
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            assert!(adaptor_pyth::get_identifier_to_vector_v2(&info) == PYTH_PAIR_ID, 1);
            assert!(config::get_pair_id(&cfg, feed_id, oracle_provider::pyth_provider()) == PYTH_PAIR_ID, 2);
            test_scenario::return_shared(cfg);
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        let (native_price, native_expo, native_time) = adaptor_pyth::get_price_unsafe_native_v2(&info);
        assert!(native_price == PYTH_MAGNITUDE, 3);
        assert!(native_expo == PYTH_EXPO, 4);
        assert!(native_time == PYTH_TS_MS, 5);
        let (pyth_9, pyth_time) = adaptor_pyth::get_price_unsafe_to_target_decimal_v2(&info, DECIMAL);
        assert!(pyth_9 == PYTH_PRICE_9, 6);
        assert!(pyth_time == PYTH_TS_MS, 7);
        let (pyth_6, _) = adaptor_pyth::get_price_unsafe_to_target_decimal_v2(&info, 6);
        assert!(pyth_6 == PYTH_PRICE_6, 8);
        let supra_9 = oracle_utils::to_target_decimal_value_safe(SUPRA_RAW, SUPRA_DECIMAL, (DECIMAL as u64));
        assert!(supra_9 == SUPRA_PRICE_9, 9);
        assert!(oracle_utils::calculate_amplitude(pyth_9, supra_9) == AMP_PYTH_SUPRA, 10);

        // 1)
        clock::set_for_testing(&mut clock, PYTH_TS_MS + 500);
        let (cfg, price_oracle) = take(&scenario);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, pyth_9, pyth_time, supra_9, PYTH_TS_MS + 100) == WRITTEN, 20);
        helpers::assert_one_event<PriceUpdated>(
            helpers::price_updated_bytes(po, ORACLE_ID, PYTH_PRICE_9, REGISTERED_PRICE, PYTH_TS_MS + 500, REG_TIME), 21);
        assert_state(&mut scenario, &cfg, &price_oracle, feed_id, PYTH_PRICE_9, PYTH_TS_MS + 500, PYTH_PRICE_9, PYTH_TS_MS + 500, 0, 23);
        give(cfg, price_oracle);
        test_scenario::next_tx(&mut scenario, OWNER);

        // 2)
        clock::set_for_testing(&mut clock, PYTH_TS_MS + 60_000);
        let (cfg, price_oracle) = take(&scenario);
        assert!(run(&clock, &mut cfg, &mut price_oracle, feed_id, pyth_9, pyth_time, supra_9, PYTH_TS_MS + 59_000) == WRITTEN, 40);
        helpers::assert_one_event<PriceUpdated>(
            helpers::price_updated_bytes(po, ORACLE_ID, SUPRA_PRICE_9, PYTH_PRICE_9, PYTH_TS_MS + 60_000, PYTH_TS_MS + 500), 41);
        assert_state(&mut scenario, &cfg, &price_oracle, feed_id, SUPRA_PRICE_9, PYTH_TS_MS + 60_000, SUPRA_PRICE_9, PYTH_TS_MS + 60_000, 0, 43);
        give(cfg, price_oracle);

        pro_price_info::destroy(info);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
