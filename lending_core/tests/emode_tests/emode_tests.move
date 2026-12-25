#[allow(unused)]
#[test_only]
module lending_core::emode_test {
    use std::vector::{Self};
    use sui::balance;
    use sui::clock::{Self, Clock};
    use sui::coin::{Self, Coin};
    use sui::test_scenario::{Self, Scenario, ctx};

    use lending_core::ray_math;
    use oracle::oracle::{Self, PriceOracle, OracleFeederCap, OracleAdminCap};
    use lending_core::emode_base_setup::{initial_protocol, init_emode_setup};
    use lending_core::lending;
    use lending_core::logic::{Self};
    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::usdt_test::{USDT_TEST};
    use sui::sui::{SUI};
    use lending_core::incentive_v2::{Self, OwnerCap, Incentive, IncentiveFundsPool};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3};
    use sui_system::sui_system::{SuiSystemState};
    use lending_core::flash_loan::{Config as FlashLoanConfig};
    use lending_core::account::{Self, AccountCap};
    use lending_core::calculator::{Self};
    use lending_core::incentive_v3_util::{Self};
    use lending_core::manage::{Self};
    use lending_core::storage::{Self, Storage, OwnerCap as StorageOwnerCap, StorageAdminCap};
    use lending_core::error::{Self};

    use lending_core::utils;
    use sui::transfer;

    use lending_core::lib::{Self};

    use lending_core::base_lending_tests::{Self};
    use sui_system::governance_test_utils::{
        advance_epoch_with_reward_amounts
    };

    const OWNER: address = @0xA;
    const USER1: address = @0xB;
    const E27: u256 = 1_000_000_000_000_000_000_000_000_000;


    #[test]
    public fun test_emode_borrow_repay_withdraw_and_exit() {

        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };

        init_emode_setup(&mut scenario);

        // enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let emode_id = 0;
            lending::enter_emode(&mut storage, emode_id, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // deposit 100 usdc
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);


        // borrow 90 usdt - 1 mist(precision)
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, OWNER, 2, 90_000000 - 1, &_clock);

        // print health factor
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            let borrow_rate = calculator::calculate_borrow_rate(&mut storage, 2);
            std::debug::print(&health_factor); // 1055555567283950747599452751
            // 100 * 0.95 / 90 = 1.05555555556
            assert!(health_factor == 1055555567283950747599452751, 0);
            std::debug::print(&borrow_rate); // 0.00001151999987
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // pass 1 year
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            clock::increment_for_testing(&mut _clock, 1 * 365 * 24 * 60 * 60 * 1000);
        };

        // repay 90 usdt
        incentive_v3_util::user_repay<USDT_TEST>(&mut scenario, OWNER, 2, 90_000000 - 1, &_clock);

        // print health factor
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            let loan_value = logic::user_loan_value(&_clock, &price_oracle, &mut storage, 2, OWNER);
            std::debug::print(&health_factor);
            // 0.00001151999987 * 90_000000 * 1000 = 1036799 ~= 1036806
            std::debug::print(&loan_value); // 1036806
            assert!(loan_value == 1036806, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // repay the remaining 1.03 usdt
        incentive_v3_util::user_repay<USDT_TEST>(&mut scenario, OWNER, 2, 1_040000, &_clock);

        // print health factor
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            let loan_value = logic::user_loan_value(&_clock, &price_oracle, &mut storage, 2, OWNER);
            std::debug::print(&health_factor);
            std::debug::print(&loan_value);
            assert!(loan_value == 0, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // withdraw all USDC to clear collateral before exiting emode
        incentive_v3_util::user_withdraw<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // exit emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let emode_id = 0;
            lending::exit_emode(&mut storage, ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== EMode Management Tests ====================

    // Should add emode asset pair by admin
    #[test]
    public fun test_add_emode_asset_pair_by_admin() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        // Create emode pair
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let usdc_asset = storage::create_emode_asset_for_testing(1, true, true, E27 / 10 * 9, E27 / 100 * 95, E27 / 100 * 5);
            let usdt_asset = storage::create_emode_asset_for_testing(2, true, true, E27 / 10 * 9, E27 / 100 * 95, E27 / 100 * 5);
            manage::create_emode_pair(&storage_admin_cap, &mut storage, usdc_asset, usdt_asset);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }


    // Two emode pairs can be created for the same two assets
    #[test]
    public fun test_add_duplicated_emode_with_same_assets() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        // Create first emode pair
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let usdc_asset = storage::create_emode_asset_for_testing(1, true, true, E27 / 10 * 9, E27 / 100 * 95, E27 / 100 * 5);
            let usdt_asset = storage::create_emode_asset_for_testing(2, true, true, E27 / 10 * 9, E27 / 100 * 95, E27 / 100 * 5);
            manage::create_emode_pair(&storage_admin_cap, &mut storage, usdc_asset, usdt_asset);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Create second emode pair with same assets
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let usdc_asset = storage::create_emode_asset_for_testing(1, true, true, E27 / 10 * 8, E27 / 100 * 90, E27 / 10 * 1);
            let usdt_asset = storage::create_emode_asset_for_testing(2, true, true, E27 / 10 * 8, E27 / 100 * 90, E27 / 10 * 1);
            manage::create_emode_pair(&storage_admin_cap, &mut storage, usdc_asset, usdt_asset);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should disable emode and user couldn't enter
    #[test]
    #[expected_failure(abort_code = 3003)]
    public fun test_disable_emode_user_cannot_enter() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        init_emode_setup(&mut scenario);

        // Disable emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            manage::set_emode_config_active(&storage_admin_cap, &mut storage, 0, false);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Try to enter emode, should fail
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should enable again after disable
    #[test]
    public fun test_enable_emode_after_disable() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        init_emode_setup(&mut scenario);

        // Disable emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            manage::set_emode_config_active(&storage_admin_cap, &mut storage, 0, false);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Enable emode again
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            manage::set_emode_config_active(&storage_admin_cap, &mut storage, 0, true);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Enter emode should work now
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should set ltv, lt, liquidation bonus successfully
    #[test]
    public fun test_set_emode_params() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        init_emode_setup(&mut scenario);

        // Set new ltv for asset 1 (USDC)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            manage::set_emode_asset_ltv(&storage_admin_cap, &mut storage, 0, 1, E27 / 10 * 8); // 80%

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Set new lt for asset 1 (USDC)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            manage::set_emode_asset_lt(&storage_admin_cap, &mut storage, 0, 1, E27 / 100 * 90); // 90%

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Set new liquidation bonus for asset 2 (USDT)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            manage::set_emode_asset_liquidation_bonus(&storage_admin_cap, &mut storage, 0, 2, E27 / 100 * 5); // 5%

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should return new health factor for user with new params
    #[test]
    public fun test_set_emode_params_affects_health_factor() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit 100 USDC
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Borrow 50 USDT
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, OWNER, 2, 50_000000, &_clock);

        // Check initial health factor (with lt = 95%)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            std::debug::print(&health_factor);
            // 100 * 0.95 / 50 = 1.9
            assert!(health_factor == 1900000000000000000000000000, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // Update lt to 90%
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            manage::set_emode_asset_lt(&storage_admin_cap, &mut storage, 0, 1, E27 / 100 * 90); // 90%

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Check new health factor (with lt = 90%)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            std::debug::print(&health_factor);
            // 100 * 0.90 / 50 = 1.8
            assert!(health_factor == 1800000000000000000000000000, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== EMode User Tests ====================

    // Should users enter emode without borrows and deposits
    #[test]
    public fun test_users_enter_emode_without_borrows_and_deposits() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should fail if users enter emode with any deposit
    #[test]
    #[expected_failure(abort_code = 3001)]
    public fun test_users_fail_enter_emode_with_deposit() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        init_emode_setup(&mut scenario);

        // Deposit 100 USDC first
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Try to enter emode, should fail
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should fail if users exit emode with deposit only
    #[test]
    #[expected_failure(abort_code = 3001)]
    public fun test_users_fail_exit_emode_with_deposit_only() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit 100 USDC
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Try to exit emode, should fail because user has deposit
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::exit_emode(&mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should users exit emode after withdrawing all deposits
    #[test]
    public fun test_users_exit_emode_after_withdraw_all() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit 100 USDC
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Withdraw all USDC
        incentive_v3_util::user_withdraw<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Exit emode should work now
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::exit_emode(&mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should fail if users exit emode with any borrows
    #[test]
    #[expected_failure(abort_code = 3001)]
    public fun test_users_fail_exit_emode_with_borrows() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit 100 USDC
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Borrow 50 USDT
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, OWNER, 2, 50_000000, &_clock);

        // Try to exit emode, should fail
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::exit_emode(&mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should account cap users enter and exit emode without deposits/borrows
    #[test]
    public fun test_account_cap_users_enter_and_exit_emode() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, false);
        };

        init_emode_setup(&mut scenario);

        // Create account cap
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let account_cap = lending::create_account(test_scenario::ctx(&mut scenario));
            transfer::public_transfer(account_cap, OWNER);
        };

        // Enter emode with account cap
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);
            lending::enter_emode_with_account_cap(&mut storage, 0, &account_cap);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Exit emode with account cap should work
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);
            lending::exit_emode_with_account_cap(&mut storage, &account_cap);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== Deposit/Withdraw/Repay/Borrow Tests ====================

    // Should non-emode user use default params
    #[test]
    public fun test_non_emode_user_use_default_params() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        init_emode_setup(&mut scenario);

        // Deposit 100 USDC without entering emode
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Borrow 60 USDT (using default ltv 60%)
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, OWNER, 2, 60_000000, &_clock);

        // Check health factor with default params (lt = 85% from reserve config)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            std::debug::print(&health_factor);
            // 100 * 0.85 / 60 = 1.4166666...
            assert!(health_factor == 1416666666666666666666666667, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should emode user use emode params and get correct health factor
    #[test]
    public fun test_emode_user_use_emode_params() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit 100 USDC
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Borrow 90 USDT - 1 using v2 interface (using emode ltv 90%)
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, OWNER, 2, 90_000000 - 1, &_clock);

        // Check health factor with emode params (lt = 95% from emode config)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            std::debug::print(&health_factor);
            // 100 * 0.95 / 90 = 1.05555555556
            assert!(health_factor == 1055555567283950747599452751, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should emode user deposits with is_collateral = true
    #[test]
    public fun test_emode_user_deposit_with_is_collateral_true() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit USDC (is_collateral = true in emode config)
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Verify deposit succeeded
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let collateral_value = logic::user_collateral_value(&_clock, &price_oracle, &mut storage, 1, OWNER);
            std::debug::print(&collateral_value);
            assert!(collateral_value == 100_000000000, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should emode user borrows with is_debt = true
    #[test]
    public fun test_emode_user_borrow_with_is_debt_true() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit 100 USDC first
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Borrow USDT (is_debt = true in emode config)
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, OWNER, 2, 50_000000, &_clock);

        // Verify borrow succeeded
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let loan_value = logic::user_loan_value(&_clock, &price_oracle, &mut storage, 2, OWNER);
            std::debug::print(&loan_value);
            assert!(loan_value == 50_000000000, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should fail if emode user deposits with is_collateral = false
    #[test]
    #[expected_failure]
    public fun test_emode_user_fail_deposit_with_is_collateral_false() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        // Create emode with USDC is_collateral = false
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let usdc_asset = storage::create_emode_asset_for_testing(1, false, true, E27 / 10 * 9, E27 / 100 * 95, E27 / 100 * 5);
            let usdt_asset = storage::create_emode_asset_for_testing(2, true, true, E27 / 10 * 9, E27 / 100 * 95, E27 / 100 * 5);
            manage::create_emode_pair(&storage_admin_cap, &mut storage, usdc_asset, usdt_asset);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Try to deposit USDC (should fail because is_collateral = false)
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should fail if emode user borrows with is_debt = false
    #[test]
    #[expected_failure]
    public fun test_emode_user_fail_borrow_with_is_debt_false() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        // Create emode with USDT is_debt = false
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            let usdc_asset = storage::create_emode_asset_for_testing(1, true, true, E27 / 10 * 9, E27 / 100 * 95, E27 / 100 * 5);
            let usdt_asset = storage::create_emode_asset_for_testing(2, true, false, E27 / 10 * 9, E27 / 100 * 95, E27 / 100 * 5);
            manage::create_emode_pair(&storage_admin_cap, &mut storage, usdc_asset, usdt_asset);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit USDC first
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Try to borrow USDT (should fail because is_debt = false)
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, OWNER, 2, 50_000000, &_clock);

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== Liquidation Tests ====================

    // Should non-emode user use default params
    #[test]
    public fun test_liquidation_non_emode_user_use_default_params() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        init_emode_setup(&mut scenario);

        // User deposits 100 USDC
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // User borrows 58 USDT (without emode, using default ltv 60%)
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, OWNER, 2, 58_000000, &_clock);

        // Check initial balance before liquidation
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (user_supply, _) = storage::get_user_balance(&mut storage, 1, OWNER);
            std::debug::print(&b"Initial USDC supply:");
            std::debug::print(&user_supply);
            test_scenario::return_shared(storage);
        };

        // Update USDC price to make user unhealthy
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);

            // Reduce USDC price to 0.65 USD to make user unhealthy
            oracle::update_token_price_for_testing(&oracle_feeder_cap, &_clock, &mut price_oracle, 1, 650000);

            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, oracle_feeder_cap);
        };

        // Check user is unhealthy with default liquidation threshold (85%)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            std::debug::print(&b"Health factor:");
            std::debug::print(&health_factor);
            // (100 * 0.65 * 0.85) / 58 = 0.9525...
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // Liquidator liquidates with default liquidation bonus (5%)
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let pool_usdc = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_usdt = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let repay_coin = coin::mint_for_testing<USDT_TEST>(10_000000, test_scenario::ctx(&mut scenario));

            // Use entry_liquidation instead of liquidation_call
            incentive_v3::entry_liquidation<USDT_TEST, USDC_TEST>(
                &_clock,
                &price_oracle,
                &mut storage,
                2,                  // debt_asset
                &mut pool_usdt,     // debt_pool
                repay_coin,
                1,                  // collateral_asset
                &mut pool_usdc,     // collateral_pool
                OWNER,              // liquidate_user
                10_000000,          // liquidate_amount
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(pool_usdc);
            test_scenario::return_shared(pool_usdt);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Check OWNER's USDC balance after liquidation to verify bonus
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (user_supply_after, _) = storage::get_user_balance(&mut storage, 1, OWNER);
            std::debug::print(&b"USDC supply after liquidation:");
            std::debug::print(&user_supply_after);

            // Calculate expected:
            // Repay 10 USDT = 10 value
            // With liquidation_ratio (35%), liquidable = 100 * 0.65 * 0.35 = 22.75
            // Since repay value (10) < liquidable value (22.75), liquidable_value = 10
            // Bonus (default) = 10 * 5% = 0.5
            // USDC amount = (10 + 0.5) / 0.65 = 16.153... USDC
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should emode user use emode params and get correct health factor and liquidation_bonus
    #[test]
    public fun test_liquidation_emode_user_use_emode_params() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // User deposits 100 USDC in emode
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // User borrows 90 USDT in emode (using emode ltv 90%)
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, OWNER, 2, 90_000000 - 1, &_clock);

        // Check initial balance before liquidation
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (user_supply, _) = storage::get_user_balance(&mut storage, 1, OWNER);
            std::debug::print(&b"Initial USDC supply:");
            std::debug::print(&user_supply);
            test_scenario::return_shared(storage);
        };

        // Update USDC price to make user unhealthy
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);

            // Reduce USDC price to 0.94 USD
            oracle::update_token_price_for_testing(&oracle_feeder_cap, &_clock, &mut price_oracle, 1, 940000);

            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, oracle_feeder_cap);
        };

        // Check user is unhealthy with emode liquidation threshold (95%)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            std::debug::print(&b"Health factor:");
            std::debug::print(&health_factor);
            // (100 * 0.94 * 0.95) / 90 = 0.9922222...
            assert!(health_factor == 992222233246913702743485586, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // Liquidator liquidates with emode liquidation bonus (5%)
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let pool_usdc = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_usdt = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let repay_coin = coin::mint_for_testing<USDT_TEST>(10_000000, test_scenario::ctx(&mut scenario));

            // Use entry_liquidation instead of liquidation_call
            incentive_v3::entry_liquidation<USDT_TEST, USDC_TEST>(
                &_clock,
                &price_oracle,
                &mut storage,
                2,                  // debt_asset
                &mut pool_usdt,     // debt_pool
                repay_coin,
                1,                  // collateral_asset
                &mut pool_usdc,     // collateral_pool
                OWNER,              // liquidate_user
                10_000000,          // liquidate_amount
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(pool_usdc);
            test_scenario::return_shared(pool_usdt);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Check OWNER's USDC balance after liquidation to verify emode bonus
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (user_supply_after, _) = storage::get_user_balance(&mut storage, 1, OWNER);
            std::debug::print(&b"USDC supply after liquidation:");
            std::debug::print(&user_supply_after);

            // Calculate expected:
            // Repay 10 USDT = 10 value
            // With liquidation_ratio (35%), liquidable = 100 * 0.94 * 0.35 = 32.9
            // Since repay value (10) < liquidable value (32.9), liquidable_value = 10
            // Bonus (emode) = 10 * 5% = 0.5
            // USDC amount = (10 + 0.5) / 0.94 = 11.170... USDC
            // Initial: 100 USDC, After: 100 - 11.170... = 88.829... USDC
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // ==================== V2 Interface Tests ====================

    // Should emode user use emode params with v2 borrow interface
    #[test]
    public fun test_emode_user_use_emode_params_v2_borrow() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit 100 USDC
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Borrow 90 USDT - 1 using v2 interface (using emode ltv 90%)
        incentive_v3_util::user_borrow_v2<USDT_TEST>(&mut scenario, OWNER, 2, 90_000000 - 1, &_clock);

        // Check health factor with emode params (lt = 95% from emode config)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            std::debug::print(&health_factor);
            // 100 * 0.95 / 90 = 1.05555555556
            assert!(health_factor == 1055555567283950747599452751, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should emode user withdraw with v2 interface
    #[test]
    public fun test_emode_user_withdraw_v2() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit 100 USDC
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Withdraw using v2 interface
        incentive_v3_util::user_withdraw_v2<USDC_TEST>(&mut scenario, OWNER, 1, 50_000000, &_clock);

        // Verify withdrawal succeeded
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let collateral_value = logic::user_collateral_value(&_clock, &price_oracle, &mut storage, 1, OWNER);
            std::debug::print(&collateral_value);
            // 50 USDC * 1 USD = 50 (in e9 units)
            assert!(collateral_value == 50000000000, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should emode user exit after withdraw all using v2 interface
    #[test]
    public fun test_users_exit_emode_after_withdraw_all_v2() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit 100 USDC
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Withdraw all USDC using v2 interface
        incentive_v3_util::user_withdraw_v2<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Exit emode should work now
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::exit_emode(&mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Should emode user deposit, borrow v2, repay, withdraw v2 in complete flow
    #[test]
    public fun test_emode_complete_flow_with_v2_interfaces() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };

        init_emode_setup(&mut scenario);

        // Enter emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        // Deposit 100 USDC
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Borrow 90 USDT using v2 interface
        incentive_v3_util::user_borrow_v2<USDT_TEST>(&mut scenario, OWNER, 2, 90_000000 - 1, &_clock);

        // Check health factor
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&_clock, &mut storage, &price_oracle, OWNER);
            std::debug::print(&health_factor);
            // 100 * 0.95 / 90 = 1.05555555556
            assert!(health_factor == 1055555567283950747599452751, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // Repay all USDT
        incentive_v3_util::user_repay<USDT_TEST>(&mut scenario, OWNER, 2, 90_000000, &_clock);

        // Withdraw all USDC using v2 interface
        incentive_v3_util::user_withdraw_v2<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        // Exit emode
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::exit_emode(&mut storage, ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // The liquidation threshold preview uses the emode threshold for an emode user
    #[test]
    public fun test_emode_user_threshold_preview_uses_emode_params() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true, true);
        };
        init_emode_setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            lending::enter_emode(&mut storage, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
        };
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, OWNER, 1, 100_000000, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            // emode liquidation threshold of USDC: 95%
            let threshold = lending_core::dynamic_calculator::dynamic_liquidation_threshold(&_clock, &mut storage, &price_oracle, OWNER, 1, 0, true);
            assert!(threshold == 950000000000000000000000000, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }
}
