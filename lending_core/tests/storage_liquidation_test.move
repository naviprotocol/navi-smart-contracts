#[test_only]
module lending_core::storage_liquidation_test {
    use sui::test_scenario::{Self as ts, Scenario};
    use sui::clock;
    use sui::coin::{Self, Coin};
    use lending_core::storage::{Self, Storage, OwnerCap as StorageOwnerCap};
    use lending_core::manage::{Self};
    use lending_core::base;
    use lending_core::pool::{Pool};
    use lending_core::sui_test::{SUI_TEST};
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::incentive_v2::{Self, OwnerCap as IncentiveOwnerCap, Incentive, IncentiveFundsPool};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3};
    use lending_core::base_lending_tests::{Self};
    use oracle::oracle::{Self, PriceOracle, OracleFeederCap};
    use sui_system::sui_system::{SuiSystemState};
    use sui_system::governance_test_utils::{
        create_validator_for_testing,
        create_sui_system_state_for_testing,
        advance_epoch
    };

    const ADMIN: address = @0xAD;
    const LIQUIDATOR_1: address = @0x111;
    const LIQUIDATOR_2: address = @0x222;
    const USER_1: address = @0x001;
    const USER_2: address = @0x002;
    const USER_3: address = @0x003;

    #[test_only]
    public fun initial_incentive_v2_v3(scenario: &mut Scenario) {
        ts::next_tx(scenario, ADMIN);
        {
            incentive_v3::init_for_testing(ts::ctx(scenario));
        };

        ts::next_tx(scenario, ADMIN);
        {
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(scenario);
            incentive_v2::create_and_transfer_owner(&storage_owner_cap, ts::ctx(scenario));
            ts::return_to_sender(scenario, storage_owner_cap);
        };

        ts::next_tx(scenario, ADMIN);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(scenario);
            incentive_v2::create_incentive(&owner_cap, ts::ctx(scenario));
            ts::return_to_sender(scenario, owner_cap);
        };

        ts::next_tx(scenario, ADMIN);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(scenario);
            let incentive = ts::take_shared<Incentive>(scenario);
            incentive_v2::create_funds_pool<USDT_TEST>(&owner_cap, &mut incentive, 2, false, ts::ctx(scenario));

            ts::return_shared(incentive);
            ts::return_to_sender(scenario, owner_cap);
        };

        ts::next_tx(scenario, ADMIN);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(scenario);
            let usdt_funds = ts::take_shared<IncentiveFundsPool<USDT_TEST>>(scenario);
            let coin = coin::mint_for_testing<USDT_TEST>(100000_000000, ts::ctx(scenario));
            incentive_v2::add_funds(&owner_cap, &mut usdt_funds, coin, 100000_000000, ts::ctx(scenario));

            ts::return_shared(usdt_funds);
            ts::return_to_sender(scenario, owner_cap);
        };
    }

    // Should allow unprotected users to be liquidatable by anyone
    #[test]
    public fun test_unprotected_user_liquidatable_by_anyone() {
        let s = ts::begin(ADMIN);

        // Init storage
        ts::next_tx(&mut s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(&mut s));
        };

        // Test: Unprotected user should be liquidatable by anyone
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);

            // USER_1 is not protected, so any liquidator should be able to liquidate
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, @0xABC, USER_1) == true, 0);

            ts::return_shared(storage);
        };

        ts::end(s);
    }

    // Should allow protected users to be liquidatable by their designated liquidator only
    #[test]
    public fun test_protected_user_liquidatable_by_designated() {
        let s = ts::begin(ADMIN);

        // Init storage
        ts::next_tx(&mut s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(&mut s));
        };

        // Set USER_1 as protected and LIQUIDATOR_1 as designated
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, true, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Test: Protected user should be liquidatable by designated liquidator
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);

            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            // But not by others
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_1) == false, 0);

            ts::return_shared(storage);
        };

        ts::end(s);
    }

    // Should disable designated liquidator when permission is revoked
    #[test]
    public fun test_designated_liquidator_can_be_disabled() {
        let s = ts::begin(ADMIN);

        // Init storage
        ts::next_tx(&mut s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(&mut s));
        };

        // Set USER_1 as protected and LIQUIDATOR_1 as designated (enabled)
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, true, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify LIQUIDATOR_1 can liquidate
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            ts::return_shared(storage);
        };

        // Disable LIQUIDATOR_1
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, false, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify LIQUIDATOR_1 can no longer liquidate
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == false, 0);
            ts::return_shared(storage);
        };

        ts::end(s);
    }

    // Should allow user to become publicly liquidatable when protection is removed
    #[test]
    public fun test_user_can_be_unprotected() {
        let s = ts::begin(ADMIN);

        // Init storage
        ts::next_tx(&mut s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(&mut s));
        };

        // Set USER_1 as protected
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, true);

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify USER_1 is protected (not liquidatable by random liquidator)
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == false, 0);
            ts::return_shared(storage);
        };

        // Unprotect USER_1
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, false);

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify USER_1 is now liquidatable by anyone
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_1) == true, 0);
            ts::return_shared(storage);
        };

        ts::end(s);
    }

    // Should handle multiple users with different protection status independently
    #[test]
    public fun test_multiple_users_with_different_protection_status() {
        let s = ts::begin(ADMIN);

        // Init storage
        ts::next_tx(&mut s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(&mut s));
        };

        // Set USER_1 as protected with LIQUIDATOR_1 designated
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, true, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Set USER_2 as protected with LIQUIDATOR_2 designated (separate transaction)
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_2, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_2, USER_2, true, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Test various liquidation scenarios
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);

            // USER_1 can only be liquidated by LIQUIDATOR_1
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_1) == false, 0);

            // USER_2 can only be liquidated by LIQUIDATOR_2
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_2) == false, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_2) == true, 0);

            // USER_3 can be liquidated by anyone (not protected)
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_3) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_3) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, @0xABC, USER_3) == true, 0);

            ts::return_shared(storage);
        };

        ts::end(s);
    }

    // Should allow one liquidator to be designated for multiple protected users
    #[test]
    public fun test_one_liquidator_can_be_designated_for_multiple_users() {
        let s = ts::begin(ADMIN);

        // Init storage
        ts::next_tx(&mut s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(&mut s));
        };

        // Set multiple users as protected with same liquidator
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, true, ts::ctx(&mut s));

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_2, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_2, true, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Test: LIQUIDATOR_1 should be able to liquidate both users
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);

            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_2) == true, 0);
            // But not by others
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_1) == false, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_2) == false, 0);

            ts::return_shared(storage);
        };

        ts::end(s);
    }

    // Should correctly fall back to public liquidation for unprotected users
    #[test]
    public fun test_fallback_to_public_liquidation_for_unprotected() {
        let s = ts::begin(ADMIN);

        // Init storage
        ts::next_tx(&mut s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(&mut s));
        };

        // Set USER_1 as protected with LIQUIDATOR_1 designated
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, true, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify USER_1 is protected
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_1) == false, 0);
            ts::return_shared(storage);
        };

        // Remove protection from USER_1
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, false);

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify USER_1 falls back to public liquidation (anyone can liquidate)
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);

            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, @0xABC, USER_1) == true, 0);

            ts::return_shared(storage);
        };

        ts::end(s);
    }

    // Should restore designated liquidator permission when re-enabled
    #[test]
    public fun test_restore_designated_liquidator_when_reenabled() {
        let s = ts::begin(ADMIN);

        // Init storage
        ts::next_tx(&mut s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(&mut s));
        };

        // Set USER_1 as protected and LIQUIDATOR_1 as designated
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, true, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify LIQUIDATOR_1 can liquidate
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_1) == false, 0);
            ts::return_shared(storage);
        };

        // Disable LIQUIDATOR_1
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, false, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify LIQUIDATOR_1 cannot liquidate after disable
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == false, 0);
            ts::return_shared(storage);
        };

        // Re-enable LIQUIDATOR_1
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, true, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify LIQUIDATOR_1 can liquidate again after re-enable
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_1) == false, 0);
            ts::return_shared(storage);
        };

        ts::end(s);
    }

    // Should prevent cross-liquidation between different user-liquidator pairs
    #[test]
    public fun test_prevent_cross_liquidation() {
        let s = ts::begin(ADMIN);

        // Init storage
        ts::next_tx(&mut s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(&mut s));
        };

        // Set USER_1 protected with LIQUIDATOR_1, and USER_2 protected with LIQUIDATOR_2
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, true, ts::ctx(&mut s));

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_2, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_2, USER_2, true, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Test: Each liquidator can only liquidate their designated user
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);

            // LIQUIDATOR_1 can liquidate USER_1 but not USER_2
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_2) == false, 0);

            // LIQUIDATOR_2 can liquidate USER_2 but not USER_1
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_2) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_1) == false, 0);

            ts::return_shared(storage);
        };

        ts::end(s);
    }

    // Should handle liquidator designation changes without affecting other users
    #[test]
    public fun test_liquidator_designation_changes_independent() {
        let s = ts::begin(ADMIN);

        // Init storage
        ts::next_tx(&mut s, ADMIN);
        {
            storage::init_for_testing(ts::ctx(&mut s));
        };

        // Set USER_1 and USER_2 as protected with their designated liquidators
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_1, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, true, ts::ctx(&mut s));

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, USER_2, true);
            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_2, USER_2, true, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify initial state
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_2) == true, 0);
            ts::return_shared(storage);
        };

        // Change LIQUIDATOR_1's designation (disable it for USER_1)
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&s);

            manage::set_designated_liquidators(&owner_cap, &mut storage, LIQUIDATOR_1, USER_1, false, ts::ctx(&mut s));

            ts::return_shared(storage);
            ts::return_to_sender(&s, owner_cap);
        };

        // Verify USER_2's liquidator is not affected by USER_1's change
        ts::next_tx(&mut s, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&s);

            // LIQUIDATOR_1 can no longer liquidate USER_1
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_1) == false, 0);

            // But LIQUIDATOR_2 can still liquidate USER_2 (unchanged)
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_2, USER_2) == true, 0);
            assert!(storage::is_liquidatable(&mut storage, LIQUIDATOR_1, USER_2) == false, 0);

            ts::return_shared(storage);
        };

        ts::end(s);
    }

    // Should entry_liquidation failed when try to liquidated protected user from lending module
    #[test]
    #[expected_failure(abort_code = 1607, location = lending_core::storage)]
    public fun test_entry_liquidation_protected_user_should_fail() {
        let userA = USER_1;
        let userB = USER_2;
        let liquidator = LIQUIDATOR_1;
        let scenarioA = ts::begin(userA);
        let scenarioB = ts::begin(userB);
        let scenario_liquidator = ts::begin(liquidator);

        let scenario = ts::begin(ADMIN);
        let _clock = clock::create_for_testing(ts::ctx(&mut scenario));
        {
            base::initial_protocol(&mut scenario, &_clock);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Set userB as protected user
        ts::next_tx(&mut scenario, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&scenario);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&scenario);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, userB, true);

            ts::return_shared(storage);
            ts::return_to_sender(&scenario, owner_cap);
        };

        // lending: userA deposit USDT 1000000
        ts::next_tx(&mut scenarioA, userA);
        {
            let pool = ts::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(ts::ctx(&mut scenario));
            let coin = coin::mint_for_testing<USDT_TEST>(1000000_000000, ts::ctx(&mut scenarioA));

            base_lending_tests::base_deposit_for_testing(&mut scenarioA, &clock, &mut pool, coin, 2, 1000000_000000);

            clock::destroy_for_testing(clock);
            ts::return_shared(pool);
        };

        // lending: userB deposit SUI 1000
        ts::next_tx(&mut scenarioB, userB);
        {
            let pool = ts::take_shared<Pool<SUI_TEST>>(&scenario);
            let clock = clock::create_for_testing(ts::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI_TEST>(1000_000000000, ts::ctx(&mut scenarioB));

            base_lending_tests::base_deposit_for_testing(&mut scenarioB, &clock, &mut pool, coin, 0, 1000_000000000);

            clock::destroy_for_testing(clock);
            ts::return_shared(pool);
        };

        // lending: userB borrow USDT
        ts::next_tx(&mut scenarioB, userB);
        {
            let pool = ts::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(ts::ctx(&mut scenario));
            base_lending_tests::base_borrow_for_testing(&mut scenarioB, &clock, &mut pool, 2, 250_000000);

            clock::destroy_for_testing(clock);
            ts::return_shared(pool);
        };

        // oracle: update SUI price to 0.3
        ts::next_tx(&mut scenario, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&scenario);
            let oracle_feeder_cap = ts::take_from_sender<OracleFeederCap>(&scenario);
            let price_oracle = ts::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(ts::ctx(&mut scenarioB));

            oracle::update_token_price_for_testing(&oracle_feeder_cap, &clock, &mut price_oracle, 0, 300000000);

            clock::destroy_for_testing(clock);
            ts::return_shared(price_oracle);
            ts::return_to_sender(&scenario, oracle_feeder_cap);
            ts::return_shared(storage);
        };

        // liquidation call - should fail because userB is protected
        ts::next_tx(&mut scenario, liquidator);
        {
            let clock = clock::create_for_testing(ts::ctx(&mut scenario));
            let storage = ts::take_shared<Storage>(&scenario);
            let price_oracle = ts::take_shared<PriceOracle>(&scenario);
            let incentive = ts::take_shared<Incentive>(&scenario);
            let incentive_v3 = ts::take_shared<IncentiveV3>(&scenario);
            let usdt_pool = ts::take_shared<Pool<USDT_TEST>>(&scenario);
            let sui_pool = ts::take_shared<Pool<SUI_TEST>>(&scenario);
            let usdt_coin = coin::mint_for_testing<USDT_TEST>(10_000000, ts::ctx(&mut scenario_liquidator));

            // This should abort with error code 1607 (not_liquidatable)
            incentive_v3::entry_liquidation(
                &clock,
                &price_oracle,
                &mut storage,
                2,
                &mut usdt_pool,
                usdt_coin,
                0,
                &mut sui_pool,
                userB,
                10_000000,
                &mut incentive,
                &mut incentive_v3,
                ts::ctx(&mut scenario));

            clock::destroy_for_testing(clock);
            ts::return_shared(storage);
            ts::return_shared(price_oracle);
            ts::return_shared(sui_pool);
            ts::return_shared(incentive);
            ts::return_shared(incentive_v3);
            ts::return_shared(usdt_pool);
        };

        ts::end(scenario);
        ts::end(scenarioA);
        ts::end(scenarioB);
        clock::destroy_for_testing(_clock);
        ts::end(scenario_liquidator);
    }

    // Should entry_liquidation_v2 failed when try to liquidated protected user from lending module
    #[test]
    #[expected_failure(abort_code = 1607, location = lending_core::storage)]
    public fun test_entry_liquidation_v2_protected_user_should_fail() {
        let userA = USER_1;
        let userB = USER_2;
        let liquidator = LIQUIDATOR_1;
        let scenarioA = ts::begin(userA);
        let scenarioB = ts::begin(userB);
        let scenario_liquidator = ts::begin(liquidator);

        let scenario = ts::begin(@0x0);

        // Create SuiSystemState for v2
        ts::next_tx(&mut scenario, @0x0);
        {
            let ctx = ts::ctx(&mut scenario);
            let validators = vector[
                create_validator_for_testing(@0x1, 100, ctx),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(&mut scenario);

        ts::next_tx(&mut scenario, ADMIN);

        let _clock = clock::create_for_testing(ts::ctx(&mut scenario));
        {
            base::initial_protocol(&mut scenario, &_clock);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Set userB as protected user
        ts::next_tx(&mut scenario, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&scenario);
            let owner_cap = ts::take_from_sender<StorageOwnerCap>(&scenario);

            manage::set_protected_liquidation_users(&owner_cap, &mut storage, userB, true);

            ts::return_shared(storage);
            ts::return_to_sender(&scenario, owner_cap);
        };

        // lending: userA deposit USDT 1000000
        ts::next_tx(&mut scenarioA, userA);
        {
            let pool = ts::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(ts::ctx(&mut scenario));
            let coin = coin::mint_for_testing<USDT_TEST>(1000000_000000, ts::ctx(&mut scenarioA));

            base_lending_tests::base_deposit_for_testing(&mut scenarioA, &clock, &mut pool, coin, 2, 1000000_000000);

            clock::destroy_for_testing(clock);
            ts::return_shared(pool);
        };

        // lending: userB deposit SUI 1000
        ts::next_tx(&mut scenarioB, userB);
        {
            let pool = ts::take_shared<Pool<SUI_TEST>>(&scenario);
            let clock = clock::create_for_testing(ts::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI_TEST>(1000_000000000, ts::ctx(&mut scenarioB));

            base_lending_tests::base_deposit_for_testing(&mut scenarioB, &clock, &mut pool, coin, 0, 1000_000000000);

            clock::destroy_for_testing(clock);
            ts::return_shared(pool);
        };

        // lending: userB borrow USDT
        ts::next_tx(&mut scenarioB, userB);
        {
            let pool = ts::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(ts::ctx(&mut scenario));
            base_lending_tests::base_borrow_for_testing(&mut scenarioB, &clock, &mut pool, 2, 250_000000);

            clock::destroy_for_testing(clock);
            ts::return_shared(pool);
        };

        // oracle: update SUI price to 0.3
        ts::next_tx(&mut scenario, ADMIN);
        {
            let storage = ts::take_shared<Storage>(&scenario);
            let oracle_feeder_cap = ts::take_from_sender<OracleFeederCap>(&scenario);
            let price_oracle = ts::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(ts::ctx(&mut scenarioB));

            oracle::update_token_price_for_testing(&oracle_feeder_cap, &clock, &mut price_oracle, 0, 300000000);

            clock::destroy_for_testing(clock);
            ts::return_shared(price_oracle);
            ts::return_to_sender(&scenario, oracle_feeder_cap);
            ts::return_shared(storage);
        };

        // liquidation call v2 - should fail because userB is protected
        ts::next_tx(&mut scenario, liquidator);
        {
            let clock = clock::create_for_testing(ts::ctx(&mut scenario));
            let storage = ts::take_shared<Storage>(&scenario);
            let price_oracle = ts::take_shared<PriceOracle>(&scenario);
            let incentive = ts::take_shared<Incentive>(&scenario);
            let incentive_v3 = ts::take_shared<IncentiveV3>(&scenario);
            let usdt_pool = ts::take_shared<Pool<USDT_TEST>>(&scenario);
            let sui_pool = ts::take_shared<Pool<SUI_TEST>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let usdt_coin = coin::mint_for_testing<USDT_TEST>(10_000000, ts::ctx(&mut scenario_liquidator));

            // This should abort with error code 1607 (not_liquidatable)
            incentive_v3::entry_liquidation_v2(
                &clock,
                &price_oracle,
                &mut storage,
                2,
                &mut usdt_pool,
                usdt_coin,
                0,
                &mut sui_pool,
                userB,
                10_000000,
                &mut incentive,
                &mut incentive_v3,
                &mut system_state,
                ts::ctx(&mut scenario));

            clock::destroy_for_testing(clock);
            ts::return_shared(storage);
            ts::return_shared(price_oracle);
            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
            ts::return_shared(incentive);
            ts::return_shared(incentive_v3);
            ts::return_shared(usdt_pool);
        };

        ts::end(scenario);
        ts::end(scenarioA);
        ts::end(scenarioB);
        clock::destroy_for_testing(_clock);
        ts::end(scenario_liquidator);
    }

}
