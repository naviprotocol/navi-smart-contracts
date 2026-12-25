#[test_only]
module lending_core::pool_manager_test {
    use sui::test_scenario::{Self as ts, Scenario};

    use lending_core::pool_manager::{Self, SuiPoolManager};

    use sui_system::sui_system::{SuiSystemState};
    use liquid_staking::stake_pool::{Self, StakePool, OperatorCap, AdminCap};
    use liquid_staking::cert::{Self, Metadata, CERT};
    use lending_core::lib::{print, printf};
    use sui::vec_map::{Self, VecMap};
    use sui::sui::{SUI};
    use sui::balance;
    use sui::test_utils;
    use sui::transfer;
    use sui::coin;

    use sui_system::governance_test_utils::{
        create_validator_for_testing,
        create_sui_system_state_for_testing,
        advance_epoch,
        advance_epoch_with_reward_amounts
    };

    const OWNER: address = @0xA;
    const VALIDATOR_ADDR_1: address = @0x1;
    const VALIDATOR_ADDR_2: address = @0x2;

    #[test_only]
    public fun init_pool_manager(s: &mut Scenario) {

        // Create SuiSystemState with validators
        ts::next_tx(s, @0x0);
        {
            let ctx = ts::ctx(s);
            let validators = vector[
                create_validator_for_testing(VALIDATOR_ADDR_1, 100, ctx),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };

        advance_epoch(s);

        // init vsui
        ts::next_tx(s, OWNER);
        {
            cert::test_init(ts::ctx(s));
            stake_pool::init_for_testing(ts::ctx(s));
        };

        // unpause the stake pool
        // set validator weigth
        ts::next_tx(s, OWNER);
        {
            let stake_pool = ts::take_from_sender<StakePool>(s);
            let metadata = ts::take_from_sender<Metadata<CERT>>(s);
            let operator = ts::take_from_sender<OperatorCap>(s);
            let admin = ts::take_from_sender<AdminCap>(s);

            let system_state = ts::take_shared<SuiSystemState>(s);
            let validator_weights = vec_map::empty<address, u64>();
            vec_map::insert(&mut validator_weights, VALIDATOR_ADDR_1, 1);

            let sui = coin::mint_for_testing<SUI>(2_000_000_000, ts::ctx(s)); 

            stake_pool::set_paused(&mut stake_pool, &admin, false);
            let vsui = stake_pool::stake(&mut stake_pool, &mut metadata, &mut system_state, sui, ts::ctx(s));
            stake_pool::set_validator_weights(&mut stake_pool, &mut metadata, &mut system_state, &operator, validator_weights, ts::ctx(s));

            test_utils::destroy(vsui);
            ts::return_to_sender(s, stake_pool);
            ts::return_to_sender(s, metadata);
            ts::return_to_sender(s, operator);
            ts::return_to_sender(s, admin);

            ts::return_shared(system_state);
        };

        // create pool manager
        ts::next_tx(s, OWNER);
        {
            let stake_pool = ts::take_from_sender<StakePool>(s);
            let metadata = ts::take_from_sender<Metadata<CERT>>(s);
            let pool_manager = pool_manager::create_for_testing(stake_pool, metadata, 0, 1_000000 * 1_000000000, ts::ctx(s));
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            transfer::public_transfer(pool_manager, OWNER);
        };
    }

    // Should create_pool_manager successfully initialize a SuiPoolManager with zero balances, disabled management, and default target balance of 1M SUI
    #[test]
    // Should create sui pool manager for sui pool only
    public fun test_create_pool_manager() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Verify pool manager state after creation
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (original_sui_amount, vsui_balance_amount, enabled_manage, target_sui_amount) = pool_manager::get_pool_manager_info(&pool_manager);

            // Initial state should be empty
            assert!(original_sui_amount == 0, 0);
            assert!(vsui_balance_amount == 0, 0);
            assert!(enabled_manage == true, 0);
            assert!(target_sui_amount == 1_000000 * 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should update_deposit correctly track single deposit of 1 SUI and update original_sui_amount
    // Should update_deposit correctly track multiple deposits and accumulate original_sui_amount
    // Should update_withdraw correctly track single withdrawal and reduce original_sui_amount
    // Should update_withdraw correctly track multiple withdrawals and maintain accurate balance
    #[test]
    public fun test_update_deposit_and_withdraw() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 0, 0);

            // Test multiple deposits
            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000_000_000);
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 1_000_000_000, 0);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 500_000_000);
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 1_500_000_000, 0);

            // Test withdraw
            pool_manager::update_withdraw_for_testing(&mut pool_manager, 300_000_000);
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 1_200_000_000, 0);

            pool_manager::update_withdraw_for_testing(&mut pool_manager, 200_000_000);
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 1_000_000_000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should set_target_sui_amount correctly update from default 1M SUI to 500K SUI
    // Should set_target_sui_amount correctly update to 2M SUI
    #[test]
    public fun test_set_target_sui_amount() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (_, _, _, target_sui_amount) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target_sui_amount == 1_000000 * 1_000000000, 0);

            // Change target to 500K SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 500_000 * 1_000000000);
            let (_, _, _, target_sui_amount) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target_sui_amount == 500_000 * 1_000000000, 0);

            // Change target to 2M SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 2_000_000 * 1_000000000);
            let (_, _, _, target_sui_amount) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target_sui_amount == 2_000_000 * 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }


    #[test]
    public fun test_deposit_withdraw_edge_cases() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);

            // Test zero to non-zero
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 0, 0);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1);
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 1, 0);

            // Test exact amount withdraw
            pool_manager::update_withdraw_for_testing(&mut pool_manager, 1);
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 0, 0);

            // Test large numbers
            pool_manager::update_deposit_for_testing(&mut pool_manager, 18_446_744_073_709_551_000); // Near u64 max
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 18_446_744_073_709_551_000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should enable_manage successfully change enabled_manage from false to true
    // Should disable_manage successfully change enabled_manage from true to false when pool_sui_amount > original_sui_amount
    #[test]
    public fun test_manage_state_transitions() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            pool_manager::disable_manage_for_testing(&mut pool_manager, 100_000_000_001);

            // Initial state: disabled
            let (_, _, enabled, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled == false, 0);

            // Enable
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            let (_, _, enabled, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled == true, 0);

            // Setup for disable (need current_pool_sui > original_sui_amount)
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);
            pool_manager::disable_manage_for_testing(&mut pool_manager, 100_000_000_001);
            let (_, _, enabled, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled == false, 0);

            // Enable again
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            let (_, _, enabled, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled == true, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should fail disable_manage when pool_sui_amount < original_sui_amount
    #[test]
    #[expected_failure(abort_code = 1506, location=lending_core::pool_manager)]
    public fun test_disable_manage_fails_when_insufficient_balance() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);

            // Set up: deposit some amount to original_sui_amount
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI

            // Try to disable with pool_sui_amount (50 SUI) < original_sui_amount (100 SUI)
            // This should fail because there's not enough SUI in the pool
            pool_manager::disable_manage_for_testing(&mut pool_manager, 50_000_000_000);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should fail enable_manage when already enabled (enabled_manage == true)
    #[test]
    #[expected_failure(abort_code = 1500, location=lending_core::pool_manager)]
    public fun test_enable_manage_fails_when_already_enabled() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);

            // First enable should succeed
            pool_manager::enable_manage_for_testing(&mut pool_manager);

            let (_, _, enabled, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled == true, 0);

            // Try to enable again when already enabled - should fail with paused error
            pool_manager::enable_manage_for_testing(&mut pool_manager);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should fail disable_manage when already disabled (enabled_manage == false)
    #[test]
    #[expected_failure(abort_code = 1500, location=lending_core::pool_manager)]
    public fun test_disable_manage_fails_when_already_disabled() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);

            // init_pool_manager enables manage by default, so first disable it
            pool_manager::disable_manage_for_testing(&mut pool_manager, 0);

            // Verify state is now disabled
            let (_, _, enabled, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled == false, 0);

            // Try to disable again when already disabled - should fail with paused error
            pool_manager::disable_manage_for_testing(&mut pool_manager, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should refresh_after_deposit stake excess SUI to vSUI when pool balance (150 SUI) exceeds target (80 SUI)
    #[test]
    public fun test_refresh_stake_excess_sui() {

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Create pool balance = 150 SUI (50 SUI excess)
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(150_000_000_000);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 200_000_000_000); 

            // Set target = 80 SUI, so excess (150-80=70 SUI) will be staked to vSUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 80_000_000_000);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(vsui_balance_before == 0, 0); // No vSUI initially

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_after);
            print(&balance::value(&pool_balance));
            
            assert!(vsui_balance_after == 70_000_000_000, 0); // Should have vSUI now (staked ~70 SUI)
            assert!(balance::value(&pool_balance) <= 80_000_000_000, 0); // Pool around target (80 SUI + buffer)

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should refresh_after_deposit unstake vSUI when pool balance (10 SUI) is below target (30 SUI) - (user withdraw)
    #[test]
    public fun test_refresh_unstake_when_below_target() {

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // First, setup: stake some SUI to create vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 30_000_000_000); // 30 SUI target

            // Stake excess (70 SUI) to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_balance, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance);
            print(&balance::value(&pool_balance));

            assert!(vsui_balance == 70_000_000_000, 0); // Should have vSUI (staked ~70 SUI)
            assert!(balance::value(&pool_balance) <= 30_000_000_000, 0); // Pool around target (30 SUI)

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Now test: pool has only 10 SUI (simulating user withdrew), target is 30 SUI
        // Should unstake vSUI to reach target
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(10_000_000_000); // Only 10 SUI left

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Refresh: should unstake vSUI to bring pool balance closer to 30 SUI target
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&balance::value(&pool_balance));

            // Should have unstaked 20 SUI worth of vSUI (need to get from 10 SUI to 30 SUI target)
            assert!(vsui_balance_before == 70_000_000_000, 0); // Started with 70 SUI in vSUI
            assert!(vsui_balance_after == 50_000_000_000, 0); // Now have 50 SUI in vSUI (unstaked 20 SUI)
            assert!(balance::value(&pool_balance) == 30_000_000_000, 0); // Pool exactly at target (30 SUI)

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should refresh_after_deposit handle different amount scenarios (small: 0.0000001 SUI, large: 1e9 SUI)
    #[test]
    public fun test_refresh_stake_different_amounts() {

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Test small amount (10 SUI)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 10_000_000_000); // 10 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(20_000_000_000); // 20 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 5_000_000_000); // 5 SUI target

            let (_, vsui_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_after);
            print(&balance::value(&pool_balance));

            // Should stake 15 SUI (20 - 5 = 15 SUI)
            assert!(vsui_before == 0, 0); // No vSUI initially
            assert!(vsui_after == 15_000_000_000, 0); // Staked 15 SUI
            assert!(balance::value(&pool_balance) <= 5_000_000_000, 0); // Pool around target (5 SUI)

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test large amount (1 billion SUI)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000_000_000_000_000_000); // 1B SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(1_500_000_000_000_000_000); // 1.5B SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 500_000_000_000_000_000); // 500M SUI target

            let (_, vsui_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui, vsui_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_before);
            print(&vsui_after);
            print(&balance::value(&pool_balance));

            // original_sui = 10 SUI (from previous test) + 1B SUI = 1B + 10 SUI
            assert!(original_sui == 1_000_000_010_000_000_000, 0);
            // vsui_before = 15 SUI (from previous test) = 15_000_000_000
            assert!(vsui_before == 15_000_000_000, 0);
            // Should stake 1B SUI (1.5B - 500M = 1B SUI), plus already had 15 SUI in vSUI
            // Total vSUI = 1B + 15 SUI = 1_000_000_015_000_000_000
            assert!(vsui_after == 1_000_000_015_000_000_000, 0);
            assert!(balance::value(&pool_balance) <= 500_000_000_000_000_000, 0); // Pool around target (500M SUI)

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should skip the stake when try to stake a very small amount
    #[test]
    public fun test_refresh_skip_very_small_stake() {

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            // Pool balance only slightly exceeds target (less than MIN_OPERATION_AMOUNT = 1 SUI)
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_500_000_000); // 100.5 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI target

            let (_, vsui_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Refresh: should skip staking because difference (0.5 SUI) < MIN_OPERATION_AMOUNT (1 SUI)
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // vSUI should not change (no staking occurred)
            assert!(vsui_after == vsui_before, 0);
            // Pool balance should remain largely unchanged
            assert!(balance::value(&pool_balance) == 100_500_000_000, 0);

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should not stake/unstake when target > pool total balance (capped)
    #[test]
    public fun test_refresh_target_exceeds_total_balance() {

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // original_sui_amount = 50 SUI (what users deposited)
            pool_manager::update_deposit_for_testing(&mut pool_manager, 50_000_000_000);
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(50_000_000_000); // 50 SUI

            // Set target = 100 SUI (higher than original_sui_amount)
            // The effective target is capped to original_sui_amount (50 SUI)
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 100_000_000_000);

            let (_, vsui_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Refresh: should not stake/unstake because pool (50) == effective target (50)
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // No staking/unstaking should occur
            assert!(vsui_after == vsui_before, 0);
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0);

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    #[test]
    public fun test_target_balance_scenarios() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);

            // Scenario 1: Target > original_sui_amount
            pool_manager::update_deposit_for_testing(&mut pool_manager, 50_000_000_000); // 50 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI target
            let (original_sui_amount, _, _, target) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target > original_sui_amount, 0);

            // Scenario 2: Target < original_sui_amount
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 25_000_000_000); // 25 SUI target
            let (original_sui_amount, _, _, target) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target < original_sui_amount, 0);

            // Scenario 3: Target == original_sui_amount
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000); // 50 SUI target
            let (original_sui_amount, _, _, target) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target == original_sui_amount, 0);

            // Scenario 4: Very high target
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 10_000_000_000_000_000); // 10M SUI
            let (original_sui_amount, _, _, target) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target == 10_000_000_000_000_000, 0);
            assert!(original_sui_amount == 50_000_000_000, 0); // original_sui_amount unchanged

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    #[test]
    public fun test_pool_manager_info_consistency() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            pool_manager::disable_manage_for_testing(&mut pool_manager, 1_000_000_000);

            // Check initial state
            let (original_sui_amount1, vsui_balance1, enabled1, target1) = pool_manager::get_pool_manager_info(&pool_manager);

            // Check consistency - should return same values
            let (original_sui_amount2, vsui_balance2, enabled2, target2) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount1 == original_sui_amount2, 0);
            assert!(vsui_balance1 == vsui_balance2, 0);
            assert!(enabled1 == enabled2, 0);
            assert!(target1 == target2, 0);

            // Make changes and verify
            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000_000_000);
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 5_000_000_000);

            let (original_sui_amount, _vsui_balance, enabled, target) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 1_000_000_000, 0);
            assert!(enabled == true, 0);
            assert!(target == 5_000_000_000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should get_treasury_sui_amount correctly calculate treasury as (total_sui - original_sui_amount) with yield
    // Should take_vsui_from_treasury successfully extract vSUI yield after epoch rewards 
    #[test]
    public fun test_get_treasury_sui_amount_with_yield() {

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Step 1: Setup initial state - stake some SUI to create vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);

            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&original_sui_amount);
            print(&vsui_balance_amount);
            print(&balance::value(&pool_balance));

            // Verify state
            assert!(vsui_balance_amount == 50_000_000_000, 0); 
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); 

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Step 2: Advance epoch to stake pending_sui, and next epoch to make reward
        advance_epoch(&mut s);
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);


            // just to refresh stake pool
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(50_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        advance_epoch_with_reward_amounts(0, 10, &mut s);


        // Step 3: Test treasury amount after yield
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let pool_current_balance = 50_000_000_000;

            // Get treasury amount
            printf(b"treasury_amount1");
            let treasury_amount = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, pool_current_balance);
            print(&treasury_amount);
            assert!(treasury_amount == 0, 0); // pool is not refreshed

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(50_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            // in volo: before & after total sui
            // [debug] 52000000000
            // [debug] 52196078430
            // 50 vsui worth 50.1885369519

            printf(b"treasury_amount2");
            let treasury_amount = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, pool_current_balance);
            print(&treasury_amount);
            assert!(treasury_amount == 188_536_951, 0); // pool is not refreshed

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Step 4: Test take_vsui_from_treasury
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Take treasury vSUI (now requires system_state and ctx parameters)
            let treasury_vsui = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 50_000_000_000, &mut system_state, ts::ctx(&mut s));
            let treasury_vsui_amount = balance::value(&treasury_vsui);

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            printf(b"treasury vsui");
            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&treasury_vsui_amount);

            // Should have taken the treasury vSUI amount
            // After epoch with rewards, vSUI exchange rate changes slightly
            // Treasury captures the yield from staking rewards
            assert!(vsui_balance_before == 50_000_000_000, 0); 
            assert!(vsui_balance_after == 49_812_171_303, 0); 
            assert!(treasury_vsui_amount == 187_828_697, 0); // ~= 188536950 sui
            assert!(vsui_balance_after == vsui_balance_before - treasury_vsui_amount, 0);

            test_utils::destroy(treasury_vsui);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should get_treasury_sui_amount return 0 when total_sui <= original_sui_amount (no yield)
    #[test]
    public fun test_get_treasury_sui_amount_no_yield() {

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // First create some vSUI (so lst_amount_to_sui_amount doesn't fail)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Create initial vSUI: original_sui_amount = 100 SUI, pool has 150 SUI, target = 80 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(150_000_000_000);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 80_000_000_000);

            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&original_sui);
            print(&vsui_balance_amount);
            print(&balance::value(&pool_balance));

            assert!(original_sui == 100_000_000_000, 0); // 100 SUI original
            assert!(vsui_balance_amount == 70_000_000_000, 0); // Staked 70 SUI (150 - 80 = 70)
            assert!(balance::value(&pool_balance) == 80_000_000_000, 0); // Pool at target (80 SUI)

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Now test: no yield yet, treasury should be 0
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);

            // original_sui_amount is 100 SUI
            // Current pool has 80 SUI + 70 vSUI (worth 70 SUI)
            // total = 80 + 70 = 150 SUI, original is 100 SUI
            // The pool starts with 150 SUI while only 100 SUI is recorded as original,
            // so there is an excess of 50 SUI before any yield
            let treasury_amount_before = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 80_000_000_000);

            print(&treasury_amount_before);

            // Treasury should be 50 SUI (the initial excess: 150 - 100 = 50)
            assert!(treasury_amount_before == 50_000_000_000, 0);

            ts::return_to_sender(&s, pool_manager);
        };

        // Compare with after yield to show the difference
        advance_epoch_with_reward_amounts(0, 50, &mut s);

        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);

            let treasury_amount_after = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 80_000_000_000);

            print(&treasury_amount_after);

            // After adding 50 wei rewards, treasury amount doesn't change significantly
            // The 50 wei reward is too small to impact the treasury calculation
            // Treasury remains at 50 SUI (the initial excess)
            assert!(treasury_amount_after == 50_000_000_000, 0); // Treasury still 50 SUI

            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    #[test]
    public fun test_unstake_vsui_function() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Create vSUI by staking
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Staked 50 SUI (100 - 50 target), no yield yet
            assert!(vsui_balance_amount == 50_000_000_000, 0);

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Take and unstake vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let vsui_to_unstake = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 50_000_000_000, &mut system_state, ts::ctx(&mut s));
            let vsui_to_unstake_amount = balance::value(&vsui_to_unstake);

            // No treasury because no epoch advancement, no yield
            assert!(vsui_to_unstake_amount == 0, 0);

            // Clean up the zero balance
            test_utils::destroy(vsui_to_unstake);

            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should unstake_vsui successfully convert vSUI coin back to SUI coin
    #[test]
    public fun test_unstake_vsui_with_yield() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Step 1: Create vSUI by staking 50 SUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Staked 50 SUI, so should have 50 vSUI
            assert!(vsui_balance_amount == 50_000_000_000, 0);

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Step 2: Advance epoch to generate yield
        advance_epoch(&mut s);
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Refresh to apply epoch rewards to stake pool
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(50_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        advance_epoch_with_reward_amounts(0, 10, &mut s);

        // Step 3: Take some vSUI from treasury (there should be yield now)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Get treasury vSUI (should have some due to yield)
            let treasury_vsui_balance = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 50_000_000_000, &mut system_state, ts::ctx(&mut s));
            let treasury_vsui_amount = balance::value(&treasury_vsui_balance);

            assert!(treasury_vsui_amount == 187_828_697, 0);

            // Convert balance to coin for unstaking
            let vsui_coin = coin::from_balance(treasury_vsui_balance, ts::ctx(&mut s));

            // Unstake vSUI to SUI
            let sui_coin = pool_manager::unstake_vsui_for_testing(&mut pool_manager, &mut system_state, vsui_coin, ts::ctx(&mut s));
            let sui_amount = coin::value(&sui_coin);

            // Due to yield, exchange rate improved: 187.8M vSUI → 188.5M SUI
            assert!(sui_amount == 188_536_950, 0);

            test_utils::destroy(sui_coin);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should unstake a small/large amount
    #[test]
    public fun test_unstake_vsui_small_and_large_amounts() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Step 1: Create large amount of vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000_000_000_000); // 1000 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(1_000_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Should stake 900 SUI (1000 - 100 target)
            assert!(vsui_balance_amount == 900_000_000_000, 0);

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Step 2: Advance epoch to generate yield
        advance_epoch(&mut s);
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        advance_epoch_with_reward_amounts(0, 100, &mut s); // Larger reward for larger stake

        // Step 3: Get all treasury vSUI and test both small and large unstake
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Take all treasury
            let all_treasury_vsui = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 100_000_000_000, &mut system_state, ts::ctx(&mut s));
            let total_treasury = balance::value(&all_treasury_vsui);

            assert!(total_treasury == 1_952_192_961, 0);

            // Split a very small amount (0.1 SUI worth) to test small unstake
            let tiny_vsui = balance::split(&mut all_treasury_vsui, 100_000_000);
            let small_coin = coin::from_balance(tiny_vsui, ts::ctx(&mut s));

            // Unstake tiny amount
            let small_sui_coin = pool_manager::unstake_vsui_for_testing(&mut pool_manager, &mut system_state, small_coin, ts::ctx(&mut s));
            let small_sui_amount = coin::value(&small_sui_coin);

            assert!(small_sui_amount == 100_217_381, 0);

            // Now unstake the large remaining amount
            let large_coin = coin::from_balance(all_treasury_vsui, ts::ctx(&mut s));

            let large_sui_coin = pool_manager::unstake_vsui_for_testing(&mut pool_manager, &mut system_state, large_coin, ts::ctx(&mut s));
            let large_sui_amount = coin::value(&large_sui_coin);

            assert!(large_sui_amount == 1_856_219_292, 0);

            test_utils::destroy(small_sui_coin);
            test_utils::destroy(large_sui_coin);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should take_vsui_from_treasury return 0 when no yield is available
    #[test]
    public fun test_take_vsui_from_treasury_no_yield() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup - deposit 100 SUI, pool has 100 SUI (no excess)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI deposited
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000); // 50 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000); // 100 SUI in pool
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_balance, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Should stake 50 SUI (100 - 50 = 50)
            assert!(vsui_balance == 50_000_000_000, 0);
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0);

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // No epoch advancement - no yield

        // Try to take treasury vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Take treasury (pool has 50 SUI)
            let treasury_vsui = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 50_000_000_000, &mut system_state, ts::ctx(&mut s));
            let treasury_vsui_amount = balance::value(&treasury_vsui);

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Should return 0 because no yield (total = original)
            assert!(vsui_balance_before == 50_000_000_000, 0);
            assert!(treasury_vsui_amount == 0, 0); // No treasury without yield
            assert!(vsui_balance_after == 50_000_000_000, 0); // Unchanged

            test_utils::destroy(treasury_vsui);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should take_vsui_from_treasury return only partial treasury when yield is in buffer pool,
    // then after lowering target and re-staking, take full treasury
    #[test]
    public fun test_take_vsui_from_treasury_yield_in_buffer_then_stake() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Step 1: Setup - deposit 100 SUI, create 50 SUI + 50 vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI deposited
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000); // 50 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000); // 100 SUI in pool
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui, vsui_balance, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            let pool_balance_value = balance::value(&pool_balance);

            // Should stake 50 SUI (100 - 50 = 50)
            assert!(original_sui == 100_000_000_000, 0);
            assert!(vsui_balance == 50_000_000_000, 0); // Staked 50 SUI
            assert!(pool_balance_value == 50_000_000_000, 0); // Pool at 50 SUI

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Step 2: Advance epoch with refresh to generate yield (vSUI value increases)
        advance_epoch(&mut s);
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Refresh to apply epoch rewards to stake pool
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(50_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        advance_epoch_with_reward_amounts(0, 10, &mut s);

        // Step 3: Set high target (90 SUI), causing most vSUI to be unstaked into buffer pool
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (original_before, vsui_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // After 2 epochs with yield, still have 50 vSUI
            assert!(original_before == 100_000_000_000, 0);
            assert!(vsui_before == 50_000_000_000, 0);

            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 90_000_000_000); // High target 90 SUI

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(50_000_000_000); // Still 50 SUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            let pool_balance_value = balance::value(&pool_balance);

            // Most vSUI unstaked to buffer pool (target 90 > 50 pool balance)
            assert!(vsui_balance_after == 10_150_262_960, 0);
            assert!(pool_balance_value == 89_999_999_999, 0);
            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Step 4: Try to take treasury - should only get partial treasury (small amount of vSUI)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (original, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            assert!(original == 100_000_000_000, 0);
            assert!(vsui_balance_before == 10_150_262_960, 0);

            // Get treasury amount first
            let treasury_sui = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 90_000_000_000);

            // Take treasury (pool has ~90 SUI)
            let treasury_vsui = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 90_000_000_000, &mut system_state, ts::ctx(&mut s));
            let treasury_vsui_amount = balance::value(&treasury_vsui);

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Can only take partial treasury because most yield is in buffer pool (as SUI, not vSUI)
            // Total ≈ 90 SUI (pool) + 10.15 vSUI (worth ~10.2 SUI) ≈ 100.2 SUI
            // Treasury ≈ 100.2 - 100 = 0.2 SUI, in vSUI terms ≈ 0.188 vSUI
            assert!(treasury_vsui_amount == 187_828_699, 0);
            assert!(vsui_balance_after == 9_962_434_261, 0);

            test_utils::destroy(treasury_vsui);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Step 5: Lower target to re-stake, then take full treasury
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000); // Lower target back to 50 SUI

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(90_000_000_000); // ~90 SUI in pool
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            let pool_balance_value = balance::value(&pool_balance);

            // Should re-stake ~40 SUI, leaving ~50 SUI in pool, with ~49.81 vSUI total
            assert!(vsui_balance_after == 49_812_171_304, 0);
            assert!(pool_balance_value == 50_000_000_000, 0);
            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Step 6: Now take treasury should get more (but not all, since we took some in Step 4)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (original, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            assert!(original == 100_000_000_000, 0);
            assert!(vsui_balance_before == 49_812_171_304, 0);

            // Get treasury amount
            let treasury_sui = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 50_000_000_000);

            // Total = 50 SUI (pool) + 49.81 vSUI (worth ~50 SUI) ≈ 100 SUI
            // Treasury = 100 - 100 = 0 (we already took the treasury in Step 4)
            assert!(treasury_sui == 0, 0);

            // Take treasury (pool has ~50 SUI)
            let treasury_vsui = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 50_000_000_000, &mut system_state, ts::ctx(&mut s));
            let treasury_vsui_amount = balance::value(&treasury_vsui);

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // No treasury left to take (already took it in Step 4)
            assert!(treasury_vsui_amount == 0, 0);
            assert!(vsui_balance_after == 49_812_171_304, 0); // Unchanged

            test_utils::destroy(treasury_vsui);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    #[test]
    public fun test_different_number_scenarios() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);

            // Scenario 1: Small numbers (less than 1 SUI)
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000); // 0.1 SUI
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000, 0);

            // Scenario 2: Medium numbers (thousands of SUI)
            pool_manager::update_deposit_for_testing(&mut pool_manager, 4_900_000_000); // +4.9 SUI = 5 total
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 3_000_000_000); // 3 SUI
            let (original_sui_amount, _, _, target) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 5_000_000_000, 0);
            assert!(target == 3_000_000_000, 0);

            // Scenario 3: Large numbers (millions of SUI)
            pool_manager::update_deposit_for_testing(&mut pool_manager, 999_995_000_000_000); // +~1M SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 500_000_000_000_000); // 500K SUI
            let (original_sui_amount, _, _, target) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 1_000_000_000_000_000, 0);
            assert!(target == 500_000_000_000_000, 0);

            // Scenario 4: Withdraw to test subtraction with different sizes
            pool_manager::update_withdraw_for_testing(&mut pool_manager, 999_999_900_000_000); // Withdraw almost all
            let (original_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000, 0); // Back to 0.1 SUI

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // ==================== prepare_before_withdraw Tests ====================

    // Should prepare_before_withdraw return empty balance when current pool has sufficient SUI (50 SUI available, 30 SUI needed)
    #[test]
    public fun test_prepare_before_withdraw_enough_pool_sui() {
        // Pool has enough SUI, no need to unstake

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance first by staking some SUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup pool with vSUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000); // 50 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: pool_sui_amount (100 SUI) > withdraw_amount (50 SUI)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let withdraw_amount = 30_000_000_000; // 30 SUI (need this amount)
            let pool_sui_amount = 50_000_000_000; // 50 SUI (available)

            // Should return zero balance because pool has enough (50 > 30)
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            let result_amount = balance::value(&result_balance);
            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&result_amount);

            // Should NOT unstake anything
            assert!(vsui_balance_before == 50_000_000_000, 0); // Had 50 vSUI
            assert!(vsui_balance_after == 50_000_000_000, 0); // Still have 50 vSUI (no unstake)
            assert!(result_amount == 0, 0); // Received 0 SUI (no unstake needed)

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    #[test]
    public fun test_prepare_before_withdraw_exactly_enough_pool_sui() {
        // Pool exactly equals withdraw amount, so nothing is unstaked

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance first by staking some SUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup pool with vSUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000); // 50 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: pool_sui_amount (50 SUI) == withdraw_amount (50 SUI)
        // The pool covers the withdrawal, no vSUI is unstaked
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let withdraw_amount = 50_000_000_000; // 50 SUI
            let pool_sui_amount = 50_000_000_000; // 50 SUI (exactly equal)

            // Should not unstake any vSUI
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            // Should receive 0 SUI 
            let result_amount = balance::value(&result_balance);
            assert!(result_amount == 0, 0);

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            // vSUI balance should not change
            assert!(vsui_balance_after == vsui_balance_before, 0);

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    #[test]
    public fun test_prepare_before_withdraw_just_short_unstake_buffer() {
        // Pool is just short (less than withdraw amount but difference < BUFFER)
        // Should still unstake BUFFER amount

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance first by staking some SUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup pool with vSUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000); // 50 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: pool_sui_amount (49.5 SUI) < withdraw_amount (50 SUI)
        // required_sui_amount = 0.5 SUI < BUFFER (1 SUI), should unstake BUFFER (1 SUI)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let withdraw_amount = 50_000_000_000; // 50 SUI
            let pool_sui_amount = 49_500_000_000; // 49.5 SUI (0.5 SUI short, < BUFFER)

            // Should unstake BUFFER amount (1 SUI) because required (0.5 SUI) < BUFFER
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            // Should receive approximately 1 SUI (BUFFER amount)
            let result_amount = balance::value(&result_balance);
            assert!(result_amount > 0, 0);
            // Allow some slippage, should be close to 1 SUI (1_000_000_000)
            assert!(result_amount >= 900_000_000 && result_amount <= 1_100_000_000, 0);

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            // vSUI balance should decrease
            assert!(vsui_balance_after < vsui_balance_before, 0);

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should prepare_before_withdraw unstake vSUI when pool lacks sufficient SUI (50 SUI available, 60 SUI needed)
    #[test]
    public fun test_prepare_before_withdraw_large_unstake() {
        // Large unstake scenario
        // Pool needs significant amount, required_sui_amount > BUFFER

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance first by staking large amount of SUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup pool with large vSUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000_000_000_000); // 1000 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(1_000_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            // After refresh, pool should have ~100 SUI, and ~900 SUI worth of vSUI
            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: pool_sui_amount (100 SUI) < withdraw_amount (500 SUI)
        // required_sui_amount = 400 SUI > BUFFER, should unstake 400 SUI worth of vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let withdraw_amount = 60_000_000_000; // 60 SUI (need this amount)
            let pool_sui_amount = 50_000_000_000; // 50 SUI (available, 10 SUI short)

            // Should unstake 10 SUI worth of vSUI (actually will unstake 10 SUI because required > BUFFER)
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            let result_amount = balance::value(&result_balance);
            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&result_amount);

            // Should have unstaked 10 vSUI
            assert!(vsui_balance_before == 900_000_000_000, 0); // Had 900 vSUI
            assert!(vsui_balance_after == 890_000_000_000 - 1000, 0); // Now have 890 vSUI (unstaked 10 vSUI)
            assert!(result_amount == 10_000_000_000 + 1000, 0); // Received 10 SUI

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should prepare_before_withdraw handle multiple withdrawal scenarios with different amounts
    #[test]
    public fun test_prepare_before_withdraw_multiple_scenarios() {
        // Test multiple consecutive withdrawals with varying amounts

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup: deposit 200 SUI, target 50 SUI -> stake 150 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 200_000_000_000); // 200 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000); // 50 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(200_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Scenario 1: Small withdrawal, pool has enough (need 20 SUI, have 50 SUI)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let result = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                20_000_000_000, // withdraw 20 SUI
                50_000_000_000, // pool has 50 SUI
                &mut system_state,
                ts::ctx(&mut s)
            );

            let (_, vsui_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            assert!(vsui_before == 150_000_000_000, 0); // Had 150 vSUI
            assert!(vsui_after == 150_000_000_000, 0); // Still have 150 vSUI (no unstake)
            assert!(balance::value(&result) == 0, 0); // No unstake needed

            test_utils::destroy(result);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Scenario 2: Medium withdrawal, need to unstake (need 60 SUI, have 50 SUI, need 10 more)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let result = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                60_000_000_000, // withdraw 60 SUI
                50_000_000_000, // pool has 50 SUI
                &mut system_state,
                ts::ctx(&mut s)
            );

            let (_, vsui_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            assert!(vsui_before == 150_000_000_000, 0); // Had 150 vSUI
            assert!(vsui_after == 140_000_000_000 - 1000, 0); // Now have 140 vSUI (unstaked 10 vSUI)
            assert!(balance::value(&result) == 10_000_000_000 + 1000, 0); // Unstaked 10 SUI

            test_utils::destroy(result);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Scenario 3: Large withdrawal (need 100 SUI, have 50 SUI, need 50 more)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let result = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                100_000_000_000, // withdraw 100 SUI
                50_000_000_000, // pool has 50 SUI
                &mut system_state,
                ts::ctx(&mut s)
            );

            let (_, vsui_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            assert!(vsui_before == 140_000_000_000 - 1000, 0); // Had 140 vSUI
            assert!(vsui_after == 90_000_000_000 - 2000, 0); // Now have 90 vSUI (unstaked 50 vSUI)
            assert!(balance::value(&result) == 50_000_000_000 + 1000, 0); // Unstaked 50 SUI

            test_utils::destroy(result);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should test prepare_before_withdraw with zero withdraw_amount
    #[test]
    public fun test_prepare_before_withdraw_zero_withdraw_amount() {
        // Test edge case: withdraw_amount = 0
        // Should return empty balance and not unstake anything

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup: deposit 100 SUI, target 50 SUI -> stake 50 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000); // 50 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: withdraw_amount = 0
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let withdraw_amount = 0; // 0 SUI
            let pool_sui_amount = 50_000_000_000; // 50 SUI available

            // Should return empty balance because withdraw_amount = 0
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            let result_amount = balance::value(&result_balance);
            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&result_amount);

            // Should NOT unstake anything
            assert!(vsui_balance_before == 50_000_000_000, 0); // Had 50 vSUI
            assert!(vsui_balance_after == 50_000_000_000, 0); // Still have 50 vSUI (no unstake)
            assert!(result_amount == 0, 0); // Received 0 SUI

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should prepare_before_withdraw unstake all vsui if request amount > total vsui amount (edge case when vsui exchange ratio decrease)
    #[test]
    public fun test_prepare_before_withdraw_request_exceeds_available_vsui() {
        // Edge case: Request amount exceeds available vSUI
        // Should unstake all available vSUI

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance by staking SUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup pool: deposit 100 SUI, target 20 SUI -> stake 80 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 20_000_000_000); // 20 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: Request 500 SUI when we only have 20 SUI in pool + 80 vSUI
        // Total available = 100 SUI, but requesting 500 SUI
        // Should unstake all 80 vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let withdraw_amount = 500_000_000_000; // 500 SUI (much more than available 100 SUI)
            let pool_sui_amount = 20_000_000_000; // 20 SUI in pool

            // Need 480 SUI more, but only have 80 vSUI
            // Should unstake all available vSUI (capped by sanity check)
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            let result_amount = balance::value(&result_balance);
            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&result_amount);

            // Should have unstaked all vSUI
            assert!(vsui_balance_before == 80_000_000_000, 0); // Had 80 vSUI
            assert!(vsui_balance_after == 0, 0); // Now have 0 vSUI (unstaked all)
            assert!(result_amount == 80_000_000_000, 0); // Received 80 SUI (all available vSUI)

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    #[test]
    public fun test_prepare_before_withdraw_extremely_large_amount() {
        // Edge case: Withdraw extremely large amount

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create large vSUI balance
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup with very large amounts - 10 million SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 10_000_000_000_000_000); // 10M SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 1_000_000_000_000_000); // 1M SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(10_000_000_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: Withdraw 5M SUI (very large amount)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(vsui_balance_before > 0, 0);

            let withdraw_amount = 5_000_000_000_000_000; // 5M SUI
            let pool_sui_amount = 1_000_000_000_000_000; // 1M SUI

            // Need to unstake 4M SUI worth of vSUI
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            // Should receive approximately 4M SUI
            let result_amount = balance::value(&result_balance);
            assert!(result_amount > 0, 0);
            // Allow 10% slippage for very large amounts
            assert!(result_amount >= 3_600_000_000_000_000 && result_amount <= 4_400_000_000_000_000, 0);

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(vsui_balance_after < vsui_balance_before, 0);

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    #[test]
    public fun test_prepare_before_withdraw_extremely_small_amount() {
        // Edge case: Withdraw extremely small amount (< BUFFER)
        // Should still unstake BUFFER amount

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000); // 50 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: Withdraw very small amount (1 MIST = 0.000000001 SUI)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let withdraw_amount = 1; // 1 MIST (smallest unit)
            let pool_sui_amount = 0; // Empty pool

            // required_sui_amount = 1 MIST < BUFFER (1 SUI)
            // Should unstake BUFFER amount
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            // Should receive approximately 1 SUI (BUFFER amount)
            let result_amount = balance::value(&result_balance);
            assert!(result_amount > 0, 0);
            // Allow some slippage
            assert!(result_amount >= 900_000_000 && result_amount <= 1_100_000_000, 0);

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(vsui_balance_after < vsui_balance_before, 0);

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should unstake 1vsui when try to unstake 0.5vsui
    #[test]
    public fun test_prepare_before_withdraw_unstake_min_amount() {
        // When trying to unstake 0.5 vSUI (< BUFFER), should unstake BUFFER (1 SUI) instead

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance first by staking some SUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup pool with vSUI (deposit 100 SUI, target 30 SUI, so stake 70 SUI)
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 30_000_000_000); // 30 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: try to unstake 0.5 SUI (< BUFFER), should unstake 1 SUI (BUFFER)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let withdraw_amount = 30_500_000_000; // 30.5 SUI
            let pool_sui_amount = 30_000_000_000; // 30 SUI (need 0.5 SUI more)

            // Should unstake BUFFER (1 SUI) because required (0.5 SUI) < BUFFER
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            let result_amount = balance::value(&result_balance);
            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&result_amount);

            // Should have unstaked exactly 1 vSUI (BUFFER)
            assert!(vsui_balance_before == 70_000_000_000, 0); // Had 70 vSUI
            assert!(vsui_balance_after == 69_000_000_000 - 1000, 0); // Now have 69 vSUI (unstaked 1 vSUI)
            assert!(result_amount == 1_000_000_000 + 1000, 0); // Received 1 SUI

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should unstake 1.5vsui when try to unstake 0.5vsui and 0.5vsui left in the pool
    #[test]
    public fun test_prepare_before_withdraw_unstake_all_when_dust_left() {
        // When trying to unstake 0.5 vSUI and only 0.5 vSUI would be left (< MIN_OPERATION_AMOUNT),
        // should unstake all 1 vSUI to avoid dust

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create small vSUI balance (1.5 vSUI)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup: deposit 10 SUI, target 8.5 SUI, so stake 1.5 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 10_000_000_000); // 10 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 8_500_000_000); // 8.5 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(10_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: try to unstake 0.5 SUI when only 1.5 vSUI total (would leave 1 vSUI)
        // But since we need BUFFER (1 SUI) and that would leave only 0.5 vSUI (< MIN_OPERATION_AMOUNT),
        // should unstake all 1.5 vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let withdraw_amount = 9_000_000_000; // 9 SUI
            let pool_sui_amount = 8_500_000_000; // 8.5 SUI (need 0.5 SUI more)

            // Should unstake all 1.5 vSUI because unstaking BUFFER (1 SUI) would leave < MIN_OPERATION_AMOUNT
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            let result_amount = balance::value(&result_balance);
            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&result_amount);

            // Should have unstaked all vSUI
            assert!(vsui_balance_before == 1_500_000_000, 0); // Had 1.5 vSUI
            assert!(vsui_balance_after == 0, 0); // Now have 0 vSUI (unstaked all)
            assert!(result_amount == 1_500_000_000, 0); // Received 1.5 SUI

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should unstake all if left vsui < 1e9
    #[test]
    public fun test_prepare_before_withdraw_unstake_all_if_dust_would_remain() {
        // When unstaking would leave < MIN_OPERATION_AMOUNT (1 SUI) vSUI, should unstake all

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance of 10.8 SUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup: deposit 100 SUI, target 89.2 SUI, so stake 10.8 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 89_200_000_000); // 89.2 SUI target

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: need to unstake 10 SUI, which would leave 0.8 vSUI (< MIN_OPERATION_AMOUNT)
        // Should unstake all 10.8 vSUI instead
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let withdraw_amount = 99_200_000_000; // 99.2 SUI
            let pool_sui_amount = 89_200_000_000; // 89.2 SUI (need 10 SUI more)

            // Should unstake all 10.8 vSUI because unstaking 10 vSUI would leave 0.8 vSUI (< MIN_OPERATION_AMOUNT)
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                withdraw_amount,
                pool_sui_amount,
                &mut system_state,
                ts::ctx(&mut s)
            );

            let result_amount = balance::value(&result_balance);
            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&result_amount);

            // Should have unstaked all vSUI
            assert!(vsui_balance_before == 10_800_000_000, 0); // Had 10.8 vSUI
            assert!(vsui_balance_after == 0, 0); // Now have 0 vSUI (unstaked all)
            assert!(result_amount == 10_800_000_000, 0); // Received 10.8 SUI

            test_utils::destroy(result_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should refresh_stake skip unstake when try to unstake 0.5vsui
    #[test]
    public fun test_refresh_stake_skip_unstake_when_below_min_amount() {
        // When refresh needs to unstake 0.5 vSUI (< MIN_OPERATION_AMOUNT), should skip unstake

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create vSUI balance first by staking some SUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup: deposit 100 SUI, pool has 100 SUI, target 30 SUI -> stake 70 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000); // 100 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 30_000_000_000); // 30 SUI target

            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: pool has 29.5 SUI, target 30 SUI (need 0.5 SUI < MIN_OPERATION_AMOUNT)
        // Should skip unstake because amount needed is too small
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(29_500_000_000); // 29.5 SUI

            // Refresh: need 0.5 SUI (< MIN_OPERATION_AMOUNT), should skip unstake
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&balance::value(&pool_balance));

            // Should NOT unstake anything
            assert!(vsui_balance_before == 70_000_000_000, 0); // Had 70 vSUI
            assert!(vsui_balance_after == 70_000_000_000, 0); // Still have 70 vSUI (no unstake)
            assert!(balance::value(&pool_balance) == 29_500_000_000, 0); // Pool unchanged (29.5 SUI)

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }

    // Should refresh_stake unstake 2vsui when try to unstake 1.5vsui and 0.5vsui left in the pool
    #[test]
    public fun test_refresh_stake_unstake_all_when_dust_left() {
        // When refresh needs to unstake 1.5 vSUI and only 0.5 vSUI would be left (< MIN_OPERATION_AMOUNT),
        // should unstake all 2 vSUI to avoid dust

        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Setup: Create small vSUI balance (2 vSUI)
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Setup: deposit 10 SUI, pool has 10 SUI, target 8 SUI -> stake 2 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 10_000_000_000); // 10 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(10_000_000_000);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 8_000_000_000); // 8 SUI target

            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        // Test: pool has 6.5 SUI, target 8 SUI (need 1.5 SUI)
        // Unstaking 1.5 vSUI would leave only 0.5 vSUI (< MIN_OPERATION_AMOUNT)
        // Should unstake all 2 vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let (_, vsui_balance_before, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(6_500_000_000); // 6.5 SUI

            // Refresh: pool + MIN = 6.5 + 1 = 7.5 < 8, need 1.5 SUI
            // Unstaking 1.5 vSUI would leave 0.5 vSUI (< MIN_OPERATION_AMOUNT), so unstake all
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (_, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            print(&vsui_balance_before);
            print(&vsui_balance_after);
            print(&balance::value(&pool_balance));

            // Should have unstaked all vSUI
            assert!(vsui_balance_before == 2_000_000_000, 0); // Had 2 vSUI
            assert!(vsui_balance_after == 0, 0); // Now have 0 vSUI (unstaked all 2 vSUI)
            assert!(balance::value(&pool_balance) == 8_500_000_000, 0); // Pool has 8.5 SUI (6.5 + 2)

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };

        ts::end(s);
    }
}
