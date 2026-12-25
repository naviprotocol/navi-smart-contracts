// Composite prices (own feed x ratio feed), oracle side: the get_token_price composition,
// set_composite / remove_composite / is_composite / is_ratio / composite_ratio_id and the CompositeSet /
// CompositeRemoved events.
//
// Asset ids 10, 11, 12, 199 are below the reserved range; ratio ids are 200, 201, 255.
#[test_only]
module oracle::composite_binding_tests {
    use std::bcs;
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::event;
    use sui::object;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{Self, PriceOracle, OracleAdminCap, OracleFeederCap, CompositeSet, CompositeRemoved};

    const OWNER: address = @0xA;

    const ID_1: u8 = 1;        // plain asset, never bound
    const ID_10: u8 = 10;
    const ID_11: u8 = 11;
    const ID_12: u8 = 12;
    const ID_199: u8 = 199;    // highest asset id
    const ID_200: u8 = 200;    // lowest ratio id
    const ID_201: u8 = 201;
    const ID_255: u8 = 255;    // highest ratio id
    const ID_UNKNOWN: u8 = 77; // never registered
    const ID_UNKNOWN_RATIO: u8 = 250; // never registered

    // Expected values (exact integers)
    const PLAIN_1: u256 = 1000000;               // 1.000000 at 6 decimals
    const OWN_10: u256 = 2500000000;
    const RATIO_200: u256 = 1050000000;
    const PRICE_10_RATIO_200: u256 = 2625000000;
    const OWN_11: u256 = 3000000000;
    const RATIO_201: u256 = 1020000000;
    const PRICE_11_RATIO_201: u256 = 3060000000;
    const RATIO_200_NEW: u256 = 1100000000;
    const PRICE_10_RATIO_200_NEW: u256 = 2750000000;
    const PRICE_10_RATIO_201: u256 = 2550000000;
    const PRICE_11_RATIO_200: u256 = 3150000000;
    const OWN_12: u256 = 4000000000;
    const RATIO_255: u256 = 1234567891;
    const PRICE_12_RATIO_255: u256 = 4938271564;
    const OWN_199: u256 = 5000000000;
    const PRICE_199_RATIO_200: u256 = 5250000000;
    const OWN_TRUNC: u256 = 3141592653;
    const RATIO_TRUNC: u256 = 1068123457;
    const PRICE_TRUNC: u256 = 3355608805;
    const OWN_MIXED: u256 = 123456789;
    const RATIO_MIXED: u256 = 1234;
    const PRICE_MIXED: u256 = 152345677;
    const RATIO_16: u256 = 10500000000000000;
    const PRICE_10_RATIO_16: u256 = 2625000000;
    const OWN_BIG: u256 = 1000000000000000000000000000000;
    const RATIO_BIG: u256 = 1000000000000000000;
    const PRICE_BIG: u256 = 100000000000000000000000000000000;
    const OWN_2_128: u256 = 340282366920938463463374607431768211456;
    const RATIO_2_128_MINUS_1: u256 = 340282366920938463463374607431768211455;
    const PRICE_2_128_EDGE: u256 = 11579208923731619542357098500868790785292970229871962557599420;

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    fun start(): (Scenario, Clock) {
        let scenario = test_scenario::begin(OWNER);
        oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        (scenario, clock)
    }

    // Registers every id the tests use, all at clock 0 with the default update_interval (30 s).
    fun setup(): (Scenario, Clock) {
        let (scenario, clock) = start();
        register(&mut scenario, &clock, ID_1, PLAIN_1, 6);
        register(&mut scenario, &clock, ID_10, OWN_10, 9);
        register(&mut scenario, &clock, ID_11, OWN_11, 9);
        register(&mut scenario, &clock, ID_12, OWN_12, 9);
        register(&mut scenario, &clock, ID_199, OWN_199, 9);
        register(&mut scenario, &clock, ID_200, RATIO_200, 9);
        register(&mut scenario, &clock, ID_201, RATIO_201, 9);
        register(&mut scenario, &clock, ID_255, RATIO_255, 9);
        (scenario, clock)
    }

    fun register(scenario: &mut Scenario, clock: &Clock, id: u8, value: u256, decimal: u8) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        oracle::register_token_price(&admin, clock, &mut po, id, value, decimal);
        test_scenario::return_shared(po);
        test_scenario::return_to_sender(scenario, admin);
    }

    // The only price setter of this module.
    fun set_price(scenario: &mut Scenario, clock: &Clock, id: u8, value: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let feeder = test_scenario::take_from_sender<OracleFeederCap>(scenario);
        oracle::update_token_price_for_testing(&feeder, clock, &mut po, id, value);
        test_scenario::return_shared(po);
        test_scenario::return_to_sender(scenario, feeder);
    }

    fun set_interval(scenario: &mut Scenario, interval: u64) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        oracle::set_update_interval(&admin, &mut po, interval);
        test_scenario::return_shared(po);
        test_scenario::return_to_sender(scenario, admin);
    }

    fun bind(scenario: &mut Scenario, id: u8, ratio_id: u8) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        oracle::set_composite(&admin, &mut po, id, ratio_id, test_scenario::ctx(scenario));
        test_scenario::return_shared(po);
        test_scenario::return_to_sender(scenario, admin);
    }

    fun unbind(scenario: &mut Scenario, id: u8) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        oracle::remove_composite(&admin, &mut po, id);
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

    // Asserts is_composite(id) and is_ratio(id) with codes code, code + 1.
    fun check_roles(scenario: &mut Scenario, id: u8, composite: bool, ratio: bool, code: u64) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        assert!(oracle::is_composite(&po, id) == composite, code);
        assert!(oracle::is_ratio(&po, id) == ratio, code + 1);
        test_scenario::return_shared(po);
    }

    fun ratio_of(scenario: &mut Scenario, id: u8): u8 {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let ratio_id = oracle::composite_ratio_id(&po, id);
        test_scenario::return_shared(po);
        ratio_id
    }

    // BCS of CompositeSet / CompositeRemoved: {price_oracle: address, id: u8, ratio_id: u8}.
    fun composite_event_bytes(price_oracle: address, id: u8, ratio_id: u8): vector<u8> {
        let bytes = bcs::to_bytes(&price_oracle);
        vector::append(&mut bytes, bcs::to_bytes(&id));
        vector::append(&mut bytes, bcs::to_bytes(&ratio_id));
        bytes
    }

    fun finish(scenario: Scenario, clock: Clock) {
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ---------------------------------------------------------------------------------------------
    // Freshness boundary
    // ---------------------------------------------------------------------------------------------

    // update_interval = 1000 ms, both legs written at 100 ms: valid at 1100, invalid at 1101.
    // The value and decimal do not depend on the validity flag.
    #[test]
    fun test_both_legs_fresh_through_exact_interval() {
        let (scenario, clock) = setup();
        set_interval(&mut scenario, 1000);
        bind(&mut scenario, ID_10, ID_200);
        clock::set_for_testing(&mut clock, 100);
        set_price(&mut scenario, &clock, ID_10, OWN_10);
        set_price(&mut scenario, &clock, ID_200, RATIO_200);
        clock::set_for_testing(&mut clock, 1100);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 10);
        clock::set_for_testing(&mut clock, 1101);
        check_price(&mut scenario, &clock, ID_10, false, PRICE_10_RATIO_200, 9, 20);
        // far past the interval: still invalid, same value
        clock::set_for_testing(&mut clock, 50000);
        check_price(&mut scenario, &clock, ID_10, false, PRICE_10_RATIO_200, 9, 30);
        finish(scenario, clock);
    }

    // Own leg at 100 ms, ratio leg at 600 ms: at 1101 only the own leg is 1 ms past the interval.
    #[test]
    fun test_own_leg_alone_expires_one_ms_after_interval() {
        let (scenario, clock) = setup();
        set_interval(&mut scenario, 1000);
        bind(&mut scenario, ID_10, ID_200);
        clock::set_for_testing(&mut clock, 100);
        set_price(&mut scenario, &clock, ID_10, OWN_10);
        clock::set_for_testing(&mut clock, 600);
        set_price(&mut scenario, &clock, ID_200, RATIO_200);
        clock::set_for_testing(&mut clock, 1100);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 10);
        clock::set_for_testing(&mut clock, 1101);
        check_price(&mut scenario, &clock, ID_10, false, PRICE_10_RATIO_200, 9, 20);
        finish(scenario, clock);
    }

    // Own leg at 600 ms, ratio leg at 100 ms: at 1101 only the ratio leg is 1 ms past the interval.
    #[test]
    fun test_ratio_leg_alone_expires_one_ms_after_interval() {
        let (scenario, clock) = setup();
        set_interval(&mut scenario, 1000);
        bind(&mut scenario, ID_10, ID_200);
        clock::set_for_testing(&mut clock, 100);
        set_price(&mut scenario, &clock, ID_200, RATIO_200);
        clock::set_for_testing(&mut clock, 600);
        set_price(&mut scenario, &clock, ID_10, OWN_10);
        clock::set_for_testing(&mut clock, 1100);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 10);
        clock::set_for_testing(&mut clock, 1101);
        check_price(&mut scenario, &clock, ID_10, false, PRICE_10_RATIO_200, 9, 20);
        finish(scenario, clock);
    }

    // ---------------------------------------------------------------------------------------------
    // Zero components, truncation, decimals, overflow
    // ---------------------------------------------------------------------------------------------

    // Fresh legs, one of them 0: valid = false, value = 0.
    #[test]
    fun test_zero_own_or_zero_ratio_invalidates_composite() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 10);
        set_price(&mut scenario, &clock, ID_10, 0);
        check_price(&mut scenario, &clock, ID_10, false, 0, 9, 20);
        set_price(&mut scenario, &clock, ID_10, OWN_10);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 30);
        set_price(&mut scenario, &clock, ID_200, 0);
        check_price(&mut scenario, &clock, ID_10, false, 0, 9, 40);
        // the ratio id itself reads its raw 0, never valid
        check_price(&mut scenario, &clock, ID_200, false, 0, 9, 50);
        finish(scenario, clock);
    }

    // own 3.141592653 x ratio 1.068123457 (9 decimals): floor(own * ratio / 1e9).
    #[test]
    fun test_non_round_ratio_truncates_exactly() {
        let (scenario, clock) = setup();
        set_price(&mut scenario, &clock, ID_10, OWN_TRUNC);
        set_price(&mut scenario, &clock, ID_200, RATIO_TRUNC);
        bind(&mut scenario, ID_10, ID_200);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_TRUNC, 9, 10);
        finish(scenario, clock);
    }

    // The ratio's own decimal divides; the asset decimal is returned.
    // 123456789 (8 dec) x 1234 (3 dec) = 152345677 (8 dec); 2.5 (9 dec) x 1.05 at 16 decimals = 2.625.
    #[test]
    fun test_mixed_decimals_use_ratio_decimal() {
        let (scenario, clock) = setup();
        register(&mut scenario, &clock, 20, OWN_MIXED, 8);
        register(&mut scenario, &clock, 220, RATIO_MIXED, 3);
        register(&mut scenario, &clock, 221, RATIO_16, 16);
        bind(&mut scenario, 20, 220);
        bind(&mut scenario, ID_10, 221);
        check_price(&mut scenario, &clock, 20, true, PRICE_MIXED, 8, 10);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_16, 9, 20);
        finish(scenario, clock);
    }

    // Own 1e30 x ratio 1e18 (at the 16-decimal limit) = 1e32, exact, and 2^128 x (2^128 - 1), exact.
    #[test]
    fun test_largest_realistic_inputs_do_not_overflow() {
        let (scenario, clock) = setup();
        register(&mut scenario, &clock, 20, OWN_BIG, 9);
        register(&mut scenario, &clock, 210, RATIO_BIG, 16);
        register(&mut scenario, &clock, 21, OWN_2_128, 9);
        register(&mut scenario, &clock, 211, RATIO_2_128_MINUS_1, 16);
        bind(&mut scenario, 20, 210);
        bind(&mut scenario, 21, 211);
        check_price(&mut scenario, &clock, 20, true, PRICE_BIG, 9, 10);
        check_price(&mut scenario, &clock, 21, true, PRICE_2_128_EDGE, 9, 20);
        finish(scenario, clock);
    }

    // register_token_price rejects decimal 17 with 6014, so a ratio has at most 16 decimals.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_ratio_decimal_above_limit_rejected() {
        let (scenario, clock) = setup();
        register(&mut scenario, &clock, 213, RATIO_BIG, 17);
        finish(scenario, clock);
    }

    // ---------------------------------------------------------------------------------------------
    // Plain ids, unknown ids, objects without composite fields
    // ---------------------------------------------------------------------------------------------

    // A plain id is valid iff value > 0 and age <= interval, with raw value and raw decimal, while other
    // ids are bound.
    #[test]
    fun test_plain_id_keeps_raw_semantics() {
        let (scenario, clock) = setup();
        check_price(&mut scenario, &clock, ID_1, true, PLAIN_1, 6, 10);
        bind(&mut scenario, ID_10, ID_200);
        bind(&mut scenario, ID_11, ID_201);
        check_roles(&mut scenario, ID_1, false, false, 20);
        check_price(&mut scenario, &clock, ID_1, true, PLAIN_1, 6, 30);
        clock::set_for_testing(&mut clock, 30000);       // age == default update_interval
        check_price(&mut scenario, &clock, ID_1, true, PLAIN_1, 6, 40);
        clock::set_for_testing(&mut clock, 30001);
        check_price(&mut scenario, &clock, ID_1, false, PLAIN_1, 6, 50);
        set_price(&mut scenario, &clock, ID_1, 0);
        check_price(&mut scenario, &clock, ID_1, false, 0, 6, 60);
        finish(scenario, clock);
    }

    // Oracle without composite fields: an unknown id aborts 6011 in oracle::oracle.
    #[test]
    #[expected_failure(abort_code = 6011, location = oracle::oracle)]
    fun test_unknown_id_aborts_6011_without_composites() {
        let (scenario, clock) = setup();
        check_roles(&mut scenario, ID_UNKNOWN, false, false, 10);
        test_scenario::next_tx(&mut scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(&scenario);
        let (_, _, _) = oracle::get_token_price(&clock, &po, ID_UNKNOWN);
        test_scenario::return_shared(po);
        finish(scenario, clock);
    }

    // Oracle with composite fields: the same 6011.
    #[test]
    #[expected_failure(abort_code = 6011, location = oracle::oracle)]
    fun test_unknown_id_aborts_6011_with_composites() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        check_roles(&mut scenario, ID_UNKNOWN, false, false, 10);
        test_scenario::next_tx(&mut scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(&scenario);
        let (_, _, _) = oracle::get_token_price(&clock, &po, ID_UNKNOWN);
        test_scenario::return_shared(po);
        finish(scenario, clock);
    }

    // A PriceOracle that never saw set_composite (no COMPOSITE_KEY / RATIO_KEY fields) reads the raw
    // tuple, and is_composite / is_ratio are false for registered and unregistered ids.
    #[test]
    fun test_reads_before_any_binding_return_raw_tuple() {
        let (scenario, clock) = setup();
        check_price(&mut scenario, &clock, ID_10, true, OWN_10, 9, 10);
        check_roles(&mut scenario, ID_10, false, false, 20);
        check_roles(&mut scenario, ID_200, false, false, 30);
        check_roles(&mut scenario, ID_UNKNOWN, false, false, 40);
        // an unbound ratio-range id is an ordinary price
        check_price(&mut scenario, &clock, ID_200, true, RATIO_200, 9, 50);
        // reading again gives the same tuple
        check_price(&mut scenario, &clock, ID_10, true, OWN_10, 9, 60);
        finish(scenario, clock);
    }

    // ---------------------------------------------------------------------------------------------
    // set_composite: product, mappings, events
    // ---------------------------------------------------------------------------------------------

    // 2.5 x 1.05 = 2.625 at 9 decimals, both directions of the mapping, exactly one CompositeSet
    // {price_oracle, 10, 200} and no CompositeRemoved.
    #[test]
    fun test_exact_product_mappings_and_event() {
        let (scenario, clock) = setup();
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let po = test_scenario::take_shared<PriceOracle>(&scenario);
            let admin = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle::set_composite(&admin, &mut po, ID_10, ID_200, test_scenario::ctx(&mut scenario));
            let set_events = event::events_by_type<CompositeSet>();
            assert!(vector::length(&set_events) == 1, 1);
            assert!(bcs::to_bytes(vector::borrow(&set_events, 0)) == composite_event_bytes(object::id_address(&po), ID_10, ID_200), 2);
            assert!(vector::length(&event::events_by_type<CompositeRemoved>()) == 0, 3);
            assert!(oracle::is_composite(&po, ID_10) == true, 4);
            assert!(oracle::is_ratio(&po, ID_10) == false, 5);
            assert!(oracle::is_composite(&po, ID_200) == false, 6);
            assert!(oracle::is_ratio(&po, ID_200) == true, 7);
            assert!(oracle::composite_ratio_id(&po, ID_10) == ID_200, 8);
            test_scenario::return_shared(po);
            test_scenario::return_to_sender(&scenario, admin);
        };
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 10);
        finish(scenario, clock);
    }

    // 10 -> 200 then 10 -> 201 emits exactly one CompositeSet with the new ratio and no CompositeRemoved;
    // 200 is released (is_ratio false, prices again), 201 is the ratio; 11 can then take the freed 200.
    // Both resulting prices are exact.
    #[test]
    fun test_rebind_emits_one_composite_set_with_new_ratio() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let po = test_scenario::take_shared<PriceOracle>(&scenario);
            let admin = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle::set_composite(&admin, &mut po, ID_10, ID_201, test_scenario::ctx(&mut scenario));
            let set_events = event::events_by_type<CompositeSet>();
            assert!(vector::length(&set_events) == 1, 1);
            assert!(bcs::to_bytes(vector::borrow(&set_events, 0)) == composite_event_bytes(object::id_address(&po), ID_10, ID_201), 2);
            assert!(vector::length(&event::events_by_type<CompositeRemoved>()) == 0, 3);
            test_scenario::return_shared(po);
            test_scenario::return_to_sender(&scenario, admin);
        };
        assert!(ratio_of(&mut scenario, ID_10) == ID_201, 4);
        check_roles(&mut scenario, ID_10, true, false, 10);
        check_roles(&mut scenario, ID_200, false, false, 20);
        check_roles(&mut scenario, ID_201, false, true, 30);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_201, 9, 40);
        check_price(&mut scenario, &clock, ID_200, true, RATIO_200, 9, 50);
        bind(&mut scenario, ID_11, ID_200);
        assert!(ratio_of(&mut scenario, ID_11) == ID_200, 60);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_201, 9, 70);
        check_price(&mut scenario, &clock, ID_11, true, PRICE_11_RATIO_200, 9, 80);
        finish(scenario, clock);
    }

    // ---------------------------------------------------------------------------------------------
    // set_composite: reserved range and role rejections (each attempt aborts the transaction; the
    // pre-state is asserted)
    // ---------------------------------------------------------------------------------------------

    // Oracle id 200 as the LST: oracle_id < 200 fails, 6014.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_lst_id_200_rejected() {
        let (scenario, clock) = setup();
        check_roles(&mut scenario, ID_200, false, false, 10);
        check_roles(&mut scenario, ID_201, false, false, 20);
        bind(&mut scenario, ID_200, ID_201);
        finish(scenario, clock);
    }

    // (200, 199): swapped roles across the boundary, 6014.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_pair_200_199_rejected() {
        let (scenario, clock) = setup();
        check_roles(&mut scenario, ID_200, false, false, 10);
        check_roles(&mut scenario, ID_199, false, false, 20);
        bind(&mut scenario, ID_200, ID_199);
        finish(scenario, clock);
    }

    // (10, 199): ratio below the reserved range, 6014.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_pair_10_199_rejected() {
        let (scenario, clock) = setup();
        check_roles(&mut scenario, ID_10, false, false, 10);
        check_roles(&mut scenario, ID_199, false, false, 20);
        bind(&mut scenario, ID_10, ID_199);
        finish(scenario, clock);
    }

    // (10, 10): oracle_id != ratio_id fails, 6014.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_pair_10_10_rejected() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_11, ID_201);           // tables exist, unrelated binding
        check_roles(&mut scenario, ID_10, false, false, 10);
        bind(&mut scenario, ID_10, ID_10);
        finish(scenario, clock);
    }

    // (199, 200): both boundaries of the ranges at once are accepted.
    #[test]
    fun test_pair_199_200_accepted() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_199, ID_200);
        assert!(ratio_of(&mut scenario, ID_199) == ID_200, 1);
        check_roles(&mut scenario, ID_199, true, false, 10);
        check_roles(&mut scenario, ID_200, false, true, 20);
        check_price(&mut scenario, &clock, ID_199, true, PRICE_199_RATIO_200, 9, 30);
        check_price(&mut scenario, &clock, ID_200, false, RATIO_200, 9, 40);
        finish(scenario, clock);
    }

    // With 10 -> 200 and 11 -> 201 bound, sending 10 -> 200 again aborts 6014 (is_ratio(200) is true).
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_identical_binding_twice_rejected() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        bind(&mut scenario, ID_11, ID_201);
        assert!(ratio_of(&mut scenario, ID_10) == ID_200, 1);
        assert!(ratio_of(&mut scenario, ID_11) == ID_201, 2);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 10);
        check_price(&mut scenario, &clock, ID_11, true, PRICE_11_RATIO_201, 9, 20);
        bind(&mut scenario, ID_10, ID_200);
        finish(scenario, clock);
    }

    // 10 -> 201 while 11 owns 201 aborts 6014.
    // Both bindings and prices are asserted right before the attempt.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_rebind_to_ratio_owned_by_other_lst_rejected() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        bind(&mut scenario, ID_11, ID_201);
        assert!(ratio_of(&mut scenario, ID_10) == ID_200, 1);
        assert!(ratio_of(&mut scenario, ID_11) == ID_201, 2);
        check_roles(&mut scenario, ID_200, false, true, 10);
        check_roles(&mut scenario, ID_201, false, true, 20);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 30);
        check_price(&mut scenario, &clock, ID_11, true, PRICE_11_RATIO_201, 9, 40);
        bind(&mut scenario, ID_10, ID_201);
        finish(scenario, clock);
    }

    // 11 (unbound) -> 200 while 10 owns 200 aborts 6014.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_second_lst_on_used_ratio_rejected() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        assert!(ratio_of(&mut scenario, ID_10) == ID_200, 1);
        check_roles(&mut scenario, ID_11, false, false, 10);
        check_price(&mut scenario, &clock, ID_11, true, OWN_11, 9, 20);
        bind(&mut scenario, ID_11, ID_200);
        finish(scenario, clock);
    }

    // With 10 -> 200 and 11 -> 201 bound, a new asset 12 -> 255 is accepted; all three prices are exact.
    #[test]
    fun test_new_lst_on_ratio_255_accepted_with_others_bound() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        bind(&mut scenario, ID_11, ID_201);
        bind(&mut scenario, ID_12, ID_255);
        assert!(ratio_of(&mut scenario, ID_10) == ID_200, 1);
        assert!(ratio_of(&mut scenario, ID_11) == ID_201, 2);
        assert!(ratio_of(&mut scenario, ID_12) == ID_255, 3);
        check_roles(&mut scenario, ID_255, false, true, 10);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 20);
        check_price(&mut scenario, &clock, ID_11, true, PRICE_11_RATIO_201, 9, 30);
        check_price(&mut scenario, &clock, ID_12, true, PRICE_12_RATIO_255, 9, 40);
        finish(scenario, clock);
    }

    // 11 -> 10 while 10 is a composite: 6014.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_composite_as_ratio_rejected() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        check_roles(&mut scenario, ID_10, true, false, 10);
        check_roles(&mut scenario, ID_11, false, false, 20);
        bind(&mut scenario, ID_11, ID_10);
        finish(scenario, clock);
    }

    // 200 -> 201 while 200 is 10's ratio: 6014.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_bound_ratio_as_lst_rejected() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        check_roles(&mut scenario, ID_200, false, true, 10);
        check_roles(&mut scenario, ID_201, false, false, 20);
        bind(&mut scenario, ID_200, ID_201);
        finish(scenario, clock);
    }

    // 200 -> 10 while 10 -> 200 exists would close a cycle: 6014.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    fun test_cycle_back_to_lst_rejected() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        assert!(ratio_of(&mut scenario, ID_10) == ID_200, 1);
        bind(&mut scenario, ID_200, ID_10);
        finish(scenario, clock);
    }

    // Unregistered asset id: 6011.
    #[test]
    #[expected_failure(abort_code = 6011, location = oracle::oracle)]
    fun test_bind_requires_registered_asset() {
        let (scenario, clock) = setup();
        check_roles(&mut scenario, ID_UNKNOWN, false, false, 10);
        check_roles(&mut scenario, ID_200, false, false, 20);
        bind(&mut scenario, ID_UNKNOWN, ID_200);
        finish(scenario, clock);
    }

    // Unregistered ratio id: 6011, with another binding in place.
    #[test]
    #[expected_failure(abort_code = 6011, location = oracle::oracle)]
    fun test_bind_requires_registered_ratio() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_11, ID_201);
        check_roles(&mut scenario, ID_10, false, false, 10);
        check_roles(&mut scenario, ID_UNKNOWN_RATIO, false, false, 20);
        bind(&mut scenario, ID_10, ID_UNKNOWN_RATIO);
        finish(scenario, clock);
    }

    // ---------------------------------------------------------------------------------------------
    // remove_composite and composite_ratio_id
    // ---------------------------------------------------------------------------------------------

    // The tables exist (10 -> 200), 11 is not a key: table::remove aborts EFieldDoesNotExist (1) in
    // sui::dynamic_field.
    #[test]
    #[expected_failure(abort_code = 1, location = sui::dynamic_field)]
    fun test_remove_unbound_id_aborts_in_table() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        check_roles(&mut scenario, ID_11, false, false, 10);
        unbind(&mut scenario, ID_11);
        finish(scenario, clock);
    }

    // No COMPOSITE_KEY field: dynamic_field::borrow_mut aborts EFieldDoesNotExist (1) in
    // sui::dynamic_field.
    #[test]
    #[expected_failure(abort_code = 1, location = sui::dynamic_field)]
    fun test_remove_on_never_configured_oracle_aborts() {
        let (scenario, clock) = setup();
        check_roles(&mut scenario, ID_10, false, false, 10);
        unbind(&mut scenario, ID_10);
        finish(scenario, clock);
    }

    // Removal restores the raw tuple of both ids and both directions; the freed pair binds again to the
    // exact original composed tuple.
    #[test]
    fun test_remove_then_readd_restores_exact_tuple() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 10);
        unbind(&mut scenario, ID_10);
        check_roles(&mut scenario, ID_10, false, false, 20);
        check_roles(&mut scenario, ID_200, false, false, 30);
        check_price(&mut scenario, &clock, ID_10, true, OWN_10, 9, 40);
        check_price(&mut scenario, &clock, ID_200, true, RATIO_200, 9, 50);
        bind(&mut scenario, ID_10, ID_200);
        assert!(ratio_of(&mut scenario, ID_10) == ID_200, 60);
        check_roles(&mut scenario, ID_10, true, false, 70);
        check_roles(&mut scenario, ID_200, false, true, 80);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 90);
        finish(scenario, clock);
    }

    // After 10 -> 200 -> 201, remove_composite(10) emits exactly
    // one CompositeRemoved {price_oracle, 10, 201} (the ratio being removed) and no CompositeSet.
    // The freed ratio 201 can be assigned again (11 -> 201).
    #[test]
    fun test_composite_removed_event_carries_current_ratio() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        bind(&mut scenario, ID_10, ID_201);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let po = test_scenario::take_shared<PriceOracle>(&scenario);
            let admin = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle::remove_composite(&admin, &mut po, ID_10);
            let removed_events = event::events_by_type<CompositeRemoved>();
            assert!(vector::length(&removed_events) == 1, 1);
            assert!(bcs::to_bytes(vector::borrow(&removed_events, 0)) == composite_event_bytes(object::id_address(&po), ID_10, ID_201), 2);
            assert!(vector::length(&event::events_by_type<CompositeSet>()) == 0, 3);
            assert!(oracle::is_composite(&po, ID_10) == false, 4);
            assert!(oracle::is_ratio(&po, ID_201) == false, 5);
            assert!(oracle::is_ratio(&po, ID_200) == false, 6);
            test_scenario::return_shared(po);
            test_scenario::return_to_sender(&scenario, admin);
        };
        check_price(&mut scenario, &clock, ID_10, true, OWN_10, 9, 10);
        bind(&mut scenario, ID_11, ID_201);
        check_price(&mut scenario, &clock, ID_11, true, PRICE_11_RATIO_201, 9, 20);
        finish(scenario, clock);
    }

    // Tables exist, 11 is unbound: table::borrow aborts EFieldDoesNotExist (1) in
    // sui::dynamic_field.
    #[test]
    #[expected_failure(abort_code = 1, location = sui::dynamic_field)]
    fun test_ratio_id_of_unbound_id_aborts() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        check_roles(&mut scenario, ID_11, false, false, 10);
        let _ = ratio_of(&mut scenario, ID_11);
        finish(scenario, clock);
    }

    // Never configured: dynamic_field::borrow aborts EFieldDoesNotExist (1) in
    // sui::dynamic_field.
    #[test]
    #[expected_failure(abort_code = 1, location = sui::dynamic_field)]
    fun test_ratio_id_on_never_configured_oracle_aborts() {
        let (scenario, clock) = setup();
        check_roles(&mut scenario, ID_10, false, false, 10);
        let _ = ratio_of(&mut scenario, ID_10);
        finish(scenario, clock);
    }

    // ---------------------------------------------------------------------------------------------
    // Independence and ratio ids
    // ---------------------------------------------------------------------------------------------

    // 10 -> 200 and 11 -> 201; pushing only ratio 200 (1.05 -> 1.10)
    // changes only 10's price. Mappings stay as they were; removing both bindings at the end shows the
    // raw asset values were never touched.
    #[test]
    fun test_two_lsts_on_different_ratios_are_independent() {
        let (scenario, clock) = setup();
        bind(&mut scenario, ID_10, ID_200);
        bind(&mut scenario, ID_11, ID_201);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200, 9, 10);
        check_price(&mut scenario, &clock, ID_11, true, PRICE_11_RATIO_201, 9, 20);
        set_price(&mut scenario, &clock, ID_200, RATIO_200_NEW);
        check_price(&mut scenario, &clock, ID_10, true, PRICE_10_RATIO_200_NEW, 9, 30);
        check_price(&mut scenario, &clock, ID_11, true, PRICE_11_RATIO_201, 9, 40);
        assert!(ratio_of(&mut scenario, ID_10) == ID_200, 50);
        assert!(ratio_of(&mut scenario, ID_11) == ID_201, 51);
        check_roles(&mut scenario, ID_200, false, true, 60);
        check_roles(&mut scenario, ID_201, false, true, 70);
        check_price(&mut scenario, &clock, ID_200, false, RATIO_200_NEW, 9, 80);
        check_price(&mut scenario, &clock, ID_201, false, RATIO_201, 9, 90);
        unbind(&mut scenario, ID_10);
        unbind(&mut scenario, ID_11);
        check_price(&mut scenario, &clock, ID_10, true, OWN_10, 9, 100);
        check_price(&mut scenario, &clock, ID_11, true, OWN_11, 9, 110);
        finish(scenario, clock);
    }

    // A bound ratio id with a fresh positive value reads
    // (false, raw value, raw decimal), and stays invalid after a fresh push.
    #[test]
    fun test_bound_ratio_is_never_a_price() {
        let (scenario, clock) = setup();
        check_price(&mut scenario, &clock, ID_200, true, RATIO_200, 9, 10);
        bind(&mut scenario, ID_10, ID_200);
        check_price(&mut scenario, &clock, ID_200, false, RATIO_200, 9, 20);
        clock::set_for_testing(&mut clock, 5000);
        set_price(&mut scenario, &clock, ID_200, RATIO_200_NEW);
        check_price(&mut scenario, &clock, ID_200, false, RATIO_200_NEW, 9, 30);
        finish(scenario, clock);
    }
}
