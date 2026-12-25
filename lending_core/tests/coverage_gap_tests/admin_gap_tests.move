#[test_only]
module lending_core::admin_gap_tests {
    use sui::test_scenario::{Self, Scenario};

    use lending_core::global;
    use lending_core::error;
    use lending_core::version;
    use lending_core::manage;
    use lending_core::flash_loan::{Self, Config as FlashLoanConfig};
    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::storage::{Self, Storage, StorageAdminCap, OwnerCap as StorageOwnerCap};
    use lending_core::incentive_v2::{Self, OwnerCap as IncentiveOwnerCap};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3, RewardFund};
    use lending_core::usdt_test::{USDT_TEST};

    const OWNER: address = @0xA;

    #[test_only]
    fun setup_with_incentive_v3(scenario: &mut Scenario) {
        global::init_protocol(scenario);

        test_scenario::next_tx(scenario, OWNER);
        {
            let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(scenario);
            incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, storage_owner_cap);
        };

        test_scenario::next_tx(scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(scenario);
            let storage = test_scenario::take_shared<Storage>(scenario);
            manage::create_incentive_v3_with_storage(&owner_cap, &storage, test_scenario::ctx(scenario));
            manage::create_incentive_v3_reward_fund_with_storage<USDT_TEST>(&owner_cap, &storage, test_scenario::ctx(scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(scenario, owner_cap);
        };
    }

    // ---------- version ----------

    #[test]
    public fun test_version_constants() {
        assert!(version::this_version() == 17, 0);
        assert!(version::next_version() == 18, 1);
        version::pre_check_version(17);
    }

    #[test]
    #[expected_failure(abort_code = 1400, location = lending_core::version)]
    public fun test_pre_check_version_rejects_old_version() {
        version::pre_check_version(16);
    }

    #[test]
    #[expected_failure(abort_code = 1401, location = lending_core::storage)]
    public fun test_storage_version_migrate_current_version_rejected() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            storage::version_migrate(&storage_admin_cap, &mut storage);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1400, location = lending_core::flash_loan)]
    public fun test_flash_loan_version_migrate_current_version_rejected() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_flash_loan_config_with_storage(&storage_admin_cap, &storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(storage);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            flash_loan::version_migrate(&storage_admin_cap, &mut config);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(config);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1400, location = lending_core::manage)]
    public fun test_incentive_v3_version_migrate_current_version_rejected() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v3(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            manage::incentive_v3_version_migrate(&storage_admin_cap, &mut incentive_v3);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(incentive_v3);
        };

        test_scenario::end(scenario);
    }

    // ---------- emode ----------

    #[test]
    public fun test_manage_create_emode_asset_and_pair() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            let usdt_asset = manage::create_emode_asset(
                &storage_admin_cap, 0, true, false,
                900000000000000000000000000,  // ltv 90%
                930000000000000000000000000,  // lt 93%
                10000000000000000000000000,   // liquidation bonus 1%
            );
            let eth_asset = manage::create_emode_asset(
                &storage_admin_cap, 1, false, true,
                800000000000000000000000000,  // ltv 80%
                850000000000000000000000000,  // lt 85%
                20000000000000000000000000,   // liquidation bonus 2%
            );
            manage::create_emode_pair(&storage_admin_cap, &mut storage, usdt_asset, eth_asset);

            // First pair is registered under emode id 0
            let (ltv, lt, bonus) = storage::get_emode_asset_info(&storage, 0, 0);
            assert!(ltv == 900000000000000000000000000, 0);
            assert!(lt == 930000000000000000000000000, 1);
            assert!(bonus == 10000000000000000000000000, 2);

            let (ltv, lt, bonus) = storage::get_emode_asset_info(&storage, 0, 1);
            assert!(ltv == 800000000000000000000000000, 3);
            assert!(lt == 850000000000000000000000000, 4);
            assert!(bonus == 20000000000000000000000000, 5);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // ---------- main-market re-initialization guards ----------

    // Freshly initialized storage already carries the market info
    #[test]
    #[expected_failure(abort_code = 1508, location = lending_core::storage)]
    public fun test_storage_init_for_main_market_rejected_when_initialized() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            storage::init_for_main_market(&storage_admin_cap, &mut storage);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // EFieldAlreadyExists (abort code 0 in sui::dynamic_field): the emode
    // fields already exist on freshly initialized storage
    #[test]
    #[expected_failure(abort_code = 0, location = sui::dynamic_field)]
    public fun test_storage_init_emode_for_main_market_rejected_when_initialized() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            storage::init_emode_for_main_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = sui::dynamic_field)]
    public fun test_storage_init_borrow_weight_for_main_market_rejected_when_initialized() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            storage::init_borrow_weight_for_main_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = sui::dynamic_field)]
    public fun test_flash_loan_init_config_for_main_market_rejected_when_initialized() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_flash_loan_config_with_storage(&storage_admin_cap, &storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(storage);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            flash_loan::init_config_for_main_market(&storage_admin_cap, &mut config);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(config);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = sui::dynamic_field)]
    public fun test_pool_init_for_main_market_rejected_when_initialized() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);

            pool::init_pool_for_main_market<USDT_TEST>(&pool_admin_cap, &mut pool);

            test_scenario::return_to_sender(&scenario, pool_admin_cap);
            test_scenario::return_shared(pool);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = sui::dynamic_field)]
    public fun test_incentive_v3_init_for_main_market_rejected_when_initialized() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v3(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            incentive_v3::init_for_main_market(&storage_admin_cap, &mut incentive_v3);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(incentive_v3);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = sui::dynamic_field)]
    public fun test_incentive_v3_init_fund_for_market_rejected_when_initialized() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v3(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let reward_fund = test_scenario::take_shared<RewardFund<USDT_TEST>>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            incentive_v3::init_fund_for_market<USDT_TEST>(&storage_admin_cap, &mut reward_fund);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(reward_fund);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = sui::dynamic_field)]
    public fun test_init_fields_batch_rejected_when_initialized() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v3(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(&scenario);

            manage::init_fields_batch(&storage_owner_cap, &mut storage, &mut incentive_v3, test_scenario::ctx(&mut scenario));

            test_scenario::return_to_sender(&scenario, storage_owner_cap);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // ---------- error constants ----------

    #[test]
    public fun test_error_constants() {
        assert!(error::incorrect_version() == 1400, 0);
        assert!(error::not_available_version() == 1401, 1);
        assert!(error::invalid_pool() == 1504, 2);
        assert!(error::user_have_no_collateral() == 1601, 3);
        assert!(error::no_more_reserves_allowed() == 1700, 4);
        assert!(error::non_single_value() == 1801, 5);
        assert!(error::required_parent_account_cap() == 1900, 6);
        assert!(error::invalid_user() == 2002, 7);
        assert!(error::price_feed_not_found() == 2101, 8);
        assert!(error::invalid_funds() == 2103, 9);
    }
}
