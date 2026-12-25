#[test_only]
#[allow(unused_mut_ref)]
module lending_core::bad_debt_socialization_tests {
    use std::vector;
    use sui::clock::{Self, Clock};
    use sui::test_scenario::{Self, Scenario};

    use lending_core::ray_math;
    use oracle::oracle::{Self, OracleFeederCap, PriceOracle};
    use lending_core::global;
    use lending_core::manage;
    use lending_core::incentive_v2::{Self, OwnerCap as IncentiveOwnerCap};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3};
    use lending_core::logic::{Self};
    use lending_core::eth_test::{ETH_TEST};
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::storage::{Self, Storage, OwnerCap as StorageOwnerCap};

    const OWNER: address = @0xA;
    const SUPPLIER: address = @0x51;
    const BORROWER: address = @0xB0;

    const USDT: u8 = 0;         // oracle id 0, price 1 USD, 9 decimals
    const ETH: u8 = 1;          // oracle id 1, price 1800 USD, 9 decimals, ltv 70%
    const ONE: u256 = 1_000_000_000;   // 1 token / 1 USD, normalized to 9 decimals
    const MAX_U256: u256 = 115792089237316195423570985008687907853269984665640564039457584007913129639935;
    const RAY: u256 = 1_000_000_000_000_000_000_000_000_000;
    const FLOOR: u256 = 100_000_000_000_000_000_000_000_000;    // 0.1 ray

    // ETH crashes to 5 USD: 1 ETH of collateral is then worth 5 USD < 10 USD threshold.
    const CRASHED_ETH_PRICE: u256 = 5 * ONE;

    /// SUPPLIER deposits `supply` USDT, BORROWER deposits 1 ETH and borrows `borrow` USDT.
    /// Everything happens at clock = 0 so indices are exactly 1.0.
    fun setup(scenario: &mut Scenario, supply: u256, borrow: u256): Clock {
        global::init_protocol(scenario);

        test_scenario::next_tx(scenario, OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);

            logic::execute_deposit_for_testing<USDT_TEST>(&clock, &mut storage, USDT, SUPPLIER, supply);
            logic::execute_deposit_for_testing<ETH_TEST>(&clock, &mut storage, ETH, BORROWER, ONE);
            logic::execute_borrow_for_testing<USDT_TEST>(&clock, &price_oracle, &mut storage, USDT, BORROWER, borrow);

            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(storage);
        };
        clock
    }

    fun set_price(scenario: &mut Scenario, clock: &Clock, oracle_id: u8, price: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(scenario);
        oracle::update_token_price_for_testing(&feeder_cap, clock, &mut price_oracle, oracle_id, price);
        test_scenario::return_to_sender(scenario, feeder_cap);
        test_scenario::return_shared(price_oracle);
    }

    /// Force the USDT supply index to `supply_index` (borrow index stays 1.0, timestamp 0).
    fun set_usdt_supply_index(scenario: &mut Scenario, supply_index: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        storage::update_state_for_testing(&mut storage, USDT, RAY, supply_index, 0, 0);
        test_scenario::return_shared(storage);
    }


    // socialize_bad_debt enters through incentive_v3; the market's Incentive is created on first use
    fun ensure_incentive_v3(scenario: &mut Scenario) {
        test_scenario::next_tx(scenario, OWNER);
        if (test_scenario::has_most_recent_shared<IncentiveV3>()) return;
        let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(scenario);
        incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(scenario));
        test_scenario::return_to_sender(scenario, storage_owner_cap);
        test_scenario::next_tx(scenario, OWNER);
        let owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(scenario);
        let storage = test_scenario::take_shared<Storage>(scenario);
        manage::create_incentive_v3_with_storage(&owner_cap, &storage, test_scenario::ctx(scenario));
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, owner_cap);
    }

    fun socialize(scenario: &mut Scenario, clock: &Clock, asset: u8, user: address, amount: u256) {
        ensure_incentive_v3(scenario);
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(scenario);

        let incentive = test_scenario::take_shared<IncentiveV3>(scenario);
        incentive_v3::socialize_bad_debt<USDT_TEST>(&owner_cap, clock, &price_oracle, &mut storage, &mut incentive, asset, user, amount);
        test_scenario::return_shared(incentive);

        test_scenario::return_to_sender(scenario, owner_cap);
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(storage);
    }

    fun usdt_debt(scenario: &mut Scenario, user: address): u256 {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let debt = logic::user_loan_balance(&mut storage, USDT, user);
        test_scenario::return_shared(storage);
        debt
    }

    fun usdt_supply_index(scenario: &mut Scenario): u256 {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let (supply_index, _) = storage::get_index(&mut storage, USDT);
        test_scenario::return_shared(storage);
        supply_index
    }

    // ------------------------------------------------------------------ full write-off

    #[test]
    public fun test_full_write_off_cuts_supply_index_exactly() {
        let scenario = test_scenario::begin(OWNER);
        // 1,000,000 USDT supplied, 1,000 USDT borrowed (0.1% of supply)
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        let debt_before = usdt_debt(&mut scenario, BORROWER);
        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);
        let written_off = debt_before - usdt_debt(&mut scenario, BORROWER);
        assert!(written_off == 1_000 * ONE, 0);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // borrower: debt gone, loan list empty, ETH collateral still there
            assert!(logic::user_loan_balance(&mut storage, USDT, BORROWER) == 0, 1);
            let (collaterals, loans) = storage::get_user_assets(&storage, BORROWER);
            assert!(vector::length(&loans) == 0, 2);
            assert!(collaterals == vector[ETH], 3);
            assert!(logic::user_collateral_balance(&mut storage, ETH, BORROWER) == ONE, 4);

            // reserve: scaled totals untouched, borrow index untouched, supply index cut by
            // 1,000 / 1,000,000 = 0.1%  ->  1.0 - 0.001 = 0.999 ray
            let (total_supply_scaled, total_borrow_scaled) = storage::get_total_supply(&mut storage, USDT);
            assert!(total_supply_scaled == 1_000_000 * ONE, 5);
            assert!(total_borrow_scaled == 0, 6);
            let (supply_index, borrow_index) = storage::get_index(&mut storage, USDT);
            assert!(supply_index == 999_000_000_000_000_000_000_000_000, 7);
            assert!(borrow_index == RAY, 8);
            assert!(storage::get_treasury_balance(&storage, USDT) == 0, 9);
            assert!(storage::get_last_update_timestamp(&storage, USDT) == 0, 10);

            // supplier absorbed exactly the loss: 1,000,000 * 0.999 = 999,000 USDT
            assert!(logic::user_collateral_balance(&mut storage, USDT, SUPPLIER) == 999_000 * ONE, 11);

            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_accrued_interest_is_settled_before_the_cut() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);

        // one year later: indices and treasury have moved, prices must be re-fed to stay fresh
        clock::set_for_testing(&mut clock, 365 * 24 * 60 * 60 * 1000);
        set_price(&mut scenario, &clock, USDT, ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        // Accrue explicitly first so the socialize call itself has nothing left to accrue and
        // we can compare the pure effect of the cut.
        test_scenario::next_tx(&mut scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(&scenario);
        logic::update_state_for_testing(&clock, &mut storage, USDT);
        let debt_before = logic::user_loan_balance(&mut storage, USDT, BORROWER);
        let (total_supply_scaled_before, _) = storage::get_total_supply(&mut storage, USDT);
        let (supply_index_before, borrow_index_before) = storage::get_index(&mut storage, USDT);
        let supply_value_before = ray_math::ray_mul(total_supply_scaled_before, supply_index_before);
        let treasury_before = storage::get_treasury_balance(&storage, USDT);
        test_scenario::return_shared(storage);
        // interest really accrued: debt > principal, indices > 1, treasury > 0
        assert!(debt_before > 1_000 * ONE, 0);
        assert!(borrow_index_before > RAY, 1);
        assert!(treasury_before > 0, 2);

        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);
        let written_off = debt_before - usdt_debt(&mut scenario, BORROWER);
        assert!(written_off == debt_before, 3);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);

            assert!(logic::user_loan_balance(&mut storage, USDT, BORROWER) == 0, 4);
            let (total_supply_scaled, total_borrow_scaled) = storage::get_total_supply(&mut storage, USDT);
            assert!(total_borrow_scaled == 0, 5);
            let (supply_index, borrow_index) = storage::get_index(&mut storage, USDT);

            // accounting identity: supply value dropped by exactly the written-off debt
            let supply_value_after = ray_math::ray_mul(total_supply_scaled, supply_index);
            assert!(supply_value_after == supply_value_before - written_off, 6);
            // scaled treasury and borrow index are not touched by the cut
            assert!(storage::get_treasury_balance(&storage, USDT) == treasury_before, 7);
            assert!(borrow_index == borrow_index_before, 8);

            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_amount_above_debt_is_clamped_to_full_write_off() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        let debt_before = usdt_debt(&mut scenario, BORROWER);
        socialize(&mut scenario, &clock, USDT, BORROWER, 2_000 * ONE);
        let written_off = debt_before - usdt_debt(&mut scenario, BORROWER);
        assert!(written_off == 1_000 * ONE, 0);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (_, loans) = storage::get_user_assets(&storage, BORROWER);
            assert!(vector::length(&loans) == 0, 1);
            let (supply_index, _) = storage::get_index(&mut storage, USDT);
            assert!(supply_index == 999_000_000_000_000_000_000_000_000, 2);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1602, location = lending_core::logic)]
    public fun test_second_full_call_on_same_user_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);
        // the debt is gone, so the same loss cannot be socialized twice
        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ------------------------------------------------------------------ partial write-off

    #[test]
    public fun test_partial_write_off_exact_values() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        let debt_before = usdt_debt(&mut scenario, BORROWER);
        socialize(&mut scenario, &clock, USDT, BORROWER, 300 * ONE);
        let written_off = debt_before - usdt_debt(&mut scenario, BORROWER);
        assert!(written_off == 300 * ONE, 0);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            // 700 USDT of debt left, still in the loan list
            assert!(logic::user_loan_balance(&mut storage, USDT, BORROWER) == 700 * ONE, 1);
            let (_, loans) = storage::get_user_assets(&storage, BORROWER);
            assert!(loans == vector[USDT], 2);
            let (total_supply_scaled, total_borrow_scaled) = storage::get_total_supply(&mut storage, USDT);
            assert!(total_supply_scaled == 1_000_000 * ONE, 3);
            assert!(total_borrow_scaled == 700 * ONE, 4);
            // 300 / 1,000,000 = 0.03%  ->  0.9997 ray
            let (supply_index, _) = storage::get_index(&mut storage, USDT);
            assert!(supply_index == 999_700_000_000_000_000_000_000_000, 5);
            assert!(logic::user_collateral_balance(&mut storage, USDT, SUPPLIER) == 999_700 * ONE, 6);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_partial_then_full_write_off() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 500 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        let debt_before = usdt_debt(&mut scenario, BORROWER);
        socialize(&mut scenario, &clock, USDT, BORROWER, 300 * ONE);
        assert!(debt_before - usdt_debt(&mut scenario, BORROWER) == 300 * ONE, 0);
        assert!(usdt_supply_index(&mut scenario) == 999_700_000_000_000_000_000_000_000, 1);

        // second call takes the remaining 200: cut = 200 / 1,000,000 = 0.02% more
        let debt_before = usdt_debt(&mut scenario, BORROWER);
        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);
        assert!(debt_before - usdt_debt(&mut scenario, BORROWER) == 200 * ONE, 2);
        assert!(usdt_supply_index(&mut scenario) == 999_500_000_000_000_000_000_000_000, 3);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(logic::user_loan_balance(&mut storage, USDT, BORROWER) == 0, 4);
            let (_, loans) = storage::get_user_assets(&storage, BORROWER);
            assert!(vector::length(&loans) == 0, 5);
            assert!(logic::user_collateral_balance(&mut storage, USDT, SUPPLIER) == 999_500 * ONE, 6);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_partial_write_off_after_interest_matches_scaled_balance_exactly() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        clock::set_for_testing(&mut clock, 365 * 24 * 60 * 60 * 1000);
        set_price(&mut scenario, &clock, USDT, ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        test_scenario::next_tx(&mut scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(&scenario);
        logic::update_state_for_testing(&clock, &mut storage, USDT);
        let (_, scaled_debt_before) = storage::get_user_balance(&mut storage, USDT, BORROWER);
        let (total_supply_scaled_before, _) = storage::get_total_supply(&mut storage, USDT);
        let (supply_index_before, borrow_index_before) = storage::get_index(&mut storage, USDT);
        let supply_value_before = ray_math::ray_mul(total_supply_scaled_before, supply_index_before);
        test_scenario::return_shared(storage);
        assert!(borrow_index_before > RAY, 0);

        // with borrow index > 1 the requested 400 USDT does not map to a whole scaled unit:
        // the amount written off must be exactly what the removed scaled balance is worth
        socialize(&mut scenario, &clock, USDT, BORROWER, 400 * ONE);
        let expected_scaled_removed = ray_math::ray_div(400 * ONE, borrow_index_before);
        let written_off = ray_math::ray_mul(expected_scaled_removed, borrow_index_before);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (_, scaled_debt_after) = storage::get_user_balance(&mut storage, USDT, BORROWER);
            assert!(scaled_debt_before - scaled_debt_after == expected_scaled_removed, 2);
            let (_, loans) = storage::get_user_assets(&storage, BORROWER);
            assert!(loans == vector[USDT], 3);

            let (total_supply_scaled, _) = storage::get_total_supply(&mut storage, USDT);
            let (supply_index, borrow_index) = storage::get_index(&mut storage, USDT);
            assert!(ray_math::ray_mul(total_supply_scaled, supply_index) == supply_value_before - written_off, 4);
            assert!(borrow_index == borrow_index_before, 5);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1503, location = lending_core::logic)]
    public fun test_zero_amount_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        socialize(&mut scenario, &clock, USDT, BORROWER, 0);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ------------------------------------------------------------------ 5% single-call cap

    #[test]
    public fun test_full_write_off_exactly_at_cap_succeeds() {
        let scenario = test_scenario::begin(OWNER);
        // 10,000 USDT supplied, 500 borrowed = exactly 5% of supply
        let clock = setup(&mut scenario, 10_000 * ONE, 500 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        let debt_before = usdt_debt(&mut scenario, BORROWER);
        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);
        assert!(debt_before - usdt_debt(&mut scenario, BORROWER) == 500 * ONE, 0);
        // 500 / 10,000 = 5%  ->  0.95 ray
        assert!(usdt_supply_index(&mut scenario) == 950_000_000_000_000_000_000_000_000, 1);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3503, location = lending_core::logic)]
    public fun test_full_write_off_above_cap_aborts() {
        let scenario = test_scenario::begin(OWNER);
        // 500 USDT + 1 unit: one unit over the 5% cap
        let clock = setup(&mut scenario, 10_000 * ONE, 500 * ONE + 1);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_partial_write_off_exactly_at_cap_succeeds() {
        let scenario = test_scenario::begin(OWNER);
        // debt 1,000 = 10% of supply: full write-off is over the cap, 500 (5%) is allowed
        let clock = setup(&mut scenario, 10_000 * ONE, 1_000 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        let debt_before = usdt_debt(&mut scenario, BORROWER);
        socialize(&mut scenario, &clock, USDT, BORROWER, 500 * ONE);
        assert!(debt_before - usdt_debt(&mut scenario, BORROWER) == 500 * ONE, 0);
        assert!(usdt_supply_index(&mut scenario) == 950_000_000_000_000_000_000_000_000, 1);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(logic::user_loan_balance(&mut storage, USDT, BORROWER) == 500 * ONE, 2);
            let (_, loans) = storage::get_user_assets(&storage, BORROWER);
            assert!(loans == vector[USDT], 3);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3503, location = lending_core::logic)]
    public fun test_partial_write_off_above_cap_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 10_000 * ONE, 1_000 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        socialize(&mut scenario, &clock, USDT, BORROWER, 500 * ONE + 1);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ------------------------------------------------------------------ 0.1 ray index floor

    // Supply index forced to 0.1000001 ray: with 1,000,000 USDT scaled supply the floor allows a
    // cut of exactly 0.0000001 ray = 0.1 USDT of debt. The 5% cap (5% of ~100,000 USDT of value)
    // is far above that, so the floor is the binding check here.
    const NEAR_FLOOR_INDEX: u256 = 100_000_100_000_000_000_000_000_000;

    #[test]
    public fun test_cut_to_exactly_the_floor_succeeds() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);
        set_usdt_supply_index(&mut scenario, NEAR_FLOOR_INDEX);

        let debt_before = usdt_debt(&mut scenario, BORROWER);
        socialize(&mut scenario, &clock, USDT, BORROWER, 100_000_000);   // 0.1 USDT
        assert!(debt_before - usdt_debt(&mut scenario, BORROWER) == 100_000_000, 0);
        assert!(usdt_supply_index(&mut scenario) == FLOOR, 1);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(logic::user_loan_balance(&mut storage, USDT, BORROWER) == 1_000 * ONE - 100_000_000, 2);
            // supplier's 1,000,000 scaled units are now worth exactly 100,000 USDT
            assert!(logic::user_collateral_balance(&mut storage, USDT, SUPPLIER) == 100_000 * ONE, 3);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3502, location = lending_core::logic)]
    public fun test_cut_below_the_floor_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);
        set_usdt_supply_index(&mut scenario, NEAR_FLOOR_INDEX);

        socialize(&mut scenario, &clock, USDT, BORROWER, 100_000_000 + 1);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // ------------------------------------------------------------------ eligibility

    #[test]
    #[expected_failure(abort_code = 3501, location = lending_core::logic)]
    public fun test_account_with_real_collateral_is_not_bad_debt() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        // ETH still at 1800 USD: collateral worth 1800 USD, must go through liquidation instead

        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3501, location = lending_core::logic)]
    public fun test_collateral_exactly_at_threshold_is_rejected() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        // 1 ETH at exactly 10 USD -> collateral value == threshold, check is strict '<'
        set_price(&mut scenario, &clock, ETH, 10 * ONE);

        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_collateral_one_unit_below_threshold_is_accepted() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        // 1 ETH at 10 USD minus one unit -> collateral value == threshold - 1, passes the strict '<'
        set_price(&mut scenario, &clock, ETH, 10 * ONE - 1);

        let debt_before = usdt_debt(&mut scenario, BORROWER);
        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);
        assert!(debt_before - usdt_debt(&mut scenario, BORROWER) == 1_000 * ONE, 0);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1606, location = lending_core::logic)]
    public fun test_healthy_account_below_threshold_is_rejected() {
        let scenario = test_scenario::begin(OWNER);
        // 1 USDT debt against 1 ETH; at 9 USD the collateral is under the 10 USD threshold
        // but still covers the debt (health factor well above 1), so it is not bad debt
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1 * ONE);
        set_price(&mut scenario, &clock, ETH, 9 * ONE);

        socialize(&mut scenario, &clock, USDT, BORROWER, MAX_U256);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1602, location = lending_core::logic)]
    public fun test_user_without_loan_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1_000_000 * ONE, 1_000 * ONE);
        set_price(&mut scenario, &clock, ETH, CRASHED_ETH_PRICE);

        socialize(&mut scenario, &clock, USDT, SUPPLIER, MAX_U256);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
