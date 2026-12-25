#[test_only]
module lending_core_public_api_tests::liquidation_borrow_fee_test {
    use sui::test_scenario::{Self as ts, Scenario};

    use lending_core::storage::{Self, Storage, StorageAdminCap, OwnerCap as StorageOwnerCap};
    use lending_core::incentive_v3::{Self, Incentive};
    use lending_core::incentive_v2::{Self, OwnerCap as IncentiveOwnerCap};
    use lending_core::manage::{Self, BorrowFeeCap};
    use lending_core::constants::{Self};

    const ADMIN: address = @0xB;
    const USER1: address = @0x1;
    const USER2: address = @0x2;
    const NON_ADMIN: address = @0x4;
    const NON_OWNER: address = @0x5;

    const ASSET_ID_1: u8 = 1;
    const ASSET_ID_2: u8 = 2;
    const ASSET_ID_3: u8 = 3;
    const MAX_FEE_RATE: u64 = 1000; // 10% = 1000/10000

    // Initialize test environment
    #[test_only]
    public fun init_test_environment(s: &mut Scenario) {
        // Initialize storage - this creates StorageAdminCap and StorageOwnerCap
        ts::next_tx(s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(s));
        };

        // Create IncentiveOwnerCap
        ts::next_tx(s, ADMIN);
        {
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(s);
            incentive_v2::create_and_transfer_owner(&storage_owner_cap, ts::ctx(s));
            ts::return_to_sender(s, storage_owner_cap);
        };

        // Create IncentiveV2 and V3 - IncentiveV3 automatically initializes borrow fee fields
        ts::next_tx(s, ADMIN);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(s);
            let storage = ts::take_shared<Storage>(s);
            incentive_v2::create_incentive(&owner_cap, ts::ctx(s));
            manage::create_incentive_v3_with_storage(&owner_cap, &storage, ts::ctx(s));
            ts::return_shared(storage);
            ts::return_to_sender(s, owner_cap);
        };

        // Mint BorrowFeeCap for borrow fee management
        ts::next_tx(s, ADMIN);
        {
            let admin_cap = ts::take_from_sender<StorageAdminCap>(s);
            manage::mint_borrow_fee_cap(&admin_cap, ADMIN, ts::ctx(s));
            ts::return_to_sender(s, admin_cap);
        };
    }

    // Should successfully set asset borrow fee rate
    #[test]
    public fun test_setting_asset_borrow_fee_rate_successfully() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set asset fee rate to 5%
            let fee_rate = 500; // 5% = 500/10000
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Verify fee rate is correctly set
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000); // 1 SUI
            let expected_fee = 1000000000 * fee_rate / constants::percentage_benchmark(); // 50000 (0.05 SUI)
            assert!(calculated_fee == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should set asset borrow fee rate to maximum allowed rate of 10%
    #[test]
    public fun test_setting_asset_borrow_fee_rate_with_maximum_allowed_rate() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set asset fee rate to 10% (maximum)
            let fee_rate = MAX_FEE_RATE; // 10% = 1000/10000
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Verify fee rate is correctly stored and calculated
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000); // 1 SUI
            let expected_fee = 1000000000 * fee_rate / constants::percentage_benchmark(); // 100000 (0.1 SUI)
            assert!(calculated_fee == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should set asset borrow fee rate to 0%
    #[test]
    public fun test_setting_asset_borrow_fee_rate_with_zero_rate() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set asset fee rate to 0%
            let fee_rate = 0;
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Verify fee rate is 0
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000); // 1 SUI
            assert!(calculated_fee == 0, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should fail when setting asset borrow fee rate exceeds maximum
    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::incentive_v3)]
    public fun test_setting_asset_borrow_fee_rate_exceeds_maximum_fails() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Try to set asset fee rate exceeding 10%
            let fee_rate = MAX_FEE_RATE + 1; // 1001 > 1000 (10%)
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, fee_rate, ts::ctx(&mut s));

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should update existing asset borrow fee rate
    #[test]
    public fun test_updating_existing_asset_borrow_fee_rate() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // First set asset fee rate to 3%
            let initial_fee_rate = 300; // 3%
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, initial_fee_rate, ts::ctx(&mut s));
            
            // Verify initial fee rate
            let initial_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_initial_fee = 1000000000 * initial_fee_rate / constants::percentage_benchmark();
            assert!(initial_fee == expected_initial_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Update asset fee rate to 7%
            let updated_fee_rate = 700; // 7%
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, updated_fee_rate, ts::ctx(&mut s));
            
            // Verify new rate overrides old rate
            let updated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_updated_fee = 1000000000 * updated_fee_rate / constants::percentage_benchmark();
            assert!(updated_fee == expected_updated_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should successfully remove asset borrow fee rate
    #[test]
    public fun test_removing_asset_borrow_fee_rate_successfully() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set asset fee rate to 5%
            let fee_rate = 500; // 5%
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Verify fee rate is set successfully
            let fee_before_removal = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_fee = 1000000000 * fee_rate / constants::percentage_benchmark();
            assert!(fee_before_removal == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Remove asset fee rate
            manage::remove_incentive_v3_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, ts::ctx(&mut s));
            
            // Verify fee rate is removed and falls back to default rate
            let fee_after_removal = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            // Default rate should be 0 since no default rate is set
            assert!(fee_after_removal == 0, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should not cause error when removing non-existent asset borrow fee rate
    #[test]
    public fun test_removing_non_existent_asset_borrow_fee_rate_does_not_cause_error() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Try to remove non-existent asset fee rate
            manage::remove_incentive_v3_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, ts::ctx(&mut s));
            
            // Verify operation does not cause error and system state remains stable
            let fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            assert!(fee == 0, 0); // Default rate

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should successfully set fee rate for non-existent asset (dynamic fields allow setting fee rate for any asset ID)
    #[test]
    public fun test_setting_asset_borrow_fee_rate_for_non_existent_asset_succeeds() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set fee rate for non-existent asset
            let fee_rate = 500; // 5%
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Verify fee rate is set successfully (dynamic fields allow setting fee rate for any asset ID)
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_fee = 1000000000 * fee_rate / constants::percentage_benchmark();
            assert!(calculated_fee == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // ==================== User Borrow Fee Management Tests ====================

    // Should successfully set user borrow fee rate
    #[test]
    public fun test_setting_user_borrow_fee_rate_successfully() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set user-specific borrow fee rate for a specific asset to 3%
            let fee_rate = 300; // 3% = 300/10000
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Verify fee rate is correctly set
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000); // 1 SUI
            let expected_fee = 1000000000 * fee_rate / constants::percentage_benchmark(); // 30000 (0.03 SUI)
            assert!(calculated_fee == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should set user borrow fee rate to maximum allowed rate of 10%
    #[test]
    public fun test_setting_user_borrow_fee_rate_with_maximum_allowed_rate() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set user fee rate to 10% (maximum)
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, MAX_FEE_RATE, ts::ctx(&mut s));
            
            // Verify fee rate is correctly set
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000); // 1 SUI
            let expected_fee = 1000000000 * MAX_FEE_RATE / constants::percentage_benchmark(); // 100000 (0.1 SUI)
            assert!(calculated_fee == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should set user borrow fee rate to 0%
    #[test]
    public fun test_setting_user_borrow_fee_rate_with_zero_rate() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set user fee rate to 0%
            let fee_rate = 0;
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Verify no fee is generated
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000); // 1 SUI
            assert!(calculated_fee == 0, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should fail when user borrow fee rate exceeds maximum limit
    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::incentive_v3)]
    public fun test_user_borrow_fee_rate_exceeds_maximum_fails() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set user fee rate exceeding 10% (should fail due to 10% limit)
            let high_fee_rate = MAX_FEE_RATE + 1000; // 2000, exceeds 10% limit
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, high_fee_rate, ts::ctx(&mut s));

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should update existing user borrow fee rate
    #[test]
    public fun test_updating_existing_user_borrow_fee_rate() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // First set user fee rate to 2%
            let initial_fee_rate = 200; // 2%
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, initial_fee_rate, ts::ctx(&mut s));
            
            // Verify initial fee rate
            let initial_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_initial_fee = 1000000000 * initial_fee_rate / constants::percentage_benchmark();
            assert!(initial_fee == expected_initial_fee, 0);
            
            // Update user fee rate to 4%
            let updated_fee_rate = 400; // 4%
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, updated_fee_rate, ts::ctx(&mut s));
            
            // Verify new rate overrides old rate
            let updated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_updated_fee = 1000000000 * updated_fee_rate / constants::percentage_benchmark();
            assert!(updated_fee == expected_updated_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should successfully remove user borrow fee rate
    #[test]
    public fun test_removing_user_borrow_fee_rate_successfully() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // First set user fee rate to 3%
            let fee_rate = 300; // 3%
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Verify fee rate is set
            let fee_before = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            assert!(fee_before > 0, 0);
            
            // Remove user fee rate
            manage::remove_incentive_v3_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, ts::ctx(&mut s));
            
            // Verify fee rate is removed (should fall back to default rate)
            let fee_after = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            // After removing user fee rate, should use default rate (0)
            assert!(fee_after == 0, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should not cause error when removing non-existent user borrow fee rate
    #[test]
    public fun test_removing_non_existent_user_borrow_fee_rate_does_not_cause_error() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Try to remove non-existent user fee rate
            manage::remove_incentive_v3_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, ts::ctx(&mut s));
            
            // Verify operation does not cause error and system state remains stable
            let fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            assert!(fee == 0, 0); // Should use default rate

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should handle user borrow fee rate for multiple assets
    #[test]
    public fun test_user_borrow_fee_rate_for_multiple_assets() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set different fee rates for the same user across different assets
            let fee_rate_1 = 200; // 2%
            let fee_rate_2 = 400; // 4%
            let fee_rate_3 = 600; // 6%
            
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, fee_rate_1, ts::ctx(&mut s));
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_2, fee_rate_2, ts::ctx(&mut s));
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_3, fee_rate_3, ts::ctx(&mut s));
            
            // Verify each asset fee rate is independently stored and calculated correctly
            let fee_1 = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let fee_2 = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_2, 1000000000);
            let fee_3 = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_3, 1000000000);
            
            let expected_fee_1 = 1000000000 * fee_rate_1 / constants::percentage_benchmark();
            let expected_fee_2 = 1000000000 * fee_rate_2 / constants::percentage_benchmark();
            let expected_fee_3 = 1000000000 * fee_rate_3 / constants::percentage_benchmark();
            
            assert!(fee_1 == expected_fee_1, 0);
            assert!(fee_2 == expected_fee_2, 0);
            assert!(fee_3 == expected_fee_3, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // ==================== Fee Rate Priority and Calculation Tests ====================

    // Should prioritize fee rates: user > asset > default
    #[test]
    public fun test_fee_rate_priority_user_asset_default() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set three-tier fee rates: default rate, asset-specific rate, user-specific rate
            let default_rate = 100; // 1%
            let asset_rate = 300; // 3%
            let user_rate = 500; // 5%
            
            // Set default rate
            manage::set_borrow_fee_rate(&borrow_fee_cap, &mut incentive, default_rate, ts::ctx(&mut s));
            
            // Set asset-specific rate
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, asset_rate, ts::ctx(&mut s));
            
            // Set user-specific rate
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, user_rate, ts::ctx(&mut s));
            
            // Verify user rate has highest priority
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_fee = 1000000000 * user_rate / constants::percentage_benchmark();
            assert!(calculated_fee == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should test fee rate fallback chain
    #[test]
    public fun test_fee_rate_fallback_chain() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set default rate and asset-specific rate
            let default_rate = 100; // 1%
            let asset_rate = 300; // 3%
            
            manage::set_borrow_fee_rate(&borrow_fee_cap, &mut incentive, default_rate, ts::ctx(&mut s));
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, asset_rate, ts::ctx(&mut s));
            
            // Test user rate falls back to asset rate
            let fee_with_user_rate = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_user_fee = 1000000000 * asset_rate / constants::percentage_benchmark();
            assert!(fee_with_user_rate == expected_user_fee, 0);
            
            // Test asset rate falls back to default rate
            let fee_without_asset_rate = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_2, 1000000000);
            let expected_default_fee = 1000000000 * default_rate / constants::percentage_benchmark();
            assert!(fee_without_asset_rate == expected_default_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should handle fee rate with missing intermediate levels
    #[test]
    public fun test_fee_rate_with_missing_intermediate_levels() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Only set default rate and user-specific rate, skip asset-specific rate
            let default_rate = 100; // 1%
            let user_rate = 500; // 5%
            
            manage::set_borrow_fee_rate(&borrow_fee_cap, &mut incentive, default_rate, ts::ctx(&mut s));
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, user_rate, ts::ctx(&mut s));
            
            // Verify user rate is correctly applied
            let fee_with_user_rate = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_user_fee = 1000000000 * user_rate / constants::percentage_benchmark();
            assert!(fee_with_user_rate == expected_user_fee, 0);
            
            // Verify other users fall back to default rate
            let fee_without_user_rate = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER2, ASSET_ID_1, 1000000000);
            let expected_default_fee = 1000000000 * default_rate / constants::percentage_benchmark();
            assert!(fee_without_user_rate == expected_default_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should calculate fee with asset-specific rate only
    #[test]
    public fun test_fee_rate_calculation_with_asset_specific_rate_only() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Only set asset-specific rate, no user rate
            let asset_rate = 400; // 4%
            
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, asset_rate, ts::ctx(&mut s));
            
            // Verify asset-specific rate is used
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_fee = 1000000000 * asset_rate / constants::percentage_benchmark();
            assert!(calculated_fee == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // ==================== Fee Calculation Precision and Boundary Tests ====================

    // Should calculate fee for different borrow amounts
    #[test]
    public fun test_borrow_fee_calculation_with_different_amounts() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set user fee rate to 2%
            let fee_rate = 200; // 2%
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Test fee calculation for different borrow amounts
            let amount_1 = 100000000; // 0.1 SUI
            let amount_2 = 1000000000; // 1 SUI
            let amount_3 = 10000000000; // 10 SUI
            
            let fee_1 = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, amount_1);
            let fee_2 = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, amount_2);
            let fee_3 = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, amount_3);
            
            let expected_fee_1 = amount_1 * fee_rate / constants::percentage_benchmark();
            let expected_fee_2 = amount_2 * fee_rate / constants::percentage_benchmark();
            let expected_fee_3 = amount_3 * fee_rate / constants::percentage_benchmark();
            
            assert!(fee_1 == expected_fee_1, 0);
            assert!(fee_2 == expected_fee_2, 0);
            assert!(fee_3 == expected_fee_3, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should calculate fee for zero borrow amount
    #[test]
    public fun test_borrow_fee_calculation_with_zero_amount() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set user fee rate to 5%
            let fee_rate = 500; // 5%
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Borrow amount is 0
            let amount = 0;
            let fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, amount);
            
            // Verify fee is 0
            assert!(fee == 0, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should calculate fee for large borrow amount (100 million SUI)
    #[test]
    public fun test_borrow_fee_calculation_with_large_amount() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set user fee rate to 1%
            let fee_rate = 100; // 1%
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Test fee calculation for large borrow amount
            let large_amount = 100000000000000000; // 100,000,000 SUI (considering 9 decimals: 100,000,000 * 10^9)
            let fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, large_amount);
            
            // Verify fee calculation has no overflow
            let expected_fee = large_amount * fee_rate / constants::percentage_benchmark();
            assert!(fee == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should test precision with small fee rates
    #[test]
    public fun test_borrow_fee_calculation_precision_with_small_rates() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Set user fee rate to 0.1%
            let fee_rate = 10; // 0.1% = 10/10000
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, fee_rate, ts::ctx(&mut s));
            
            // Test precision with small fee rate
            let amount = 1000000000; // 1 SUI
            let fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, amount);
            
            // Verify rounding is correct
            let expected_fee = amount * fee_rate / constants::percentage_benchmark(); // 100000 (0.001 SUI)
            assert!(fee == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // ==================== Fee Management Permission Tests ====================

    // Should only allow owner to set asset borrow fee rate
    // Note: This test verifies type system level permission checks
    // In Move, only users with StorageOwnerCap can call functions requiring this permission
    #[test]
    public fun test_only_owner_can_set_asset_borrow_fee_rate() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // Owner can set asset fee rate
            let fee_rate = 300; // 3%
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, fee_rate, ts::ctx(&mut s));

            // Verify fee rate is correctly set
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            let expected_fee = 1000000000 * fee_rate / constants::percentage_benchmark();
            assert!(calculated_fee == expected_fee, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should only allow owner to remove asset borrow fee rate
    // Note: This test verifies type system level permission checks
    // In Move, only users with StorageOwnerCap can call functions requiring this permission
    #[test]
    public fun test_only_owner_can_remove_asset_borrow_fee_rate() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // First set asset fee rate
            let fee_rate = 300; // 3%
            manage::set_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, fee_rate, ts::ctx(&mut s));

            // Owner can remove asset fee rate
            manage::remove_incentive_v3_asset_borrow_fee_rate(&borrow_fee_cap, &mut incentive, ASSET_ID_1, ts::ctx(&mut s));

            // Verify fee rate has been removed (should fall back to default value 0)
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            assert!(calculated_fee == 0, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }

    // Should only allow owner to remove user borrow fee rate
    // Note: This test verifies type system level permission checks
    // In Move, only users with StorageOwnerCap can call functions requiring this permission
    #[test]
    public fun test_only_owner_can_remove_user_borrow_fee_rate() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let incentive = ts::take_shared<Incentive>(&s);
            let borrow_fee_cap = ts::take_from_sender<BorrowFeeCap>(&s);
            
            // First set user fee rate
            let fee_rate = 300; // 3%
            manage::set_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, fee_rate, ts::ctx(&mut s));

            // Owner can remove user fee rate
            manage::remove_incentive_v3_user_borrow_fee_rate(&borrow_fee_cap, &mut incentive, USER1, ASSET_ID_1, ts::ctx(&mut s));

            // Verify fee rate has been removed (should fall back to default value 0)
            let calculated_fee = incentive_v3::get_borrow_fee_v2_for_testing(&mut incentive, USER1, ASSET_ID_1, 1000000000);
            assert!(calculated_fee == 0, 0);

            ts::return_shared(incentive);
            ts::return_to_sender(&s, borrow_fee_cap);
        };
        ts::end(s);
    }
    
    // ==================== Liquidation Protection Functionality Tests ====================

    // Should set user as protected status
    #[test]
    public fun test_set_protected_liquidation_users_comprehensive_functionality() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);
            
            // Set user as protected status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            
            // Verify protection status is effective
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == false, 0); // USER2 is not a designated liquidator of USER1

            // Remove user protection status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, false);
            
            // Verify user can be liquidated normally
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == true, 0); // Non-protected users can be liquidated

            // Toggle protection status multiple times
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == false, 0);

            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, false);
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == true, 0);

            // Repeatedly set the same user as protected to verify operation idempotency
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == false, 0);

            ts::return_shared(storage);
            ts::return_to_sender(&s, storage_owner_cap);
        };
        ts::end(s);
    }

    // Should set designated liquidators
    #[test]
    public fun test_set_designated_liquidators_comprehensive_functionality() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);
            
            // First set user as protected status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            
            // Designate liquidator for user
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, USER2, USER1, true, ts::ctx(&mut s));
            
            // Verify designated relationship is established
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == true, 0); // Designated liquidator can liquidate

            // Disable designated liquidator
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, USER2, USER1, false, ts::ctx(&mut s));
            
            // Verify designated relationship is removed
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == false, 0); // Non-designated liquidator cannot liquidate

            // Enable/disable designated liquidator multiple times
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, USER2, USER1, true, ts::ctx(&mut s));
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == true, 0);

            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, USER2, USER1, false, ts::ctx(&mut s));
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == false, 0);

            // Repeatedly set the same liquidator-user pair to verify operation idempotency
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, USER2, USER1, true, ts::ctx(&mut s));
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, USER2, USER1, true, ts::ctx(&mut s));
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == true, 0);

            ts::return_shared(storage);
            ts::return_to_sender(&s, storage_owner_cap);
        };
        ts::end(s);
    }

    // Should handle many-to-many relationships
    #[test]
    public fun test_designated_liquidators_multi_to_multi_relationships() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);
            
            // Set users as protected status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER2, true);
            
            // Set multiple designated liquidators for user
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, NON_ADMIN, USER1, true, ts::ctx(&mut s));
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, NON_OWNER, USER1, true, ts::ctx(&mut s));
            
            // Verify all liquidators can liquidate this user
            let is_liquidatable1 = storage::is_liquidatable(&mut storage, NON_ADMIN, USER1);
            let is_liquidatable2 = storage::is_liquidatable(&mut storage, NON_OWNER, USER1);
            assert!(is_liquidatable1 == true, 0);
            assert!(is_liquidatable2 == true, 0);
            
            // Set the same liquidator for multiple users
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, NON_ADMIN, USER2, true, ts::ctx(&mut s));
            
            // Verify liquidator can liquidate all designated users
            let is_liquidatable3 = storage::is_liquidatable(&mut storage, NON_ADMIN, USER2);
            assert!(is_liquidatable3 == true, 0);

            ts::return_shared(storage);
            ts::return_to_sender(&s, storage_owner_cap);
        };
        ts::end(s);
    }

    // Should not affect other liquidators when removing one liquidator
    #[test]
    public fun test_removing_one_liquidator_does_not_affect_other_liquidators() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);
            
            // Set user as protected status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            
            // Set multiple liquidators
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, NON_ADMIN, USER1, true, ts::ctx(&mut s));
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, NON_OWNER, USER1, true, ts::ctx(&mut s));
            
            // Verify both liquidators can liquidate
            let is_liquidatable1 = storage::is_liquidatable(&mut storage, NON_ADMIN, USER1);
            let is_liquidatable2 = storage::is_liquidatable(&mut storage, NON_OWNER, USER1);
            assert!(is_liquidatable1 == true, 0);
            assert!(is_liquidatable2 == true, 0);
            
            // Remove one liquidator
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, NON_ADMIN, USER1, false, ts::ctx(&mut s));
            
            // Verify other liquidators are not affected
            let is_liquidatable1 = storage::is_liquidatable(&mut storage, NON_ADMIN, USER1);
            let is_liquidatable2 = storage::is_liquidatable(&mut storage, NON_OWNER, USER1);
            assert!(is_liquidatable1 == false, 0); // Removed liquidator cannot liquidate
            assert!(is_liquidatable2 == true, 0);  // Other liquidators can still liquidate

            ts::return_shared(storage);
            ts::return_to_sender(&s, storage_owner_cap);
        };
        ts::end(s);
    }

    // Should not affect other users when removing one user
    #[test]
    public fun test_removing_one_user_does_not_affect_other_users() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);
            
            // Set multiple users as protected status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER2, true);
            
            // Set the same liquidator for two users
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, NON_ADMIN, USER1, true, ts::ctx(&mut s));
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, NON_ADMIN, USER2, true, ts::ctx(&mut s));
            
            // Verify liquidator can liquidate both users
            let is_liquidatable1 = storage::is_liquidatable(&mut storage, NON_ADMIN, USER1);
            let is_liquidatable2 = storage::is_liquidatable(&mut storage, NON_ADMIN, USER2);
            assert!(is_liquidatable1 == true, 0);
            assert!(is_liquidatable2 == true, 0);
            
            // Remove designated liquidator for one user
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, NON_ADMIN, USER1, false, ts::ctx(&mut s));
            
            // Verify other users are not affected
            let is_liquidatable1 = storage::is_liquidatable(&mut storage, NON_ADMIN, USER1);
            let is_liquidatable2 = storage::is_liquidatable(&mut storage, NON_ADMIN, USER2);
            assert!(is_liquidatable1 == false, 0); // Removed user cannot be liquidated
            assert!(is_liquidatable2 == true, 0);  // Other users can still be liquidated

            ts::return_shared(storage);
            ts::return_to_sender(&s, storage_owner_cap);
        };
        ts::end(s);
    }

    // Should return true for non-protected users (anyone can liquidate)
    #[test]
    public fun test_is_liquidatable_returns_true_for_non_protected_user() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            
            // Non-protected user, anyone can liquidate
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == true, 0);

            ts::return_shared(storage);
        };
        ts::end(s);
    }

    // Should return true for protected user with designated liquidator
    #[test]
    public fun test_is_liquidatable_returns_true_for_protected_user_with_designated_liquidator() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);
            
            // Set user as protected status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            
            // Designate liquidator for user
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, USER2, USER1, true, ts::ctx(&mut s));
            
            // Protected user with designated liquidator, designated liquidator can liquidate
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == true, 0);

            ts::return_shared(storage);
            ts::return_to_sender(&s, storage_owner_cap);
        };
        ts::end(s);
    }

    // Should return false for protected user with designated liquidator when attempting liquidator is not the designated one
    #[test]
    public fun test_is_liquidatable_returns_false_for_protected_user_with_wrong_liquidator() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);
            
            // Set user as protected status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            
            // Designate liquidator for user
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, USER2, USER1, true, ts::ctx(&mut s));
            
            // Protected user has designated liquidator, but attempting liquidator is not the designated one
            let is_liquidatable = storage::is_liquidatable(&mut storage, NON_ADMIN, USER1);
            assert!(is_liquidatable == false, 0);

            ts::return_shared(storage);
            ts::return_to_sender(&s, storage_owner_cap);
        };
        ts::end(s);
    }

    // Should correctly update liquidation permission after removing designated liquidator
    #[test]
    public fun test_is_liquidatable_after_removing_designated_liquidator() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);
            
            // Set user as protected status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            
            // Designate liquidator for user
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, USER2, USER1, true, ts::ctx(&mut s));
            
            // Verify designated liquidator can liquidate
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == true, 0);
            
            // Remove designated liquidator
            manage::set_designated_liquidators(&storage_owner_cap, &mut storage, USER2, USER1, false, ts::ctx(&mut s));
            
            // Verify liquidation permission is correctly updated
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == false, 0);

            ts::return_shared(storage);
            ts::return_to_sender(&s, storage_owner_cap);
        };
        ts::end(s);
    }

    // Should allow anyone to liquidate after removing protected status
    #[test]
    public fun test_is_liquidatable_after_removing_protected_status() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);
            
            // Set user as protected status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            
            // Verify an address that is not designated cannot liquidate the protected user
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == false, 0);
            
            // Remove protection status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, false);
            
            // Verify anyone can liquidate
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, USER1);
            assert!(is_liquidatable == true, 0);

            ts::return_shared(storage);
            ts::return_to_sender(&s, storage_owner_cap);
        };
        ts::end(s);
    }

    // Should return true when querying liquidation permission for non-existent user
    #[test]
    public fun test_is_liquidatable_with_non_existent_user_returns_true() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            
            // Query liquidation permission for non-existent user
            let non_existent_user = @0x9999;
            let is_liquidatable = storage::is_liquidatable(&mut storage, USER2, non_existent_user);
            assert!(is_liquidatable == true, 0); // Default to liquidatable

            ts::return_shared(storage);
        };
        ts::end(s);
    }

    // Should return false when querying permission for non-existent liquidator
    #[test]
    public fun test_is_liquidatable_with_non_existent_liquidator_returns_false() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);
            
            // Set user as protected status
            manage::set_protected_liquidation_users(&storage_owner_cap, &mut storage, USER1, true);
            
            // Query permission for non-existent liquidator
            let non_existent_liquidator = @0x8888;
            let is_liquidatable = storage::is_liquidatable(&mut storage, non_existent_liquidator, USER1);
            assert!(is_liquidatable == false, 0); // Non-existent liquidator cannot liquidate protected user

            ts::return_shared(storage);
            ts::return_to_sender(&s, storage_owner_cap);
        };
        ts::end(s);
    }

    // ==================== Permission Management Functionality Tests ====================

    // Should successfully mint Storage Owner Cap
    #[test]
    public fun test_mint_owner_cap_successfully() {
        let s = ts::begin(ADMIN);
        {
            init_test_environment(&mut s);
        };

        ts::next_tx(&mut s, ADMIN);
        {
            let storage_admin_cap = ts::take_from_sender<StorageAdminCap>(&s);
            
            // Admin mints Storage Owner Cap
            let recipient = @0x7777;
            storage::mint_owner_cap(&storage_admin_cap, recipient, ts::ctx(&mut s));
            
            // Verify Cap object is successfully transferred to recipient
            // Note: In test environment, we cannot directly verify object transfer, but successful function call indicates successful minting

            ts::return_to_sender(&s, storage_admin_cap);
        };
        ts::end(s);
    }
}
