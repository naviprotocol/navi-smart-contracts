// The oracle pipeline end to end: deviation levels and the threshold2 timer, threshold changes, feeder
// cap destruction, the ratio feed with composite reads, provider timestamps ahead of the clock, and the
// stored price validity window.
//
// Prices are pushed with oracle_pro::update_single_price_for_testing_non_abort, the test-only copy of
// update_single_price_v3 that takes the Pyth (primary) and Supra (secondary) prices and timestamps as
// arguments and returns its decision (0 written, 10 + severity rejected by the deviation check,
// 4 no fresh source, 5 range/history). Every write asserts its PriceUpdated with exact BCS, every
// rejected update asserts that no PriceUpdated was emitted, and the timer and threshold-setter events
// are asserted exactly.
#[test_only]
module oracle::price_pipeline_flow_tests {
    use std::bcs;
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::event;
    use sui::object;
    use sui::test_scenario::{Self, Scenario};

    use oracle::config::{Self, OracleConfig, PriceFeedSetPriceDiffThreshold1, PriceFeedSetPriceDiffThreshold2,
        PriceFeedDiffThreshold2TimerUpdated, PriceFeedDiffThreshold2TimerReset};
    use oracle::oracle::{Self, OracleAdminCap, OracleFeederCap, PriceOracle, PriceUpdated, CompositeSet};
    use oracle::oracle_manage;
    use oracle::oracle_pro;
    use oracle::oracle_provider;

    // coin types of the three feeds (only their type names matter)
    struct FLOW_SUI has drop {}
    struct FLOW_VSUI has drop {}
    struct FLOW_VSUI_RATIO has drop {}

    const OWNER: address = @0xA;
    const SUI: u8 = 0;
    const VSUI: u8 = 5;
    const RR: u8 = 200;
    const T0: u64 = 1700000000000;     // realistic clock
    const MAX_DUR: u64 = 10_000;       // max_duration_within_thresholds of the SUI feed

    // ---- expected values
    const U1_SECONDARY: u256 = 2749750000;   // amplitude 999  (threshold1 - 1)
    const U2_SECONDARY: u256 = 2761000000;   // amplitude 1000 (threshold1)
    const U3_SECONDARY: u256 = 3024000000;   // amplitude 2000 (threshold2)
    const U4_SECONDARY: u256 = 2909500000;   // amplitude 1500
    const U5_SECONDARY: u256 = 3048254000;   // amplitude 2001 (threshold2 + 1)
    const U7_SECONDARY: u256 = 3174400000;   // amplitude 2400
    const U8_SECONDARY: u256 = 2827257000;   // amplitude 1001
    const COMPOSITE_R1: u256 = 2755440000;   // 2.58 x 1.068
    const COMPOSITE_R2: u256 = 2760600000;   // 2.58 x 1.07

    struct Ids has copy, drop {
        po: address,
        cfg: address,
        sui_feed: address,
        vsui_feed: address,
        rr_feed: address,
    }

    fun create_feed<T>(scenario: &mut Scenario, oracle_id: u8, t1: u64, t2: u64, span: u64, max_p: u256, min_p: u256): address {
        test_scenario::next_tx(scenario, OWNER);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        oracle_manage::create_price_feed<T>(&admin, &mut cfg, oracle_id, 60_000, t1, t2, MAX_DUR, span, max_p, min_p, 60_000, test_scenario::ctx(scenario));
        let feeds = config::get_vec_feeds(&cfg);
        let feed = *vector::borrow(&feeds, vector::length(&feeds) - 1);
        oracle_manage::create_pyth_oracle_provider_config(&admin, &mut cfg, feed, b"pyth", true);
        oracle_manage::create_supra_oracle_provider_config(&admin, &mut cfg, feed, (oracle_id as u32), true);
        oracle_manage::set_primary_oracle_provider(&admin, &mut cfg, feed, oracle_provider::pyth_provider());
        oracle_manage::set_secondary_oracle_provider(&admin, &mut cfg, feed, oracle_provider::supra_provider());
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(scenario, admin);
        feed
    }

    /// PriceOracle (update_interval 15 s) with ids 0, 5 and 200; feeds with Pyth primary and Supra
    /// secondary: SUI (0 < 1000 < 2000), vSUI's own feed (same), RR (0 < 100 < 200, placeholder type).
    fun setup(): (Scenario, Clock, Ids) {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        clock::set_for_testing(&mut clock, T0);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let po = test_scenario::take_shared<PriceOracle>(&scenario);
            let admin = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle::set_update_interval(&admin, &mut po, 15_000);
            oracle::register_token_price(&admin, &clock, &mut po, SUI, 2_500_000_000, 9);
            oracle::register_token_price(&admin, &clock, &mut po, VSUI, 2_500_000_000, 9);
            oracle::register_token_price(&admin, &clock, &mut po, RR, 1_068_000_000, 9);
            oracle_manage::create_config(&admin, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(po);
            test_scenario::return_to_sender(&scenario, admin);
        };
        let sui_feed = create_feed<FLOW_SUI>(&mut scenario, SUI, 1000, 2000, 2000, 10_000_000_000, 100_000_000);
        let vsui_feed = create_feed<FLOW_VSUI>(&mut scenario, VSUI, 1000, 2000, 2000, 10_000_000_000, 100_000_000);
        let rr_feed = create_feed<FLOW_VSUI_RATIO>(&mut scenario, RR, 100, 200, 1000, 2_000_000_000, 500_000_000);
        test_scenario::next_tx(&mut scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(&scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(&scenario);
        let ids = Ids { po: object::id_address(&po), cfg: config::get_config_id_to_address(&cfg), sui_feed, vsui_feed, rr_feed };
        test_scenario::return_shared(po);
        test_scenario::return_shared(cfg);
        (scenario, clock, ids)
    }

    fun upd(scenario: &mut Scenario, clock: &Clock, feed: address, p: u256, pt: u64, s: u256, st: u64): u8 {
        test_scenario::next_tx(scenario, OWNER);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let r = oracle_pro::update_single_price_for_testing_non_abort(clock, &mut cfg, &mut po, p, pt, s, st, feed);
        test_scenario::return_shared(cfg);
        test_scenario::return_shared(po);
        r
    }

    fun price(scenario: &mut Scenario, clock: &Clock, id: u8): (bool, u256, u8) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let (v, p, d) = oracle::get_token_price(clock, &po, id);
        test_scenario::return_shared(po);
        (v, p, d)
    }

    /// (timer, history price, history time) of a feed
    fun feed_state(scenario: &mut Scenario, feed: address): (u64, u256, u64) {
        test_scenario::next_tx(scenario, OWNER);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        let timer = config::get_diff_threshold2_timer(&cfg, feed);
        let (hp, ht) = config::get_history_price_data_from_feed(config::get_price_feed(&cfg, feed));
        test_scenario::return_shared(cfg);
        (timer, hp, ht)
    }

    fun set_t1(scenario: &mut Scenario, feed: address, v: u64) {
        test_scenario::next_tx(scenario, OWNER);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        oracle_manage::set_price_diff_threshold1_to_price_feed(&admin, &mut cfg, feed, v);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(scenario, admin);
    }

    fun set_t2(scenario: &mut Scenario, feed: address, v: u64) {
        test_scenario::next_tx(scenario, OWNER);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        let cfg = test_scenario::take_shared<OracleConfig>(scenario);
        oracle_manage::set_price_diff_threshold2_to_price_feed(&admin, &mut cfg, feed, v);
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(scenario, admin);
    }

    // ---- events (same transaction only)

    fun assert_price_updated(po: address, id: u8, p: u256, last_p: u256, at: u64, last_at: u64, code: u64) {
        let evs = event::events_by_type<PriceUpdated>();
        assert!(vector::length(&evs) == 1, code);
        let expected = bcs::to_bytes(&po);
        vector::append(&mut expected, bcs::to_bytes(&id));
        vector::append(&mut expected, bcs::to_bytes(&p));
        vector::append(&mut expected, bcs::to_bytes(&last_p));
        vector::append(&mut expected, bcs::to_bytes(&at));
        vector::append(&mut expected, bcs::to_bytes(&last_at));
        assert!(bcs::to_bytes(vector::borrow(&evs, 0)) == expected, code + 1);
    }

    fun assert_no_price_updated(code: u64) {
        assert!(vector::length(&event::events_by_type<PriceUpdated>()) == 0, code);
    }

    fun assert_timer_updated_event(feed: address, at: u64, code: u64) {
        let evs = event::events_by_type<PriceFeedDiffThreshold2TimerUpdated>();
        assert!(vector::length(&evs) == 1, code);
        let expected = bcs::to_bytes(&feed);
        vector::append(&mut expected, bcs::to_bytes(&at));
        assert!(bcs::to_bytes(vector::borrow(&evs, 0)) == expected, code + 1);
    }

    fun assert_timer_reset_event(feed: address, started: u64, code: u64) {
        let evs = event::events_by_type<PriceFeedDiffThreshold2TimerReset>();
        assert!(vector::length(&evs) == 1, code);
        let expected = bcs::to_bytes(&feed);
        vector::append(&mut expected, bcs::to_bytes(&started));
        assert!(bcs::to_bytes(vector::borrow(&evs, 0)) == expected, code + 1);
    }

    fun assert_threshold_event<T: copy + drop>(cfg: address, feed: address, value: u64, before: u64, code: u64) {
        let evs = event::events_by_type<T>();
        assert!(vector::length(&evs) == 1, code);
        let expected = bcs::to_bytes(&cfg);
        vector::append(&mut expected, bcs::to_bytes(&feed));
        vector::append(&mut expected, bcs::to_bytes(&value));
        vector::append(&mut expected, bcs::to_bytes(&before));
        assert!(bcs::to_bytes(vector::borrow(&evs, 0)) == expected, code + 1);
    }

    fun finish(scenario: Scenario, clock: Clock) {
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ================================================================ the flow

    #[test]
    public fun test_oracle_pipeline_end_to_end() {
        let (scenario, clock, ids) = setup();
        let s = &mut scenario;

        // ---- step 1: deviation classes on the SUI feed (threshold1 = 1000, threshold2 = 2000, 10 s window)
        // U1: amplitude 999 < threshold1 -> normal, written, no timer
        clock::set_for_testing(&mut clock, T0 + 1_000);
        assert!(upd(s, &clock, ids.sui_feed, 2_500_000_000, T0 + 1_000, U1_SECONDARY, T0 + 1_000) == 0, 1);
        assert_price_updated(ids.po, SUI, 2_500_000_000, 2_500_000_000, T0 + 1_000, T0, 2);
        assert!(vector::length(&event::events_by_type<PriceFeedDiffThreshold2TimerUpdated>()) == 0, 4);
        let (timer, hp, ht) = feed_state(s, ids.sui_feed);
        assert!(timer == 0 && hp == 2_500_000_000 && ht == T0 + 1_000, 5);

        // U2: amplitude exactly threshold1 -> warning: written, the timer starts now
        clock::set_for_testing(&mut clock, T0 + 2_000);
        assert!(upd(s, &clock, ids.sui_feed, 2_510_000_000, T0 + 2_000, U2_SECONDARY, T0 + 2_000) == 0, 6);
        assert_price_updated(ids.po, SUI, 2_510_000_000, 2_500_000_000, T0 + 2_000, T0 + 1_000, 7);
        assert_timer_updated_event(ids.sui_feed, T0 + 2_000, 9);
        let (timer, hp, _) = feed_state(s, ids.sui_feed);
        assert!(timer == T0 + 2_000 && hp == 2_510_000_000, 11);

        // U3: amplitude exactly threshold2, exactly at timer + max_duration -> still warning, written
        clock::set_for_testing(&mut clock, T0 + 2_000 + MAX_DUR);
        assert!(upd(s, &clock, ids.sui_feed, 2_520_000_000, T0 + 12_000, U3_SECONDARY, T0 + 12_000) == 0, 12);
        assert_price_updated(ids.po, SUI, 2_520_000_000, 2_510_000_000, T0 + 12_000, T0 + 2_000, 13);
        assert!(vector::length(&event::events_by_type<PriceFeedDiffThreshold2TimerUpdated>()) == 0, 15);
        let (timer, _, _) = feed_state(s, ids.sui_feed);
        assert!(timer == T0 + 2_000, 16);

        // U4: 1 ms past the window, amplitude 1500 -> major (severity 1): not written
        clock::set_for_testing(&mut clock, T0 + 12_001);
        assert!(upd(s, &clock, ids.sui_feed, 2_530_000_000, T0 + 12_001, U4_SECONDARY, T0 + 12_001) == 11, 17);
        assert_no_price_updated(18);
        let (valid, value, _) = price(s, &clock, SUI);
        assert!(valid == true && value == 2_520_000_000, 19);
        let (timer, hp, ht) = feed_state(s, ids.sui_feed);
        assert!(timer == T0 + 2_000 && hp == 2_520_000_000 && ht == T0 + 12_000, 20);

        // U5: amplitude threshold2 + 1 -> critical (severity 0): not written
        clock::set_for_testing(&mut clock, T0 + 13_000);
        assert!(upd(s, &clock, ids.sui_feed, 2_540_000_000, T0 + 13_000, U5_SECONDARY, T0 + 13_000) == 10, 21);
        assert_no_price_updated(22);
        let (valid, value, _) = price(s, &clock, SUI);
        assert!(valid == true && value == 2_520_000_000, 23);

        // U6: sources agree -> normal, written, the timer is reset
        clock::set_for_testing(&mut clock, T0 + 14_000);
        assert!(upd(s, &clock, ids.sui_feed, 2_550_000_000, T0 + 14_000, 2_550_000_000, T0 + 14_000) == 0, 24);
        assert_price_updated(ids.po, SUI, 2_550_000_000, 2_520_000_000, T0 + 14_000, T0 + 12_000, 25);
        assert_timer_reset_event(ids.sui_feed, T0 + 2_000, 27);
        let (timer, _, _) = feed_state(s, ids.sui_feed);
        assert!(timer == 0, 29);

        // ---- step 2: re-tune (raise threshold2 first, lower threshold1 first)
        clock::set_for_testing(&mut clock, T0 + 15_000);
        set_t2(s, ids.sui_feed, 3000);
        assert_threshold_event<PriceFeedSetPriceDiffThreshold2>(ids.cfg, ids.sui_feed, 3000, 2000, 30);
        set_t1(s, ids.sui_feed, 2500);
        assert_threshold_event<PriceFeedSetPriceDiffThreshold1>(ids.cfg, ids.sui_feed, 2500, 1000, 32);
        // amplitude 2400 is now normal (it was critical before): written
        clock::set_for_testing(&mut clock, T0 + 16_000);
        assert!(upd(s, &clock, ids.sui_feed, 2_560_000_000, T0 + 16_000, U7_SECONDARY, T0 + 16_000) == 0, 34);
        assert_price_updated(ids.po, SUI, 2_560_000_000, 2_550_000_000, T0 + 16_000, T0 + 14_000, 35);
        set_t1(s, ids.sui_feed, 500);
        assert_threshold_event<PriceFeedSetPriceDiffThreshold1>(ids.cfg, ids.sui_feed, 500, 2500, 37);
        set_t2(s, ids.sui_feed, 1000);
        assert_threshold_event<PriceFeedSetPriceDiffThreshold2>(ids.cfg, ids.sui_feed, 1000, 3000, 39);
        test_scenario::next_tx(s, OWNER);
        {
            let cfg = test_scenario::take_shared<OracleConfig>(s);
            assert!(config::get_price_diff_threshold1(&cfg, ids.sui_feed) == 500, 41);
            assert!(config::get_price_diff_threshold2(&cfg, ids.sui_feed) == 1000, 42);
            test_scenario::return_shared(cfg);
        };
        // amplitude 1001 is now critical (it was a warning before): not written
        clock::set_for_testing(&mut clock, T0 + 17_000);
        assert!(upd(s, &clock, ids.sui_feed, 2_570_000_000, T0 + 17_000, U8_SECONDARY, T0 + 17_000) == 10, 43);
        assert_no_price_updated(44);

        // ---- step 3: the feeder cap is destroyed; the pipeline keeps writing
        test_scenario::next_tx(s, OWNER);
        {
            let cap = test_scenario::take_from_sender<OracleFeederCap>(s);
            oracle::destroy_feeder_cap(cap);
        };
        test_scenario::next_tx(s, OWNER);
        assert!(test_scenario::has_most_recent_for_sender<OracleFeederCap>(s) == false, 45);
        clock::set_for_testing(&mut clock, T0 + 19_000);
        assert!(upd(s, &clock, ids.sui_feed, 2_580_000_000, T0 + 19_000, 2_580_000_000, T0 + 19_000) == 0, 46);
        // last write was U7 at +16 s: the rejected U8 wrote nothing
        assert_price_updated(ids.po, SUI, 2_580_000_000, 2_560_000_000, T0 + 19_000, T0 + 16_000, 47);
        assert!(upd(s, &clock, ids.vsui_feed, 2_580_000_000, T0 + 19_000, 2_580_000_000, T0 + 19_000) == 0, 49);
        assert_price_updated(ids.po, VSUI, 2_580_000_000, 2_500_000_000, T0 + 19_000, T0, 50);

        // ---- step 5: the RR feed through the same pipeline; composite reads follow it
        clock::set_for_testing(&mut clock, T0 + 20_000);
        test_scenario::next_tx(s, OWNER);
        {
            let po = test_scenario::take_shared<PriceOracle>(s);
            let admin = test_scenario::take_from_sender<OracleAdminCap>(s);
            oracle::set_composite(&admin, &mut po, VSUI, RR, test_scenario::ctx(s));
            test_scenario::return_shared(po);
            test_scenario::return_to_sender(s, admin);
        };
        let evs = event::events_by_type<CompositeSet>();
        let (vsui_id, rr_id) = (VSUI, RR);
        let expected = bcs::to_bytes(&ids.po);
        vector::append(&mut expected, bcs::to_bytes(&vsui_id));
        vector::append(&mut expected, bcs::to_bytes(&rr_id));
        assert!(vector::length(&evs) == 1 && bcs::to_bytes(vector::borrow(&evs, 0)) == expected, 52);
        assert!(upd(s, &clock, ids.rr_feed, 1_068_000_000, T0 + 20_000, 1_068_000_000, T0 + 20_000) == 0, 53);
        assert_price_updated(ids.po, RR, 1_068_000_000, 1_068_000_000, T0 + 20_000, T0, 54);
        let (valid, value, decimal) = price(s, &clock, VSUI);
        assert!(valid == true && value == COMPOSITE_R1 && decimal == 9, 56);
        let (valid, value, _) = price(s, &clock, RR);
        assert!(valid == false && value == 1_068_000_000, 57);       // a bound ratio is never a price

        clock::set_for_testing(&mut clock, T0 + 21_000);
        assert!(upd(s, &clock, ids.rr_feed, 1_070_000_000, T0 + 21_000, 1_070_000_000, T0 + 21_000) == 0, 58);
        assert_price_updated(ids.po, RR, 1_070_000_000, 1_068_000_000, T0 + 21_000, T0 + 20_000, 59);
        let (valid, value, _) = price(s, &clock, VSUI);
        assert!(valid == true && value == COMPOSITE_R2, 61);

        // an RR update whose sources disagree by 2.77% (> threshold2 = 2%) is not written
        clock::set_for_testing(&mut clock, T0 + 22_000);
        assert!(upd(s, &clock, ids.rr_feed, 1_080_000_000, T0 + 22_000, 1_110_000_000, T0 + 22_000) == 10, 62);
        assert_no_price_updated(63);
        let (valid, value, _) = price(s, &clock, VSUI);
        assert!(valid == true && value == COMPOSITE_R2, 64);

        // the RR (last written at +21 s) is valid for exactly update_interval; vSUI's own feed is kept fresh
        clock::set_for_testing(&mut clock, T0 + 36_000);
        assert!(upd(s, &clock, ids.vsui_feed, 2_580_000_000, T0 + 36_000, 2_580_000_000, T0 + 36_000) == 0, 65);
        let (valid, value, _) = price(s, &clock, VSUI);
        assert!(valid == true && value == COMPOSITE_R2, 66);
        clock::set_for_testing(&mut clock, T0 + 36_001);
        let (valid, value, _) = price(s, &clock, VSUI);
        assert!(valid == false && value == COMPOSITE_R2, 67);

        // ---- step 6: source timestamps ahead of the clock are not fresh
        clock::set_for_testing(&mut clock, T0 + 37_000);
        // both sources 1 ms in the future: no fresh source, nothing written
        assert!(upd(s, &clock, ids.sui_feed, 2_590_000_000, T0 + 37_001, 2_590_000_000, T0 + 37_001) == 4, 68);
        assert_no_price_updated(69);
        // both sources at the clock: written
        clock::set_for_testing(&mut clock, T0 + 38_000);
        assert!(upd(s, &clock, ids.sui_feed, 2_600_000_000, T0 + 38_000, 2_600_000_000, T0 + 38_000) == 0, 73);
        assert_price_updated(ids.po, SUI, 2_600_000_000, 2_580_000_000, T0 + 38_000, T0 + 19_000, 74);

        // ---- step 7: a price is valid for exactly update_interval after its write
        clock::set_for_testing(&mut clock, T0 + 53_000);
        let (valid, value, _) = price(s, &clock, SUI);
        assert!(valid == true && value == 2_600_000_000, 76);
        clock::set_for_testing(&mut clock, T0 + 53_001);
        let (valid, value, _) = price(s, &clock, SUI);
        assert!(valid == false && value == 2_600_000_000, 77);
        finish(scenario, clock);
    }

    // Raising threshold1 above threshold2 first aborts 6014.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    public fun test_retune_raise_threshold1_first_aborts() {
        let (scenario, clock, ids) = setup();
        set_t1(&mut scenario, ids.sui_feed, 2500);
        finish(scenario, clock);
    }

    // Lowering threshold2 below threshold1 first aborts 6014.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::config)]
    public fun test_retune_lower_threshold2_first_aborts() {
        let (scenario, clock, ids) = setup();
        set_t2(&mut scenario, ids.sui_feed, 3000);
        set_t1(&mut scenario, ids.sui_feed, 2500);
        set_t2(&mut scenario, ids.sui_feed, 1000);
        finish(scenario, clock);
    }

    // update_token_price aborts 0 with a valid feeder cap.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    public fun test_update_token_price_aborts_0() {
        let (scenario, clock, _) = setup();
        test_scenario::next_tx(&mut scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(&scenario);
        let cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
        oracle::update_token_price(&cap, &clock, &mut po, SUI, 3_000_000_000);
        test_scenario::return_shared(po);
        test_scenario::return_to_sender(&scenario, cap);
        finish(scenario, clock);
    }

    // update_token_price_batch aborts 0.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle)]
    public fun test_update_token_price_batch_aborts_0() {
        let (scenario, clock, _) = setup();
        test_scenario::next_tx(&mut scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(&scenario);
        let cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
        oracle::update_token_price_batch(&cap, &clock, &mut po, vector[SUI, VSUI], vector[3_000_000_000, 3_000_000_000]);
        test_scenario::return_shared(po);
        test_scenario::return_to_sender(&scenario, cap);
        finish(scenario, clock);
    }

    fun admin_and_config(scenario: &mut Scenario): (OracleAdminCap, OracleConfig) {
        test_scenario::next_tx(scenario, OWNER);
        (test_scenario::take_from_sender<OracleAdminCap>(scenario), test_scenario::take_shared<OracleConfig>(scenario))
    }

    fun put_back(scenario: &mut Scenario, admin: OracleAdminCap, cfg: OracleConfig) {
        test_scenario::return_shared(cfg);
        test_scenario::return_to_sender(scenario, admin);
    }

    // create_switchboard_oracle_provider_config aborts 0.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle_manage)]
    public fun test_switchboard_create_config_aborts_0() {
        let (scenario, clock, ids) = setup();
        let (admin, cfg) = admin_and_config(&mut scenario);
        oracle_manage::create_switchboard_oracle_provider_config(&admin, &mut cfg, ids.sui_feed, b"sb", true);
        put_back(&mut scenario, admin, cfg);
        finish(scenario, clock);
    }

    // set_switchboard_price_source_pair_id aborts 0.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle_manage)]
    public fun test_switchboard_set_pair_id_aborts_0() {
        let (scenario, clock, ids) = setup();
        let (admin, cfg) = admin_and_config(&mut scenario);
        oracle_manage::set_switchboard_price_source_pair_id(&admin, &mut cfg, ids.sui_feed, b"sb");
        put_back(&mut scenario, admin, cfg);
        finish(scenario, clock);
    }

    // enable_switchboard_oracle_provider aborts 0.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle_manage)]
    public fun test_switchboard_enable_aborts_0() {
        let (scenario, clock, ids) = setup();
        let (admin, cfg) = admin_and_config(&mut scenario);
        oracle_manage::enable_switchboard_oracle_provider(&admin, &mut cfg, ids.sui_feed);
        put_back(&mut scenario, admin, cfg);
        finish(scenario, clock);
    }

    // disable_switchboard_oracle_provider aborts 0.
    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle_manage)]
    public fun test_switchboard_disable_aborts_0() {
        let (scenario, clock, ids) = setup();
        let (admin, cfg) = admin_and_config(&mut scenario);
        oracle_manage::disable_switchboard_oracle_provider(&admin, &mut cfg, ids.sui_feed);
        put_back(&mut scenario, admin, cfg);
        finish(scenario, clock);
    }
}
