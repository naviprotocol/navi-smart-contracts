#[test_only]
module lending_core::param_invariants_tests {
    use sui::clock;
    use sui::test_scenario::{Self, Scenario};

    use lending_core::emode_base_setup::{initial_protocol, init_emode_setup};
    use lending_core::manage;
    use lending_core::storage::{Self, Storage, StorageAdminCap, OwnerCap};

    const OWNER: address = @0xA;
    const RAY: u256 = 1_000_000_000_000_000_000_000_000_000;
    // emode_base_setup reserves: asset 0 (SUI) ltv 55% / lt 70% / bonus 10% / ratio 35%,
    // asset 1 (USDC) ltv 60% / lt 85%, asset 2 (USDT) ltv 70% / lt 75%

    fun setup(scenario: &mut Scenario): clock::Clock {
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));
        initial_protocol(scenario, &clock, false, false);
        test_scenario::next_tx(scenario, OWNER);
        clock
    }

    fun set_ltv(scenario: &mut Scenario, asset: u8, v: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let cap = test_scenario::take_from_sender<OwnerCap>(scenario);
        storage::set_ltv(&cap, &mut storage, asset, v);
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, cap);
    }
    fun set_lt(scenario: &mut Scenario, asset: u8, v: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let cap = test_scenario::take_from_sender<OwnerCap>(scenario);
        storage::set_liquidation_threshold(&cap, &mut storage, asset, v);
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, cap);
    }
    fun set_bonus(scenario: &mut Scenario, asset: u8, v: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let cap = test_scenario::take_from_sender<OwnerCap>(scenario);
        storage::set_liquidation_bonus(&cap, &mut storage, asset, v);
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, cap);
    }
    fun set_ratio(scenario: &mut Scenario, asset: u8, v: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let cap = test_scenario::take_from_sender<OwnerCap>(scenario);
        storage::set_liquidation_ratio(&cap, &mut storage, asset, v);
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, cap);
    }
    fun pair(scenario: &mut Scenario, a: storage::EmodeAsset, b: storage::EmodeAsset) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
        manage::create_emode_pair(&cap, &mut storage, a, b);
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, cap);
    }
    fun finish(scenario: Scenario, clock: clock::Clock) {
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ---- reserve: ltv <= lt
    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_set_ltv_above_lt_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_ltv(&mut scenario, 0, RAY * 71 / 100);
        finish(scenario, clock);
    }

    #[test]
    public fun test_set_ltv_equal_to_lt_allowed() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_ltv(&mut scenario, 0, RAY * 70 / 100);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(storage::get_asset_ltv(&storage, 0) == RAY * 70 / 100, 0);
            test_scenario::return_shared(storage);
        };
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_set_lt_below_ltv_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_lt(&mut scenario, 0, RAY * 54 / 100);
        finish(scenario, clock);
    }

    // ---- reserve: lt * (1 + bonus) <= 1, boundary at lt 80% / bonus 25%
    #[test]
    public fun test_bonus_at_boundary_allowed() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_lt(&mut scenario, 0, RAY * 80 / 100);
        set_bonus(&mut scenario, 0, RAY * 25 / 100);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (_, bonus, lt) = storage::get_liquidation_factors(&mut storage, 0);
            assert!(bonus == RAY * 25 / 100 && lt == RAY * 80 / 100, 0);
            test_scenario::return_shared(storage);
        };
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_bonus_over_boundary_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_lt(&mut scenario, 0, RAY * 80 / 100);
        set_bonus(&mut scenario, 0, RAY * 25 / 100 + 1);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_lt_over_boundary_for_current_bonus_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_lt(&mut scenario, 0, RAY * 80 / 100);
        set_bonus(&mut scenario, 0, RAY * 25 / 100);
        set_lt(&mut scenario, 0, RAY * 80 / 100 + 1);
        finish(scenario, clock);
    }

    // ---- reserve: ratio * (1 + bonus) <= 0.9 (MAX_SEIZURE_FACTOR), boundary at ratio 72% / bonus 25%
    #[test]
    public fun test_ratio_at_boundary_allowed() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_lt(&mut scenario, 0, RAY * 80 / 100);
        set_bonus(&mut scenario, 0, RAY * 25 / 100);
        set_ratio(&mut scenario, 0, RAY * 72 / 100);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (ratio, _, _) = storage::get_liquidation_factors(&mut storage, 0);
            assert!(ratio == RAY * 72 / 100, 0);
            test_scenario::return_shared(storage);
        };
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_ratio_over_boundary_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_lt(&mut scenario, 0, RAY * 80 / 100);
        set_bonus(&mut scenario, 0, RAY * 25 / 100);
        set_ratio(&mut scenario, 0, RAY * 72 / 100 + 1);
        finish(scenario, clock);
    }

    // ratio 80% with bonus 25% (product exactly 1) is above the 0.9 limit and is rejected.
    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_ratio_at_full_seizure_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_lt(&mut scenario, 0, RAY * 80 / 100);
        set_bonus(&mut scenario, 0, RAY * 25 / 100);
        set_ratio(&mut scenario, 0, RAY * 80 / 100);
        finish(scenario, clock);
    }

    // ---- emode
    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_emode_pair_ltv_above_lt_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        let a = storage::create_emode_asset_for_testing(1, true, true, RAY * 90 / 100, RAY * 80 / 100, RAY * 5 / 100);
        let b = storage::create_emode_asset_for_testing(2, true, true, RAY * 90 / 100, RAY * 95 / 100, RAY * 5 / 100);
        pair(&mut scenario, a, b);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_emode_collateral_stricter_than_reserve_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        // asset 1 reserve lt is 85%; an emode lt of 80% would be stricter
        let a = storage::create_emode_asset_for_testing(1, true, true, RAY * 60 / 100, RAY * 80 / 100, RAY * 5 / 100);
        let b = storage::create_emode_asset_for_testing(2, true, true, RAY * 90 / 100, RAY * 95 / 100, RAY * 5 / 100);
        pair(&mut scenario, a, b);
        finish(scenario, clock);
    }

    // ---- emode: reserve ratio * (1 + emode bonus) <= 0.9 (emode liquidations use the reserve's ratio)
    // asset 2 reserve: bonus 5%, ratio 80% (0.8 * 1.05 = 0.84); the two tests differ only in the emode bonus
    fun asset2_ratio_80(scenario: &mut Scenario) {
        set_bonus(scenario, 2, RAY * 5 / 100);
        set_ratio(scenario, 2, RAY * 80 / 100);
    }

    #[test]
    public fun test_emode_bonus_within_reserve_ratio_allowed() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        asset2_ratio_80(&mut scenario);
        // 0.8 * 1.10 = 0.88
        let a = storage::create_emode_asset_for_testing(1, true, true, RAY * 90 / 100, RAY * 95 / 100, RAY * 5 / 100);
        let b = storage::create_emode_asset_for_testing(2, true, true, RAY * 80 / 100, RAY * 85 / 100, RAY * 10 / 100);
        pair(&mut scenario, a, b);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (_, _, bonus) = storage::get_emode_asset_info(&storage, 0, 2);
            assert!(bonus == RAY * 10 / 100, 0);
            test_scenario::return_shared(storage);
        };
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_emode_bonus_over_reserve_ratio_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        asset2_ratio_80(&mut scenario);
        // 0.8 * 1.15 = 0.92 > 0.9, while the emode lt check still passes (0.85 * 1.15 = 0.9775)
        let a = storage::create_emode_asset_for_testing(1, true, true, RAY * 90 / 100, RAY * 95 / 100, RAY * 5 / 100);
        let b = storage::create_emode_asset_for_testing(2, true, true, RAY * 80 / 100, RAY * 85 / 100, RAY * 15 / 100);
        pair(&mut scenario, a, b);
        finish(scenario, clock);
    }

    #[test]
    public fun test_emode_debt_only_asset_is_not_compared_to_reserve() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        let a = storage::create_emode_asset_for_testing(1, false, true, 0, RAY * 1 / 100, 0);
        let b = storage::create_emode_asset_for_testing(2, true, false, RAY * 90 / 100, RAY * 95 / 100, RAY * 5 / 100);
        pair(&mut scenario, a, b);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (ltv, lt, bonus) = storage::get_emode_asset_info(&storage, 0, 1);
            assert!(ltv == 0 && lt == RAY * 1 / 100 && bonus == 0, 0);
            test_scenario::return_shared(storage);
        };
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 2000, location = lending_core::storage)]
    public fun test_emode_collateral_without_reserve_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        let a = storage::create_emode_asset_for_testing(1, true, true, RAY * 90 / 100, RAY * 95 / 100, RAY * 5 / 100);
        let b = storage::create_emode_asset_for_testing(7, true, true, RAY * 90 / 100, RAY * 95 / 100, RAY * 5 / 100);
        pair(&mut scenario, a, b);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_set_emode_lt_below_emode_ltv_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        init_emode_setup(&mut scenario); // emode 0: assets 1 & 2, ltv 90% / lt 95% / bonus 5%
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::set_emode_asset_lt(&cap, &mut storage, 0, 1, RAY * 85 / 100);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, cap);
        };
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_set_emode_bonus_over_boundary_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        init_emode_setup(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            // 95% * 1.06 = 100.7%
            manage::set_emode_asset_liquidation_bonus(&cap, &mut storage, 0, 1, RAY * 6 / 100);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, cap);
        };
        finish(scenario, clock);
    }
    // ---- interest-rate curve parameters: base_rate, multiplier <= 10 ray (1000%); jump_rate_multiplier <= 100 ray (10000%)
    fun set_rate_param(scenario: &mut Scenario, which: u8, v: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let cap = test_scenario::take_from_sender<OwnerCap>(scenario);
        if (which == 0) { storage::set_base_rate(&cap, &mut storage, 0, v) }
        else if (which == 1) { storage::set_multiplier(&cap, &mut storage, 0, v) }
        else { storage::set_jump_rate_multiplier(&cap, &mut storage, 0, v) };
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, cap);
    }

    #[test]
    public fun test_rate_params_at_cap_allowed() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_rate_param(&mut scenario, 0, 10 * RAY);
        set_rate_param(&mut scenario, 1, 10 * RAY);
        set_rate_param(&mut scenario, 2, 100 * RAY);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (base, mult, jump, _, _) = storage::get_borrow_rate_factors(&mut storage, 0);
            assert!(base == 10 * RAY && mult == 10 * RAY && jump == 100 * RAY, 0);
            test_scenario::return_shared(storage);
        };
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_base_rate_over_cap_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_rate_param(&mut scenario, 0, 10 * RAY + 1);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_multiplier_over_cap_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_rate_param(&mut scenario, 1, 10 * RAY + 1);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_jump_rate_over_cap_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_rate_param(&mut scenario, 2, 100 * RAY + 1);
        finish(scenario, clock);
    }

}
