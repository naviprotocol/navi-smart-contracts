#[test_only]
module lending_core::same_asset_liquidation_tests {
    use std::vector;
    use sui::balance::{Self, Balance};
    use sui::clock::{Self, Clock};
    use sui::coin;
    use sui::test_scenario::{Self, Scenario};
    use sui_system::sui_system::{SuiSystemState};
    use sui_system::governance_test_utils::{create_validator_for_testing, create_sui_system_state_for_testing, advance_epoch};

    use oracle::oracle::{PriceOracle};
    use lending_core::incentive_v3::{Self, Incentive as Incentive_V3};
    use lending_core::incentive_v3_util;
    use lending_core::logic;
    use lending_core::pool::{Self, Pool};
    use lending_core::storage::{Self, Storage, OwnerCap};
    use lending_core::usdc_test_v2::{USDC_TEST_V2};

    const OWNER: address = @0xA;
    const ALICE: address = @0xaaaaaaaa;
    const USDC: u8 = 1;                       // $1, 6 decimals, ratio 35%, bonus 5%
    const RAY: u256 = 1_000_000_000_000_000_000_000_000_000;
    const ONE: u256 = 1_000_000_000;          // 1 USDC, normalized to 9 decimals

    // Alice supplies `supply` USDC and borrows `borrow` USDC; treasury factor set to 10%.
    fun setup(scenario: &mut Scenario, supply: u64, borrow: u64): Clock {
        test_scenario::next_tx(scenario, @0x0);
        {
            let ctx = test_scenario::ctx(scenario);
            let validators = vector[create_validator_for_testing(@0x1, 100, ctx)];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(scenario);

        test_scenario::next_tx(scenario, OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));
        incentive_v3_util::init_protocol(scenario);
        incentive_v3_util::user_deposit<USDC_TEST_V2>(scenario, ALICE, USDC, supply, &clock);
        incentive_v3_util::user_borrow<USDC_TEST_V2>(scenario, ALICE, USDC, borrow, &clock);

        test_scenario::next_tx(scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let cap = test_scenario::take_from_sender<OwnerCap>(scenario);
            storage::set_treasury_factor(&cap, &mut storage, USDC, RAY / 10);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(scenario, cap);
        };
        clock
    }

    // Lowers ltv first, then lt, so the change also passes the ltv <= lt invariant.
    fun set_ltv_lt(scenario: &mut Scenario, ltv: u256, lt: u256) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let cap = test_scenario::take_from_sender<OwnerCap>(scenario);
        storage::set_ltv(&cap, &mut storage, USDC, ltv);
        storage::set_liquidation_threshold(&cap, &mut storage, USDC, lt);
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, cap);
    }

    // OWNER repays `repay` USDC of Alice's debt; returns (collateral + bonus, excess) amounts.
    fun liquidate(scenario: &mut Scenario, clock: &Clock, repay: u64): (u64, u64) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
        let pool = test_scenario::take_shared<Pool<USDC_TEST_V2>>(scenario);
        let incentive = test_scenario::take_shared<Incentive_V3>(scenario);
        let system_state = test_scenario::take_shared<SuiSystemState>(scenario);
        let cap = test_scenario::take_from_sender<OwnerCap>(scenario);

        let repay_balance = coin::into_balance(coin::mint_for_testing<USDC_TEST_V2>(repay, test_scenario::ctx(scenario)));
        let (collateral, excess): (Balance<USDC_TEST_V2>, Balance<USDC_TEST_V2>) = incentive_v3::liquidation_same_asset_v2<USDC_TEST_V2>(
            &cap, clock, &price_oracle, &mut storage, USDC, &mut pool, repay_balance, ALICE,
            &mut incentive, &mut system_state, test_scenario::ctx(scenario)
        );
        let collateral_amount = balance::value(&collateral);
        let excess_amount = balance::value(&excess);
        balance::destroy_for_testing(collateral);
        balance::destroy_for_testing(excess);

        test_scenario::return_shared(storage);
        test_scenario::return_shared(price_oracle);
        test_scenario::return_shared(pool);
        test_scenario::return_shared(incentive);
        test_scenario::return_shared(system_state);
        test_scenario::return_to_sender(scenario, cap);
        (collateral_amount, excess_amount)
    }

    fun alice_position(scenario: &mut Scenario): (u256, u256) {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let collateral = logic::user_collateral_balance(&mut storage, USDC, ALICE);
        let debt = logic::user_loan_balance(&mut storage, USDC, ALICE);
        test_scenario::return_shared(storage);
        (collateral, debt)
    }

    fun pool_treasury(scenario: &mut Scenario): u64 {
        test_scenario::next_tx(scenario, OWNER);
        let pool = test_scenario::take_shared<Pool<USDC_TEST_V2>>(scenario);
        let (_, treasury, _) = pool::get_pool_info(&pool);
        test_scenario::return_shared(pool);
        treasury
    }

    // 1000 supplied, 700 borrowed, lt 60% -> HF 0.857. Repay 100 (< 35% close factor of 350):
    // bonus 5, treasury 10% of it = 0.5, liquidator gets 104.5; Alice: supply 895, debt 600.
    #[test]
    public fun test_partial_liquidation_exact_values() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1000_000000, 700_000000);
        set_ltv_lt(&mut scenario, RAY / 2, RAY * 6 / 10);

        let (collateral, excess) = liquidate(&mut scenario, &clock, 100_000000);
        assert!(collateral == 104_500000, 0);
        assert!(excess == 0, 1);

        let (supply, debt) = alice_position(&mut scenario);
        assert!(supply == 895 * ONE, 2);
        assert!(debt == 600 * ONE, 3);
        assert!(pool_treasury(&mut scenario) == 500000, 4);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // 1000 supplied, 300 borrowed, lt 25% -> HF 0.833. Repay 400: the close factor allows 350, which
    // covers the whole 300 debt, so 100 comes back as excess; bonus 15, treasury 1.5, liquidator 313.5.
    #[test]
    public fun test_full_liquidation_clears_the_loan() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1000_000000, 300_000000);
        set_ltv_lt(&mut scenario, RAY / 5, RAY / 4);

        let (collateral, excess) = liquidate(&mut scenario, &clock, 400_000000);
        assert!(collateral == 313_500000, 0);
        assert!(excess == 100_000000, 1);

        let (supply, debt) = alice_position(&mut scenario);
        assert!(supply == 685 * ONE, 2);
        assert!(debt == 0, 3);
        assert!(pool_treasury(&mut scenario) == 1_500000, 4);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (collaterals, loans) = storage::get_user_assets(&storage, ALICE);
            assert!(collaterals == vector[USDC], 5);
            assert!(vector::length(&loans) == 0, 6);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // 1000 supplied, 700 borrowed at lt 75% -> HF 1.07
    #[test]
    #[expected_failure(abort_code = 1606, location = lending_core::logic)]
    public fun test_healthy_position_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1000_000000, 700_000000);
        liquidate(&mut scenario, &clock, 100_000000);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_paused_aborts() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup(&mut scenario, 1000_000000, 700_000000);
        set_ltv_lt(&mut scenario, RAY / 2, RAY * 6 / 10);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let cap = test_scenario::take_from_sender<OwnerCap>(&scenario);
            storage::set_pause(&cap, &mut storage, true);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, cap);
        };
        liquidate(&mut scenario, &clock, 100_000000);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
