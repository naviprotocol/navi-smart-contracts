#[allow(unused)]
#[test_only]
module lending_core::borrow_weight_tests {
    use sui::clock::{Self, Clock};
    use sui::coin::{Self, CoinMetadata};
    use sui::test_scenario::{Self, Scenario};


    use oracle::oracle::{Self, OracleAdminCap, PriceOracle, OracleFeederCap};

    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::manage::{Self};
    use lending_core::usdc_test::{Self, USDC_TEST};
    use lending_core::usdt_test::{Self, USDT_TEST};
    use lending_core::storage::{Self, Storage, StorageAdminCap, OwnerCap as StorageOwnerCap};
    use lending_core::incentive_v2::{Self, Incentive as IncentiveV2, OwnerCap as IncentiveOwnerCap};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3};
    use lending_core::logic::{Self};
    use lending_core::constants::{Self};
    use lending_core::incentive_v3_util::{Self};

    const OWNER: address = @0xA;
    const USER_A: address = @0xB;
    const USER_B: address = @0xC;

    const E27: u256 = 1_000_000_000_000_000_000_000_000_000;

    // Helper: Setup protocol with USDC and USDT
    fun setup_protocol(scenario: &mut Scenario, clock: &Clock) {
        // Initialize modules
        test_scenario::next_tx(scenario, OWNER);
        {
            pool::init_for_testing(test_scenario::ctx(scenario));
            storage::init_for_testing(test_scenario::ctx(scenario));
            oracle::init_for_testing(test_scenario::ctx(scenario));
            usdc_test::init_for_testing(test_scenario::ctx(scenario));
            usdt_test::init_for_testing(test_scenario::ctx(scenario));
        };

        // Register oracle prices: USDC = $1, USDT = $1
        test_scenario::next_tx(scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
            let oracle_admin_cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);

            oracle::register_token_price(&oracle_admin_cap, clock, &mut price_oracle, 1, 1_000000, 6); // USDC
            oracle::register_token_price(&oracle_admin_cap, clock, &mut price_oracle, 2, 1_000000, 6); // USDT

            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(scenario, oracle_admin_cap);
        };

        // Create USDC pool (asset 0)
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
            let usdc_metadata = test_scenario::take_immutable<CoinMetadata<USDC_TEST>>(scenario);

            storage::init_reserve<USDC_TEST>(
                &storage_admin_cap,
                &pool_admin_cap,
                clock,
                &mut storage,
                1, // oracle id
                false, // is_isolated
                30000000000000000000000000000000000000000000, // supply_cap_ceiling
                900000000000000000000000000, // borrow_cap_ceiling
                0, // base_rate
                500000000000000000000000000, // optimal_utilization
                128000000000000000000000000, // multiplier
                3000000000000000000000000000, // jump_rate_multiplier
                200000000000000000000000000, // reserve_factor
                600000000000000000000000000, // ltv: 60%
                100000000000000000000000000, // treasury_factor
                350000000000000000000000000, // liquidation_ratio
                50000000000000000000000000, // liquidation_bonus: 5%
                850000000000000000000000000, // liquidation_threshold: 85%
                &usdc_metadata,
                test_scenario::ctx(scenario)
            );

            test_scenario::return_immutable(usdc_metadata);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(scenario, pool_admin_cap);
            test_scenario::return_to_sender(scenario, storage_admin_cap);
        };

        // Create USDT pool (asset 1)
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
            let metadata = test_scenario::take_immutable<CoinMetadata<USDT_TEST>>(scenario);

            storage::init_reserve<USDT_TEST>(
                &storage_admin_cap,
                &pool_admin_cap,
                clock,
                &mut storage,
                2, // oracle id
                false, // is_isolated
                30000000000000000000000000000000000000000000, // supply_cap_ceiling
                900000000000000000000000000, // borrow_cap_ceiling
                0, // base_rate
                500000000000000000000000000, // optimal_utilization
                128000000000000000000000000, // multiplier
                3000000000000000000000000000, // jump_rate_multiplier
                200000000000000000000000000, // reserve_factor
                600000000000000000000000000, // ltv: 60%
                100000000000000000000000000, // treasury_factor
                350000000000000000000000000, // liquidation_ratio
                50000000000000000000000000, // liquidation_bonus: 5%
                850000000000000000000000000, // liquidation_threshold: 85%
                &metadata,
                test_scenario::ctx(scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(scenario, pool_admin_cap);
            test_scenario::return_to_sender(scenario, storage_admin_cap);
            test_scenario::return_immutable(metadata);
        };

        // Create flash loan config
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
            let storage = test_scenario::take_shared<Storage>(scenario);
            manage::create_flash_loan_config_with_storage(&storage_admin_cap, &storage, test_scenario::ctx(scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(scenario, storage_admin_cap);
        };

        // Initialize incentive v3
        test_scenario::next_tx(scenario, OWNER);
        {
            incentive_v3::init_for_testing(test_scenario::ctx(scenario));
        };

        // Create incentive v2 owner cap
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(scenario);
            incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, storage_owner_cap);
        };

        // Create incentive v2
        test_scenario::next_tx(scenario, OWNER);
        {
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(scenario);
            incentive_v2::create_incentive(&incentive_owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, incentive_owner_cap);
        };
    }

    // Test: Should set borrow weight for existing asset
    #[test]
    public fun test_set_borrow_weight_for_existing_asset() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_protocol(&mut scenario, &clock);

        // Set borrow weight to 200% for USDT (asset 1)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 1, 20000); // 200%

            let weight = storage::get_borrow_weight(&storage, 1);
            assert!(weight == 20000, 0);

            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test: Users get new health factor after setting borrow weight
    #[test]
    public fun test_users_get_new_health_factor() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_protocol(&mut scenario, &clock);

        // OWNER deposits USDT for liquidity
        incentive_v3_util::user_deposit<USDT_TEST>(&mut scenario, OWNER, 1, 10000_000000, &clock);

        // USER_A deposits 1000 USDC and borrows 500 USDT
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_A, 0, 1000_000000, &clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_A, 1, 500_000000, &clock);

        // Check initial health factor: (1000 * 0.85) / 500 = 1.7
        test_scenario::next_tx(&mut scenario, USER_A);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&clock, &mut storage, &price_oracle, USER_A);
            std::debug::print(&health_factor);
            assert!(health_factor == 1700000000000000000000000000, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // Set borrow weight to 200% for USDT - doubles the borrow value
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 1, 20000);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Check new health factor: (1000 * 0.85) / (500 * 2) = 0.85
        test_scenario::next_tx(&mut scenario, USER_A);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&clock, &mut storage, &price_oracle, USER_A);
            std::debug::print(&health_factor);
            assert!(health_factor == 850000000000000000000000000, 1);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test: Should liquidate users with new borrow weight
    #[test]
    public fun test_liquidate_with_new_borrow_weight() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_protocol(&mut scenario, &clock);

        // OWNER deposits USDT for liquidity
        incentive_v3_util::user_deposit<USDT_TEST>(&mut scenario, OWNER, 1, 10000_000000, &clock);

        // USER_A deposits 1000 USDC and borrows 600 USDT (health factor = 850/600 = 1.417)
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_A, 0, 1000_000000, &clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_A, 1, 600_000000, &clock);

        // Set borrow weight to 250% - makes health factor = 850/(600*2.5) = 0.567 < 1
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 1, 25000); // 250%
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Verify health factor < 1
        test_scenario::next_tx(&mut scenario, USER_A);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&clock, &mut storage, &price_oracle, USER_A);
            std::debug::print(&health_factor);
            assert!(health_factor < E27, 2);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // OWNER liquidates USER_A
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let pool_usdc = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_usdt = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let repay_coin = coin::mint_for_testing<USDT_TEST>(200_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_liquidation<USDT_TEST, USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                1, // debt_asset (USDT)
                &mut pool_usdt,
                repay_coin,
                0, // collateral_asset (SUI)
                &mut pool_usdc,
                USER_A,
                200_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(pool_usdc);
            test_scenario::return_shared(pool_usdt);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        std::debug::print(&b"Liquidation successful");

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test: Integration scenario - A and B with different borrow weights
    #[test]
    public fun test_integration_ab_scenario() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_protocol(&mut scenario, &clock);

        // OWNER deposits USDT for liquidity
        incentive_v3_util::user_deposit<USDT_TEST>(&mut scenario, OWNER, 1, 10000_000000, &clock);


        // A deposits 1000 USDC and borrows 600 USDT
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_A, 0, 1000_000000, &clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_A, 1, 600_000000, &clock);
        std::debug::print(&b"User A: deposited 1000 USDC, borrowed 600 USDT");

        // B deposits 1000 USDC and borrows 600 USDT
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER_B, 0, 1000_000000, &clock);
        incentive_v3_util::user_borrow<USDT_TEST>(&mut scenario, USER_B, 1, 600_000000, &clock);
        std::debug::print(&b"User B: deposited 1000 USDC, borrowed 600 USDT");


        // Set borrow weight to 250% - makes health factor < 1
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::set_borrow_weight(&storage_admin_cap, &mut storage, 1, 25000); // 250%
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Check both users have health factor < 1
        test_scenario::next_tx(&mut scenario, USER_A);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let hf_a = logic::user_health_factor(&clock, &mut storage, &price_oracle, USER_A);
            let hf_b = logic::user_health_factor(&clock, &mut storage, &price_oracle, USER_B);
            std::debug::print(&b"Health factor A:");
            std::debug::print(&hf_a);
            std::debug::print(&b"Health factor B:");
            std::debug::print(&hf_b);
            assert!(hf_a < E27, 0);
            assert!(hf_b < E27, 1);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };


        // Liquidate B
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let pool_usdc = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_usdt = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let repay_coin = coin::mint_for_testing<USDT_TEST>(200_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_liquidation<USDT_TEST, USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                1,
                &mut pool_usdt,
                repay_coin,
                0,
                &mut pool_usdc,
                USER_B,
                200_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(pool_usdc);
            test_scenario::return_shared(pool_usdt);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };


        // Remove borrow weight (back to 100%)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::remove_borrow_weight(&storage_admin_cap, &mut storage, 1);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Verify A's health factor is now > 1
        test_scenario::next_tx(&mut scenario, USER_A);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let hf_a = logic::user_health_factor(&clock, &mut storage, &price_oracle, USER_A);
            std::debug::print(&hf_a);
            assert!(hf_a > E27, 2);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // Note: This test will abort if we try to liquidate A, so we just verify health factor > 1
        // In a real scenario, the liquidation call would fail with health factor check

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
