#[test_only]
module lending_core::pool_manager_gap_tests {
    use sui::balance;
    use sui::clock;
    use sui::coin::{Self, Coin};
    use sui::sui::{SUI};
    use sui::test_scenario::{Self as ts};
    use sui::test_utils;
    use sui_system::sui_system::{SuiSystemState};

    use lending_core::ray_math;
    use lending_core::base_sui;
    use lending_core::pool_manager::{Self, SuiPoolManager};
    use lending_core::pool_manager_test::{init_pool_manager};
    use lending_core::pool_manager_lending_test::{initial_incentive_v2_v3};
    use lending_core::incentive_v2::{Incentive as IncentiveV2};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3};
    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::storage::{Self, Storage, StorageAdminCap};

    const OWNER: address = @0xA;
    const RECIPIENT: address = @0xD;

    const SUI_UNIT: u64 = 1_000_000_000;

    // pool_manager_test::init_pool_manager: manager enabled, original 0, target 1M SUI, no vSUI yet.
    // Stakes are 1:1 (no epoch advances), which keeps every amount below exact.

    // ---------- pool_manager::prepare_before_withdraw ----------

    // enabled_manage == false short-circuits the condition and returns a zero balance
    #[test]
    public fun test_prepare_before_withdraw_manage_disabled_returns_zero() {
        let s = ts::begin(OWNER);
        init_pool_manager(&mut s);

        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // original_sui_amount is 0, so disabling with a 0 pool balance is allowed
            pool_manager::disable_manage_for_testing(&mut pool_manager, 0);
            let (original, vsui, enabled, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original == 0, 0);
            assert!(vsui == 0, 1);
            assert!(enabled == false, 2);

            // the pool is short of the withdraw amount, but the manager is disabled -> no unstake
            let prepared = pool_manager::prepare_before_withdraw_for_testing<SUI>(&mut pool_manager, 100 * SUI_UNIT, 0, &mut system_state, ts::ctx(&mut s));
            assert!(balance::value(&prepared) == 0, 3);
            balance::destroy_zero(prepared);

            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // ---------- pool_manager::take_vsui_from_treasury ----------

    #[test_only]
    fun stake_fifty_of_hundred(s: &mut ts::Scenario) {
        ts::next_tx(s, OWNER);
        let pool_manager = ts::take_from_sender<SuiPoolManager>(s);
        let system_state = ts::take_shared<SuiSystemState>(s);

        pool_manager::update_deposit_for_testing(&mut pool_manager, 100 * SUI_UNIT);
        pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50 * SUI_UNIT);

        let pool_balance = balance::create_for_testing<SUI>(100 * SUI_UNIT);
        pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(s));

        let (original, vsui, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
        assert!(original == 100 * SUI_UNIT, 0);
        assert!(vsui == 50 * SUI_UNIT, 1);
        assert!(balance::value(&pool_balance) == 50 * SUI_UNIT, 2);

        test_utils::destroy(pool_balance);
        ts::return_shared(system_state);
        ts::return_to_sender(s, pool_manager);
    }

    // treasury (pool_sui + vsui - original) is worth more vSUI than the manager holds -> take everything
    #[test]
    public fun test_take_vsui_from_treasury_clamps_to_vsui_balance() {
        let s = ts::begin(OWNER);
        init_pool_manager(&mut s);
        stake_fifty_of_hundred(&mut s);

        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // claimed pool balance 1000 SUI: treasury = 1000 + 50 - 100 = 950 SUI > 50 vSUI held
            let treasury_sui = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 1000 * SUI_UNIT);
            assert!(treasury_sui == 950 * SUI_UNIT, 0);

            let taken = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 1000 * SUI_UNIT, &mut system_state, ts::ctx(&mut s));
            assert!(balance::value(&taken) == 50 * SUI_UNIT, 1);

            let (_, vsui_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(vsui_after == 0, 2);

            test_utils::destroy(taken);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // taking leaves 0.5 vSUI behind: not zero and not above MIN_OPERATION_AMOUNT -> insufficient_balance
    #[test]
    #[expected_failure(abort_code = 1506, location = lending_core::pool_manager)]
    public fun test_take_vsui_from_treasury_dust_left_aborts_insufficient_balance() {
        let s = ts::begin(OWNER);
        init_pool_manager(&mut s);
        stake_fifty_of_hundred(&mut s);

        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // claimed pool balance 99.5 SUI: treasury = 99.5 + 50 - 100 = 49.5 SUI, leaving 0.5 vSUI
            let pool_sui_amount = 99 * SUI_UNIT + SUI_UNIT / 2;
            let treasury_sui = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, pool_sui_amount);
            assert!(treasury_sui == 49 * SUI_UNIT + SUI_UNIT / 2, 0);

            let taken = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, pool_sui_amount, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(taken);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // ---------- pool_manager::refresh_stake ----------

    // the vSUI needed to reach the target exceeds the vSUI held: clamp to the held amount and unstake it all
    #[test]
    public fun test_refresh_stake_unstake_clamped_to_vsui_balance() {
        let s = ts::begin(OWNER);
        init_pool_manager(&mut s);

        // deposit 100, target 90, pool 100 -> stake 10
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 100 * SUI_UNIT);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 90 * SUI_UNIT);

            let pool_balance = balance::create_for_testing<SUI>(100 * SUI_UNIT);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(vsui == 10 * SUI_UNIT, 0);
            assert!(balance::value(&pool_balance) == 90 * SUI_UNIT, 1);

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // pool now holds only 10 SUI: target 90 needs 80 SUI of vSUI but only 10 vSUI exist
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let pool_balance = balance::create_for_testing<SUI>(10 * SUI_UNIT);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original, vsui, _, target) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original == 100 * SUI_UNIT, 2);
            assert!(target == 90 * SUI_UNIT, 3);
            assert!(vsui == 0, 4);
            assert!(balance::value(&pool_balance) == 20 * SUI_UNIT, 5);

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // ---------- pool::withdraw_reserve_balance_v2 on a managed SUI pool ----------

    // storage::withdraw_treasury_v2 on the managed Pool<SUI> goes through the pool-manager branch
    // (prepare_before_withdraw + update_withdraw) of pool::withdraw_reserve_balance_v2
    #[test]
    public fun test_withdraw_treasury_v2_managed_sui_pool_updates_pool_manager() {
        let s = ts::begin(OWNER);
        let clock = clock::create_for_testing(ts::ctx(&mut s));
        base_sui::initial_protocol(&mut s, &clock, true);
        initial_incentive_v2_v3(&mut s);

        // 100 SUI deposited through lending so the manager tracks it (original_sui_amount = 100)
        ts::next_tx(&mut s, OWNER);
        {
            let stg = ts::take_shared<Storage>(&s);
            let sui_pool = ts::take_shared<Pool<SUI>>(&s);
            let incentive_v2 = ts::take_shared<IncentiveV2>(&s);
            let incentive_v3 = ts::take_shared<IncentiveV3>(&s);
            let deposit_coin = coin::mint_for_testing<SUI>(100 * SUI_UNIT, ts::ctx(&mut s));

            incentive_v3::entry_deposit<SUI>(&clock, &mut stg, &mut sui_pool, 0, deposit_coin, 100 * SUI_UNIT, &mut incentive_v2, &mut incentive_v3, ts::ctx(&mut s));

            let manager = pool::get_pool_manager(&mut sui_pool);
            let (original, vsui, enabled, _) = pool_manager::get_pool_manager_info(manager);
            assert!(original == 100 * SUI_UNIT, 0);
            assert!(vsui == 0, 1);
            assert!(enabled == true, 2);

            ts::return_shared(incentive_v3);
            ts::return_shared(incentive_v2);
            ts::return_shared(sui_pool);
            ts::return_shared(stg);
        };

        // book 1 SUI of treasury and withdraw it
        ts::next_tx(&mut s, OWNER);
        {
            let stg = ts::take_shared<Storage>(&s);
            let sui_pool = ts::take_shared<Pool<SUI>>(&s);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(&s);
            let storage_admin_cap = ts::take_from_sender<StorageAdminCap>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            storage::increase_treasury_balance_for_testing(&mut stg, 0, (SUI_UNIT as u256));
            assert!(storage::get_treasury_balance(&stg, 0) == (SUI_UNIT as u256), 3);
            let (supply_index, _) = storage::get_index(&mut stg, 0);
            assert!(supply_index == ray_math::ray(), 4);

            storage::withdraw_treasury_v2<SUI>(&storage_admin_cap, &pool_admin_cap, &mut stg, 0, &mut sui_pool, SUI_UNIT, RECIPIENT, &mut system_state, ts::ctx(&mut s));

            assert!(storage::get_treasury_balance(&stg, 0) == 0, 5);
            let (pool_balance, pool_treasury, _) = pool::get_pool_info(&sui_pool);
            assert!(pool_balance == 99 * SUI_UNIT, 6);
            assert!(pool_treasury == 0, 7);

            let manager = pool::get_pool_manager(&mut sui_pool);
            let (original, vsui, _, _) = pool_manager::get_pool_manager_info(manager);
            assert!(original == 99 * SUI_UNIT, 8);
            assert!(vsui == 0, 9);

            ts::return_shared(system_state);
            ts::return_to_sender(&s, storage_admin_cap);
            ts::return_to_sender(&s, pool_admin_cap);
            ts::return_shared(sui_pool);
            ts::return_shared(stg);
        };

        ts::next_tx(&mut s, RECIPIENT);
        {
            let received = ts::take_from_sender<Coin<SUI>>(&s);
            assert!(coin::value(&received) == SUI_UNIT, 10);
            ts::return_to_sender(&s, received);
        };

        clock::destroy_for_testing(clock);
        ts::end(s);
    }
}
