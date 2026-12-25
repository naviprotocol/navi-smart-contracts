#[test_only]
module lending_core::storage_gap_tests {
    use std::vector;
    use sui::clock;
    use sui::coin;
    use sui::test_scenario::{Self};
    use sui_system::sui_system::{SuiSystemState};

    use lending_core::constants;

    use lending_core::global;
    use lending_core::sup_global;
    use lending_core::lending;
    use lending_core::manage;
    use lending_core::base_lending_tests;
    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::eth_test::{ETH_TEST};
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::storage::{Self, Storage, OwnerCap, StorageAdminCap};

    const OWNER: address = @0xA;
    const USER: address = @0xB;

    // global::init_protocol: reserves USDT(0), ETH(1), BTC(2), USDC(3), TEST_COIN(4)
    const USDT_ASSET: u8 = 0;
    const ETH_ASSET: u8 = 1;

    const RAY: u256 = 1_000_000_000_000_000_000_000_000_000;
    const USD: u256 = 1_000_000_000;
    const HOUR_MS: u64 = 3_600_000;

    // ---------- storage::decrease_balance ----------

    // user has no balance entry at all: current_amount (0) < amount -> insufficient_balance
    #[test]
    #[expected_failure(abort_code = 1506, location = lending_core::storage)]
    public fun test_decrease_supply_balance_without_balance_aborts_insufficient_balance() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            storage::decrease_supply_balance_for_testing(&mut stg, USDT_ASSET, USER, 1);

            test_scenario::return_shared(stg);
        };

        test_scenario::end(scenario);
    }

    // user has a smaller balance than the requested decrease -> insufficient_balance
    #[test]
    #[expected_failure(abort_code = 1506, location = lending_core::storage)]
    public fun test_decrease_borrow_balance_below_user_balance_aborts_insufficient_balance() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            storage::increase_borrow_balance_for_testing(&mut stg, USDT_ASSET, USER, 100);
            let (_, user_borrow) = storage::get_user_balance(&mut stg, USDT_ASSET, USER);
            assert!(user_borrow == 100, 0);

            storage::decrease_borrow_balance_for_testing(&mut stg, USDT_ASSET, USER, 101);

            test_scenario::return_shared(stg);
        };

        test_scenario::end(scenario);
    }

    // ---------- storage::update_user_loans / update_user_collaterals ----------

    // second registration of the same loan asset is a no-op (the "already contains" branch)
    #[test]
    public fun test_update_user_loans_twice_keeps_single_entry() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            storage::update_user_loans_for_testing(&mut stg, USDT_ASSET, USER);
            storage::update_user_loans_for_testing(&mut stg, USDT_ASSET, USER);

            let (collaterals, loans) = storage::get_user_assets(&stg, USER);
            assert!(loans == vector[USDT_ASSET], 0);
            assert!(vector::length(&collaterals) == 0, 1);

            // a different asset is still appended after the user entry exists
            storage::update_user_loans_for_testing(&mut stg, ETH_ASSET, USER);
            let (_, loans) = storage::get_user_assets(&stg, USER);
            assert!(loans == vector[USDT_ASSET, ETH_ASSET], 2);

            test_scenario::return_shared(stg);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_update_user_collaterals_twice_keeps_single_entry() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);

            storage::update_user_collaterals_for_testing(&mut stg, USDT_ASSET, USER);
            storage::update_user_collaterals_for_testing(&mut stg, USDT_ASSET, USER);

            let (collaterals, loans) = storage::get_user_assets(&stg, USER);
            assert!(collaterals == vector[USDT_ASSET], 0);
            assert!(vector::length(&loans) == 0, 1);

            storage::update_user_collaterals_for_testing(&mut stg, ETH_ASSET, USER);
            let (collaterals, _) = storage::get_user_assets(&stg, USER);
            assert!(collaterals == vector[USDT_ASSET, ETH_ASSET], 2);

            test_scenario::return_shared(stg);
        };

        test_scenario::end(scenario);
    }

    // ---------- storage::exit_emode ----------

    #[test]
    #[expected_failure(abort_code = 3002, location = lending_core::storage)]
    public fun test_exit_emode_when_not_in_emode_aborts_not_in_emode() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            assert!(!storage::is_in_emode(&stg, USER), 0);

            lending::exit_emode(&mut stg, test_scenario::ctx(&mut scenario));

            test_scenario::return_shared(stg);
        };

        test_scenario::end(scenario);
    }

    // ---------- storage::withdraw_treasury_v2 ----------

    // CoinType (ETH_TEST) does not match the coin type of asset 0 (USDT_TEST) -> invalid_coin_type
    #[test]
    #[expected_failure(abort_code = 1505, location = lending_core::storage)]
    public fun test_withdraw_treasury_v2_coin_type_mismatch_aborts_invalid_coin_type() {
        let scenario = test_scenario::begin(OWNER);
        sup_global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<ETH_TEST>>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            storage::withdraw_treasury_v2<ETH_TEST>(&storage_admin_cap, &pool_admin_cap, &mut stg, USDT_ASSET, &mut pool, 1, OWNER, &mut system_state, test_scenario::ctx(&mut scenario));

            test_scenario::return_shared(pool);
            test_scenario::return_shared(stg);
            test_scenario::return_shared(system_state);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
    }

    // ---------- storage rate-limit setters before set_rate_limit ----------

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_set_rate_limit_enabled_without_rate_limit_aborts_invalid_value() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(&scenario);

            storage::set_rate_limit_enabled(&owner_cap, &mut stg, true);

            test_scenario::return_to_sender(&scenario, owner_cap);
            test_scenario::return_shared(stg);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_fill_rate_limit_without_rate_limit_aborts_invalid_value() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(&scenario);

            storage::fill_rate_limit(&owner_cap, &mut stg, 1);

            test_scenario::return_to_sender(&scenario, owner_cap);
            test_scenario::return_shared(stg);
        };

        test_scenario::end(scenario);
    }

    // ---------- storage::version_migrate ----------

    #[test]
    public fun test_version_migrate_from_previous_version_succeeds() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            storage::set_version_for_testing(&mut stg, constants::version() - 1);
            storage::version_migrate(&storage_admin_cap, &mut stg);
            // passes only when the object version equals constants::version() after the migration
            storage::version_verification(&stg);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(stg);
        };

        test_scenario::end(scenario);
    }

    // ---------- storage::verify_market_storage_pool ----------

    // a pool created for market 1 handed to the main-market storage -> unmatched_market_id
    #[test]
    #[expected_failure(abort_code = 3100, location = lending_core::storage)]
    public fun test_withdraw_treasury_v2_pool_of_other_market_aborts_unmatched_market_id() {
        let scenario = test_scenario::begin(OWNER);
        sup_global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            pool::create_pool_with_market_id_for_testing<USDT_TEST>(&pool_admin_cap, 9, 1, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            // most recent Pool<USDT_TEST> is the market-1 pool
            let other_market_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            assert!(pool::get_market_id(&other_market_pool) == 1, 0);
            assert!(storage::get_market_id(&stg) == 0, 1);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            storage::withdraw_treasury_v2<USDT_TEST>(&storage_admin_cap, &pool_admin_cap, &mut stg, USDT_ASSET, &mut other_market_pool, 1, OWNER, &mut system_state, test_scenario::ctx(&mut scenario));

            test_scenario::return_shared(other_market_pool);
            test_scenario::return_shared(stg);
            test_scenario::return_shared(system_state);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
    }

    // ---------- storage::consume_rate_limit ----------

    // with a rate limit configured, a withdraw whose asset price is older than the oracle update
    // interval (30 s default) aborts inside consume_rate_limit before the health check -> invalid_price
    #[test]
    #[expected_failure(abort_code = 1502, location = lending_core::storage)]
    public fun test_consume_rate_limit_with_stale_price_aborts_invalid_price() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            storage::set_rate_limit(&owner_cap, &clock, &mut stg, 1000 * USD, HOUR_MS);
            let (enabled, capacity, window_ms, available, _) = storage::rate_limit(&stg);
            assert!(enabled == true, 0);
            assert!(capacity == 1000 * USD, 1);
            assert!(window_ms == HOUR_MS, 2);
            assert!(available == 1000 * USD, 3);

            clock::destroy_for_testing(clock);
            test_scenario::return_to_sender(&scenario, owner_cap);
            test_scenario::return_shared(stg);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let deposit_coin = coin::mint_for_testing<USDT_TEST>(100_000000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_deposit_for_testing<USDT_TEST>(&mut scenario, &clock, &mut pool, deposit_coin, USDT_ASSET, 100_000000000);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            clock::set_for_testing(&mut clock, 30001);

            base_lending_tests::base_withdraw_for_testing<USDT_TEST>(&mut scenario, &clock, &mut pool, USDT_ASSET, 1_000000000);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::end(scenario);
    }

    // ---------- storage::emode_ratio_validation / emode_asset_ratio_validation ----------

    // changing a reserve's liquidation ratio re-validates it against every emode pair that lists the
    // asset as collateral (loop body of emode_ratio_validation)
    #[test]
    public fun test_set_liquidation_ratio_with_emode_pair_validates_each_pair() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            let usdt_asset = manage::create_emode_asset(&storage_admin_cap, USDT_ASSET, true, false, RAY / 100 * 90, RAY / 100 * 93, RAY / 100);
            let eth_asset = manage::create_emode_asset(&storage_admin_cap, ETH_ASSET, false, true, RAY / 100 * 80, RAY / 100 * 85, RAY / 100 * 2);
            manage::create_emode_pair(&storage_admin_cap, &mut stg, usdt_asset, eth_asset);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(stg);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(&scenario);

            let (ratio_before, bonus, threshold) = storage::get_liquidation_factors(&mut stg, USDT_ASSET);
            assert!(ratio_before == RAY / 100 * 35, 0);

            storage::set_liquidation_ratio(&owner_cap, &mut stg, USDT_ASSET, RAY / 100 * 36);

            let (ratio_after, bonus_after, threshold_after) = storage::get_liquidation_factors(&mut stg, USDT_ASSET);
            assert!(ratio_after == RAY / 100 * 36, 1);
            assert!(bonus_after == bonus, 2);
            assert!(threshold_after == threshold, 3);

            test_scenario::return_to_sender(&scenario, owner_cap);
            test_scenario::return_shared(stg);
        };

        test_scenario::end(scenario);
    }

    // ---------- storage::emode_params_validation ----------

    // an emode collateral ltv (70%) below the reserve ltv (80%) short-circuits the `ltv >= reserve.ltv
    // && lt >= threshold` check -> invalid_value
    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_create_emode_pair_collateral_ltv_below_reserve_ltv_aborts_invalid_value() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let stg = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            assert!(storage::get_asset_ltv(&stg, USDT_ASSET) == RAY / 100 * 80, 0);

            let usdt_asset = manage::create_emode_asset(&storage_admin_cap, USDT_ASSET, true, false, RAY / 100 * 70, RAY / 100 * 93, RAY / 100);
            let eth_asset = manage::create_emode_asset(&storage_admin_cap, ETH_ASSET, false, true, RAY / 100 * 80, RAY / 100 * 85, RAY / 100 * 2);
            manage::create_emode_pair(&storage_admin_cap, &mut stg, usdt_asset, eth_asset);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(stg);
        };

        test_scenario::end(scenario);
    }
}
