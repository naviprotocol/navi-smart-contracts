// The ratio (RR) feed in oracle_pro / config. The RR feed gets its own oracle id (200..=255) and a
// placeholder coin type, is updated by oracle_pro like any feed, and is then bound with set_composite.
//
// Feed updates go through oracle_pro::update_single_price_for_testing_non_abort, the test-only mirror of
// update_single_price_v3 with the provider prices injected, because update_single_price_v3 takes a
// Supra OracleHolder, which has no test-only constructor.
#[test_only]
module oracle::ratio_feed_tests {
    use std::bcs;
    use std::type_name;
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::event;
    use sui::object;
    use sui::test_scenario::{Self, Scenario};

    use oracle::config::{Self, OracleConfig};
    use oracle::oracle::{Self, PriceOracle, OracleAdminCap, PriceUpdated};
    use oracle::oracle_manage;
    use oracle::oracle_pro;
    use oracle::oracle_provider::{pyth_provider, supra_provider};

    // Coin types for the feeds: the LST itself and the placeholders the RR feeds are registered under.
    struct TEST_LST has drop {}
    struct TEST_LST_RATIO has drop {}

    const OWNER: address = @0xA;

    const LST_ID: u8 = 10;
    const RR_ID: u8 = 200;

    // Feed parameters shared by every feed (ms)
    const MAX_TIMESTAMP_DIFF: u64 = 60000;
    const MAX_DURATION_WITHIN_THRESHOLDS: u64 = 10000;
    const HISTORICAL_PRICE_TTL: u64 = 60000;

    // Expected values (exact integers)
    const T0: u64 = 86400000;
    const OWN_RAW: u256 = 2500000000;
    const OWN_RAW_UP: u256 = 2600000000;
    const RATIO_1_00: u256 = 1000000000;
    const RATIO_1_10: u256 = 1100000000;
    const RATIO_RR: u256 = 1068000000;
    const LST_SPAN: u64 = 500;
    const RR_SPAN: u64 = 2000;
    const PRICE_RAW_X_1_00: u256 = 2500000000;
    const PRICE_RAW_X_1_10: u256 = 2750000000;
    const PRICE_UP_X_1_10: u256 = 2860000000;
    const PRICE_RAW_X_RR: u256 = 2670000000;
    const T1: u64 = 1000;
    const T2: u64 = 2000;
    const SECONDARY_NORMAL: u256 = 1069000000;
    const PRIMARY_CRITICAL: u256 = 1070000000;
    const SECONDARY_CRITICAL: u256 = 1400000000;
    const CODE_UPDATED: u8 = 0;
    const CODE_CRITICAL: u8 = 10;

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    // PriceOracle + OracleConfig at clock T0; ids 10 (LST own price) and 200 (ratio range) registered;
    // feed 0 = the LST feed (coin type TEST_LST, id 10, Pyth primary only, span 5%).
    fun setup(): (Scenario, Clock) {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, T0);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let po = test_scenario::take_shared<PriceOracle>(&scenario);
            let admin = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle_manage::create_config(&admin, test_scenario::ctx(&mut scenario));
            oracle::register_token_price(&admin, &clock, &mut po, LST_ID, OWN_RAW, 9);
            oracle::register_token_price(&admin, &clock, &mut po, RR_ID, RATIO_1_00, 9);
            test_scenario::return_shared(po);
            test_scenario::return_to_sender(&scenario, admin);
        };
        create_feed<TEST_LST>(&mut scenario, LST_ID, T1, T2, LST_SPAN);
        add_providers(&mut scenario, 0, false);
        (scenario, clock)
    }

    fun create_feed<CoinType>(scenario: &mut Scenario, oracle_id: u8, t1: u64, t2: u64, span: u64) {
        test_scenario::next_tx(scenario, OWNER);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        oracle_manage::create_price_feed<CoinType>(
            &admin,
            &mut cfg,
            oracle_id,
            MAX_TIMESTAMP_DIFF,
            t1,
            t2,
            MAX_DURATION_WITHIN_THRESHOLDS,
            span,
            0,                      // maximum_effective_price: 0 = no ceiling
            0,                      // minimum_effective_price
            HISTORICAL_PRICE_TTL,
            test_scenario::ctx(scenario),
        );
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(scenario, admin);
    }

    // Pyth as primary; with_secondary adds Supra as secondary.
    fun add_providers(scenario: &mut Scenario, feed_index: u64, with_secondary: bool) {
        test_scenario::next_tx(scenario, OWNER);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        let feed = *vector::borrow(&config::get_vec_feeds(&cfg), feed_index);
        oracle_manage::create_pyth_oracle_provider_config(&admin, &mut cfg, feed, b"00", true);
        oracle_manage::set_primary_oracle_provider(&admin, &mut cfg, feed, pyth_provider());
        if (with_secondary) {
            oracle_manage::create_supra_oracle_provider_config(&admin, &mut cfg, feed, 0, true);
            oracle_manage::set_secondary_oracle_provider(&admin, &mut cfg, feed, supra_provider());
        };
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(scenario, admin);
    }

    fun feed_at(scenario: &mut Scenario, feed_index: u64): address {
        test_scenario::next_tx(scenario, OWNER);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        let feed = *vector::borrow(&config::get_vec_feeds(&cfg), feed_index);
        test_scenario::return_shared(cfg);
        feed
    }

    // One oracle_pro update with both provider prices stamped at the current clock; returns the result
    // code of update_single_price_for_testing_non_abort (0 = PriceOracle updated).
    fun push(scenario: &mut Scenario, clock: &Clock, feed_index: u64, primary: u256, secondary: u256): u8 {
        test_scenario::next_tx(scenario, OWNER);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let feed = *vector::borrow(&config::get_vec_feeds(&cfg), feed_index);
        let now = clock::timestamp_ms(clock);
        let code = oracle_pro::update_single_price_for_testing_non_abort(clock, &mut cfg, &mut po, primary, now, secondary, now, feed);
        test_scenario::return_shared(cfg);
        test_scenario::return_shared(po);
        code
    }

    fun bind(scenario: &mut Scenario, id: u8, ratio_id: u8) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        oracle::set_composite(&admin, &mut po, id, ratio_id, test_scenario::ctx(scenario));
        test_scenario::return_shared(po);
        test_scenario::return_to_sender(scenario, admin);
    }

    // Asserts the exact (valid, value, decimal) tuple with codes code, code + 1, code + 2.
    fun check_price(scenario: &mut Scenario, clock: &Clock, id: u8, valid: bool, value: u256, decimal: u8, code: u64) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let (v, p, d) = oracle::get_token_price(clock, &po, id);
        assert!(v == valid, code);
        assert!(p == value, code + 1);
        assert!(d == decimal, code + 2);
        test_scenario::return_shared(po);
    }

    // Asserts the feed History {price, updated_time} with codes code, code + 1.
    fun check_history(scenario: &mut Scenario, feed_index: u64, price: u256, updated_time: u64, code: u64) {
        test_scenario::next_tx(scenario, OWNER);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        let feed = *vector::borrow(&config::get_vec_feeds(&cfg), feed_index);
        let (history_price, history_time) = config::get_history_price_data_from_feed(config::get_price_feed(&cfg, feed));
        assert!(history_price == price, code);
        assert!(history_time == updated_time, code + 1);
        test_scenario::return_shared(cfg);
    }

    // BCS of PriceUpdated {price_oracle, id, price, last_price, update_at, last_update_at}.
    fun price_updated_bytes(price_oracle: address, id: u8, price: u256, last_price: u256, update_at: u64, last_update_at: u64): vector<u8> {
        let bytes = bcs::to_bytes(&price_oracle);
        vector::append(&mut bytes, bcs::to_bytes(&id));
        vector::append(&mut bytes, bcs::to_bytes(&price));
        vector::append(&mut bytes, bcs::to_bytes(&last_price));
        vector::append(&mut bytes, bcs::to_bytes(&update_at));
        vector::append(&mut bytes, bcs::to_bytes(&last_update_at));
        bytes
    }

    fun finish(scenario: Scenario, clock: Clock) {
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ---------------------------------------------------------------------------------------------
    // Feed identity
    // ---------------------------------------------------------------------------------------------

    // A second feed with the LST's coin type under the unused ratio id 200 is rejected:
    // price_feed_already_exists (6001) in oracle::config.
    #[test]
    #[expected_failure(abort_code = 6001, location = oracle::config)]
    fun test_second_feed_with_lst_coin_type_rejected() {
        let (scenario, clock) = setup();
        create_feed<TEST_LST>(&mut scenario, RR_ID, T1, T2, RR_SPAN);
        finish(scenario, clock);
    }

    // A placeholder coin type under the LST's oracle id 10 is rejected with the same 6001.
    #[test]
    #[expected_failure(abort_code = 6001, location = oracle::config)]
    fun test_placeholder_coin_type_with_used_id_rejected() {
        let (scenario, clock) = setup();
        create_feed<TEST_LST_RATIO>(&mut scenario, LST_ID, T1, T2, RR_SPAN);
        finish(scenario, clock);
    }

    // A distinct placeholder coin type with the registered, unused id 200 is accepted, updates through
    // oracle_pro, and reads (true, 1.068, 9) before binding. After set_composite(10, 200) the LST reads
    // own x ratio and the ratio id reads invalid.
    #[test]
    fun test_placeholder_rr_feed_registers_and_updates() {
        let (scenario, clock) = setup();
        create_feed<TEST_LST_RATIO>(&mut scenario, RR_ID, T1, T2, RR_SPAN);
        add_providers(&mut scenario, 1, false);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            let feeds = config::get_vec_feeds(&cfg);
            assert!(vector::length(&feeds) == 2, 1);
            let lst_feed = *vector::borrow(&feeds, 0);
            let rr_feed = *vector::borrow(&feeds, 1);
            assert!(config::get_oracle_id(&cfg, lst_feed) == LST_ID, 2);
            assert!(config::get_oracle_id(&cfg, rr_feed) == RR_ID, 3);
            assert!(config::get_coin_type(&cfg, lst_feed) == type_name::into_string(type_name::with_defining_ids<TEST_LST>()), 4);
            assert!(config::get_coin_type(&cfg, rr_feed) == type_name::into_string(type_name::with_defining_ids<TEST_LST_RATIO>()), 5);
            test_scenario::return_shared(cfg);
        };
        assert!(push(&mut scenario, &clock, 1, RATIO_RR, 0) == CODE_UPDATED, 10);
        check_price(&mut scenario, &clock, RR_ID, true, RATIO_RR, 9, 20);
        check_history(&mut scenario, 1, RATIO_RR, T0, 30);
        bind(&mut scenario, LST_ID, RR_ID);
        check_price(&mut scenario, &clock, LST_ID, true, PRICE_RAW_X_RR, 9, 40);
        check_price(&mut scenario, &clock, RR_ID, false, RATIO_RR, 9, 50);
        finish(scenario, clock);
    }

    // ---------------------------------------------------------------------------------------------
    // Thresholds on the RR feed
    // ---------------------------------------------------------------------------------------------

    // The RR feed under a placeholder coin type with two sources behaves like any feed: a 0.09% gap is
    // normal and updates PriceOracle and History; a 30.84% gap (> t2) is critical and changes nothing
    // (value, timestamp and History stay at T0).
    #[test]
    fun test_rr_feed_thresholds_apply_like_any_feed() {
        let (scenario, clock) = setup();
        create_feed<TEST_LST_RATIO>(&mut scenario, RR_ID, T1, T2, RR_SPAN);
        add_providers(&mut scenario, 1, true);
        let rr_feed = feed_at(&mut scenario, 1);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
            assert!(config::get_price_diff_threshold1(&cfg, rr_feed) == T1, 1);
            assert!(config::get_price_diff_threshold2(&cfg, rr_feed) == T2, 2);
            test_scenario::return_shared(cfg);
        };
        assert!(push(&mut scenario, &clock, 1, RATIO_RR, SECONDARY_NORMAL) == CODE_UPDATED, 10);
        check_price(&mut scenario, &clock, RR_ID, true, RATIO_RR, 9, 20);
        check_history(&mut scenario, 1, RATIO_RR, T0, 30);
        clock::set_for_testing(&mut clock, T0 + 1000);
        assert!(push(&mut scenario, &clock, 1, PRIMARY_CRITICAL, SECONDARY_CRITICAL) == CODE_CRITICAL, 40);
        check_price(&mut scenario, &clock, RR_ID, true, RATIO_RR, 9, 50);
        check_history(&mut scenario, 1, RATIO_RR, T0, 60);
        // the PriceOracle timestamp is still T0: valid through T0 + 30000, invalid 1 ms later
        clock::set_for_testing(&mut clock, T0 + 30000);
        check_price(&mut scenario, &clock, RR_ID, true, RATIO_RR, 9, 70);
        clock::set_for_testing(&mut clock, T0 + 30001);
        check_price(&mut scenario, &clock, RR_ID, false, RATIO_RR, 9, 80);
        finish(scenario, clock);
    }

    // ---------------------------------------------------------------------------------------------
    // Raw history versus composed output
    // ---------------------------------------------------------------------------------------------

}
