#[test_only]
module lending_core::multi_market_tests {
    use std::vector;
    use std::ascii::{String};
    use sui::test_scenario::{Self};
    use sui::clock::{Self};
    use sui::coin;
    use sui::balance;
    use sui::sui::SUI;
    use lending_core::storage::{Self, Storage, StorageAdminCap};
    use lending_core::manage;
    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::lending;
    use lending_core::incentive;
    use lending_core::incentive_v3_util;
    use lending_core::logic;
    use lending_core::incentive_v2::{Self, Incentive as IncentiveV2, OwnerCap as IncentiveOwnerCap};
    use lending_core::incentive_v3::{Self, Incentive, RewardFund};
    use lending_core::usdc_test::USDC_TEST;
    use oracle::oracle::{Self, PriceOracle, OracleAdminCap, OracleFeederCap};
    use sui_system::sui_system::{SuiSystemState};
    use sui_system::governance_test_utils::{
        create_validator_for_testing,
        create_sui_system_state_for_testing,
        advance_epoch
    };

    const ADMIN: address = @0xAD;
    const USER: address = @0x123;
    const LIQUIDATOR: address = @0x456;

    fun setup_incentive_v2(scenario: &mut test_scenario::Scenario) {
        test_scenario::next_tx(scenario, ADMIN);
        {
            let storage_owner_cap = test_scenario::take_from_sender<storage::OwnerCap>(scenario);
            incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, storage_owner_cap);
        };
        test_scenario::next_tx(scenario, ADMIN);
        {
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(scenario);
            incentive_v2::create_incentive(&incentive_owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, incentive_owner_cap);
        };
    }

    fun setup_reserve_for_test(
        storage_admin_cap: &StorageAdminCap,
        pool_admin_cap: &PoolAdminCap,
        clock: &clock::Clock,
        storage: &mut Storage,
        scenario: &mut test_scenario::Scenario
    ) {
        let supply_cap = 10000000000000000000000000000000000000000000000; // 10^45
        let borrow_cap = 900000000000000000000000000; // 0.9 RAY
        storage::init_reserve_without_metadata_for_testing<SUI>(
            storage_admin_cap, pool_admin_cap, clock, storage,
            0, false, 
            supply_cap,
            borrow_cap,
            0, 
            500000000000000000000000000, // optimal_utilization: 0.5 RAY
            128000000000000000000000000, // multiplier
            3000000000000000000000000000, // jump_rate_multiplier
            200000000000000000000000000, // reserve_factor
            600000000000000000000000000, // ltv: 0.6 RAY
            100000000000000000000000000, // treasury_factor
            350000000000000000000000000, // liquidation_ratio
            50000000000000000000000000, // liquidation_bonus
            850000000000000000000000000, // liquidation_threshold
            9,
            test_scenario::ctx(scenario)
        );
    }

    fun setup_usdc_reserve_for_test(
        storage_admin_cap: &StorageAdminCap,
        pool_admin_cap: &PoolAdminCap,
        clock: &clock::Clock,
        storage: &mut Storage,
        scenario: &mut test_scenario::Scenario
    ) {
        let supply_cap = 10000000000000000000000000000000000000000000000;
        let borrow_cap = 900000000000000000000000000;
        storage::init_reserve_without_metadata_for_testing<USDC_TEST>(
            storage_admin_cap, pool_admin_cap, clock, storage,
            1, // oracle_id
            false, 
            supply_cap,
            borrow_cap,
            0, 
            500000000000000000000000000, 
            128000000000000000000000000, 
            3000000000000000000000000000, 
            200000000000000000000000000, 
            600000000000000000000000000, // ltv
            100000000000000000000000000, // treasury_factor
            350000000000000000000000000, // liquidation_ratio
            50000000000000000000000000, // liquidation_bonus
            850000000000000000000000000, // liquidation_threshold
            6,
            test_scenario::ctx(scenario)
        );
    }

    #[test]
    fun test_market_creation_increment() {
        let scenario = test_scenario::begin(ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            let (m0, m1) = if (storage::get_market_id(&s1) == 0) (s1, s2) else (s2, s1);
            assert!(storage::get_market_id(&m0) == 0, 1);
            assert!(storage::get_market_id(&m1) == 1, 2);

            manage::create_new_market(&storage_admin_cap, &mut m0, test_scenario::ctx(&mut scenario));

            test_scenario::return_shared(m0);
            test_scenario::return_shared(m1);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let s3 = test_scenario::take_shared<Storage>(&scenario);
            
            let id1 = storage::get_market_id(&s1);
            let id2 = storage::get_market_id(&s2);
            let id3 = storage::get_market_id(&s3);

            let ids = vector[id1, id2, id3];
            assert!(vector::contains(&ids, &0), 3);
            assert!(vector::contains(&ids, &1), 4);
            assert!(vector::contains(&ids, &2), 5);

            test_scenario::return_shared(s1);
            test_scenario::return_shared(s2);
            test_scenario::return_shared(s3);
        };
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1508)] // error::invalid_function_call()
    fun test_only_main_market_can_create() {
        let scenario = test_scenario::begin(ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            
            let (m1, other) = if (storage::get_market_id(&s1) != 0) (s1, s2) else (s2, s1);
            
            manage::create_new_market(&storage_admin_cap, &mut m1, test_scenario::ctx(&mut scenario));

            test_scenario::return_shared(m1);
            test_scenario::return_shared(other);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
    }

    #[test]
    fun test_balance_and_pause_isolation() {
        let scenario = test_scenario::begin(ADMIN);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            
            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut storage, &mut scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let owner_cap = test_scenario::take_from_sender<storage::OwnerCap>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            
            let (m0, m1) = if (storage::get_market_id(&s1) == 0) (s1, s2) else (s2, s1);

            // Setup Reserve 0 in M1 too
            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut m1, &mut scenario);

            storage::increase_supply_balance_for_testing(&mut m0, 0, USER, 100);
            let (bal0, _) = storage::get_user_balance(&mut m0, 0, USER);
            let (bal1, _) = storage::get_user_balance(&mut m1, 0, USER);
            assert!(bal0 == 100, 0);
            assert!(bal1 == 0, 1);

            storage::set_pause(&owner_cap, &mut m0, true);
            assert!(storage::pause(&m0) == true, 2);
            assert!(storage::pause(&m1) == false, 3);

            test_scenario::return_shared(m0);
            test_scenario::return_shared(m1);
            test_scenario::return_to_sender(&scenario, owner_cap);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_verify_market_storage_pool_mismatch() {
        let scenario = test_scenario::begin(ADMIN);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            // Create pool for Market 0
            pool::create_pool_with_market_id_for_testing<SUI>(&pool_admin_cap, 9, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        // Attempt Cross-Market Deposit: Storage(M1) + Pool(M0)
        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let p0 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            let sui_coin = coin::mint_for_testing<SUI>(100, test_scenario::ctx(&mut scenario));
            // m1_storage (Market 1) and p0 (Market 0) mismatch
            lending::verify_market_storage_pool(&m1_storage, &p0);
            
            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(p0);
            coin::burn_for_testing(sui_coin);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_verify_market_storage_incentive_mismatch() {
        let scenario = test_scenario::begin(ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            // incentive was initialized with Market 0 in init_for_testing
            // m1_storage (Market 1) and incentive (Market 0) mismatch
            incentive_v3::verify_market_storage_incentive(&m1_storage, &incentive);
            
            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(incentive);
        };
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_verify_market_incentive_funds_mismatch() {
        let scenario = test_scenario::begin(ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage_owner_cap = test_scenario::take_from_sender<storage::OwnerCap>(&scenario);
            lending_core::incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, storage_owner_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let incentive_owner_cap = test_scenario::take_from_sender<lending_core::incentive_v2::OwnerCap>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            // Create RewardFund for Market 1
            manage::create_incentive_v3_reward_fund_with_storage<SUI>(&incentive_owner_cap, &m1_storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_to_sender(&scenario, incentive_owner_cap);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let reward_fund = test_scenario::take_shared<RewardFund<SUI>>(&scenario);
            
            // incentive is Market 0, reward_fund is Market 1 - mismatch
            incentive_v3::verify_market_incentive_funds(&incentive, &reward_fund);
            
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(reward_fund);
        };
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_verify_market_flash_loan_config_pool_mismatch() {
        let scenario = test_scenario::begin(ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            // Create FlashLoan Config for Market 1
            lending_core::flash_loan::create_config_with_market_id_for_testing(&m1_storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            // Create pool for Market 0
            pool::create_pool_with_market_id_for_testing<SUI>(&pool_admin_cap, 9, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let flash_config = test_scenario::take_shared<lending_core::flash_loan::Config>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            
            // flash_config is Market 1, pool is Market 0 - mismatch
            lending::verify_market_flash_loan_config_pool(&flash_config, &pool);
            
            test_scenario::return_shared(flash_config);
            test_scenario::return_shared(pool);
        };
        test_scenario::end(scenario);
    }

    #[test]
    fun test_borrow_weight_isolation() {
        let scenario = test_scenario::begin(ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let (m0, m1) = if (storage::get_market_id(&s1) == 0) (s1, s2) else (s2, s1);

            manage::set_borrow_weight(&storage_admin_cap, &mut m0, 0, 20000); // 200%
            
            assert!(storage::get_borrow_weight(&m0, 0) == 20000, 8);
            assert!(storage::get_borrow_weight(&m1, 0) == 10000, 9); 

            test_scenario::return_shared(m0);
            test_scenario::return_shared(m1);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_manage_create_flash_loan_asset_mismatch() {
        let scenario = test_scenario::begin(ADMIN);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            // Create Market 1
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            // Create FlashLoan Config for Market 1
            lending_core::flash_loan::create_config_with_market_id_for_testing(&m1_storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            // Create pool for Market 0
            pool::create_pool_with_market_id_for_testing<SUI>(&pool_admin_cap, 9, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let flash_config = test_scenario::take_shared<lending_core::flash_loan::Config>(&scenario);
            let p0 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            
            // Setup Reserve 0 in Market 1 to avoid reserve check failure
            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut m1_storage, &mut scenario);
            
            // config is M1, storage is M1, but pool is M0 - mismatch
            manage::create_flash_loan_asset<SUI>(
                &storage_admin_cap,
                &mut flash_config,
                &m1_storage,
                &p0,
                0, // asset_id
                10, // rate_to_supplier
                10, // rate_to_treasury
                1000, // maximum
                1, // minimum
                test_scenario::ctx(&mut scenario)
            );
            
            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(flash_config);
            test_scenario::return_shared(p0);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_shared_oracle_impact() {
        let scenario = test_scenario::begin(ADMIN);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            
            // Setup Market 0
            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut storage, &mut scenario);
            // Create Market 1
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m0, m1) = if (storage::get_market_id(&s1) == 0) (s1, s2) else (s2, s1);

            // Setup Reserve 0 in Market 1
            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut m1, &mut scenario);

            // Deposit 100 SUI (100 * 10^9) in both markets
            storage::increase_supply_balance_for_testing(&mut m0, 0, USER, 100000000000); 
            storage::increase_supply_balance_for_testing(&mut m1, 0, USER, 100000000000);

            test_scenario::return_shared(m0);
            test_scenario::return_shared(m1);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        // Set Price to $1.00 and check both markets
        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);
            let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m0, m1) = if (storage::get_market_id(&s1) == 0) (s1, s2) else (s2, s1);

            // Set SUI price to $1.00 (Oracle ID 0, price 10^8, 8 decimals)
            oracle::register_token_price(&oracle_cap, &clock, &mut oracle, 0, 100000000, 8);

            // Check value in both markets
            let val0 = logic::user_collateral_value(&clock, &oracle, &mut m0, 0, USER);
            let val1 = logic::user_collateral_value(&clock, &oracle, &mut m1, 0, USER);
            
            // 100 SUI * $1.00 = $100.00
            // Value is in token decimals (9 for SUI), so 100 * 10^9 = 100,000,000,000
            assert!(val0 == 100000000000, 1);
            assert!(val1 == 100000000000, 2);

            // Change Price to $2.00 using update_token_price
            oracle::update_token_price_for_testing(&feeder_cap, &clock, &mut oracle, 0, 200000000);

            // Check value again - both should double
            let val0_new = logic::user_collateral_value(&clock, &oracle, &mut m0, 0, USER);
            let val1_new = logic::user_collateral_value(&clock, &oracle, &mut m1, 0, USER);
            
            assert!(val0_new == 200000000000, 3);
            assert!(val1_new == 200000000000, 4);

            test_scenario::return_shared(m0);
            test_scenario::return_shared(m1);
            test_scenario::return_shared(oracle);
            test_scenario::return_to_sender(&scenario, oracle_cap);
            test_scenario::return_to_sender(&scenario, feeder_cap);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_claim_reward_mismatch_integration() {
        let scenario = test_scenario::begin(ADMIN);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage_owner_cap = test_scenario::take_from_sender<storage::OwnerCap>(&scenario);
            lending_core::incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, storage_owner_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let incentive_owner_cap = test_scenario::take_from_sender<lending_core::incentive_v2::OwnerCap>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            // Create RewardFund for Market 1
            manage::create_incentive_v3_reward_fund_with_storage<SUI>(&incentive_owner_cap, &m1_storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_to_sender(&scenario, incentive_owner_cap);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let funds = test_scenario::take_shared<RewardFund<SUI>>(&scenario);
            
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);

            // INTEGRATION CALL: incentive(M0) + reward_fund(M1)
            // Internally calls verify_market_incentive_funds
            let b = incentive_v3::claim_reward<SUI>(
                &clock,
                &mut incentive,
                &mut m1_storage,
                &mut funds,
                vector::empty(),
                vector::empty(),
                test_scenario::ctx(&mut scenario)
            );
            balance::destroy_zero(b);

            test_scenario::return_shared(incentive);
            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(funds);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // =========================================================================
    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_deposit_mismatch_integration() {
        let scenario = test_scenario::begin(ADMIN);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            
            // Setup Reserve 0 in Market 0
            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut storage, &mut scenario);
            // Create Market 1
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            // Create Pool for Market 0
            pool::create_pool_with_market_id_for_testing<SUI>(&pool_admin_cap, 9, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let p0 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            let sui_coin = coin::from_balance(balance::zero<SUI>(), test_scenario::ctx(&mut scenario));

            // INTEGRATION CALL: Market 1 Storage + Market 0 Pool
            incentive_v3::entry_deposit<SUI>(
                &clock,
                &mut m1_storage,
                &mut p0,
                0, // asset_id
                sui_coin,
                0, // amount
                &mut incentive_v2,
                &mut incentive,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(p0);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_borrow_mismatch_integration() {
        let scenario = test_scenario::begin(@0x0);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let ctx = test_scenario::ctx(&mut scenario);
            let validators = vector[
                create_validator_for_testing(@0x1, 100, ctx),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            
            // Create Market 1
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            // Create Pool for Market 1
            pool::create_pool_with_market_id_for_testing<SUI>(&pool_admin_cap, 9, 1, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let p1 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let oracle_obj = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            
            let (_m1_storage, m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);

            // INTEGRATION CALL: Market 0 Storage + Market 1 Pool
            incentive_v3::entry_borrow_v2<SUI>(
                &clock,
                &oracle_obj,
                &mut m0_storage,
                &mut p1,
                0, // asset_id
                50,
                &mut incentive_v2,
                &mut incentive,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m0_storage);
            test_scenario::return_shared(_m1_storage);
            test_scenario::return_shared(p1);
            test_scenario::return_shared(oracle_obj);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_withdraw_mismatch_integration() {
        let scenario = test_scenario::begin(@0x0);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let ctx = test_scenario::ctx(&mut scenario);
            let validators = vector[
                create_validator_for_testing(@0x1, 100, ctx),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            
            // Create Market 1
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            // Create Pool for Market 0
            pool::create_pool_with_market_id_for_testing<SUI>(&pool_admin_cap, 9, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let p0 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let oracle_obj = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);

            // INTEGRATION CALL: Market 1 Storage + Market 0 Pool
            incentive_v3::entry_withdraw_v2<SUI>(
                &clock,
                &oracle_obj,
                &mut m1_storage,
                &mut p0,
                0, // asset_id
                0, // amount
                &mut incentive_v2,
                &mut incentive,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(p0);
            test_scenario::return_shared(oracle_obj);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_repay_mismatch_integration() {
        let scenario = test_scenario::begin(ADMIN);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            
            // Create Market 1
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            // Create Pool for Market 0
            pool::create_pool_with_market_id_for_testing<SUI>(&pool_admin_cap, 9, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let p0 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let oracle_obj = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            let sui_coin = coin::from_balance(balance::zero<SUI>(), test_scenario::ctx(&mut scenario));

            // INTEGRATION CALL: Market 1 Storage + Market 0 Pool
            incentive_v3::entry_repay<SUI>(
                &clock,
                &oracle_obj,
                &mut m1_storage,
                &mut p0,
                0, // asset_id
                sui_coin,
                0, // amount
                &mut incentive_v2,
                &mut incentive,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(p0);
            test_scenario::return_shared(oracle_obj);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_liquidation_v2_debt_pool_mismatch_integration() {
        let scenario = test_scenario::begin(@0x0);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let ctx = test_scenario::ctx(&mut scenario);
            let validators = vector[
                create_validator_for_testing(@0x1, 100, ctx),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            
            // Create Market 1
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            // Create Pool for Market 0
            pool::create_pool_with_market_id_for_testing<SUI>(&pool_admin_cap, 9, 0, test_scenario::ctx(&mut scenario));
            pool::create_pool_with_market_id_for_testing<USDC_TEST>(&pool_admin_cap, 6, 0, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let debt_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let collateral_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let oracle_obj = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            let debt_coin = coin::from_balance(balance::zero<SUI>(), test_scenario::ctx(&mut scenario));

            // INTEGRATION CALL: Market 1 Storage + Market 0 Debt Pool - mismatch
            incentive_v3::entry_liquidation_v2<SUI, USDC_TEST>(
                &clock,
                &oracle_obj,
                &mut m1_storage,
                0, // debt_asset
                &mut debt_pool,
                debt_coin,
                1, // collateral_asset
                &mut collateral_pool,
                @0x1,
                0,
                &mut incentive_v2,
                &mut incentive,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(debt_pool);
            test_scenario::return_shared(collateral_pool);
            test_scenario::return_shared(oracle_obj);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 3100)] // error::unmatched_market_id()
    fun test_liquidation_v2_collateral_pool_mismatch_integration() {
        let scenario = test_scenario::begin(@0x0);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let ctx = test_scenario::ctx(&mut scenario);
            let validators = vector[
                create_validator_for_testing(@0x1, 100, ctx),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            
            // Create Market 1
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            // Debt Pool in Market 0, Collateral Pool in Market 1
            pool::create_pool_with_market_id_for_testing<SUI>(&pool_admin_cap, 9, 0, test_scenario::ctx(&mut scenario));
            pool::create_pool_with_market_id_for_testing<USDC_TEST>(&pool_admin_cap, 6, 1, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let debt_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let collateral_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let oracle_obj = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            
            let (_m1_storage, m0_storage) = if (storage::get_market_id(&s1) == 0) (s1, s2) else (s2, s1);
            let debt_coin = coin::from_balance(balance::zero<SUI>(), test_scenario::ctx(&mut scenario));

            // INTEGRATION CALL: Market 0 Storage + Market 0 Debt Pool + Market 1 Collateral Pool - mismatch on collateral_pool
            incentive_v3::entry_liquidation_v2<SUI, USDC_TEST>(
                &clock,
                &oracle_obj,
                &mut m0_storage,
                0, // debt_asset
                &mut debt_pool,
                debt_coin,
                1, // collateral_asset
                &mut collateral_pool,
                @0x1,
                0,
                &mut incentive_v2,
                &mut incentive,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m0_storage);
            test_scenario::return_shared(_m1_storage);
            test_scenario::return_shared(debt_pool);
            test_scenario::return_shared(collateral_pool);
            test_scenario::return_shared(oracle_obj);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // Successful Match Integration Tests (Normal Protocol Flow)
    // =========================================================================

    #[test]
    fun test_deposit_match_success() {
        let scenario = test_scenario::begin(ADMIN);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut storage, &mut scenario);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        let amount = 10 * 1000000000; // 10 SUI
        incentive_v3_util::user_deposit<SUI>(&mut scenario, USER, 0, amount, &clock);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (supply, _) = storage::get_user_balance(&mut storage, 0, USER);
            assert!(supply == (amount as u256), 0);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_borrow_match_success() {
        let scenario = test_scenario::begin(@0x0);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let ctx = test_scenario::ctx(&mut scenario);
            let validators = vector[create_validator_for_testing(@0x1, 100, ctx)];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);

            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut storage, &mut scenario);
            oracle::register_token_price(&oracle_cap, &clock, &mut oracle, 0, 100000000, 8); // $1.00

            test_scenario::return_shared(storage);
            test_scenario::return_shared(oracle);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
            test_scenario::return_to_sender(&scenario, oracle_cap);
        };

        // ADMIN deposits liquidity first
        incentive_v3_util::user_deposit<SUI>(&mut scenario, ADMIN, 0, 100 * 1000000000, &clock);

        // USER deposits collateral
        incentive_v3_util::user_deposit<SUI>(&mut scenario, USER, 0, 10 * 1000000000, &clock);

        // USER borrows
        incentive_v3_util::user_borrow_v2<SUI>(&mut scenario, USER, 0, 2 * 1000000000, &clock);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (_, borrow) = storage::get_user_balance(&mut storage, 0, USER);
            assert!(borrow > 0, 1);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_withdraw_match_success() {
        let scenario = test_scenario::begin(@0x0);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let ctx = test_scenario::ctx(&mut scenario);
            let validators = vector[create_validator_for_testing(@0x1, 100, ctx)];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);

            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut storage, &mut scenario);
            oracle::register_token_price(&oracle_cap, &clock, &mut oracle, 0, 100000000, 8);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(oracle);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
            test_scenario::return_to_sender(&scenario, oracle_cap);
        };

        incentive_v3_util::user_deposit<SUI>(&mut scenario, USER, 0, 10 * 1000000000, &clock);
        incentive_v3_util::user_withdraw_v2<SUI>(&mut scenario, USER, 0, 5 * 1000000000, &clock);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (supply, _) = storage::get_user_balance(&mut storage, 0, USER);
            assert!(supply == 5 * 1000000000, 2);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_repay_match_success() {
        let scenario = test_scenario::begin(@0x0);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let ctx = test_scenario::ctx(&mut scenario);
            let validators = vector[create_validator_for_testing(@0x1, 100, ctx)];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);

            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut storage, &mut scenario);
            oracle::register_token_price(&oracle_cap, &clock, &mut oracle, 0, 100000000, 8);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(oracle);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
            test_scenario::return_to_sender(&scenario, oracle_cap);
        };

        incentive_v3_util::user_deposit<SUI>(&mut scenario, ADMIN, 0, 100 * 1000000000, &clock);
        incentive_v3_util::user_deposit<SUI>(&mut scenario, USER, 0, 10 * 1000000000, &clock);
        incentive_v3_util::user_borrow_v2<SUI>(&mut scenario, USER, 0, 2 * 1000000000, &clock);
        incentive_v3_util::user_repay<SUI>(&mut scenario, USER, 0, 1 * 1000000000, &clock);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (_, borrow) = storage::get_user_balance(&mut storage, 0, USER);
            assert!(borrow >= 1000000000 && borrow < 1100000000, 3);
            test_scenario::return_shared(storage);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_liquidation_v2_match_success() {
        let scenario = test_scenario::begin(@0x0);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let ctx = test_scenario::ctx(&mut scenario);
            let validators = vector[create_validator_for_testing(@0x1, 100, ctx)];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);

            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut storage, &mut scenario);
            setup_usdc_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut storage, &mut scenario);
            
            oracle::register_token_price(&oracle_cap, &clock, &mut oracle, 0, 100000000, 8);
            oracle::register_token_price(&oracle_cap, &clock, &mut oracle, 1, 100000000, 8);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(oracle);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
            test_scenario::return_to_sender(&scenario, oracle_cap);
        };

        incentive_v3_util::user_deposit<USDC_TEST>(&mut scenario, ADMIN, 1, 1000 * 1000000, &clock);
        incentive_v3_util::user_deposit<SUI>(&mut scenario, USER, 0, 100 * 1000000000, &clock);
        incentive_v3_util::user_borrow_v2<USDC_TEST>(&mut scenario, USER, 1, 50 * 1000000, &clock);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            oracle::update_token_price_for_testing(&feeder_cap, &clock, &mut oracle, 0, 50000000); // SUI drops to $0.50
            test_scenario::return_shared(oracle);
            test_scenario::return_to_sender(&scenario, feeder_cap);
        };

        // Capture borrow balance before liquidation and perform liquidation
        test_scenario::next_tx(&mut scenario, LIQUIDATOR);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (_, borrow_before) = storage::get_user_balance(&mut storage, 1, USER);
            
            let debt_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let collateral_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let incentive_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            
            let repay_amount = 10 * 1000000;
            let usdc_coin = coin::mint_for_testing<USDC_TEST>(repay_amount, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_liquidation_v2<USDC_TEST, SUI>(
                &clock, &oracle, &mut storage, 1, &mut debt_pool, usdc_coin, 0, &mut collateral_pool, USER, repay_amount, &mut incentive_v2, &mut incentive, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            let (_, borrow_after) = storage::get_user_balance(&mut storage, 1, USER);
            assert!(borrow_after < borrow_before, 4);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(debt_pool);
            test_scenario::return_shared(collateral_pool);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    fun test_new_market_integration_success() {
        let scenario = test_scenario::begin(@0x0);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            let ctx = test_scenario::ctx(&mut scenario);
            let validators = vector[create_validator_for_testing(@0x1, 100, ctx)];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };
        advance_epoch(&mut scenario);

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
            pool::init_for_testing(test_scenario::ctx(&mut scenario));
            oracle::init_for_testing(test_scenario::ctx(&mut scenario));
            incentive_v3::init_for_testing(test_scenario::ctx(&mut scenario));
        };
        setup_incentive_v2(&mut scenario);

        // 1. Create Market 1
        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            manage::create_new_market(&storage_admin_cap, &mut storage, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        // 2. Setup Market 1 Pools & Reserves
        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            // Market 1 pools
            pool::create_pool_with_market_id_for_testing<SUI>(&pool_admin_cap, 9, 1, test_scenario::ctx(&mut scenario));
            pool::create_pool_with_market_id_for_testing<USDC_TEST>(&pool_admin_cap, 6, 1, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
        };

        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);

            setup_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut m1_storage, &mut scenario);
            setup_usdc_reserve_for_test(&storage_admin_cap, &pool_admin_cap, &clock, &mut m1_storage, &mut scenario);
            
            oracle::register_token_price(&oracle_cap, &clock, &mut oracle, 0, 100000000, 8); // SUI $1
            oracle::register_token_price(&oracle_cap, &clock, &mut oracle, 1, 100000000, 8); // USDC $1

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(oracle);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_to_sender(&scenario, pool_admin_cap);
            test_scenario::return_to_sender(&scenario, oracle_cap);
        };

        // 3. Setup Incentive V3 for Market 1
        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            let incentive_owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(&scenario);
            manage::create_incentive_v3_with_storage(&incentive_owner_cap, &m1_storage, test_scenario::ctx(&mut scenario));
            
            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_to_sender(&scenario, incentive_owner_cap);
        };

        // 4. USER Operations on Market 1
        // Deposit
        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            let p1 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let p2 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let (m1_sui_pool, _m0_sui_pool) = if (pool::get_market_id(&p1) == 1) (p1, p2) else (p2, p1);

            let inc_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let i1 = test_scenario::take_shared<Incentive>(&scenario);
            let i2 = test_scenario::take_shared<Incentive>(&scenario);
            let (inc_v3, _m0_inc_v3) = if (incentive_v3::get_market_id(&i1) == 1) (i1, i2) else (i2, i1);
            
            let deposit_amount = 100 * 1000000000;
            let deposit_coin = coin::mint_for_testing<SUI>(deposit_amount, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<SUI>(
                &clock, &mut m1_storage, &mut m1_sui_pool, 0, deposit_coin, deposit_amount, &mut inc_v2, &mut inc_v3, test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(m1_sui_pool);
            test_scenario::return_shared(_m0_sui_pool);
            test_scenario::return_shared(inc_v2);
            test_scenario::return_shared(inc_v3);
            test_scenario::return_shared(_m0_inc_v3);
        };

        // ADMIN provides USDC liquidity to Market 1
        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            let p1 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let p2 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let (m1_usdc_pool, _m0_usdc_pool) = if (pool::get_market_id(&p1) == 1) (p1, p2) else (p2, p1);

            let inc_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let i1 = test_scenario::take_shared<Incentive>(&scenario);
            let i2 = test_scenario::take_shared<Incentive>(&scenario);
            let (inc_v3, _m0_inc_v3) = if (incentive_v3::get_market_id(&i1) == 1) (i1, i2) else (i2, i1);
            
            let deposit_amount = 1000 * 1000000;
            let deposit_coin = coin::mint_for_testing<USDC_TEST>(deposit_amount, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock, &mut m1_storage, &mut m1_usdc_pool, 1, deposit_coin, deposit_amount, &mut inc_v2, &mut inc_v3, test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(m1_usdc_pool);
            test_scenario::return_shared(_m0_usdc_pool);
            test_scenario::return_shared(inc_v2);
            test_scenario::return_shared(inc_v3);
            test_scenario::return_shared(_m0_inc_v3);
        };

        // Borrow USDC on Market 1
        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            let p1 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let p2 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let (m1_usdc_pool, _m0_usdc_pool) = if (pool::get_market_id(&p1) == 1) (p1, p2) else (p2, p1);

            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let inc_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let i1 = test_scenario::take_shared<Incentive>(&scenario);
            let i2 = test_scenario::take_shared<Incentive>(&scenario);
            let (inc_v3, _m0_inc_v3) = if (incentive_v3::get_market_id(&i1) == 1) (i1, i2) else (i2, i1);
            
            let borrow_amount = 50 * 1000000;
            incentive_v3::entry_borrow_v2<USDC_TEST>(
                &clock, &oracle, &mut m1_storage, &mut m1_usdc_pool, 1, borrow_amount, &mut inc_v2, &mut inc_v3, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(m1_usdc_pool);
            test_scenario::return_shared(_m0_usdc_pool);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(inc_v2);
            test_scenario::return_shared(inc_v3);
            test_scenario::return_shared(_m0_inc_v3);
        };

        // Repay USDC on Market 1
        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            let p1 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let p2 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let (m1_usdc_pool, _m0_usdc_pool) = if (pool::get_market_id(&p1) == 1) (p1, p2) else (p2, p1);

            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let inc_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let i1 = test_scenario::take_shared<Incentive>(&scenario);
            let i2 = test_scenario::take_shared<Incentive>(&scenario);
            let (inc_v3, _m0_inc_v3) = if (incentive_v3::get_market_id(&i1) == 1) (i1, i2) else (i2, i1);
            
            let repay_amount = 10 * 1000000;
            let repay_coin = coin::mint_for_testing<USDC_TEST>(repay_amount, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_repay<USDC_TEST>(
                &clock, &oracle, &mut m1_storage, &mut m1_usdc_pool, 1, repay_coin, repay_amount, &mut inc_v2, &mut inc_v3, test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(m1_usdc_pool);
            test_scenario::return_shared(_m0_usdc_pool);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(inc_v2);
            test_scenario::return_shared(inc_v3);
            test_scenario::return_shared(_m0_inc_v3);
        };

        // Withdraw SUI on Market 1
        test_scenario::next_tx(&mut scenario, USER);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            let p1 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let p2 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let (m1_sui_pool, _m0_sui_pool) = if (pool::get_market_id(&p1) == 1) (p1, p2) else (p2, p1);

            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let inc_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let i1 = test_scenario::take_shared<Incentive>(&scenario);
            let i2 = test_scenario::take_shared<Incentive>(&scenario);
            let (inc_v3, _m0_inc_v3) = if (incentive_v3::get_market_id(&i1) == 1) (i1, i2) else (i2, i1);
            
            let withdraw_amount = 10 * 1000000000;
            incentive_v3::entry_withdraw_v2<SUI>(
                &clock, &oracle, &mut m1_storage, &mut m1_sui_pool, 0, withdraw_amount, &mut inc_v2, &mut inc_v3, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(m1_sui_pool);
            test_scenario::return_shared(_m0_sui_pool);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(inc_v2);
            test_scenario::return_shared(inc_v3);
            test_scenario::return_shared(_m0_inc_v3);
        };

        // Liquidation on Market 1
        test_scenario::next_tx(&mut scenario, ADMIN);
        {
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            oracle::update_token_price_for_testing(&feeder_cap, &clock, &mut oracle, 0, 50000000); // SUI drops to $0.50
            test_scenario::return_shared(oracle);
            test_scenario::return_to_sender(&scenario, feeder_cap);
        };

        test_scenario::next_tx(&mut scenario, LIQUIDATOR);
        {
            let s1 = test_scenario::take_shared<Storage>(&scenario);
            let s2 = test_scenario::take_shared<Storage>(&scenario);
            let (m1_storage, _m0_storage) = if (storage::get_market_id(&s1) == 1) (s1, s2) else (s2, s1);
            
            let dp1 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let dp2 = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let (m1_usdc_pool, _m0_usdc_pool) = if (pool::get_market_id(&dp1) == 1) (dp1, dp2) else (dp2, dp1);

            let cp1 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let cp2 = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let (m1_sui_pool, _m0_sui_pool) = if (pool::get_market_id(&cp1) == 1) (cp1, cp2) else (cp2, cp1);

            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let inc_v2 = test_scenario::take_shared<IncentiveV2>(&scenario);
            let i1 = test_scenario::take_shared<Incentive>(&scenario);
            let i2 = test_scenario::take_shared<Incentive>(&scenario);
            let (inc_v3, _m0_inc_v3) = if (incentive_v3::get_market_id(&i1) == 1) (i1, i2) else (i2, i1);
            
            let liquidate_amount = 10 * 1000000;
            let usdc_coin = coin::mint_for_testing<USDC_TEST>(liquidate_amount, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_liquidation_v2<USDC_TEST, SUI>(
                &clock, &oracle, &mut m1_storage, 1, &mut m1_usdc_pool, usdc_coin, 0, &mut m1_sui_pool, USER, liquidate_amount, &mut inc_v2, &mut inc_v3, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(m1_storage);
            test_scenario::return_shared(_m0_storage);
            test_scenario::return_shared(m1_usdc_pool);
            test_scenario::return_shared(_m0_usdc_pool);
            test_scenario::return_shared(m1_sui_pool);
            test_scenario::return_shared(_m0_sui_pool);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(inc_v2);
            test_scenario::return_shared(inc_v3);
            test_scenario::return_shared(_m0_inc_v3);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
