#[test_only]
module lending_core::emode_tests_v2 {
    use sui::test_scenario;
    use sui::clock;
    use lending_core::emode_base_setup::{initial_protocol, init_emode_setup};
    use lending_core::manage;
    use lending_core::storage::{Self, Storage, StorageAdminCap};
    use lending_core::lending;
    use lending_core::incentive_v3_util;
    use lending_core::usdc_test::USDC_TEST;
    use lending_core::usdt_test::USDT_TEST;
    use sui::sui::SUI;
    use lending_core::logic;
    use oracle::oracle::PriceOracle;
    use lending_core::account::{Self, AccountCap};
    use sui::transfer;

    const OWNER: address = @0xA;
    const USER_1: address = @0xB;
    const USER_2: address = @0xC;
    const RAY: u256 = 1_000_000_000_000_000_000_000_000_000;

    // ==================== 1. Admin Configuration Tests ====================

    // [Admin] Create E-Mode Asset - Valid Params
    #[test]
    public fun test_create_valid_emode_asset() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Valid params: LTV 90%, LT 95%, Bonus 1%
            let asset_config = storage::create_emode_asset_for_testing(
                1, // asset id
                true, // is_collateral
                true, // is_debt
                (RAY * 90) / 100, // ltv
                (RAY * 95) / 100, // lt
                (RAY * 1) / 100   // liquidation bonus
            );

            // Create pair to verify it can be added
            let asset_config_2 = storage::create_emode_asset_for_testing(
                2, true, true, (RAY * 90) / 100, (RAY * 95) / 100, (RAY * 1) / 100
            );
            
            manage::create_emode_pair(&storage_admin_cap, &mut storage, asset_config, asset_config_2);

            // Verify creation by checking asset info
            let (ltv, lt, bonus) = storage::get_emode_asset_info(&storage, 0, 1);
            assert!(ltv == (RAY * 90) / 100, 0);
            assert!(lt == (RAY * 95) / 100, 1);
            assert!(bonus == (RAY * 1) / 100, 2);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Create E-Mode Asset - Boundary Params
    #[test]
    public fun test_create_boundary_emode_asset() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Boundary params: LTV 0%, LT 1%, Bonus 0%
            let asset_config_low = storage::create_emode_asset_for_testing(
                1, false, true, // debt only: a collateral-side emode asset may not be stricter than its reserve
                0, // ltv 0
                (RAY * 1) / 100, // lt 1%
                0   // liquidation bonus 0
            );

            // Boundary params: LTV 98%, LT 99%, Bonus 0.1%
            let asset_config_high = storage::create_emode_asset_for_testing(
                2, true, true,
                (RAY * 98) / 100, // ltv 98%
                (RAY * 99) / 100, // lt 99%
                (RAY * 1) / 1000   // liquidation bonus 0.1%
            );
            
            manage::create_emode_pair(&storage_admin_cap, &mut storage, asset_config_low, asset_config_high);

            // Verify low params
            let (ltv1, lt1, bonus1) = storage::get_emode_asset_info(&storage, 0, 1);
            assert!(ltv1 == 0, 0);
            assert!(lt1 == (RAY * 1) / 100, 1);
            assert!(bonus1 == 0, 2);

            // Verify high params
            let (ltv2, lt2, bonus2) = storage::get_emode_asset_info(&storage, 0, 2);
            assert!(ltv2 == (RAY * 98) / 100, 3);
            assert!(lt2 == (RAY * 99) / 100, 4);
            assert!(bonus2 == (RAY * 1) / 1000, 5);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Create E-Mode Pair
    #[test]
    public fun test_create_emode_pair() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let asset_1 = storage::create_emode_asset_for_testing(1, true, true, (RAY * 9) / 10, (RAY * 95) / 100, (RAY * 1) / 100);
            let asset_2 = storage::create_emode_asset_for_testing(2, true, true, (RAY * 9) / 10, (RAY * 95) / 100, (RAY * 1) / 100);
            
            // First pair is ID 0
            manage::create_emode_pair(&storage_admin_cap, &mut storage, asset_1, asset_2);
            
            // Check ID 0 info
            let (_, _, _, _, _, _,_,_,_,_, is_active) = storage::get_emode_info(&storage, 0);
            assert!(is_active == true, 0);

            // Create another pair, ID 1
            let asset_3 = storage::create_emode_asset_for_testing(0, true, true, (RAY * 8) / 10, (RAY * 85) / 100, (RAY * 1) / 100);
            let asset_4 = storage::create_emode_asset_for_testing(1, true, true, (RAY * 8) / 10, (RAY * 85) / 100, (RAY * 1) / 100);
            manage::create_emode_pair(&storage_admin_cap, &mut storage, asset_3, asset_4);
            
            // Check ID 1 info
            let (_, _, _, _, _, _,_,_,_,_, is_active_2) = storage::get_emode_info(&storage, 1);
            assert!(is_active_2 == true, 1);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Dynamic Update - LTV
    #[test]
    public fun test_update_emode_ltv() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario); // Creates emode 0 with assets 1 & 2

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Update LTV for asset 1 in emode 0 to 88%
            let new_ltv = (RAY * 88) / 100;
            manage::set_emode_asset_ltv(&storage_admin_cap, &mut storage, 0, 1, new_ltv);

            // Verify
            let (ltv, _, _) = storage::get_emode_asset_info(&storage, 0, 1);
            assert!(ltv == new_ltv, 0);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Dynamic Update - LT
    #[test]
    public fun test_update_emode_lt() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Update LT for asset 1 in emode 0 to 92%
            let new_lt = (RAY * 92) / 100;
            manage::set_emode_asset_lt(&storage_admin_cap, &mut storage, 0, 1, new_lt);

            // Verify
            let (_, lt, _) = storage::get_emode_asset_info(&storage, 0, 1);
            assert!(lt == new_lt, 0);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Dynamic Update - Liquidation Bonus
    #[test]
    public fun test_update_emode_liquidation_bonus() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Update Bonus for asset 1 in emode 0 to 2%
            let new_bonus = (RAY * 2) / 100;
            manage::set_emode_asset_liquidation_bonus(&storage_admin_cap, &mut storage, 0, 1, new_bonus);

            // Verify
            let (_, _, bonus) = storage::get_emode_asset_info(&storage, 0, 1);
            assert!(bonus == new_bonus, 0);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Dynamic Update - LTV (Invalid > 100%)
    #[test]
    #[expected_failure(abort_code = 1507)]
    public fun test_update_emode_ltv_invalid() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Invalid LTV: 101% (RAY + 1% RAY)
            let invalid_ltv = RAY + (RAY / 100);
            manage::set_emode_asset_ltv(&storage_admin_cap, &mut storage, 0, 1, invalid_ltv);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Dynamic Update - LT (Invalid > 100%)
    #[test]
    #[expected_failure(abort_code = 1507)]
    public fun test_update_emode_lt_invalid() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Invalid LT: 105%
            let invalid_lt = (RAY * 105) / 100;
            manage::set_emode_asset_lt(&storage_admin_cap, &mut storage, 0, 1, invalid_lt);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Dynamic Update - Liquidation Bonus (Invalid > 100%)
    #[test]
    #[expected_failure(abort_code = 1507)]
    public fun test_update_emode_liquidation_bonus_invalid() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Invalid Bonus: 200%
            let invalid_bonus = RAY * 2;
            manage::set_emode_asset_liquidation_bonus(&storage_admin_cap, &mut storage, 0, 1, invalid_bonus);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Active/Inactive Status
    #[test]
    public fun test_set_emode_active_status() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Deactivate
            manage::set_emode_config_active(&storage_admin_cap, &mut storage, 0, false);
            let (_, _, _, _, _, _,_,_,_,_, is_active) = storage::get_emode_info(&storage, 0);
            assert!(is_active == false, 0);

            // Reactivate
            manage::set_emode_config_active(&storage_admin_cap, &mut storage, 0, true);
            let (_, _, _, _, _, _,_,_,_,_, is_active_new) = storage::get_emode_info(&storage, 0);
            assert!(is_active_new == true, 1);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Auth] Admin Permission Check (Failure Case)
    // Permission is enforced by function signature requiring StorageAdminCap.
    // Integration tests cover missing capability scenarios.

    // ==================== 2. Failure Cases & Edge Cases ====================

    // [Admin] Create Pair - Invalid Asset Order (A >= B)
    #[test]
    #[expected_failure(abort_code = 1507)]
    public fun test_create_emode_pair_invalid_order() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Asset 2 and Asset 1 (Invalid order: 2 > 1)
            let asset_1 = storage::create_emode_asset_for_testing(2, true, true, (RAY * 9) / 10, (RAY * 95) / 100, (RAY * 1) / 100);
            let asset_2 = storage::create_emode_asset_for_testing(1, true, true, (RAY * 9) / 10, (RAY * 95) / 100, (RAY * 1) / 100);
            
            manage::create_emode_pair(&storage_admin_cap, &mut storage, asset_1, asset_2);
            
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Update - Non-existent Emode ID
    #[test]
    #[expected_failure(abort_code = 1, location = sui::dynamic_field)] 
    public fun test_update_non_existent_emode() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Emode 999 does not exist
            manage::set_emode_asset_lt(&storage_admin_cap, &mut storage, 999, 1, (RAY * 90) / 100);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Update - Asset Not in Pair
    #[test]
    #[expected_failure(abort_code = 3002)]
    public fun test_update_asset_not_in_pair() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario); // Emode 0 has assets 1 and 2

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            // Asset 3 is not in Emode 0
            manage::set_emode_asset_lt(&storage_admin_cap, &mut storage, 0, 3, (RAY * 90) / 100);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== 3. Enter & Exit Logic Tests ====================

    // [User] Enter E-Mode - Success Empty Account
    #[test]
    public fun test_enter_emode_success_empty_account() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            
            // Verify
            let emode_id = storage::get_user_emode_id(&storage, USER_1);
            assert!(emode_id == 0, 0);
            
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [User] Enter E-Mode - Fail with Collateral
    #[test]
    #[expected_failure(abort_code = 3001)] // error::ineligible_for_emode()
    public fun test_enter_emode_fail_with_collateral() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        init_emode_setup(&mut scenario);

        // Deposit SUI (Asset 0)
        incentive_v3_util::user_deposit<SUI>(&mut scenario, USER_1, 0, 10 * 1_000_000_000, &_clock);

        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [User] Enter E-Mode - Fail Duplicate
    #[test]
    #[expected_failure(abort_code = 3000)] // error::duplicate_emode()
    public fun test_enter_emode_fail_duplicate() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            
            // Try enter again
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [User] Exit E-Mode - Success Cleared Account
    #[test]
    public fun test_exit_emode_success_cleared_account() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            
            // Exit immediately
            lending::exit_emode(&mut storage, test_scenario::ctx(&mut scenario));
            
            // Verify
            assert!(!storage::is_in_emode(&storage, USER_1), 0);
            
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [User] Exit E-Mode - Fail with Debt
    #[test]
    #[expected_failure(abort_code = 3001)] // error::ineligible_for_emode()
    public fun test_exit_emode_fail_with_debt() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        init_emode_setup(&mut scenario);

        // Enter E-Mode
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit USDC (Asset 1) and Borrow USDT (Asset 2)
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 50_000_000, &_clock);

        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            // Try exit with debt
            lending::exit_emode(&mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== 4. Operation Constraints Tests ====================

    // [Operation] Deposit Fail Invalid Asset
    #[test]
    #[expected_failure(abort_code = 3002)] // error::not_in_emode()
    public fun test_emode_deposit_fail_invalid_asset() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        init_emode_setup(&mut scenario);

        // Enter E-Mode (USDC-USDT, Assets 1 & 2)
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Try deposit SUI (Asset 0) - Should fail because SUI is not in E-mode 0
        incentive_v3_util::user_deposit<SUI>(&mut scenario, USER_1, 0, 1_000_000_000, &_clock);

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Operation] Borrow Fail Invalid Asset
    #[test]
    #[expected_failure(abort_code = 3002)] // error::not_in_emode()
    public fun test_emode_borrow_fail_invalid_asset() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        init_emode_setup(&mut scenario);

        // Enter E-Mode (USDC-USDT)
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit USDC (Asset 1)
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);

        // Try borrow SUI (Asset 0) - Should fail
        incentive_v3_util::user_borrow<SUI>(&mut scenario, USER_1, 0, 1_000_000_000, &_clock);

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Operation] Deposit Fail Non-Collateral Config
    #[test]
    #[expected_failure(abort_code = 3001)] // error::ineligible_for_emode()
    public fun test_emode_deposit_fail_non_collateral_config() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        
        // Setup E-mode where USDC (1) is NOT collateral
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let usdc_asset = storage::create_emode_asset_for_testing(1, false, true, (RAY * 9) / 10, (RAY * 95) / 100, (RAY * 5) / 100);
            let usdt_asset = storage::create_emode_asset_for_testing(2, true, true, (RAY * 9) / 10, (RAY * 95) / 100, (RAY * 5) / 100);
            manage::create_emode_pair(&storage_admin_cap, &mut storage, usdc_asset, usdt_asset);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Enter E-Mode 0
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Try deposit USDC (Asset 1) - Should fail because isCollateral=false
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Operation] Borrow Fail Non-Debt Config
    #[test]
    #[expected_failure(abort_code = 3001)] // error::ineligible_for_emode()
    public fun test_emode_borrow_fail_non_debt_config() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        
        // Setup E-mode where USDT (2) is NOT debt
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let usdc_asset = storage::create_emode_asset_for_testing(1, true, true, (RAY * 9) / 10, (RAY * 95) / 100, (RAY * 5) / 100);
            let usdt_asset = storage::create_emode_asset_for_testing(2, true, false, (RAY * 9) / 10, (RAY * 95) / 100, (RAY * 5) / 100);
            manage::create_emode_pair(&storage_admin_cap, &mut storage, usdc_asset, usdt_asset);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Enter E-Mode 0
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit USDC (Asset 1)
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);

        // Try borrow USDT (Asset 2) - Should fail because isDebt=false
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 50_000_000, &_clock);

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== 5. Math & Liquidation Tests ====================

    // [Math] Health Factor Comparison
    #[test]
    public fun test_health_factor_comparison() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        init_emode_setup(&mut scenario);

        // Case 1: USER_1 not in E-mode, deposit 100 USDC, borrow 60 USDT
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 60_000_000, &_clock);

        // Case 2: USER_2 in E-mode, deposit 100 USDC, borrow 60 USDT
        test_scenario::next_tx(&mut scenario, USER_2);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_2, 1, 100_000_000, &_clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_2, 2, 60_000_000, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            
            let hf_normal = logic::user_health_factor(&_clock, &mut storage, &price_oracle, USER_1);
            let hf_emode = logic::user_health_factor(&_clock, &mut storage, &price_oracle, USER_2);
            
            // E-mode LT is 95%, Normal USDC LT is lower (e.g. 80%)
            // hf_emode is higher than hf_normal
            assert!(hf_emode > hf_normal, 0);
            
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== 6. Security & AccountCap ====================

    // [Auth] AccountCap Enter/Exit
    #[test]
    public fun test_account_cap_enter_exit() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };
        init_emode_setup(&mut scenario);

        // Create AccountCap for USER_1
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let account_cap = lending::create_account(test_scenario::ctx(&mut scenario));
            transfer::public_transfer(account_cap, USER_1);
        };

        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);
            let acc_owner = account::account_owner(&account_cap);

            // Enter via AccountCap
            lending::enter_emode_with_account_cap(&mut storage, 0, &account_cap);
            assert!(storage::get_user_emode_id(&storage, acc_owner) == 0, 0);
            
            // Exit via AccountCap
            lending::exit_emode_with_account_cap(&mut storage, &account_cap);
            assert!(!storage::is_in_emode(&storage, acc_owner), 1);
            
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== 7. Advanced & Edge Cases ====================

    // [Impact] LT Reduction Triggers Liquidation
    #[test]
    public fun test_emode_lt_reduction_triggers_liquidation() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        init_emode_setup(&mut scenario); // LTV 90%, LT 95% for Asset 1 & 2

        // USER_1: Deposit 100 USDC, Borrow 88 USDT. Safe (88/100 < 0.90 LTV)
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 88_000_000, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let hf = logic::user_health_factor(&_clock, &mut storage, &price_oracle, USER_1);
            assert!(hf > RAY, 0); // Safe
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // Admin reduces LT to 85%: the reserve's own LT, the lowest an emode may go
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            manage::set_emode_asset_ltv(&storage_admin_cap, &mut storage, 0, 1, (RAY * 85) / 100);
            manage::set_emode_asset_lt(&storage_admin_cap, &mut storage, 0, 1, (RAY * 85) / 100);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // USER_1 is liquidatable (88 debt > 100 collateral * 0.85 LT)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let hf = logic::user_health_factor(&_clock, &mut storage, &price_oracle, USER_1);
            assert!(hf < RAY, 1); // Not safe anymore
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [State] Parameter Revert on Exit
    #[test]
    public fun test_exit_emode_reverts_to_normal_params() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        init_emode_setup(&mut scenario); // USDC E-mode LTV 90%

        // 1. Check HF in E-mode
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 85_000_000, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let hf_emode = logic::user_health_factor(&_clock, &mut storage, &price_oracle, USER_1);
            assert!(hf_emode > RAY, 0); // Safe in E-mode (85 < 100 * 0.95)
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // 2. Clear positions and Exit E-mode
        incentive_v3_util::user_repay<USDT_TEST>(&mut scenario, USER_1, 2, 85_000_000, &_clock);
        incentive_v3_util::user_withdraw_v2<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);
        
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::exit_emode(&mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // 3. Re-deposit in normal mode and try to borrow 85 USDT - unsafe
        // Normal USDC LTV is 55% (see init_reserve_without_metadata_for_testing in base_setup)
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 100_000_000, &_clock);
        
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            // This borrow fails because 85 > 100 * 0.55
            // Test HF directly after deposit
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            
            // HF calculation with 0 debt is special, borrow a small amount
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };
        
        // Borrow 50 USDT to check HF (Below 60% LTV)
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 50_000_000, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let hf_normal = logic::user_health_factor(&_clock, &mut storage, &price_oracle, USER_1);
            
            // Normal USDC LT is 85%
            // Normal HF = (100 * 0.85) / 50 = 1.7
            
            // In E-mode with same position:
            // E-mode LT is 95%
            // E-mode HF = (100 * 0.95) / 50 = 1.9
            
            // Verify HF is lower than in E-mode
            assert!(hf_normal < ((RAY * 180) / 100), 1); // 1.7 < 1.8
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Complex] Mixed Collateral and Debt
    #[test]
    public fun test_emode_mixed_collateral_and_debt() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // USER_1: Deposit both USDC & USDT, Borrow both USDC & USDT
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_1, 1, 50_000_000, &_clock);
        incentive_v3_util::user_deposit<USDT_TEST>(&mut scenario, USER_1, 2, 50_000_000, &_clock);
        incentive_v3_util::user_borrow<USDC_TEST>(&mut scenario, USER_1, 1, 30_000_000, &_clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_1, 2, 50_000_000, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let hf = logic::user_health_factor(&_clock, &mut storage, &price_oracle, USER_1);
            
            // Total Collateral = 50 + 50 = 100, Total Debt = 30 + 50 = 80
            // LT = 95%, LTV = 90%
            // Expected HF = (100 * 0.95) / 80 = 1.1875 > 1.0
            assert!(hf > RAY, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Status] Deactivated prevents new users from entering emode
    #[test]
    #[expected_failure(abort_code = 3003)] // error::emode_is_not_active()
    public fun test_emode_deactivated_cannot_enter() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        init_emode_setup(&mut scenario);

        // Admin deactivates E-mode 0
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            manage::set_emode_config_active(&storage_admin_cap, &mut storage, 0, false);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Try to enter emode - Should fail (abort 3003: emode_is_not_active)
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // [Admin] Two pairs with the same assets and different params get separate emode ids
    #[test]
    public fun test_create_duplicate_emode_pair() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        // 1. Create first pair (Asset 1 & 2)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let asset1 = storage::create_emode_asset_for_testing(1, true, true, (RAY * 9) / 10, (RAY * 95) / 100, (RAY * 1) / 100);
            let asset2 = storage::create_emode_asset_for_testing(2, true, true, (RAY * 9) / 10, (RAY * 95) / 100, (RAY * 1) / 100);
            manage::create_emode_pair(&storage_admin_cap, &mut storage, asset1, asset2);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // 2. Create second pair with SAME assets (1 & 2) but DIFFERENT params
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let asset1_alt = storage::create_emode_asset_for_testing(1, true, true, (RAY * 8) / 10, (RAY * 85) / 100, (RAY * 2) / 100);
            let asset2_alt = storage::create_emode_asset_for_testing(2, true, true, (RAY * 8) / 10, (RAY * 85) / 100, (RAY * 2) / 100);
            
            // Each pair gets its own auto-incremented emode_id
            manage::create_emode_pair(&storage_admin_cap, &mut storage, asset1_alt, asset2_alt);

            // Verify both exist (emode_id 0 and 1)
            let (ltv0_a, lt0_a, bonus0_a, is_collateral0_a, is_debt0_a, ltv0_b, lt0_b, bonus0_b, is_collateral0_b, is_debt0_b, active0) = storage::get_emode_info(&storage, 0);
            let (ltv1_a, lt1_a, bonus1_a, is_collateral1_a, is_debt1_a, ltv1_b, lt1_b, bonus1_b, is_collateral1_b, is_debt1_b, active1) = storage::get_emode_info(&storage, 1);
            assert!(active0 && active1, 0);

            // Verify Pair 0 values (Asset 1 & 2)
            assert!(ltv0_a == (RAY * 9) / 10, 1);
            assert!(lt0_a == (RAY * 95) / 100, 2);
            assert!(bonus0_a == (RAY * 1) / 100, 3);
            assert!(ltv0_b == (RAY * 9) / 10, 4);
            assert!(lt0_b == (RAY * 95) / 100, 5);
            assert!(bonus0_b == (RAY * 1) / 100, 6);
            assert!(is_collateral0_a == true, 7);
            assert!(is_debt0_a == true, 8);
            assert!(is_collateral0_b == true, 9);
            assert!(is_debt0_b == true, 10);

            // Verify Pair 1 values (Asset 1 & 2)
            assert!(ltv1_a == (RAY * 8) / 10, 7);
            assert!(lt1_a == (RAY * 85) / 100, 8);
            assert!(bonus1_a == (RAY * 2) / 100, 9);
            assert!(ltv1_b == (RAY * 8) / 10, 10);
            assert!(lt1_b == (RAY * 85) / 100, 11);
            assert!(bonus1_b == (RAY * 2) / 100, 12);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // 3. Verify users can enter these specific emode_ids
        test_scenario::next_tx(&mut scenario, USER_1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            assert!(storage::get_user_emode_id(&storage, USER_1) == 0, 13);
            test_scenario::return_shared(storage);
        };

        test_scenario::next_tx(&mut scenario, USER_2);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 1, test_scenario::ctx(&mut scenario));
            assert!(storage::get_user_emode_id(&storage, USER_2) == 1, 14);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }
}
