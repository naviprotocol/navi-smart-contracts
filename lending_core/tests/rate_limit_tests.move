#[test_only]
module lending_core::rate_limit_tests {
    use sui::clock;
    use sui::coin;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{Self, PriceOracle, OracleFeederCap};
    use lending_core::incentive_v2::{Incentive as Incentive_V2};
    use lending_core::incentive_v3::{Self, Incentive as Incentive_V3};
    use lending_core::pool::{Pool};
    use lending_core::storage::{Self, Storage, OwnerCap};
    use lending_core::sui_test_v2::{SUI_TEST_V2};
    use lending_core::usdc_test_v2::{USDC_TEST_V2};
    use lending_core::incentive_v3_util;

    const OWNER: address = @0xA;
    const ALICE: address = @0xaaaaaaaa;
    const BOB: address = @0xbbbbbbbb;
    const HOUR: u64 = 3_600_000;
    // incentive_v3_util prices: SUI $4 (asset 0), USDC $1 (asset 1). Values are USD * 1e9.
    const USD: u256 = 1_000000000;

    fun setup(scenario: &mut Scenario): clock::Clock {
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));
        incentive_v3_util::init_protocol(scenario);
        incentive_v3_util::user_deposit<SUI_TEST_V2>(scenario, ALICE, 0, 1000_000000000, &clock); // $4000
        clock
    }

    fun set_limit(scenario: &mut Scenario, clock: &clock::Clock, capacity_usd: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let cap = test_scenario::take_from_sender<OwnerCap>(scenario);
        storage::set_rate_limit(&cap, clock, &mut storage, capacity_usd * USD, HOUR);
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, cap);
    }

    fun available(scenario: &mut Scenario): u256 {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let (_, _, _, available, _) = storage::rate_limit(&storage);
        test_scenario::return_shared(storage);
        available
    }

    fun withdraw_sui(scenario: &mut Scenario, amount: u64, clock: &clock::Clock) {
        incentive_v3_util::user_withdraw<SUI_TEST_V2>(scenario, ALICE, 0, amount, clock);
    }

    fun finish(scenario: Scenario, clock: clock::Clock) {
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_disabled_by_default() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (enabled, capacity, window, available, last) = storage::rate_limit(&storage);
            assert!(!enabled && capacity == 0 && window == 0 && available == 0 && last == 0, 0);
            test_scenario::return_shared(storage);
        };
        withdraw_sui(&mut scenario, 900_000000000, &clock); // $3600, no limit
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 3200, location = lending_core::storage)]
    public fun test_withdraw_over_limit_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        withdraw_sui(&mut scenario, 251_000000000, &clock); // $1004
        finish(scenario, clock);
    }

    #[test]
    public fun test_withdraw_at_limit_passes() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        withdraw_sui(&mut scenario, 250_000000000, &clock); // $1000
        assert!(available(&mut scenario) == 0, 0);
        finish(scenario, clock);
    }

    #[test]
    public fun test_borrow_shares_the_bucket() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        withdraw_sui(&mut scenario, 150_000000000, &clock); // $600
        incentive_v3_util::user_borrow<SUI_TEST_V2>(&mut scenario, ALICE, 0, 100_000000000, &clock); // $400
        assert!(available(&mut scenario) == 0, 0);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 3200, location = lending_core::storage)]
    public fun test_borrow_over_remaining_aborts() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        withdraw_sui(&mut scenario, 150_000000000, &clock); // $600
        incentive_v3_util::user_borrow<SUI_TEST_V2>(&mut scenario, ALICE, 0, 101_000000000, &clock); // $404
        finish(scenario, clock);
    }

    #[test]
    public fun test_refill_is_linear_and_capped() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        withdraw_sui(&mut scenario, 250_000000000, &clock); // bucket empty
        clock::increment_for_testing(&mut clock, HOUR / 2);
        withdraw_sui(&mut scenario, 125_000000000, &clock); // exactly the $500 refilled
        assert!(available(&mut scenario) == 0, 0);
        clock::increment_for_testing(&mut clock, 2 * HOUR);
        withdraw_sui(&mut scenario, 250_000000000, &clock); // refill capped at $1000, not $2000
        assert!(available(&mut scenario) == 0, 1);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 3200, location = lending_core::storage)]
    public fun test_refill_does_not_exceed_capacity() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        withdraw_sui(&mut scenario, 250_000000000, &clock);
        clock::increment_for_testing(&mut clock, 2 * HOUR);
        withdraw_sui(&mut scenario, 250_000000000, &clock);
        withdraw_sui(&mut scenario, 1_000000000, &clock); // $4 over
        finish(scenario, clock);
    }

    #[test]
    public fun test_lowering_capacity_clamps_available() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        set_limit(&mut scenario, &clock, 500);
        assert!(available(&mut scenario) == 500 * USD, 0);
        finish(scenario, clock);
    }

    #[test]
    public fun test_fill_never_exceeds_capacity() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        withdraw_sui(&mut scenario, 250_000000000, &clock);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let cap = test_scenario::take_from_sender<OwnerCap>(&scenario);
            storage::fill_rate_limit(&cap, &mut storage, 400 * USD);
            let (_, _, _, available, _) = storage::rate_limit(&storage);
            assert!(available == 400 * USD, 0);
            storage::fill_rate_limit(&cap, &mut storage, 10000 * USD);
            let (_, _, _, available, _) = storage::rate_limit(&storage);
            assert!(available == 1000 * USD, 1);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, cap);
        };
        finish(scenario, clock);
    }

    #[test]
    public fun test_disabled_limit_is_bypassed() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let cap = test_scenario::take_from_sender<OwnerCap>(&scenario);
            storage::set_rate_limit_enabled(&cap, &mut storage, false);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, cap);
        };
        withdraw_sui(&mut scenario, 251_000000000, &clock);
        assert!(available(&mut scenario) == 1000 * USD, 0);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_zero_window_rejected() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let cap = test_scenario::take_from_sender<OwnerCap>(&scenario);
            storage::set_rate_limit(&cap, &clock, &mut storage, 1000 * USD, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, cap);
        };
        finish(scenario, clock);
    }

    // 1 billion USD is the largest capacity accepted. Even at that capacity a century-long gap refills
    // without overflowing, and the bucket is back at exactly the capacity.
    #[test]
    public fun test_max_capacity_refills_without_overflow() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1_000_000_000);
        withdraw_sui(&mut scenario, 250_000000000, &clock); // $1000
        assert!(available(&mut scenario) == 1_000_000_000 * USD - 1000 * USD, 0);

        clock::increment_for_testing(&mut clock, 100 * 365 * 24 * HOUR);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(storage::rate_limit_available(&clock, &storage) == 1_000_000_000 * USD, 1);
            test_scenario::return_shared(storage);
        };
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_capacity_above_one_billion_usd_rejected() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let cap = test_scenario::take_from_sender<OwnerCap>(&scenario);
            storage::set_rate_limit(&cap, &clock, &mut storage, 1_000_000_000 * USD + 1, HOUR);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, cap);
        };
        finish(scenario, clock);
    }

    fun set_count_withdraw(scenario: &mut Scenario, count_withdraw: bool) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let cap = test_scenario::take_from_sender<OwnerCap>(scenario);
        storage::set_rate_limit_count_withdraw(&cap, &mut storage, count_withdraw);
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, cap);
    }

    fun count_withdraw(scenario: &mut Scenario): bool {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let flag = storage::rate_limit_count_withdraw(&storage);
        test_scenario::return_shared(storage);
        flag
    }

    #[test]
    public fun test_count_withdraw_defaults_on() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        assert!(!count_withdraw(&mut scenario), 0); // no rate limit yet
        set_limit(&mut scenario, &clock, 1000);
        assert!(count_withdraw(&mut scenario), 1);
        set_count_withdraw(&mut scenario, false);
        set_limit(&mut scenario, &clock, 2000); // re-configuring capacity keeps the switch as is
        assert!(!count_withdraw(&mut scenario), 2);
        finish(scenario, clock);
    }

    #[test]
    public fun test_withdraw_not_counted_when_switched_off() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        set_count_withdraw(&mut scenario, false);
        withdraw_sui(&mut scenario, 900_000000000, &clock); // $3600, over capacity
        assert!(available(&mut scenario) == 1000 * USD, 0);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 3200, location = lending_core::storage)]
    public fun test_borrow_still_counted_when_withdraw_switched_off() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        set_count_withdraw(&mut scenario, false);
        incentive_v3_util::user_borrow<SUI_TEST_V2>(&mut scenario, ALICE, 0, 251_000000000, &clock); // $1004
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 3200, location = lending_core::storage)]
    public fun test_withdraw_counted_again_when_switched_back_on() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        set_count_withdraw(&mut scenario, false);
        withdraw_sui(&mut scenario, 500_000000000, &clock); // $2000, not counted
        set_count_withdraw(&mut scenario, true);
        withdraw_sui(&mut scenario, 251_000000000, &clock); // $1004 > $1000
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_count_withdraw_requires_rate_limit() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_count_withdraw(&mut scenario, false);
        finish(scenario, clock);
    }

    // Liquidation: alice 100 SUI ($400) collateral, 300 USDC debt; SUI drops to $2 (HF 0.57).
    // Bob repays 50 USDC -> seized 26.25 SUI = $52.5. Liquidations are not counted.
    #[test]
    public fun test_liquidation_does_not_consume_bucket() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        incentive_v3_util::init_protocol(&mut scenario);
        incentive_v3_util::user_deposit<USDC_TEST_V2>(&mut scenario, BOB, 1, 1000_000000, &clock);
        incentive_v3_util::user_deposit<SUI_TEST_V2>(&mut scenario, ALICE, 0, 100_000000000, &clock);
        incentive_v3_util::user_borrow<USDC_TEST_V2>(&mut scenario, ALICE, 1, 300_000000, &clock);
        set_limit(&mut scenario, &clock, 1000);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let feeder = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            oracle::update_token_price_for_testing(&feeder, &clock, &mut price_oracle, 0, 2_000000000);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, feeder);
        };

        test_scenario::next_tx(&mut scenario, BOB);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let pool_usdc = test_scenario::take_shared<Pool<USDC_TEST_V2>>(&scenario);
            let pool_sui = test_scenario::take_shared<Pool<SUI_TEST_V2>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive_V2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<Incentive_V3>(&scenario);
            let repay = coin::mint_for_testing<USDC_TEST_V2>(50_000000, test_scenario::ctx(&mut scenario));
            incentive_v3::entry_liquidation<USDC_TEST_V2, SUI_TEST_V2>(
                &clock, &price_oracle, &mut storage,
                1, &mut pool_usdc, repay,
                0, &mut pool_sui, ALICE, 50_000000,
                &mut incentive_v2, &mut incentive_v3, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(pool_usdc);
            test_scenario::return_shared(pool_sui);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };
        assert!(available(&mut scenario) == 1000 * USD, 0);
        finish(scenario, clock);
    }

    // ------------------------------------------------------------------ live view and settle-on-set

    const U256_MAX: u256 = 115792089237316195423570985008687907853269984665640564039457584007913129639935;

    fun live_available(scenario: &mut Scenario, clock: &clock::Clock): u256 {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let v = storage::rate_limit_available(clock, &storage);
        test_scenario::return_shared(storage);
        v
    }

    #[test]
    public fun test_live_available_includes_refill() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        withdraw_sui(&mut scenario, 250_000000000, &clock); // bucket empty
        clock::increment_for_testing(&mut clock, HOUR / 4);
        assert!(available(&mut scenario) == 0, 0);                         // stored value is stale
        assert!(live_available(&mut scenario, &clock) == 250 * USD, 1);    // a quarter window refilled
        finish(scenario, clock);
    }

    #[test]
    public fun test_live_available_unlimited_when_absent_or_disabled() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        assert!(live_available(&mut scenario, &clock) == U256_MAX, 0);
        set_limit(&mut scenario, &clock, 1000);
        assert!(live_available(&mut scenario, &clock) == 1000 * USD, 1);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let cap = test_scenario::take_from_sender<OwnerCap>(&scenario);
            storage::set_rate_limit_enabled(&cap, &mut storage, false);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, cap);
        };
        assert!(live_available(&mut scenario, &clock) == U256_MAX, 2);
        finish(scenario, clock);
    }

    // 1000/h, emptied, half a window passes (500 pending), capacity lowered to 100:
    // the 500 is settled first and clamped to 100 (without settling it would be 0, then 50 by refill).
    #[test]
    public fun test_lowering_capacity_settles_pending_refill() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 1000);
        withdraw_sui(&mut scenario, 250_000000000, &clock);
        clock::increment_for_testing(&mut clock, HOUR / 2);
        set_limit(&mut scenario, &clock, 100);
        assert!(available(&mut scenario) == 100 * USD, 0);
        assert!(live_available(&mut scenario, &clock) == 100 * USD, 1);
        finish(scenario, clock);
    }

    // 100/h, emptied, half a window passes (50 pending), capacity raised to 1000:
    // only the 50 earned under the old rate counts (without settling the new rate would backdate it to 500).
    #[test]
    public fun test_raising_capacity_does_not_backdate_refill() {
        let scenario = test_scenario::begin(OWNER); let clock = setup(&mut scenario);
        set_limit(&mut scenario, &clock, 100);
        withdraw_sui(&mut scenario, 25_000000000, &clock); // $100, bucket empty
        clock::increment_for_testing(&mut clock, HOUR / 2);
        set_limit(&mut scenario, &clock, 1000);
        assert!(available(&mut scenario) == 50 * USD, 0);
        assert!(live_available(&mut scenario, &clock) == 50 * USD, 1);
        finish(scenario, clock);
    }
}
