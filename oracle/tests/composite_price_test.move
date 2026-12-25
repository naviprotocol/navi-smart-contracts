#[test_only]
module oracle::composite_price_test {
    use sui::clock;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{Self, PriceOracle, OracleAdminCap, OracleFeederCap};

    const OWNER: address = @0xA;
    const SUI: u8 = 0;
    const USDC: u8 = 1;
    const VSUI: u8 = 5;
    const HASUI: u8 = 6;
    // ratio ids come from the reserved range 200..=255
    const VSUI_RR: u8 = 200;     // vSUI/SUI ratio, 9 decimals
    const HASUI_RR: u8 = 201;    // haSUI/SUI ratio, 9 decimals
    const HASUI_RR_8: u8 = 202;  // same ratio, 8 decimals
    const SUI_PRICE: u256 = 4_000000000;
    // default update_interval is 30 s

    fun setup(scenario: &mut Scenario): clock::Clock {
        oracle::init_for_testing(test_scenario::ctx(scenario));
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));
        test_scenario::next_tx(scenario, OWNER);
        {
            let po = test_scenario::take_shared<PriceOracle>(scenario);
            let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
            oracle::register_token_price(&admin, &clock, &mut po, SUI, SUI_PRICE, 9);
            oracle::register_token_price(&admin, &clock, &mut po, USDC, 1_000000, 6);
            oracle::register_token_price(&admin, &clock, &mut po, VSUI, SUI_PRICE, 9);
            oracle::register_token_price(&admin, &clock, &mut po, HASUI, SUI_PRICE, 9);
            oracle::register_token_price(&admin, &clock, &mut po, VSUI_RR, 1_100000000, 9);
            oracle::register_token_price(&admin, &clock, &mut po, HASUI_RR, 1_050000000, 9);
            oracle::register_token_price(&admin, &clock, &mut po, HASUI_RR_8, 1_05000000, 8);
            test_scenario::return_shared(po);
            test_scenario::return_to_sender(scenario, admin);
        };
        clock
    }

    fun set_composite(scenario: &mut Scenario, id: u8, ratio_id: u8) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        oracle::set_composite(&admin, &mut po, id, ratio_id, test_scenario::ctx(scenario));
        test_scenario::return_shared(po);
        test_scenario::return_to_sender(scenario, admin);
    }

    // Test-only price setter.
    fun push_price(scenario: &mut Scenario, clock: &clock::Clock, id: u8, price: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let feeder = test_scenario::take_from_sender<OracleFeederCap>(scenario);
        oracle::update_token_price_for_testing(&feeder, clock, &mut po, id, price);
        test_scenario::return_shared(po);
        test_scenario::return_to_sender(scenario, feeder);
    }

    fun price(scenario: &mut Scenario, clock: &clock::Clock, id: u8): (bool, u256, u8) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let (valid, value, decimal) = oracle::get_token_price(clock, &po, id);
        test_scenario::return_shared(po);
        (valid, value, decimal)
    }

    fun finish(scenario: Scenario, clock: clock::Clock) {
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_composite_is_own_price_times_ratio() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        let (valid, value, _) = price(&mut scenario, &clock, VSUI);
        assert!(valid && value == SUI_PRICE, 0);                       // before binding: the own price alone
        set_composite(&mut scenario, VSUI, VSUI_RR);
        let (valid, value, decimal) = price(&mut scenario, &clock, VSUI);
        assert!(valid && value == 4_400000000 && decimal == 9, 1);
        let (valid, value, _) = price(&mut scenario, &clock, SUI);
        assert!(valid && value == SUI_PRICE, 2);                        // ordinary asset untouched
        let (valid, value, _) = price(&mut scenario, &clock, VSUI_RR);
        assert!(!valid && value == 1_100000000, 3);                     // a ratio is never a price
        finish(scenario, clock);
    }

    #[test]
    public fun test_ratio_decimals_may_differ() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, HASUI, HASUI_RR_8);
        let (valid, value, decimal) = price(&mut scenario, &clock, HASUI);
        assert!(valid && value == 4_200000000 && decimal == 9, 0);
        finish(scenario, clock);
    }

    #[test]
    public fun test_own_price_update_is_reflected_immediately() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI, VSUI_RR);
        push_price(&mut scenario, &clock, VSUI, 5_000000000);
        let (valid, value, _) = price(&mut scenario, &clock, VSUI);
        assert!(valid && value == 5_500000000, 0);
        finish(scenario, clock);
    }

    #[test]
    public fun test_stale_own_price_invalidates() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI, VSUI_RR);
        clock::increment_for_testing(&mut clock, 20_000);
        push_price(&mut scenario, &clock, VSUI_RR, 1_100000000);       // ratio fresh at t=20s, own price still t=0
        clock::increment_for_testing(&mut clock, 20_000);              // t=40s
        let (valid, value, _) = price(&mut scenario, &clock, VSUI);
        assert!(!valid && value == 4_400000000, 0);
        finish(scenario, clock);
    }

    #[test]
    public fun test_stale_ratio_invalidates() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI, VSUI_RR);
        clock::increment_for_testing(&mut clock, 20_000);
        push_price(&mut scenario, &clock, VSUI, SUI_PRICE);            // own price fresh, ratio still t=0
        clock::increment_for_testing(&mut clock, 20_000);
        let (valid, _, _) = price(&mut scenario, &clock, VSUI);
        assert!(!valid, 0);
        finish(scenario, clock);
    }

    #[test]
    public fun test_remove_composite_restores_both_ids() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI, VSUI_RR);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let po = test_scenario::take_shared<PriceOracle>(&scenario);
            let admin = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            oracle::remove_composite(&admin, &mut po, VSUI);
            assert!(!oracle::is_composite(&po, VSUI) && !oracle::is_ratio(&po, VSUI_RR), 0);
            test_scenario::return_shared(po);
            test_scenario::return_to_sender(&scenario, admin);
        };
        let (valid, value, _) = price(&mut scenario, &clock, VSUI);
        assert!(valid && value == SUI_PRICE, 1);
        let (valid, value, _) = price(&mut scenario, &clock, VSUI_RR);
        assert!(valid && value == 1_100000000, 2);
        finish(scenario, clock);
    }

    #[test]
    public fun test_rebind_releases_old_ratio_id() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI, VSUI_RR);
        set_composite(&mut scenario, VSUI, HASUI_RR);
        let (valid, value, _) = price(&mut scenario, &clock, VSUI);
        assert!(valid && value == 4_200000000, 0);
        let (valid, _, _) = price(&mut scenario, &clock, VSUI_RR);
        assert!(valid, 1);                                              // released: readable again
        let (valid, _, _) = price(&mut scenario, &clock, HASUI_RR);
        assert!(!valid, 2);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    public fun test_rejects_self() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI, VSUI);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    public fun test_rejects_ratio_id_used_twice() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI, VSUI_RR);
        set_composite(&mut scenario, HASUI, VSUI_RR);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    public fun test_rejects_lst_id_as_ratio() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI, VSUI_RR);
        set_composite(&mut scenario, HASUI, VSUI);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    public fun test_rejects_ratio_id_as_lst() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI, VSUI_RR);
        set_composite(&mut scenario, VSUI_RR, HASUI_RR);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 6011, location = oracle::oracle)]
    public fun test_rejects_unknown_oracle() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI, 250);
        finish(scenario, clock);
    }

    fun register(scenario: &mut Scenario, clock: &clock::Clock, id: u8, value: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let po = test_scenario::take_shared<PriceOracle>(scenario);
        let admin = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        oracle::register_token_price(&admin, clock, &mut po, id, value, 9);
        test_scenario::return_shared(po);
        test_scenario::return_to_sender(scenario, admin);
    }

    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    public fun test_rejects_ratio_id_below_reserved_range() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        register(&mut scenario, &clock, 199, 1_100000000);
        set_composite(&mut scenario, VSUI, 199);
        finish(scenario, clock);
    }

    // Swapped arguments are rejected: the asset id must be below 200 and the ratio id in 200..=255.
    #[test]
    #[expected_failure(abort_code = 6014, location = oracle::oracle)]
    public fun test_rejects_swapped_ids() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_composite(&mut scenario, VSUI_RR, VSUI);
        finish(scenario, clock);
    }

    #[test]
    public fun test_accepts_range_boundaries() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        register(&mut scenario, &clock, 199, SUI_PRICE);
        register(&mut scenario, &clock, 255, 1_100000000);
        set_composite(&mut scenario, 199, 255);
        let (valid, value, decimal) = price(&mut scenario, &clock, 199);
        assert!(valid && value == 4_400000000 && decimal == 9, 0);
        finish(scenario, clock);
    }
}
