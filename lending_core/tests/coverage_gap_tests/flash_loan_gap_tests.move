#[test_only]
module lending_core::flash_loan_gap_tests {
    use sui::clock;
    use sui::object::{Self, ID};
    use sui::balance;
    use sui::coin;
    use sui::test_scenario::{Self, Scenario};
    use sui::sui::{SUI};
    use sui_system::sui_system::{SuiSystemState};

    use lending_core::constants;

    use lending_core::base;
    use lending_core::base_sui;
    use lending_core::base_lending_tests;
    use lending_core::lending;
    use lending_core::manage;
    use lending_core::flash_loan::{Self, Config as FlashLoanConfig};
    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::storage::{Self, Storage, StorageAdminCap};
    use lending_core::sui_test::{SUI_TEST};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::usdt_test::{USDT_TEST};

    const OWNER: address = @0xA;

    // base::initial_protocol registers reserves SUI_TEST(0), USDC_TEST(1), USDT_TEST(2), ETH_TEST(3)
    // and flash-loan assets for SUI_TEST (max 100k SUI, min 0) and USDC_TEST (max 100k USDC, min 0).
    const SUI_FLASH_MAX: u64 = 100000_000000000;
    const USDC_FLASH_MAX: u64 = 100000_000000;

    #[test_only]
    fun deposit_sui(scenario: &mut Scenario, amount: u64): ID {
        test_scenario::next_tx(scenario, OWNER);
        let sui_pool = test_scenario::take_shared<Pool<SUI_TEST>>(scenario);
        let pool_id = object::id(&sui_pool);
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));
        let sui_coin = coin::mint_for_testing<SUI_TEST>(amount, test_scenario::ctx(scenario));

        base_lending_tests::base_deposit_for_testing(scenario, &clock, &mut sui_pool, sui_coin, 0, amount);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(sui_pool);
        pool_id
    }

    #[test_only]
    fun create_second_pool<T>(scenario: &mut Scenario, decimal: u8) {
        test_scenario::next_tx(scenario, OWNER);
        let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(scenario);
        pool::create_pool_for_testing<T>(&pool_admin_cap, decimal, test_scenario::ctx(scenario));
        test_scenario::return_to_sender(scenario, pool_admin_cap);
    }

    // ---------- flash_loan::loan ----------

    // loan: coin type has a pool but no flash-loan asset config -> reserve_not_found
    #[test]
    #[expected_failure(abort_code = 2000, location = lending_core::flash_loan)]
    public fun test_loan_unregistered_coin_type_aborts_reserve_not_found() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let usdt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);

            let (loan_balance, receipt) = lending::flash_loan_with_ctx<USDT_TEST>(&flash_loan_config, &mut usdt_pool, 1, test_scenario::ctx(&mut scenario));

            let _excess = lending::flash_repay_with_ctx<USDT_TEST>(&_clock, &mut storage, &mut usdt_pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            balance::destroy_zero(_excess);
            test_scenario::return_shared(usdt_pool);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // loan: a second Pool<SUI_TEST> in the same market is not the pool recorded in the asset config -> invalid_pool
    #[test]
    #[expected_failure(abort_code = 1504, location = lending_core::flash_loan)]
    public fun test_loan_wrong_pool_aborts_invalid_pool() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);
        create_second_pool<SUI_TEST>(&mut scenario, 9);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            // most recent Pool<SUI_TEST> is the second pool
            let second_pool = test_scenario::take_shared<Pool<SUI_TEST>>(&scenario);

            let (loan_balance, receipt) = lending::flash_loan_with_ctx<SUI_TEST>(&flash_loan_config, &mut second_pool, 1, test_scenario::ctx(&mut scenario));

            let _excess = lending::flash_repay_with_ctx<SUI_TEST>(&_clock, &mut storage, &mut second_pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            balance::destroy_zero(_excess);
            test_scenario::return_shared(second_pool);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // ---------- flash_loan::repay ----------

    // repay: the receipt was issued for the first pool, repaying into a second pool -> invalid_pool
    #[test]
    #[expected_failure(abort_code = 1504, location = lending_core::flash_loan)]
    public fun test_repay_wrong_pool_aborts_invalid_pool() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);
        let first_pool_id = deposit_sui(&mut scenario, 1000_000000000);
        create_second_pool<SUI_TEST>(&mut scenario, 9);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let first_pool = test_scenario::take_shared_by_id<Pool<SUI_TEST>>(&scenario, first_pool_id);
            let second_pool = test_scenario::take_shared<Pool<SUI_TEST>>(&scenario);

            let loan_amount = 100_000000000;
            let (loan_balance, receipt) = lending::flash_loan_with_ctx<SUI_TEST>(&flash_loan_config, &mut first_pool, loan_amount, test_scenario::ctx(&mut scenario));
            let (_, _, amount, pool_address, fee_to_supplier, fee_to_treasury) = flash_loan::parsed_receipt<SUI_TEST>(&receipt);
            assert!(amount == loan_amount, 0);
            assert!(pool_address == object::id_to_address(&first_pool_id), 1);

            let fee = coin::mint_for_testing<SUI_TEST>(fee_to_supplier + fee_to_treasury, test_scenario::ctx(&mut scenario));
            balance::join(&mut loan_balance, coin::into_balance(fee));

            let _excess = lending::flash_repay_with_ctx<SUI_TEST>(&_clock, &mut storage, &mut second_pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));

            balance::destroy_zero(_excess);
            test_scenario::return_shared(first_pool);
            test_scenario::return_shared(second_pool);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // repay: a Storage of the same market that has no reserve for the coin type makes
    // get_storage_asset_id_from_coin_type run off the end of the reserve list -> reserve_not_found
    #[test]
    #[expected_failure(abort_code = 2000, location = lending_core::flash_loan)]
    public fun test_repay_storage_without_reserve_aborts_reserve_not_found() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);
        let _ = deposit_sui(&mut scenario, 1000_000000000);

        // a fresh main-market Storage with zero reserves
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            // most recent Storage is the empty one
            let empty_storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(storage::get_reserves_count(&empty_storage) == 0, 0);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let sui_pool = test_scenario::take_shared<Pool<SUI_TEST>>(&scenario);

            let loan_amount = 100_000000000;
            let (loan_balance, receipt) = lending::flash_loan_with_ctx<SUI_TEST>(&flash_loan_config, &mut sui_pool, loan_amount, test_scenario::ctx(&mut scenario));
            let (_, _, _, _, fee_to_supplier, fee_to_treasury) = flash_loan::parsed_receipt<SUI_TEST>(&receipt);
            let fee = coin::mint_for_testing<SUI_TEST>(fee_to_supplier + fee_to_treasury, test_scenario::ctx(&mut scenario));
            balance::join(&mut loan_balance, coin::into_balance(fee));

            let _excess = lending::flash_repay_with_ctx<SUI_TEST>(&_clock, &mut empty_storage, &mut sui_pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));

            balance::destroy_zero(_excess);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(empty_storage);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // ---------- flash_loan::get_asset ----------

    #[test]
    #[expected_failure(abort_code = 2000, location = lending_core::flash_loan)]
    public fun test_get_asset_unregistered_coin_type_aborts_reserve_not_found() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);

            let (_, _, _, _, _, _, _, _) = flash_loan::get_asset<USDT_TEST>(&flash_loan_config);

            test_scenario::return_shared(flash_loan_config);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // ---------- flash_loan::create_asset / manage::create_flash_loan_asset ----------

    // create_asset: SUI_TEST already has an asset config -> duplicate_config
    #[test]
    #[expected_failure(abort_code = 2001, location = lending_core::flash_loan)]
    public fun test_create_asset_duplicate_coin_type_aborts_duplicate_config() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let sui_pool = test_scenario::take_shared<Pool<SUI_TEST>>(&scenario);

            manage::create_flash_loan_asset<SUI_TEST>(
                &storage_admin_cap,
                &mut flash_loan_config,
                &storage,
                &sui_pool,
                0,
                16,
                4,
                SUI_FLASH_MAX,
                0,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // manage::create_flash_loan_asset: asset_id >= reserves_count -> reserve_not_found
    #[test]
    #[expected_failure(abort_code = 2000, location = lending_core::manage)]
    public fun test_create_flash_loan_asset_unknown_asset_id_aborts_reserve_not_found() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let usdt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            assert!(storage::get_reserves_count(&storage) == 4, 0);

            manage::create_flash_loan_asset<USDT_TEST>(
                &storage_admin_cap,
                &mut flash_loan_config,
                &storage,
                &usdt_pool,
                4,
                16,
                4,
                1000_000000,
                0,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(usdt_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // manage::create_flash_loan_asset: T (USDT_TEST) is not the coin type of asset 3 (ETH_TEST) -> invalid_coin_type
    #[test]
    #[expected_failure(abort_code = 1505, location = lending_core::manage)]
    public fun test_create_flash_loan_asset_coin_type_mismatch_aborts_invalid_coin_type() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let usdt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);

            manage::create_flash_loan_asset<USDT_TEST>(
                &storage_admin_cap,
                &mut flash_loan_config,
                &storage,
                &usdt_pool,
                3,
                16,
                4,
                1000_000000,
                0,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(usdt_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // ---------- flash_loan::loan_v2 ----------
    // base_sui::initial_protocol(with_manager = true) gives a SuiSystemState, a managed Pool<SUI> (asset 0)
    // and a Pool<USDC_TEST> (asset 1), both registered as flash-loan assets with min 0.

    #[test]
    #[expected_failure(abort_code = 2000, location = lending_core::flash_loan)]
    public fun test_loan_v2_unregistered_coin_type_aborts_reserve_not_found() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base_sui::initial_protocol(&mut scenario, &_clock, true);
        create_second_pool<USDT_TEST>(&mut scenario, 6);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let usdt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let (loan_balance, receipt) = lending::flash_loan_with_ctx_v2<USDT_TEST>(&flash_loan_config, &mut usdt_pool, 1, &mut system_state, test_scenario::ctx(&mut scenario));

            let _excess = lending::flash_repay_with_ctx<USDT_TEST>(&_clock, &mut storage, &mut usdt_pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            balance::destroy_zero(_excess);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(usdt_pool);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1503, location = lending_core::flash_loan)]
    public fun test_loan_v2_above_max_aborts_invalid_amount() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base_sui::initial_protocol(&mut scenario, &_clock, true);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let (_, _, _, _, _, _, max, min) = flash_loan::get_asset<USDC_TEST>(&flash_loan_config);
            assert!(max == USDC_FLASH_MAX, 0);
            assert!(min == 0, 1);

            let (loan_balance, receipt) = lending::flash_loan_with_ctx_v2<USDC_TEST>(&flash_loan_config, &mut usdc_pool, USDC_FLASH_MAX + 1, &mut system_state, test_scenario::ctx(&mut scenario));

            let _excess = lending::flash_repay_with_ctx<USDC_TEST>(&_clock, &mut storage, &mut usdc_pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            balance::destroy_zero(_excess);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1503, location = lending_core::flash_loan)]
    public fun test_loan_v2_below_min_aborts_invalid_amount() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base_sui::initial_protocol(&mut scenario, &_clock, true);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);

            manage::set_flash_loan_asset_min<USDC_TEST>(&storage_admin_cap, &mut flash_loan_config, 1000_000000);
            let (_, _, _, _, _, _, _, min) = flash_loan::get_asset<USDC_TEST>(&flash_loan_config);
            assert!(min == 1000_000000, 0);

            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let (loan_balance, receipt) = lending::flash_loan_with_ctx_v2<USDC_TEST>(&flash_loan_config, &mut usdc_pool, 1000_000000 - 1, &mut system_state, test_scenario::ctx(&mut scenario));

            let _excess = lending::flash_repay_with_ctx<USDC_TEST>(&_clock, &mut storage, &mut usdc_pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            balance::destroy_zero(_excess);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1504, location = lending_core::flash_loan)]
    public fun test_loan_v2_wrong_pool_aborts_invalid_pool() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base_sui::initial_protocol(&mut scenario, &_clock, true);
        create_second_pool<USDC_TEST>(&mut scenario, 6);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            // most recent Pool<USDC_TEST> is the second pool
            let second_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let (loan_balance, receipt) = lending::flash_loan_with_ctx_v2<USDC_TEST>(&flash_loan_config, &mut second_pool, 1, &mut system_state, test_scenario::ctx(&mut scenario));

            let _excess = lending::flash_repay_with_ctx<USDC_TEST>(&_clock, &mut storage, &mut second_pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            balance::destroy_zero(_excess);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(second_pool);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // loan_v2 success path on the managed SUI pool, asserting the receipt fields exactly
    #[test]
    public fun test_loan_v2_managed_sui_pool_receipt_fields() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base_sui::initial_protocol(&mut scenario, &_clock, true);

        // 100 SUI of liquidity through lending so the pool manager tracks the deposit
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let sui_coin = coin::mint_for_testing<SUI>(100_000000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_deposit_for_testing<SUI>(&mut scenario, &_clock, &mut sui_pool, sui_coin, 0, 100_000000000);
            test_scenario::return_shared(sui_pool);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let loan_amount = 10_000000000;
            let (loan_balance, receipt) = lending::flash_loan_with_ctx_v2<SUI>(&flash_loan_config, &mut sui_pool, loan_amount, &mut system_state, test_scenario::ctx(&mut scenario));
            assert!(balance::value(&loan_balance) == loan_amount, 0);

            let (user, asset, amount, pool_address, fee_to_supplier, fee_to_treasury) = flash_loan::parsed_receipt<SUI>(&receipt);
            let (asset_config_address, _, _, _, _, _, _, _) = flash_loan::get_asset<SUI>(&flash_loan_config);
            assert!(user == OWNER, 1);
            assert!(asset == asset_config_address, 2);
            assert!(amount == loan_amount, 3);
            assert!(pool_address == object::uid_to_address(pool::uid(&sui_pool)), 4);
            assert!(fee_to_supplier == 16_000000, 5); // 10 SUI * 16 / 10000
            assert!(fee_to_treasury == 4_000000, 6);  // 10 SUI * 4 / 10000

            let fee = coin::mint_for_testing<SUI>(fee_to_supplier + fee_to_treasury, test_scenario::ctx(&mut scenario));
            balance::join(&mut loan_balance, coin::into_balance(fee));
            let _excess = lending::flash_repay_with_ctx<SUI>(&_clock, &mut storage, &mut sui_pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            assert!(balance::value(&_excess) == 0, 7);
            balance::destroy_zero(_excess);

            let (pool_balance, treasury_balance, _) = pool::get_pool_info(&sui_pool);
            assert!(pool_balance == 100_000000000 + 16_000000, 8);
            assert!(treasury_balance == 4_000000, 9);

            test_scenario::return_shared(system_state);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }

    // ---------- flash_loan::version_migrate ----------

    #[test]
    public fun test_version_migrate_from_previous_version_succeeds() {
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &_clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);

            flash_loan::set_version_for_testing(&mut flash_loan_config, constants::version() - 1);
            flash_loan::version_migrate(&storage_admin_cap, &mut flash_loan_config);
            // passes only when the object version equals constants::version() after the migration
            flash_loan::version_verification(&flash_loan_config);

            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
    }
}
