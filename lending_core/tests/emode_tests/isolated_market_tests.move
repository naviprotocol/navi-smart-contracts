#[allow(unused)]
#[test_only]
module lending_core::isolated_market_tests {
    use sui::clock::{Self, Clock};
    use sui::coin::{Self, CoinMetadata};
    use sui::test_scenario::{Self, Scenario};
    use sui::object::{Self};
    use sui::balance::{Self};
    use sui_system::sui_system::{SuiSystemState};
    use sui_system::governance_test_utils::{
        create_validator_for_testing,
        create_sui_system_state_for_testing
    };
    use std::vector::{Self};
    use std::ascii::{Self};

    use oracle::oracle::{Self, OracleAdminCap, PriceOracle, OracleFeederCap};

    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::manage::{Self};
    use lending_core::usdc_test::{Self, USDC_TEST};
    use lending_core::usdt_test::{Self, USDT_TEST};
    use lending_core::storage::{Self, Storage, StorageAdminCap, OwnerCap as StorageOwnerCap};
    use lending_core::flash_loan::{Self, Config as FlashLoanConfig};
    use lending_core::incentive_v2::{Self, Incentive as IncentiveV2, OwnerCap as IncentiveOwnerCap};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3};
    use lending_core::lending::{Self};
    use lending_core::logic::{Self};
    use lending_core::account::{Self, AccountCap};
    use lending_core::incentive_v3_util::{Self};

    const OWNER: address = @0xA;
    const USER1: address = @0xB;
    const VALIDATOR_ADDR: address = @0x1;

    const E27: u256 = 1_000_000_000_000_000_000_000_000_000;

    // Error codes
    const EUnmatchedMarketId: u64 = 3100;

    // Helper: Setup main market with USDC
    fun setup_main_market(scenario: &mut Scenario, clock: &Clock) {
        // init_for_testing already initializes main market internally
        test_scenario::next_tx(scenario, OWNER);
        {
            pool::init_for_testing(test_scenario::ctx(scenario));
            storage::init_for_testing(test_scenario::ctx(scenario));
            oracle::init_for_testing(test_scenario::ctx(scenario));
            usdc_test::init_for_testing(test_scenario::ctx(scenario));
        };

        // Create USDC pool and register price
        test_scenario::next_tx(scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
            let oracle_admin_cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);
            let storage = test_scenario::take_shared<Storage>(scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
            let metadata = test_scenario::take_immutable<CoinMetadata<USDC_TEST>>(scenario);

            oracle::register_token_price(&oracle_admin_cap, clock, &mut price_oracle, 1, 1_000000, 6);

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
                &metadata,
                test_scenario::ctx(scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(scenario, oracle_admin_cap);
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

    // The main market storage is initialized
    #[test]
    public fun test_main_market_storage_initialized() {
        let scenario = test_scenario::begin(OWNER);

        // init_for_testing already calls init_main_market internally
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        // Verify main market is initialized
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            std::debug::print(&b"Main market initialized successfully");
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // Market: Should create new storage with cap
    #[test]
    public fun test_market_create_new_storage_with_cap() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_main_market(&mut scenario, &clock);

        // Create new market
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let main_storage = test_scenario::take_shared<Storage>(&scenario);

            std::debug::print(&b"Creating new market...");
            manage::create_new_market(&storage_admin_cap, &mut main_storage, test_scenario::ctx(&mut scenario));

            test_scenario::return_shared(main_storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Verify new storage created (test passes if no error)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            std::debug::print(&b"New market created successfully");
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Market: Should create new flashLoan config based on market
    #[test]
    public fun test_market_create_flash_loan_config() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_main_market(&mut scenario, &clock);

        // Create new market (market 1)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let main_storage = test_scenario::take_shared<Storage>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut main_storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(main_storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Create flash loan config for market 1
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&mut scenario);
            manage::create_flash_loan_config_with_storage(&storage_admin_cap, &storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Management: Should markets be managed by the same admin cap
    #[test]
    public fun test_management_same_admin_cap() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_main_market(&mut scenario, &clock);

        // Create new market with same admin cap
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let main_storage = test_scenario::take_shared<Storage>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut main_storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(main_storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Verify only one admin cap exists
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            std::debug::print(&b"Same admin cap manages all markets");
            test_scenario::return_to_sender(&scenario, admin_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // User Interaction: Should get correct health factor in specific market
    #[test]
    public fun test_user_interaction_correct_health_factor() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_main_market(&mut scenario, &clock);

        // User deposits 100 USDC in market 0
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER1, 0, 100_000000, &clock);

        // Check health factor after deposit
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&clock, &mut storage, &price_oracle, USER1);
            std::debug::print(&b"Health factor after deposit:");
            std::debug::print(&health_factor);
            // No debt, health factor should be max value
            assert!(health_factor == 115792089237316195423570985008687907853269984665640564039457584007913129639935, 0);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        // User borrows 50 USDC
        incentive_v3_util::user_borrow<USDC_TEST>(&mut scenario, USER1, 0, 50_000000, &clock);

        // Check health factor after borrow: (100 * 0.85) / 50 = 1.7
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let health_factor = logic::user_health_factor(&clock, &mut storage, &price_oracle, USER1);
            std::debug::print(&b"Health factor after borrow:");
            std::debug::print(&health_factor);
            assert!(health_factor == 1700000000000000000000000000, 1);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Integration: Multi-market scenario with time passage
    #[test]
    public fun test_integration_multi_market_scenario() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_main_market(&mut scenario, &clock);

        std::debug::print(&b"=== Market 0 Operations ===");

        // USER1 deposits 1000 USDC and borrows 500 USDC in Market 0
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER1, 0, 1000_000000, &clock);
        std::debug::print(&b"Market 0: Deposited 1000 USDC");

        incentive_v3_util::user_borrow<USDC_TEST>(&mut scenario, USER1, 0, 500_000000, &clock);
        std::debug::print(&b"Market 0: Borrowed 500 USDC");

        // Pass 1 year
        std::debug::print(&b"=== Passing 1 year ===");
        clock::increment_for_testing(&mut clock, 365 * 24 * 60 * 60 * 1000);

        // Create Market 1
        std::debug::print(&b"=== Creating Market 1 ===");
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let main_storage = test_scenario::take_shared<Storage>(&scenario);

            manage::create_new_market(&storage_admin_cap, &mut main_storage, test_scenario::ctx(&mut scenario));
            std::debug::print(&b"Market 1 created");

            test_scenario::return_shared(main_storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Create flash loan config for Market 1
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            
            let storage = test_scenario::take_shared<Storage>(&mut scenario);
            manage::create_flash_loan_config_with_storage(&storage_admin_cap, &storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // Pass another year
        std::debug::print(&b"=== Passing another year ===");
        clock::increment_for_testing(&mut clock, 365 * 24 * 60 * 60 * 1000);

        // Update oracle price after time passage
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            oracle::update_token_price_for_testing(&oracle_feeder_cap, &clock, &mut price_oracle, 1, 1_000000);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, oracle_feeder_cap);
        };

        // USER1 repays and withdraws from Market 0
        std::debug::print(&b"=== Repaying and withdrawing from Market 0 ===");

        // Get borrow amount to repay
        test_scenario::next_tx(&mut scenario, USER1);
        let repay_amount = {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (_, user_borrow) = storage::get_user_balance(&mut storage, 0, USER1);
            std::debug::print(&b"User borrow balance:");
            std::debug::print(&user_borrow);
            test_scenario::return_shared(storage);
            (user_borrow as u64)
        };

        // Repay using helper
        incentive_v3_util::user_repay<USDC_TEST>(&mut scenario, USER1, 0, repay_amount, &clock);
        std::debug::print(&b"Market 0: Repaid all debt");

        // Withdraw most of the collateral (use fixed amount due to interest accumulation)
        incentive_v3_util::user_withdraw<USDC_TEST>(&mut scenario, USER1, 0, 999_000000, &clock);
        std::debug::print(&b"Market 0: Withdrawn collateral");

        std::debug::print(&b"=== Integration test completed successfully ===");

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Helper: Setup two markets for cross-market testing
    fun setup_two_markets_with_usdc(scenario: &mut Scenario, clock: &Clock) {
        // Setup main market (market 0)
        setup_main_market(scenario, clock);

        // Create market 1
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
            let main_storage = test_scenario::take_shared<Storage>(scenario);
            manage::create_new_market(&storage_admin_cap, &mut main_storage, test_scenario::ctx(scenario));
            test_scenario::return_shared(main_storage);
            test_scenario::return_to_sender(scenario, storage_admin_cap);
        };

        // Initialize USDC pool for market 1
        test_scenario::next_tx(scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(scenario);
            let storage = test_scenario::take_shared<Storage>(scenario);
            let storage2 = test_scenario::take_shared<Storage>(scenario);

            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
            let metadata = test_scenario::take_immutable<CoinMetadata<USDC_TEST>>(scenario);

            storage::init_reserve<USDC_TEST>(
                &storage_admin_cap,
                &pool_admin_cap,
                clock,
                &mut storage2,
                1, // oracle id
                false, // is_isolated
                30000000000000000000000000000000000000000000,
                900000000000000000000000000,
                0,
                500000000000000000000000000,
                128000000000000000000000000,
                3000000000000000000000000000,
                200000000000000000000000000,
                600000000000000000000000000,
                100000000000000000000000000,
                350000000000000000000000000,
                50000000000000000000000000,
                850000000000000000000000000,
                &metadata,
                test_scenario::ctx(scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(storage2);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(scenario, pool_admin_cap);
            test_scenario::return_to_sender(scenario, storage_admin_cap);
            test_scenario::return_immutable(metadata);
        };

        // Create flash loan config for market 1
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(scenario);
            let storage = test_scenario::take_shared<Storage>(scenario);
            let storage2 = test_scenario::take_shared<Storage>(scenario);
            manage::create_flash_loan_config_with_storage(&storage_admin_cap, &storage2, test_scenario::ctx(scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_shared(storage2);
            test_scenario::return_to_sender(scenario, storage_admin_cap);
        };

        // Create incentive v3 for market 1
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let storage2 = test_scenario::take_shared<Storage>(scenario);
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(scenario);
            manage::create_incentive_v3_with_storage(&incentive_owner_cap, &storage2, test_scenario::ctx(scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_shared(storage2);
            test_scenario::return_to_sender(scenario, incentive_owner_cap);
        };
    }

    // ========== Cross-Market Object Mixing Tests ==========

    // Test 1: deposit with wrong storage (storage from market 0, pool from market 1)
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_deposit_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Mint USDC for USER1
        test_scenario::next_tx(&mut scenario, USER1);
        let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));

        // Try to deposit: use storage from market 1, pool from market 0
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_market0 = test_scenario::take_shared<Storage>(&scenario);
            let storage_market1 = test_scenario::take_shared<Storage>(&scenario);
            let pool_market0 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3_market0 = test_scenario::take_shared<IncentiveV3>(&scenario);

            // This should fail with EUnmatchedMarketId
            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage_market1,
                &mut pool_market0,
                1, // asset
                deposit_coin,
                1000_000000,
                &mut incentive_v2,
                &mut incentive_v3_market0,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(storage_market1);
            test_scenario::return_shared(pool_market0);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3_market0);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 2: withdraw with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_withdraw_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // First deposit to market 0
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER1, 0, 1000_000000, &clock);

        // Try to withdraw: use storage from market 1, pool from market 0
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_market0 = test_scenario::take_shared<Storage>(&scenario);
            let storage_market1 = test_scenario::take_shared<Storage>(&scenario);
            let pool_market0 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3_market0 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_withdraw<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage_market1,
                &mut pool_market0,
                1,
                500_000000,
                &mut incentive_v2,
                &mut incentive_v3_market0,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(storage_market1);
            test_scenario::return_shared(pool_market0);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3_market0);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 3: borrow with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_borrow_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Deposit to market 0 first
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER1, 0, 1000_000000, &clock);

        // Try to borrow: use storage from market 1, pool from market 0
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_market0 = test_scenario::take_shared<Storage>(&scenario);
            let storage_market1 = test_scenario::take_shared<Storage>(&scenario);
            let pool_market0 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3_market0 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_borrow<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage_market1,
                &mut pool_market0,
                1,
                100_000000,
                &mut incentive_v2,
                &mut incentive_v3_market0,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(storage_market1);
            test_scenario::return_shared(pool_market0);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3_market0);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 4: repay with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_repay_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Deposit and borrow from market 0
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER1, 0, 1000_000000, &clock);
        incentive_v3_util::user_borrow<USDC_TEST>(&mut scenario, USER1, 0, 100_000000, &clock);

        // Try to repay: use storage from market 1, pool from market 0
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let repay_coin = coin::mint_for_testing<USDC_TEST>(150_000000, test_scenario::ctx(&mut scenario));
            let storage_market0 = test_scenario::take_shared<Storage>(&scenario);
            let storage_market1 = test_scenario::take_shared<Storage>(&scenario);
            let pool_market0 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3_market0 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_repay<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage_market1,
                &mut pool_market0,
                1,
                repay_coin,
                150_000000,
                &mut incentive_v2,
                &mut incentive_v3_market0,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(storage_market1);
            test_scenario::return_shared(pool_market0);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3_market0);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 5a: liquidation with wrong debt_pool
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_liquidation_with_wrong_debt_pool() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Try to liquidate: storage from market 0, debt_pool from market 1, collateral_pool from market 0
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let liquidate_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            // Identify which is which
            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_a_id = pool::get_market_id(&pool_a);
            let pool_b_id = pool::get_market_id(&pool_b);

            // This should fail: storage from market0, debt_pool from market1
            if (storage_0_id == 0 && pool_a_id == 1 && pool_b_id == 0) {
                incentive_v3::entry_liquidation<USDC_TEST, USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,      // market 0
                    0,  // debt_asset
                    &mut pool_a,         // market 1 - debt_pool mismatch!
                    liquidate_coin,
                    0,  // collateral_asset
                    &mut pool_b,         // market 0 - collateral_pool
                    USER1,
                    50_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    test_scenario::ctx(&mut scenario)
                );
            } else if (storage_0_id == 0 && pool_a_id == 0 && pool_b_id == 1) {
                incentive_v3::entry_liquidation<USDC_TEST, USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,      // market 0
                    0,  // debt_asset
                    &mut pool_b,         // market 1 - debt_pool mismatch!
                    liquidate_coin,
                    0,  // collateral_asset
                    &mut pool_a,         // market 0 - collateral_pool
                    USER1,
                    50_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    test_scenario::ctx(&mut scenario)
                );
            } else {
                incentive_v3::entry_liquidation<USDC_TEST, USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_b,      // market 0
                    0,  // debt_asset
                    &mut pool_a,         // market 1 - debt_pool mismatch!
                    liquidate_coin,
                    0,  // collateral_asset
                    &mut pool_b,         // market 0 - collateral_pool
                    USER1,
                    50_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    test_scenario::ctx(&mut scenario)
                );
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 5b: liquidation with wrong collateral_pool
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_liquidation_with_wrong_collateral_pool() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Try to liquidate: storage from market 0, debt_pool from market 0, collateral_pool from market 1
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let liquidate_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            // Identify which is which
            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_a_id = pool::get_market_id(&pool_a);
            let pool_b_id = pool::get_market_id(&pool_b);

            // This should fail: storage from market0, collateral_pool from market1
            if (storage_0_id == 0 && pool_a_id == 0 && pool_b_id == 1) {
                incentive_v3::entry_liquidation<USDC_TEST, USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,      // market 0
                    0,  // debt_asset
                    &mut pool_a,         // market 0 - debt_pool
                    liquidate_coin,
                    0,  // collateral_asset
                    &mut pool_b,         // market 1 - collateral_pool mismatch!
                    USER1,
                    50_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    test_scenario::ctx(&mut scenario)
                );
            } else if (storage_0_id == 0 && pool_a_id == 1 && pool_b_id == 0) {
                incentive_v3::entry_liquidation<USDC_TEST, USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,      // market 0
                    0,  // debt_asset
                    &mut pool_b,         // market 0 - debt_pool
                    liquidate_coin,
                    0,  // collateral_asset
                    &mut pool_a,         // market 1 - collateral_pool mismatch!
                    USER1,
                    50_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    test_scenario::ctx(&mut scenario)
                );
            } else {
                incentive_v3::entry_liquidation<USDC_TEST, USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_b,      // market 0
                    0,  // debt_asset
                    &mut pool_b,         // market 0 - debt_pool
                    liquidate_coin,
                    0,  // collateral_asset
                    &mut pool_a,         // market 1 - collateral_pool mismatch!
                    USER1,
                    50_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    test_scenario::ctx(&mut scenario)
                );
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 6: deposit with wrong incentive_v3
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_deposit_with_wrong_incentive() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Try to deposit: use storage/pool from market 0, incentive_v3 from market 1
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage_market0 = test_scenario::take_shared<Storage>(&scenario);
            let _storage_market1 = test_scenario::take_shared<Storage>(&scenario);
            let pool_market0 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3_market0 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let incentive_v3_market1 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage_market0,
                &mut pool_market0,
                1,
                deposit_coin,
                1000_000000,
                &mut incentive_v2,
                &mut incentive_v3_market1, // wrong incentive!
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(_storage_market1);
            test_scenario::return_shared(pool_market0);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3_market0);
            test_scenario::return_shared(incentive_v3_market1);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 7: flash_loan with wrong FlashLoanConfig (config from market 1, pool from market 0)
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_flash_loan_with_wrong_config() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Deposit some liquidity to market 0
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER1, 0, 10000_000000, &clock);

        // Try flash loan: use config from market 1, pool from market 0
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let flash_loan_config_market0 = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let flash_loan_config_market1 = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let pool_market0 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);

            // This should fail
            let (loan_balance, receipt) = lending::flash_loan_with_ctx<USDC_TEST>(
                &flash_loan_config_market1,
                &mut pool_market0,
                100_000000,
                test_scenario::ctx(&mut scenario)
            );

            // Should not reach here - clean up if we somehow get here
            balance::destroy_for_testing(loan_balance);
            test_scenario::return_shared(flash_loan_config_market0);
            test_scenario::return_shared(flash_loan_config_market1);
            test_scenario::return_shared(pool_market0);
            abort 9999 // Should never reach this point
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 8: flash_repay with wrong storage (storage from market 1, pool from market 0)
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_flash_repay_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Deposit some liquidity to market 0
        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, USER1, 0, 10000_000000, &clock);

        // Take flash loan from market 0 first (correctly)
        test_scenario::next_tx(&mut scenario, OWNER);
        let (loan_balance, receipt) = {
            let flash_loan_config_market0 = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let flash_loan_config_market1 = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let pool_market0 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);

            let (loan_bal, rcpt) = lending::flash_loan_with_ctx<USDC_TEST>(
                &flash_loan_config_market0,
                &mut pool_market0,
                100_000000,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(flash_loan_config_market0);
            test_scenario::return_shared(flash_loan_config_market1);
            test_scenario::return_shared(pool_market0);
            (loan_bal, rcpt)
        };

        // Try to repay: use storage from market 1, pool from market 0
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_market0 = test_scenario::take_shared<Storage>(&scenario);
            let storage_market1 = test_scenario::take_shared<Storage>(&scenario);
            let pool_market0 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);

            // This should fail
            let excess = lending::flash_repay_with_ctx<USDC_TEST>(
                &clock,
                &mut storage_market1,
                &mut pool_market0,
                receipt,
                loan_balance,
                test_scenario::ctx(&mut scenario)
            );

            balance::destroy_zero(excess);
            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(storage_market1);
            test_scenario::return_shared(pool_market0);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 9: claim_reward with wrong storage (storage from market 1, incentive from market 0)
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_claim_reward_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Setup reward fund for market 0
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(&scenario);
            let storage_market0 = test_scenario::take_shared<Storage>(&scenario);
            let _storage_market1 = test_scenario::take_shared<Storage>(&scenario);
            manage::create_incentive_v3_reward_fund_with_storage<USDC_TEST>(&incentive_owner_cap, &storage_market0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(_storage_market1);
            test_scenario::return_to_sender(&scenario, incentive_owner_cap);
        };

        // Try to claim reward: use storage from market 1, incentive from market 0
        // NOTE: take_shared returns in reverse creation order! First take = market1, second = market0
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_market1 = test_scenario::take_shared<Storage>(&scenario);  // Actually market1
            let storage_market0 = test_scenario::take_shared<Storage>(&scenario);  // Actually market0
            let incentive_market1 = test_scenario::take_shared<IncentiveV3>(&scenario);  // Actually market1
            let incentive_market0 = test_scenario::take_shared<IncentiveV3>(&scenario);  // Actually market0
            let reward_fund = test_scenario::take_shared<incentive_v3::RewardFund<USDC_TEST>>(&scenario);

            let coin_types = vector::empty<ascii::String>();
            let rule_ids = vector::empty<address>();

            // This should fail: storage1 with incentive0
            let _balance = incentive_v3::claim_reward<USDC_TEST>(
                &clock,
                &mut incentive_market0,
                &mut storage_market1,
                &mut reward_fund,
                coin_types,
                rule_ids,
                test_scenario::ctx(&mut scenario)
            );

            balance::destroy_zero(_balance);
            test_scenario::return_shared(storage_market1);
            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(incentive_market1);
            test_scenario::return_shared(incentive_market0);
            test_scenario::return_shared(reward_fund);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 10: claim_reward with wrong incentive (storage from market 0, incentive from market 1)
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_claim_reward_with_wrong_incentive() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Setup reward fund for market 0
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(&scenario);
            let storage_market0 = test_scenario::take_shared<Storage>(&scenario);
            let _storage_market1 = test_scenario::take_shared<Storage>(&scenario);
            manage::create_incentive_v3_reward_fund_with_storage<USDC_TEST>(&incentive_owner_cap, &storage_market0, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(_storage_market1);
            test_scenario::return_to_sender(&scenario, incentive_owner_cap);
        };

        // Try to claim reward: use storage from market 0, incentive from market 1
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_market0 = test_scenario::take_shared<Storage>(&scenario);
            let _storage_market1 = test_scenario::take_shared<Storage>(&scenario);
            let _incentive_market0 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let incentive_market1 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let reward_fund = test_scenario::take_shared<incentive_v3::RewardFund<USDC_TEST>>(&scenario);

            let coin_types = vector::empty<ascii::String>();
            let rule_ids = vector::empty<address>();

            // This should fail
            let _balance = incentive_v3::claim_reward<USDC_TEST>(
                &clock,
                &mut incentive_market1,
                &mut storage_market0,
                &mut reward_fund,
                coin_types,
                rule_ids,
                test_scenario::ctx(&mut scenario)
            );

            balance::destroy_zero(_balance);
            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(_storage_market1);
            test_scenario::return_shared(_incentive_market0);
            test_scenario::return_shared(incentive_market1);
            test_scenario::return_shared(reward_fund);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 11: claim_reward with wrong reward_fund (incentive from market 0, reward_fund from market 1)
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_claim_reward_with_wrong_reward_fund() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Setup reward fund for market 0
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(&scenario);
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);

            // Determine which is market 0
            if (storage::get_market_id(&storage_a) == 0) {
                manage::create_incentive_v3_reward_fund_with_storage<USDC_TEST>(&incentive_owner_cap, &storage_a, test_scenario::ctx(&mut scenario));
            } else {
                manage::create_incentive_v3_reward_fund_with_storage<USDC_TEST>(&incentive_owner_cap, &storage_b, test_scenario::ctx(&mut scenario));
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_to_sender(&scenario, incentive_owner_cap);
        };

        // Setup reward fund for market 1
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(&scenario);
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);

            // Determine which is market 1
            if (storage::get_market_id(&storage_a) == 1) {
                manage::create_incentive_v3_reward_fund_with_storage<USDC_TEST>(&incentive_owner_cap, &storage_a, test_scenario::ctx(&mut scenario));
            } else {
                manage::create_incentive_v3_reward_fund_with_storage<USDC_TEST>(&incentive_owner_cap, &storage_b, test_scenario::ctx(&mut scenario));
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_to_sender(&scenario, incentive_owner_cap);
        };

        // Try to claim reward: use incentive from market 0, reward_fund from market 1
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let incentive_a = test_scenario::take_shared<IncentiveV3>(&scenario);
            let incentive_b = test_scenario::take_shared<IncentiveV3>(&scenario);
            let reward_fund_a = test_scenario::take_shared<incentive_v3::RewardFund<USDC_TEST>>(&scenario);
            let reward_fund_b = test_scenario::take_shared<incentive_v3::RewardFund<USDC_TEST>>(&scenario);

            // Identify which is which by market_id
            let (storage_market0, storage_market1) = if (storage::get_market_id(&storage_a) == 0) {
                (storage_a, storage_b)
            } else {
                (storage_b, storage_a)
            };

            let (incentive_market0, incentive_market1) = if (incentive_v3::get_market_id(&incentive_a) == 0) {
                (incentive_a, incentive_b)
            } else {
                (incentive_b, incentive_a)
            };

            let (reward_fund_market0, reward_fund_market1) = if (incentive_v3::get_fund_market_id(&reward_fund_a) == 0) {
                (reward_fund_a, reward_fund_b)
            } else {
                (reward_fund_b, reward_fund_a)
            };

            let coin_types = vector::empty<ascii::String>();
            let rule_ids = vector::empty<address>();

            // This should fail: incentive from market0, reward_fund from market1
            let _balance = incentive_v3::claim_reward<USDC_TEST>(
                &clock,
                &mut incentive_market0,
                &mut storage_market0,
                &mut reward_fund_market1,
                coin_types,
                rule_ids,
                test_scenario::ctx(&mut scenario)
            );

            balance::destroy_zero(_balance);
            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(storage_market1);
            test_scenario::return_shared(incentive_market0);
            test_scenario::return_shared(incentive_market1);
            test_scenario::return_shared(reward_fund_market0);
            test_scenario::return_shared(reward_fund_market1);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Storage and incentive objects carry the market id they were created for
    #[test]
    public fun test_verify_market_ids() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Check market IDs
        // NOTE: take_shared returns in REVERSE creation order!
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_1st = test_scenario::take_shared<Storage>(&scenario);
            let storage_2nd = test_scenario::take_shared<Storage>(&scenario);
            let incentive_1st = test_scenario::take_shared<IncentiveV3>(&scenario);
            let incentive_2nd = test_scenario::take_shared<IncentiveV3>(&scenario);

            let storage_1st_id = storage::get_market_id(&storage_1st);
            let storage_2nd_id = storage::get_market_id(&storage_2nd);
            let incentive_1st_id = incentive_v3::get_market_id(&incentive_1st);
            let incentive_2nd_id = incentive_v3::get_market_id(&incentive_2nd);

            std::debug::print(&b"Storage 1st take market_id:");
            std::debug::print(&storage_1st_id);
            std::debug::print(&b"Storage 2nd take market_id:");
            std::debug::print(&storage_2nd_id);
            std::debug::print(&b"Incentive 1st take market_id:");
            std::debug::print(&incentive_1st_id);
            std::debug::print(&b"Incentive 2nd take market_id:");
            std::debug::print(&incentive_2nd_id);

            // take_shared returns in reverse order: market1 first, market0 second
            assert!(storage_1st_id == 1, 0);
            assert!(storage_2nd_id == 0, 1);
            assert!(incentive_1st_id == 1, 2);
            assert!(incentive_2nd_id == 0, 3);

            test_scenario::return_shared(storage_1st);
            test_scenario::return_shared(storage_2nd);
            test_scenario::return_shared(incentive_1st);
            test_scenario::return_shared(incentive_2nd);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Reward funds can be created for each market
    #[test]
    public fun test_verify_reward_fund_market_ids() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // First, check the order of Storage objects
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_1st_take = test_scenario::take_shared<Storage>(&scenario);
            let storage_2nd_take = test_scenario::take_shared<Storage>(&scenario);
            std::debug::print(&b"1st take Storage market_id:");
            std::debug::print(&storage::get_market_id(&storage_1st_take));
            std::debug::print(&b"2nd take Storage market_id:");
            std::debug::print(&storage::get_market_id(&storage_2nd_take));
            test_scenario::return_shared(storage_1st_take);
            test_scenario::return_shared(storage_2nd_take);
        };

        // Setup reward fund for market 0
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(&scenario);
            let storage_1st_take = test_scenario::take_shared<Storage>(&scenario);
            let storage_2nd_take = test_scenario::take_shared<Storage>(&scenario);
            std::debug::print(&b"Creating reward fund - using 2nd take (market_id=");
            std::debug::print(&storage::get_market_id(&storage_2nd_take));
            std::debug::print(&b")");
            manage::create_incentive_v3_reward_fund_with_storage<USDC_TEST>(&incentive_owner_cap, &storage_2nd_take, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage_1st_take);
            test_scenario::return_shared(storage_2nd_take);
            test_scenario::return_to_sender(&scenario, incentive_owner_cap);
        };

        // Setup reward fund for market 1
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(&scenario);
            let storage_1st_take = test_scenario::take_shared<Storage>(&scenario);
            let storage_2nd_take = test_scenario::take_shared<Storage>(&scenario);
            std::debug::print(&b"Creating reward fund - using 1st take (market_id=");
            std::debug::print(&storage::get_market_id(&storage_1st_take));
            std::debug::print(&b")");
            manage::create_incentive_v3_reward_fund_with_storage<USDC_TEST>(&incentive_owner_cap, &storage_1st_take, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage_1st_take);
            test_scenario::return_shared(storage_2nd_take);
            test_scenario::return_to_sender(&scenario, incentive_owner_cap);
        };

        // Check reward fund market IDs
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_market1 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let incentive_market0 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let reward_fund_1 = test_scenario::take_shared<incentive_v3::RewardFund<USDC_TEST>>(&scenario);
            let reward_fund_2 = test_scenario::take_shared<incentive_v3::RewardFund<USDC_TEST>>(&scenario);

            let fund1_market_id = incentive_v3::get_fund_market_id(&reward_fund_1);
            let fund2_market_id = incentive_v3::get_fund_market_id(&reward_fund_2);
            let incentive0_market_id = incentive_v3::get_market_id(&incentive_market0);
            let incentive1_market_id = incentive_v3::get_market_id(&incentive_market1);

            std::debug::print(&b"First reward fund market ID:");
            std::debug::print(&fund1_market_id);
            std::debug::print(&b"Second reward fund market ID:");
            std::debug::print(&fund2_market_id);
            std::debug::print(&b"Incentive 0 market ID:");
            std::debug::print(&incentive0_market_id);
            std::debug::print(&b"Incentive 1 market ID:");
            std::debug::print(&incentive1_market_id);

            test_scenario::return_shared(incentive_market1);
            test_scenario::return_shared(incentive_market0);
            test_scenario::return_shared(reward_fund_1);
            test_scenario::return_shared(reward_fund_2);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 12: create_incentive_pool with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_create_incentive_pool_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Try to create incentive pool: use storage from market 1, incentive from market 0
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(&scenario);
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let incentive_a = test_scenario::take_shared<IncentiveV3>(&scenario);
            let incentive_b = test_scenario::take_shared<IncentiveV3>(&scenario);

            // Identify which is which
            let (storage_market0, storage_market1) = if (storage::get_market_id(&storage_a) == 0) {
                (storage_a, storage_b)
            } else {
                (storage_b, storage_a)
            };

            let (incentive_market0, incentive_market1) = if (incentive_v3::get_market_id(&incentive_a) == 0) {
                (incentive_a, incentive_b)
            } else {
                (incentive_b, incentive_a)
            };

            // This should fail: incentive from market0, storage from market1
            manage::create_incentive_v3_pool<USDC_TEST>(
                &incentive_owner_cap,
                &mut incentive_market0,  // market 0
                &storage_market1,        // market 1 - mismatch!
                0,  // asset_id
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage_market0);
            test_scenario::return_shared(storage_market1);
            test_scenario::return_shared(incentive_market0);
            test_scenario::return_shared(incentive_market1);
            test_scenario::return_to_sender(&scenario, incentive_owner_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 13: get_user_claimable_rewards with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_get_claimable_rewards_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Try to get claimable rewards: use storage from market 1, incentive from market 0
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let incentive_a = test_scenario::take_shared<IncentiveV3>(&scenario);
            let incentive_b = test_scenario::take_shared<IncentiveV3>(&scenario);

            // Identify which is which by market_id
            let storage_0_id = storage::get_market_id(&storage_a);
            let incentive_0_id = incentive_v3::get_market_id(&incentive_a);

            // This should fail: storage from market1, incentive from market0
            if (storage_0_id == 1 && incentive_0_id == 0) {
                let _rewards = incentive_v3::get_user_claimable_rewards(
                    &clock,
                    &mut storage_a,  // market 1
                    &incentive_a,    // market 0 - mismatch!
                    USER1
                );
            } else if (storage_0_id == 0 && incentive_0_id == 1) {
                let _rewards = incentive_v3::get_user_claimable_rewards(
                    &clock,
                    &mut storage_b,  // market 1
                    &incentive_a,    // market 1
                    USER1
                );
            } else {
                let _rewards = incentive_v3::get_user_claimable_rewards(
                    &clock,
                    &mut storage_a,  // market 0
                    &incentive_b,    // market 1 - mismatch!
                    USER1
                );
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(incentive_a);
            test_scenario::return_shared(incentive_b);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 14: create_flash_loan_asset with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_create_flash_loan_asset_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Try to create flash loan asset: config from market 0, storage from market 1
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let config_a = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let config_b = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);

            // Identify which is which by market_id
            let config_0_id = flash_loan::get_market_id(&config_a);
            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            // This should fail: config from market0, storage from market1
            if (config_0_id == 0 && storage_0_id == 1 && pool_0_id == 0) {
                manage::create_flash_loan_asset<USDC_TEST>(
                    &storage_admin_cap,
                    &mut config_a,  // market 0
                    &storage_a,     // market 1 - mismatch!
                    &pool_a,        // market 0
                    0,  // asset_id
                    100,  // rate_to_supplier
                    100,  // rate_to_treasury
                    1000000000,  // maximum
                    0,  // minimum
                    test_scenario::ctx(&mut scenario)
                );
            } else if (config_0_id == 0 && storage_0_id == 0 && pool_0_id == 1) {
                manage::create_flash_loan_asset<USDC_TEST>(
                    &storage_admin_cap,
                    &mut config_a,  // market 0
                    &storage_b,     // market 1 - mismatch!
                    &pool_a,        // market 0
                    0,  // asset_id
                    100,  // rate_to_supplier
                    100,  // rate_to_treasury
                    1000000000,  // maximum
                    0,  // minimum
                    test_scenario::ctx(&mut scenario)
                );
            } else {
                manage::create_flash_loan_asset<USDC_TEST>(
                    &storage_admin_cap,
                    &mut config_b,  // market 0
                    &storage_a,     // market 1 - mismatch!
                    &pool_b,        // market 0
                    0,  // asset_id
                    100,  // rate_to_supplier
                    100,  // rate_to_treasury
                    1000000000,  // maximum
                    0,  // minimum
                    test_scenario::ctx(&mut scenario)
                );
            };

            test_scenario::return_shared(config_a);
            test_scenario::return_shared(config_b);
            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 15: create_flash_loan_asset with wrong pool
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_create_flash_loan_asset_with_wrong_pool() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Try to create flash loan asset: storage from market 0, pool from market 1
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let config_a = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let config_b = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);

            // Identify which is which by market_id
            let config_0_id = flash_loan::get_market_id(&config_a);
            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            // This should fail: storage from market0, pool from market1
            if (config_0_id == 0 && storage_0_id == 0 && pool_0_id == 1) {
                manage::create_flash_loan_asset<USDC_TEST>(
                    &storage_admin_cap,
                    &mut config_a,  // market 0
                    &storage_a,     // market 0
                    &pool_a,        // market 1 - mismatch!
                    0,  // asset_id
                    100,  // rate_to_supplier
                    100,  // rate_to_treasury
                    1000000000,  // maximum
                    0,  // minimum
                    test_scenario::ctx(&mut scenario)
                );
            } else if (config_0_id == 0 && storage_0_id == 1 && pool_0_id == 0) {
                manage::create_flash_loan_asset<USDC_TEST>(
                    &storage_admin_cap,
                    &mut config_a,  // market 0
                    &storage_a,     // market 1
                    &pool_b,        // market 1 - mismatch with storage!
                    0,  // asset_id
                    100,  // rate_to_supplier
                    100,  // rate_to_treasury
                    1000000000,  // maximum
                    0,  // minimum
                    test_scenario::ctx(&mut scenario)
                );
            } else {
                manage::create_flash_loan_asset<USDC_TEST>(
                    &storage_admin_cap,
                    &mut config_b,  // market 0
                    &storage_b,     // market 0
                    &pool_a,        // market 1 - mismatch!
                    0,  // asset_id
                    100,  // rate_to_supplier
                    100,  // rate_to_treasury
                    1000000000,  // maximum
                    0,  // minimum
                    test_scenario::ctx(&mut scenario)
                );
            };

            test_scenario::return_shared(config_a);
            test_scenario::return_shared(config_b);
            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 16: entry_withdraw_v2 with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_withdraw_v2_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Deposit first
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                1000_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Create SuiSystemState for v2 withdraw
        test_scenario::next_tx(&mut scenario, @0x0);
        {
            let validators = vector[
                create_validator_for_testing(VALIDATOR_ADDR, 100, test_scenario::ctx(&mut scenario)),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, test_scenario::ctx(&mut scenario));
        };

        // Try withdraw_v2 with mismatched storage and pool
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 1 && pool_0_id == 0) {
                incentive_v3::entry_withdraw_v2<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 1
                    &mut pool_a,     // market 0 - mismatch!
                    0,
                    500_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
            } else {
                incentive_v3::entry_withdraw_v2<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 0
                    &mut pool_b,     // market 1 - mismatch!
                    0,
                    500_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(system_state);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 17: entry_borrow_v2 with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_borrow_v2_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Deposit first so user can borrow
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                1000_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Create SuiSystemState for v2 borrow
        test_scenario::next_tx(&mut scenario, @0x0);
        {
            let validators = vector[
                create_validator_for_testing(VALIDATOR_ADDR, 100, test_scenario::ctx(&mut scenario)),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, test_scenario::ctx(&mut scenario));
        };

        // Try borrow_v2 with mismatched storage and pool
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 1 && pool_0_id == 0) {
                incentive_v3::entry_borrow_v2<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 1
                    &mut pool_a,     // market 0 - mismatch!
                    0,
                    100_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
            } else {
                incentive_v3::entry_borrow_v2<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 0
                    &mut pool_b,     // market 1 - mismatch!
                    0,
                    100_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(system_state);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 18: entry_liquidation_v2 with wrong debt pool
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_liquidation_v2_with_wrong_debt_pool() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Setup liquidation scenario - User deposits and borrows
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                1000_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_borrow<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                300_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Create SuiSystemState for v2 liquidation
        test_scenario::next_tx(&mut scenario, @0x0);
        {
            let validators = vector[
                create_validator_for_testing(VALIDATOR_ADDR, 100, test_scenario::ctx(&mut scenario)),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, test_scenario::ctx(&mut scenario));
        };

        // Try liquidation_v2 with mismatched debt pool
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let liquidate_coin = coin::mint_for_testing<USDC_TEST>(50_000000, test_scenario::ctx(&mut scenario));
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 0 && pool_0_id == 1) {
                incentive_v3::entry_liquidation_v2<USDC_TEST, USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,      // market 0
                    0,  // debt_asset
                    &mut pool_a,         // market 1 - debt_pool mismatch!
                    liquidate_coin,
                    0,  // collateral_asset
                    &mut pool_b,         // market 0 - collateral_pool
                    USER1,
                    50_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
            } else {
                incentive_v3::entry_liquidation_v2<USDC_TEST, USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_b,      // market 0
                    0,  // debt_asset
                    &mut pool_a,         // market 1 - debt_pool mismatch!
                    liquidate_coin,
                    0,  // collateral_asset
                    &mut pool_b,         // market 0 - collateral_pool
                    USER1,
                    50_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(system_state);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 19: entry_liquidation_v2 with wrong collateral pool
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_liquidation_v2_with_wrong_collateral_pool() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Setup liquidation scenario
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                1000_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_borrow<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                300_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Create SuiSystemState for v2 liquidation
        test_scenario::next_tx(&mut scenario, @0x0);
        {
            let validators = vector[
                create_validator_for_testing(VALIDATOR_ADDR, 100, test_scenario::ctx(&mut scenario)),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, test_scenario::ctx(&mut scenario));
        };

        // Try liquidation_v2 with mismatched collateral pool
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let liquidate_coin = coin::mint_for_testing<USDC_TEST>(50_000000, test_scenario::ctx(&mut scenario));
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 0 && pool_0_id == 0) {
                incentive_v3::entry_liquidation_v2<USDC_TEST, USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,      // market 0
                    0,  // debt_asset
                    &mut pool_a,         // market 0 - debt_pool
                    liquidate_coin,
                    0,  // collateral_asset
                    &mut pool_b,         // market 1 - collateral_pool mismatch!
                    USER1,
                    50_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
            } else {
                incentive_v3::entry_liquidation_v2<USDC_TEST, USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_b,      // market 0
                    0,  // debt_asset
                    &mut pool_b,         // market 0 - debt_pool
                    liquidate_coin,
                    0,  // collateral_asset
                    &mut pool_a,         // market 1 - collateral_pool mismatch!
                    USER1,
                    50_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(system_state);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 20: entry_deposit_on_behalf_of_user with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_deposit_on_behalf_of_user_with_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 1 && pool_0_id == 0) {
                incentive_v3::entry_deposit_on_behalf_of_user<USDC_TEST>(
                    &clock,
                    &mut storage_a,  // market 1
                    &mut pool_a,     // market 0 - mismatch!
                    0,
                    deposit_coin,
                    1000_000000,
                    USER1,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    test_scenario::ctx(&mut scenario)
                );
            } else {
                incentive_v3::entry_deposit_on_behalf_of_user<USDC_TEST>(
                    &clock,
                    &mut storage_a,  // market 0
                    &mut pool_b,     // market 1 - mismatch!
                    0,
                    deposit_coin,
                    1000_000000,
                    USER1,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    test_scenario::ctx(&mut scenario)
                );
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 21: deposit_with_account_cap with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_deposit_with_account_cap_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Create account cap
        test_scenario::next_tx(&mut scenario, USER1);
        let account_cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        // Try deposit with mismatched storage and pool
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 1 && pool_0_id == 0) {
                incentive_v3::deposit_with_account_cap<USDC_TEST>(
                    &clock,
                    &mut storage_a,  // market 1
                    &mut pool_a,     // market 0 - mismatch!
                    0,
                    deposit_coin,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap
                );
            } else {
                incentive_v3::deposit_with_account_cap<USDC_TEST>(
                    &clock,
                    &mut storage_a,  // market 0
                    &mut pool_b,     // market 1 - mismatch!
                    0,
                    deposit_coin,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap
                );
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        account::delete_account_cap_for_testing(account_cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 22: withdraw_with_account_cap with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_withdraw_with_account_cap_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Create account cap
        test_scenario::next_tx(&mut scenario, USER1);
        let account_cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        // Deposit first
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::deposit_with_account_cap<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Try withdraw with mismatched storage and pool
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 1 && pool_0_id == 0) {
                let _balance = incentive_v3::withdraw_with_account_cap<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 1
                    &mut pool_a,     // market 0 - mismatch!
                    0,
                    500_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap
                );
                balance::destroy_for_testing(_balance);
            } else {
                let _balance = incentive_v3::withdraw_with_account_cap<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 0
                    &mut pool_b,     // market 1 - mismatch!
                    0,
                    500_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap
                );
                balance::destroy_for_testing(_balance);
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        account::delete_account_cap_for_testing(account_cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 23: withdraw_with_account_cap_v2 with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_withdraw_with_account_cap_v2_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Create account cap
        test_scenario::next_tx(&mut scenario, USER1);
        let account_cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        // Deposit first
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::deposit_with_account_cap<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Create SuiSystemState for v2 withdraw
        test_scenario::next_tx(&mut scenario, @0x0);
        {
            let validators = vector[
                create_validator_for_testing(VALIDATOR_ADDR, 100, test_scenario::ctx(&mut scenario)),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, test_scenario::ctx(&mut scenario));
        };

        // Try withdraw_v2 with mismatched storage and pool
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 1 && pool_0_id == 0) {
                let _balance = incentive_v3::withdraw_with_account_cap_v2<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 1
                    &mut pool_a,     // market 0 - mismatch!
                    0,
                    500_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
                balance::destroy_for_testing(_balance);
            } else {
                let _balance = incentive_v3::withdraw_with_account_cap_v2<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 0
                    &mut pool_b,     // market 1 - mismatch!
                    0,
                    500_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
                balance::destroy_for_testing(_balance);
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        account::delete_account_cap_for_testing(account_cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 24: borrow_with_account_cap with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_borrow_with_account_cap_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Create account cap
        test_scenario::next_tx(&mut scenario, USER1);
        let account_cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        // Deposit first so account can borrow
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::deposit_with_account_cap<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Try borrow with mismatched storage and pool
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 1 && pool_0_id == 0) {
                let _balance = incentive_v3::borrow_with_account_cap<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 1
                    &mut pool_a,     // market 0 - mismatch!
                    0,
                    100_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap
                );
                balance::destroy_for_testing(_balance);
            } else {
                let _balance = incentive_v3::borrow_with_account_cap<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 0
                    &mut pool_b,     // market 1 - mismatch!
                    0,
                    100_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap
                );
                balance::destroy_for_testing(_balance);
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        account::delete_account_cap_for_testing(account_cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 25: borrow_with_account_cap_v2 with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_borrow_with_account_cap_v2_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Create account cap
        test_scenario::next_tx(&mut scenario, USER1);
        let account_cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        // Deposit first so account can borrow
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::deposit_with_account_cap<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Create SuiSystemState for v2 borrow
        test_scenario::next_tx(&mut scenario, @0x0);
        {
            let validators = vector[
                create_validator_for_testing(VALIDATOR_ADDR, 100, test_scenario::ctx(&mut scenario)),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, test_scenario::ctx(&mut scenario));
        };

        // Try borrow_v2 with mismatched storage and pool
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 1 && pool_0_id == 0) {
                let _balance = incentive_v3::borrow_with_account_cap_v2<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 1
                    &mut pool_a,     // market 0 - mismatch!
                    0,
                    100_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
                balance::destroy_for_testing(_balance);
            } else {
                let _balance = incentive_v3::borrow_with_account_cap_v2<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 0
                    &mut pool_b,     // market 1 - mismatch!
                    0,
                    100_000000,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap,
                    &mut system_state,
                    test_scenario::ctx(&mut scenario)
                );
                balance::destroy_for_testing(_balance);
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        account::delete_account_cap_for_testing(account_cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 26: repay_with_account_cap with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_repay_with_account_cap_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // Create account cap
        test_scenario::next_tx(&mut scenario, USER1);
        let account_cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        // Deposit and borrow first
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::deposit_with_account_cap<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let _balance = incentive_v3::borrow_with_account_cap<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                100_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );
            balance::destroy_for_testing(_balance);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Try repay with mismatched storage and pool
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let repay_coin = coin::mint_for_testing<USDC_TEST>(50_000000, test_scenario::ctx(&mut scenario));
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 1 && pool_0_id == 0) {
                let _balance = incentive_v3::repay_with_account_cap<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 1
                    &mut pool_a,     // market 0 - mismatch!
                    0,
                    repay_coin,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap
                );
                balance::destroy_for_testing(_balance);
            } else {
                let _balance = incentive_v3::repay_with_account_cap<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 0
                    &mut pool_b,     // market 1 - mismatch!
                    0,
                    repay_coin,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    &account_cap
                );
                balance::destroy_for_testing(_balance);
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        account::delete_account_cap_for_testing(account_cap);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Test 27: entry_repay_on_behalf_of_user with wrong storage
    #[test]
    #[expected_failure(abort_code = 3100)]
    public fun test_repay_on_behalf_of_user_wrong_storage() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        setup_two_markets_with_usdc(&mut scenario, &clock);

        // USER1 deposits and borrows first
        test_scenario::next_tx(&mut scenario, USER1);
        {
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                1000_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        test_scenario::next_tx(&mut scenario, USER1);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            incentive_v3::entry_borrow<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                100_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // OWNER tries to repay on behalf of USER1 with mismatched storage and pool
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let repay_coin = coin::mint_for_testing<USDC_TEST>(50_000000, test_scenario::ctx(&mut scenario));
            let storage_a = test_scenario::take_shared<Storage>(&scenario);
            let storage_b = test_scenario::take_shared<Storage>(&scenario);
            let pool_a = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let pool_b = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let storage_0_id = storage::get_market_id(&storage_a);
            let pool_0_id = pool::get_market_id(&pool_a);

            if (storage_0_id == 1 && pool_0_id == 0) {
                incentive_v3::entry_repay_on_behalf_of_user<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 1
                    &mut pool_a,     // market 0 - mismatch!
                    0,
                    repay_coin,
                    50_000000,
                    USER1,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    test_scenario::ctx(&mut scenario)
                );
            } else {
                incentive_v3::entry_repay_on_behalf_of_user<USDC_TEST>(
                    &clock,
                    &price_oracle,
                    &mut storage_a,  // market 0
                    &mut pool_b,     // market 1 - mismatch!
                    0,
                    repay_coin,
                    50_000000,
                    USER1,
                    &mut incentive_v2,
                    &mut incentive_v3,
                    test_scenario::ctx(&mut scenario)
                );
            };

            test_scenario::return_shared(storage_a);
            test_scenario::return_shared(storage_b);
            test_scenario::return_shared(pool_a);
            test_scenario::return_shared(pool_b);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
