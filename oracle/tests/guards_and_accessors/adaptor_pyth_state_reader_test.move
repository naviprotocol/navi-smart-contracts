// The Pyth Pro adaptor readers that take a Pyth Pro State: adaptor_pyth::get_price_native_v2,
// get_price_to_target_decimal_v2 and get_price_info_object_id_v2, run against a State built with the
// dependency's own test-only publish path (pyth_pro_compatible::setup::init_test_only
// + pyth::init_pyth) and a PriceInfoObject built with its test-only constructor.
//
// Values: magnitude 123456789, expo -8, publish time 1700000000 s, stale threshold 60 s.
#[test_only]
module oracle::adaptor_pyth_state_reader_test {
    use sui::address;
    use sui::clock::{Self, Clock};
    use sui::object;
    use sui::package::UpgradeCap;
    use sui::test_scenario::{Self, Scenario};

    use pyth_pro_compatible::i64 as pro_i64;
    use pyth_pro_compatible::price as pro_price;
    use pyth_pro_compatible::price_feed as pro_price_feed;
    use pyth_pro_compatible::price_identifier as pro_price_identifier;
    use pyth_pro_compatible::price_info::{Self as pro_price_info, PriceInfoObject as ProPriceInfoObject};
    use pyth_pro_compatible::pyth as pro_pyth;
    use pyth_pro_compatible::setup::{Self as pro_setup, DeployerCap};
    use pyth_pro_compatible::state::{Self as pro_state, State as ProState};

    use oracle::adaptor_pyth;

    const OWNER: address = @0xA;

    // pyth_pro_compatible::pyth::E_STALE_PRICE_UPDATE (pyth.move:30).
    const E_STALE_PRICE_UPDATE: u64 = 3;

    const STALE_THRESHOLD_S: u64 = 60;
    const GOVERNANCE_CHAIN: u64 = 1;
    const GOVERNANCE_ADDRESS: vector<u8> = x"0000000000000000000000000000000000000000000000000000000000000001";
    const PAIR_ID: vector<u8> = x"1111111111111111111111111111111111111111111111111111111111111111";

    const MAGNITUDE: u64 = 123_456_789;
    const EXPO: u64 = 8;
    const PUBLISH_TIME_S: u64 = 1_700_000_000;
    const PUBLISH_TIME_MS: u64 = 1_700_000_000_000;
    // 123456789 * 10^-8 at 9 and at 6 decimals.
    const PRICE_9: u256 = 1_234_567_890;
    const PRICE_6: u256 = 1_234_567;

    // Shared Pyth Pro State (stale threshold STALE_THRESHOLD_S, no data sources, fee 0) at a new
    // transaction, plus a clock and one PriceInfoObject for PAIR_ID.
    fun setup(): (Scenario, Clock, ProPriceInfoObject) {
        let scenario = test_scenario::begin(OWNER);
        pro_setup::init_test_only(test_scenario::ctx(&mut scenario));
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let deployer = test_scenario::take_from_sender<DeployerCap>(&scenario);
            let upgrade_cap = test_scenario::take_from_sender<UpgradeCap>(&scenario);
            pro_pyth::init_pyth(
                deployer, upgrade_cap, STALE_THRESHOLD_S, GOVERNANCE_CHAIN, GOVERNANCE_ADDRESS,
                vector[], vector[], 0, test_scenario::ctx(&mut scenario)
            );
        };
        test_scenario::next_tx(&mut scenario, OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        let price = pro_price::new(
            pro_i64::new(MAGNITUDE, false), 1, pro_i64::new(EXPO, true), PUBLISH_TIME_S
        );
        let feed = pro_price_feed::new(pro_price_identifier::from_byte_vec(PAIR_ID), price, price);
        let info = pro_price_info::new_price_info(PUBLISH_TIME_S, PUBLISH_TIME_S, feed);
        let info_object = pro_price_info::new_price_info_object_for_test(info, test_scenario::ctx(&mut scenario));
        (scenario, clock, info_object)
    }

    fun teardown(scenario: Scenario, clock: Clock, info_object: ProPriceInfoObject) {
        pro_price_info::destroy(info_object);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // get_price_native_v2 with the clock 59 s after publication (age < threshold): the magnitude,
    // the negated expo and the publish time in milliseconds.
    #[test]
    fun test_get_price_native_v2_fresh_price_returns_magnitude_expo_and_ms_timestamp() {
        let (scenario, clock, info_object) = setup();
        clock::set_for_testing(&mut clock, PUBLISH_TIME_MS + 59_000);
        let state = test_scenario::take_shared<ProState>(&scenario);
        assert!(pro_state::get_stale_price_threshold_secs(&state) == STALE_THRESHOLD_S, 1);
        let (price, expo, timestamp) = adaptor_pyth::get_price_native_v2(&clock, &state, &info_object);
        assert!(price == MAGNITUDE, 2);
        assert!(expo == EXPO, 3);
        assert!(timestamp == PUBLISH_TIME_MS, 4);
        test_scenario::return_shared(state);
        teardown(scenario, clock, info_object);
    }

    // get_price_native_v2 with the clock exactly 60 s after publication: pyth::check_price_is_fresh
    // requires age < threshold, so the dependency aborts with E_STALE_PRICE_UPDATE.
    #[test]
    #[expected_failure(abort_code = E_STALE_PRICE_UPDATE, location = pyth_pro_compatible::pyth)]
    fun test_get_price_native_v2_at_stale_threshold_aborts_in_pyth() {
        let (scenario, clock, info_object) = setup();
        clock::set_for_testing(&mut clock, PUBLISH_TIME_MS + 60_000);
        let state = test_scenario::take_shared<ProState>(&scenario);
        adaptor_pyth::get_price_native_v2(&clock, &state, &info_object);
        test_scenario::return_shared(state);
        teardown(scenario, clock, info_object);
    }

    // get_price_to_target_decimal_v2 scales expo -8 to 9 decimals (x10) and to 6 decimals (/100)
    // and returns the publish time in milliseconds.
    #[test]
    fun test_get_price_to_target_decimal_v2_scales_to_9_and_6_decimals() {
        let (scenario, clock, info_object) = setup();
        clock::set_for_testing(&mut clock, PUBLISH_TIME_MS);
        let state = test_scenario::take_shared<ProState>(&scenario);
        let (price_9, time_9) = adaptor_pyth::get_price_to_target_decimal_v2(&clock, &state, &info_object, 9);
        assert!(price_9 == PRICE_9, 1);
        assert!(time_9 == PUBLISH_TIME_MS, 2);
        let (price_6, time_6) = adaptor_pyth::get_price_to_target_decimal_v2(&clock, &state, &info_object, 6);
        assert!(price_6 == PRICE_6, 3);
        assert!(time_6 == PUBLISH_TIME_MS, 4);
        test_scenario::return_shared(state);
        teardown(scenario, clock, info_object);
    }

    // get_price_info_object_id_v2 resolves PAIR_ID (as an address) to the object id registered for it
    // in the State's price-info registry.
    #[test]
    fun test_get_price_info_object_id_v2_returns_the_registered_object_id() {
        let (scenario, clock, info_object) = setup();
        let state = test_scenario::take_shared<ProState>(&scenario);
        let expected = object::id(&info_object);
        pro_state::register_price_info_object_for_test(&mut state, pro_price_identifier::from_byte_vec(PAIR_ID), expected);
        let found = adaptor_pyth::get_price_info_object_id_v2(&state, address::from_bytes(PAIR_ID));
        assert!(found == object::id_to_address(&expected), 1);
        test_scenario::return_shared(state);
        teardown(scenario, clock, info_object);
    }
}
