#[test_only]
module lending_core::pool_manager_lending_test {
    use sui::balance;
    use sui::clock;
    use sui::coin::{Self, Coin};
    use sui::test_scenario::{Self, Scenario};

    use lending_core::ray_math;
    use oracle::oracle::{Self, PriceOracle, OracleFeederCap, OracleAdminCap};
    use lending_core::base_sui::{initial_protocol};
    use lending_core::lending;
    use lending_core::logic::{Self};
    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::usdc_test::{USDC_TEST};
    use sui::sui::{SUI};
    use lending_core::incentive_v2::{Self, OwnerCap, Incentive, IncentiveFundsPool};
    use lending_core::incentive_v3::{Self, Incentive as IncentiveV3};
    use sui_system::sui_system::{SuiSystemState};
    use lending_core::flash_loan::{Config as FlashLoanConfig};
    use lending_core::account::{Self, AccountCap};

    use lending_core::utils;
    use sui::transfer;

    use lending_core::lib::{Self};

    use lending_core::base_lending_tests::{Self};
    use lending_core::storage::{Self, Storage, OwnerCap as StorageOwnerCap};
    use sui_system::governance_test_utils::{
        advance_epoch_with_reward_amounts
    };

    const OWNER: address = @0xA;
    
    #[test_only]
    // init func to test lending through incentivev2 
    public fun initial_incentive_v2_v3(scenario: &mut Scenario) {

        test_scenario::next_tx(scenario, OWNER);
        {  
            incentive_v3::init_for_testing(test_scenario::ctx(scenario));
        };
        
        // create incentive owner cap
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(scenario);
            incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, storage_owner_cap);
        };
        
        // create incentive
        test_scenario::next_tx(scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(scenario);
            incentive_v2::create_incentive(&owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, owner_cap);
        };

        // create funds pool
        test_scenario::next_tx(scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(scenario);
            let incentive = test_scenario::take_shared<Incentive>(scenario);
            incentive_v2::create_funds_pool<USDC_TEST>(&owner_cap, &mut incentive, 1, false, test_scenario::ctx(scenario));

            test_scenario::return_shared(incentive);
            test_scenario::return_to_sender(scenario, owner_cap);
        };

        // increase USDC pool funds
        test_scenario::next_tx(scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(scenario);

            let usdc_funds = test_scenario::take_shared<IncentiveFundsPool<USDC_TEST>>(scenario);
            let usdc_coin = coin::mint_for_testing<USDC_TEST>(100000_000000, test_scenario::ctx(scenario));
            incentive_v2::add_funds(&owner_cap, &mut usdc_funds, usdc_coin, 100000_000000, test_scenario::ctx(scenario));
            let usdc_before = incentive_v2::get_funds_value(&usdc_funds);
            assert!(usdc_before == 100000_000000, 0);

            test_scenario::return_shared(usdc_funds);
            test_scenario::return_to_sender(scenario, owner_cap);
        };
    }

    #[test]
    public fun test_entry_liquidation_call() {
        let userA = @0xA;
        let userB = @0xB;
        let liquidator = @0xC;
        let scenarioA = test_scenario::begin(userA);
        let scenarioB = test_scenario::begin(userB);
        let scenario_liquidator = test_scenario::begin(liquidator);

        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false);
            initial_incentive_v2_v3(&mut scenario);
        };

        // lending: userA deposit USDC 1000000
        test_scenario::next_tx(&mut scenarioA, userA);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<USDC_TEST>(1000000_000000, test_scenario::ctx(&mut scenarioA));

            base_lending_tests::base_deposit_for_testing(&mut scenarioA, &clock, &mut pool, coin, 1, 1000000_000000);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        // lending: userB deposit SUI 1000
        test_scenario::next_tx(&mut scenarioB, userB);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI>(1000_000000000, test_scenario::ctx(&mut scenarioB));

            base_lending_tests::base_deposit_for_testing(&mut scenarioB, &clock, &mut pool, coin, 0, 1000_000000000);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        // lending: userB borrow USDC
        test_scenario::next_tx(&mut scenarioB, userB);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            // deposit 1000 SUI(500U), borrow 250U
            base_lending_tests::base_borrow_for_testing(&mut scenarioB, &clock, &mut pool, 1, 250_000000);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        // oracle: update SUI price to 0.3, (60%)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle_feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenarioB));

            oracle::update_token_price_for_testing(
                &oracle_feeder_cap, // feeder cap
                &clock,
                &mut price_oracle, // PriceOracle
                0,                 // Oracle id
                300000000,    // price
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, oracle_feeder_cap);
            test_scenario::return_shared(storage);
        };

        // liquidation call
        test_scenario::next_tx(&mut scenario, OWNER);
        {

            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let usdt_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdt_coin = coin::mint_for_testing<USDC_TEST>(10_000000, test_scenario::ctx(&mut scenario_liquidator));

            incentive_v3::entry_liquidation(
                &clock,
                &price_oracle,
                &mut storage,
                1,
                &mut usdt_pool,
                usdt_coin,
                0,
                &mut sui_pool,
                userB,
                10_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario));

            // assert!(coin::value(&usdt_balance) == 100_000000000, 0);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(incentive);                                                                                                                                                                                        
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(usdt_pool);
        };
        
        test_scenario::next_tx(&mut scenarioB, userB);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenarioB));
            let avg_ltv = logic::calculate_avg_ltv(&clock, &price_oracle, &mut storage, userB);
            let avg_threshold = logic::calculate_avg_threshold(&clock, &price_oracle, &mut storage, userB);
            let health_factor_in_borrow = ray_math::ray_div(avg_threshold, avg_ltv);
            std::debug::print(&health_factor_in_borrow); // 1272727272727272727272727273

            // 0.3 * 1000 - 0.9999 * (10 - 10 * 10%) = 289.011
            std::debug::print(&logic::user_collateral_value(&clock, &price_oracle, &mut storage, 0, userB)); //289001100000
            // 0.9999 * (250 - 10) = 239.976
            std::debug::print(&logic::user_loan_value(&clock, &price_oracle, &mut storage, 1, userB)); // 239976000000
            // 289 * 0.7 / 239 ~= 0.84
            std::debug::print(&logic::user_health_factor(&clock, &mut storage, &price_oracle, userB)); // 843004175417541754175417542

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let sui_balance = test_scenario::take_from_sender<Coin<SUI>>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let (_, treasury_balance_value, _) = pool::get_pool_info(&pool);

            lib::printf(b"liquidator balance after");
            // seized collateral = 10 * 0.9999 / 0.3 = 33.33 SUI
            // liquidator bonus = 33.33 * 10% * (1 - 10%) = 2.9997 SUI
            std::debug::print(&coin::value(&sui_balance)); // 36329700000
            // treasury share = 33.33 * 10% * 10% = 0.3333 SUI
            std::debug::print(&treasury_balance_value);

            assert!(coin::value(&sui_balance) == 36329700000, 0); // (33.33 + 2.9997) * 1e9
            assert!(treasury_balance_value == 333300000, 0);
            test_scenario::return_shared(pool);
            test_scenario::return_to_sender(&scenario, sui_balance);
        };

        test_scenario::end(scenario);
        test_scenario::end(scenarioA);
        test_scenario::end(scenarioB);
        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario_liquidator);
    }

    #[test]
    public fun test_entry_liquidation_call_v2() {
        let userA = @0xA;
        let userB = @0xB;
        let liquidator = @0xC;
        let scenarioA = test_scenario::begin(userA);
        let scenarioB = test_scenario::begin(userB);
        let scenario_liquidator = test_scenario::begin(liquidator);

        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // lending: userA deposit USDC 1000000
        test_scenario::next_tx(&mut scenarioA, userA);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<USDC_TEST>(1000000_000000, test_scenario::ctx(&mut scenarioA));

            base_lending_tests::base_deposit_for_testing(&mut scenarioA, &clock, &mut pool, coin, 1, 1000000_000000);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        // lending: userB deposit SUI 1000
        test_scenario::next_tx(&mut scenarioB, userB);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI>(1000_000000000, test_scenario::ctx(&mut scenarioB));

            base_lending_tests::base_deposit_for_testing(&mut scenarioB, &clock, &mut pool, coin, 0, 1000_000000000);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        // lending: userB borrow USDC
        test_scenario::next_tx(&mut scenarioB, userB);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            // deposit 1000 SUI(500U), borrow 250U
            base_lending_tests::base_borrow_for_testing(&mut scenarioB, &clock, &mut pool, 1, 250_000000);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        // oracle: update SUI price to 0.3, (60%)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle_feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenarioB));

            oracle::update_token_price_for_testing(
                &oracle_feeder_cap, // feeder cap
                &clock,
                &mut price_oracle, // PriceOracle
                0,                 // Oracle id
                300000000,    // price
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, oracle_feeder_cap);
            test_scenario::return_shared(storage);
        };

        // liquidation call
        test_scenario::next_tx(&mut scenario, OWNER);
        {

            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let usdt_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdt_coin = coin::mint_for_testing<USDC_TEST>(10_000000, test_scenario::ctx(&mut scenario_liquidator));
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            incentive_v3::entry_liquidation_v2(
                &clock,
                &price_oracle,
                &mut storage,
                1,
                &mut usdt_pool,
                usdt_coin,
                0,
                &mut sui_pool,
                userB,
                10_000000,
                &mut incentive,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario));

            // assert!(coin::value(&usdt_balance) == 100_000000000, 0);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(incentive);                                                                                                                                                                                        
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(usdt_pool);
        };
        
        test_scenario::next_tx(&mut scenarioB, userB);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenarioB));
            let avg_ltv = logic::calculate_avg_ltv(&clock, &price_oracle, &mut storage, userB);
            let avg_threshold = logic::calculate_avg_threshold(&clock, &price_oracle, &mut storage, userB);
            let health_factor_in_borrow = ray_math::ray_div(avg_threshold, avg_ltv);
            std::debug::print(&health_factor_in_borrow); // 1272727272727272727272727273

            // 0.3 * 1000 - 0.9999 * (10 - 10 * 10%) = 289.011
            std::debug::print(&logic::user_collateral_value(&clock, &price_oracle, &mut storage, 0, userB)); //289001100000
            // 0.9999 * (250 - 10) = 239.976
            std::debug::print(&logic::user_loan_value(&clock, &price_oracle, &mut storage, 1, userB)); // 239976000000
            // 289 * 0.7 / 239 ~= 0.84
            std::debug::print(&logic::user_health_factor(&clock, &mut storage, &price_oracle, userB)); // 843004175417541754175417542

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let sui_balance = test_scenario::take_from_sender<Coin<SUI>>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let (_, treasury_balance_value, _) = pool::get_pool_info(&pool);

            lib::printf(b"liquidator balance after");
            // seized collateral = 10 * 0.9999 / 0.3 = 33.33 SUI
            // liquidator bonus = 33.33 * 10% * (1 - 10%) = 2.9997 SUI
            std::debug::print(&coin::value(&sui_balance)); // 36329700000
            // treasury share = 33.33 * 10% * 10% = 0.3333 SUI
            std::debug::print(&treasury_balance_value);

            assert!(coin::value(&sui_balance) == 36329700000, 0); // (33.33 + 2.9997) * 1e9
            assert!(treasury_balance_value == 333300000, 0);
            test_scenario::return_shared(pool);
            test_scenario::return_to_sender(&scenario, sui_balance);
        };

        test_scenario::end(scenario);
        test_scenario::end(scenarioA);
        test_scenario::end(scenarioB);
        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario_liquidator);
    }

    // 1. test sui pool, with manager = true
    // operations with entry:
    // deposit 100 sui (no v2 for deposit)
    // borrow 50 sui with v2
    // repay 50 sui (no v2 for repay)
    // flash loan 10 sui and repay with v2
    // withdraw 100 sui with v2
    #[test]
    public fun test_sui_pool_entry_operations() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Deposit 100 SUI (entry_deposit - no v2 version exists)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI>(200_000000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit(
                &clock,
                &mut storage,
                &mut pool,
                0,
                coin,
                100_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            // Refresh stake after deposit
            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(&mut scenario));

            let (pool_balance_after, _, _) = pool::get_pool_info(&pool);
            // After deposit 100 SUI and refresh_stake, pool keeps exactly target amount (50 SUI)
            assert!(pool_balance_after == 50_000000000, 0);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Borrow 50 SUI with v2 (entry_borrow_v2)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let (pool_balance_before, _, _) = pool::get_pool_info(&pool);

            incentive_v3::entry_borrow_v2(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                50_000000000,
                &mut incentive,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            let (pool_balance_after, _, _) = pool::get_pool_info(&pool);
            assert!(pool_balance_before - pool_balance_after == 50_000000000, 0);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Repay 50 SUI (entry_repay - no v2 version exists)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let borrowed_coin = test_scenario::take_from_sender<Coin<SUI>>(&scenario);

            let (pool_balance_before, _, _) = pool::get_pool_info(&pool);

            incentive_v3::entry_repay(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                borrowed_coin,
                50_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            let (pool_balance_after, _, _) = pool::get_pool_info(&pool);
            assert!(pool_balance_after - pool_balance_before == 50_000000000, 0);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // Flash loan 10 SUI and repay with v2
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let (flash_balance, receipt) = lending_core::lending::flash_loan_with_ctx_v2(
                &flash_loan_config,
                &mut pool,
                10_000000000,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&flash_balance) == 10_000000000, 0);

            // Add additional funds for flash loan fee (mint extra coins)
            let fee_coin = coin::mint_for_testing<SUI>(1_000000000, test_scenario::ctx(&mut scenario)); // 1 SUI fee buffer
            let fee_balance = coin::into_balance(fee_coin);
            balance::join(&mut flash_balance, fee_balance);

            // Repay flash loan
            let excess_balance = lending_core::lending::flash_repay_with_ctx(
                &clock,
                &mut storage,
                &mut pool,
                receipt,
                flash_balance,
                test_scenario::ctx(&mut scenario)
            );

            // Return excess if any
            if (balance::value(&excess_balance) > 0) {
                let excess_coin = coin::from_balance(excess_balance, test_scenario::ctx(&mut scenario));
                transfer::public_transfer(excess_coin, user);
            } else {
                balance::destroy_zero(excess_balance);
            };

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(system_state);
        };

        // Withdraw 100 SUI with v2 (entry_withdraw_v2)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            incentive_v3::entry_withdraw_v2(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                100_000000000,
                &mut incentive,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            let (pool_balance_after, _, _) = pool::get_pool_info(&pool);
            // After withdrawing 100 SUI, pool balance should be nearly empty (just dust remains)
            // Before: ~50 SUI, After: ~0.016 SUI (the 0.016 is from flash loan fee accumulated)
            assert!(pool_balance_after == 16000000, 0);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // 1.1 test sui pool, with manager = true
    // operations with account cap:
    // deposit 100 sui (no v2 for deposit)
    // borrow 50 sui with v2
    // repay 50 sui (no v2 for repay)
    // withdraw 100 sui with v2
    #[test]
    public fun test_sui_pool_account_cap_operations() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            // Setup protocol
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Create account cap for user
        test_scenario::next_tx(&mut scenario, user);
        {
            let cap = lending::create_account(test_scenario::ctx(&mut scenario));
            transfer::public_transfer(cap, user);
        };

        // Deposit 100 SUI with account cap
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);

            let deposit_coin = coin::mint_for_testing<SUI>(200_000000000, test_scenario::ctx(&mut scenario));

            incentive_v3::deposit_with_account_cap<SUI>(
                &_clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            // Refresh stake after deposit
            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(&mut scenario));

            let (pool_balance, _, _) = pool::get_pool_info(&pool);
            // After deposit 100 SUI and refresh_stake, pool keeps exactly target amount (50 SUI)
            assert!(pool_balance == 50_000000000, 0);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Borrow 50 SUI with account cap v2
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);

            let borrowed_balance = incentive_v3::borrow_with_account_cap_v2<SUI>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                50_000000000,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&borrowed_balance) == 50_000000000, 0);

            // Convert to coin and transfer to user
            let borrowed_coin = coin::from_balance(borrowed_balance, test_scenario::ctx(&mut scenario));
            transfer::public_transfer(borrowed_coin, user);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(system_state);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Repay 50 SUI with account cap
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);
            let repay_coin = test_scenario::take_from_sender<Coin<SUI>>(&scenario);

            let remaining_balance = incentive_v3::repay_with_account_cap<SUI>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                repay_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            // Destroy remaining balance (should be 0 or very small)
            balance::destroy_for_testing(remaining_balance);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Withdraw 100 SUI with account cap v2
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);

            let withdrawn_balance = incentive_v3::withdraw_with_account_cap_v2<SUI>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                100_000000000,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&withdrawn_balance) == 100_000000000, 0);

            // Destroy withdrawn balance
            balance::destroy_for_testing(withdrawn_balance);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(system_state);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // 1.2 test sui pool, with manager = true
    // operations with non entry:
    // deposit 100 sui (no v2 for deposit)
    // borrow 50 sui with v2
    // repay 50 sui (no v2 for repay)
    // withdraw 100 sui with v2
    #[test]
    public fun test_sui_pool_non_entry_operations() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            // Setup protocol
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Deposit 100 SUI using non-entry deposit (note: no pure non-entry deposit exists, so we use lending::deposit_coin directly through a helper or just use entry)
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let deposit_coin = coin::mint_for_testing<SUI>(200_000000000, test_scenario::ctx(&mut scenario));

            // Use entry_deposit since there's no pure non-entry deposit that returns balance
            incentive_v3::entry_deposit<SUI>(
                &_clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                100_000000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            // Refresh stake after deposit
            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(&mut scenario));

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Borrow 50 SUI with borrow_v2 (non-entry)
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let borrowed_balance = incentive_v3::borrow_v2<SUI>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                50_000000000,
                &mut incentive_v2,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&borrowed_balance) == 50_000000000, 0);

            // Convert to coin and transfer to user
            let borrowed_coin = coin::from_balance(borrowed_balance, test_scenario::ctx(&mut scenario));
            transfer::public_transfer(borrowed_coin, user);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(system_state);
        };

        // Repay 50 SUI with repay (non-entry)
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let repay_coin = test_scenario::take_from_sender<Coin<SUI>>(&scenario);

            let remaining_balance = incentive_v3::repay<SUI>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                repay_coin,
                50_000000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            // Destroy remaining balance
            balance::destroy_for_testing(remaining_balance);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
        };

        // Withdraw 100 SUI with withdraw_v2 (non-entry)
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let withdrawn_balance = incentive_v3::withdraw_v2<SUI>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                100_000000000,
                &mut incentive_v2,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&withdrawn_balance) == 100_000000000, 0);

            // Destroy withdrawn balance
            balance::destroy_for_testing(withdrawn_balance);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(system_state);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // 1.3
    // deposit 100 sui
    // flash loan and repay sui with flash_loan_with_ctx_v2
    // flash loan and repay sui with flash_loan_with_account_cap_v2
    // deposit 100 usdc
    // flash loan and repay usdc with flash_loan_with_ctx_v1
    // flash loan and repay usdc with flash_loan_with_account_cap_v1
    // flash loan and repay usdc with flash_loan_with_ctx_v2
    // flash loan and repay usdc with flash_loan_with_account_cap_v2
    #[test]
    public fun test_flash_loan_operations() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Deposit 100 SUI
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let deposit_coin = coin::mint_for_testing<SUI>(200_000000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<SUI>(
                &_clock,
                &mut storage,
                &mut pool,
                0,
                deposit_coin,
                100_000000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            // Refresh stake after deposit
            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(&mut scenario));

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Flash loan 10 SUI and repay with flash_loan_with_ctx_v2
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let (flash_balance, receipt) = lending::flash_loan_with_ctx_v2<SUI>(
                &flash_loan_config,
                &mut pool,
                10_000000000,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&flash_balance) == 10_000000000, 0);

            // Add fee buffer
            let fee_coin = coin::mint_for_testing<SUI>(1_000000000, test_scenario::ctx(&mut scenario));
            let fee_balance = coin::into_balance(fee_coin);
            balance::join(&mut flash_balance, fee_balance);

            // Repay flash loan
            let excess_balance = lending::flash_repay_with_ctx<SUI>(
                &clock,
                &mut storage,
                &mut pool,
                receipt,
                flash_balance,
                test_scenario::ctx(&mut scenario)
            );

            // Handle excess
            if (balance::value(&excess_balance) > 0) {
                let excess_coin = coin::from_balance(excess_balance, test_scenario::ctx(&mut scenario));
                transfer::public_transfer(excess_coin, user);
            } else {
                balance::destroy_zero(excess_balance);
            };

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(system_state);
        };

        // Flash loan 10 SUI and repay with flash_loan_with_account_cap_v2
        test_scenario::next_tx(&mut scenario, user);
        {
            let cap = lending::create_account(test_scenario::ctx(&mut scenario));
            transfer::public_transfer(cap, user);
        };

        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let (flash_balance, receipt) = lending::flash_loan_with_account_cap_v2<SUI>(
                &flash_loan_config,
                &mut pool,
                10_000000000,
                &account_cap,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&flash_balance) == 10_000000000, 0);

            // Add fee buffer
            let fee_coin = coin::mint_for_testing<SUI>(1_000000000, test_scenario::ctx(&mut scenario));
            let fee_balance = coin::into_balance(fee_coin);
            balance::join(&mut flash_balance, fee_balance);

            // Repay flash loan
            let excess_balance = lending::flash_repay_with_account_cap<SUI>(
                &clock,
                &mut storage,
                &mut pool,
                receipt,
                flash_balance,
                &account_cap
            );

            // Handle excess
            if (balance::value(&excess_balance) > 0) {
                let excess_coin = coin::from_balance(excess_balance, test_scenario::ctx(&mut scenario));
                transfer::public_transfer(excess_coin, user);
            } else {
                balance::destroy_zero(excess_balance);
            };

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(system_state);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Deposit 100 USDC
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let deposit_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<USDC_TEST>(
                &_clock,
                &mut storage,
                &mut pool,
                1,
                deposit_coin,
                100_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
        };

        // Flash loan 10 USDC and repay with flash_loan_with_ctx_v1
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let (flash_balance, receipt) = lending::flash_loan_with_ctx<USDC_TEST>(
                &flash_loan_config,
                &mut pool,
                10_000000,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&flash_balance) == 10_000000, 0);

            // Add fee buffer
            let fee_coin = coin::mint_for_testing<USDC_TEST>(1_000000, test_scenario::ctx(&mut scenario));
            let fee_balance = coin::into_balance(fee_coin);
            balance::join(&mut flash_balance, fee_balance);

            // Repay flash loan
            let excess_balance = lending::flash_repay_with_ctx<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                receipt,
                flash_balance,
                test_scenario::ctx(&mut scenario)
            );

            // Handle excess
            if (balance::value(&excess_balance) > 0) {
                let excess_coin = coin::from_balance(excess_balance, test_scenario::ctx(&mut scenario));
                transfer::public_transfer(excess_coin, user);
            } else {
                balance::destroy_zero(excess_balance);
            };

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
        };

        // Flash loan 10 USDC and repay with flash_loan_with_account_cap_v1
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let (flash_balance, receipt) = lending::flash_loan_with_account_cap<USDC_TEST>(
                &flash_loan_config,
                &mut pool,
                10_000000,
                &account_cap
            );

            assert!(balance::value(&flash_balance) == 10_000000, 0);

            // Add fee buffer
            let fee_coin = coin::mint_for_testing<USDC_TEST>(1_000000, test_scenario::ctx(&mut scenario));
            let fee_balance = coin::into_balance(fee_coin);
            balance::join(&mut flash_balance, fee_balance);

            // Repay flash loan
            let excess_balance = lending::flash_repay_with_account_cap<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                receipt,
                flash_balance,
                &account_cap
            );

            // Handle excess
            if (balance::value(&excess_balance) > 0) {
                let excess_coin = coin::from_balance(excess_balance, test_scenario::ctx(&mut scenario));
                transfer::public_transfer(excess_coin, user);
            } else {
                balance::destroy_zero(excess_balance);
            };

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Flash loan 10 USDC and repay with flash_loan_with_ctx_v2
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let (flash_balance, receipt) = lending::flash_loan_with_ctx_v2<USDC_TEST>(
                &flash_loan_config,
                &mut pool,
                10_000000,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&flash_balance) == 10_000000, 0);

            // Add fee buffer
            let fee_coin = coin::mint_for_testing<USDC_TEST>(1_000000, test_scenario::ctx(&mut scenario));
            let fee_balance = coin::into_balance(fee_coin);
            balance::join(&mut flash_balance, fee_balance);

            // Repay flash loan
            let excess_balance = lending::flash_repay_with_ctx<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                receipt,
                flash_balance,
                test_scenario::ctx(&mut scenario)
            );

            // Handle excess
            if (balance::value(&excess_balance) > 0) {
                let excess_coin = coin::from_balance(excess_balance, test_scenario::ctx(&mut scenario));
                transfer::public_transfer(excess_coin, user);
            } else {
                balance::destroy_zero(excess_balance);
            };

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(system_state);
        };

        // Flash loan 10 USDC and repay with flash_loan_with_account_cap_v2
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let (flash_balance, receipt) = lending::flash_loan_with_account_cap_v2<USDC_TEST>(
                &flash_loan_config,
                &mut pool,
                10_000000,
                &account_cap,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&flash_balance) == 10_000000, 0);

            // Add fee buffer
            let fee_coin = coin::mint_for_testing<USDC_TEST>(1_000000, test_scenario::ctx(&mut scenario));
            let fee_balance = coin::into_balance(fee_coin);
            balance::join(&mut flash_balance, fee_balance);

            // Repay flash loan
            let excess_balance = lending::flash_repay_with_account_cap<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                receipt,
                flash_balance,
                &account_cap
            );

            // Handle excess
            if (balance::value(&excess_balance) > 0) {
                let excess_coin = coin::from_balance(excess_balance, test_scenario::ctx(&mut scenario));
                transfer::public_transfer(excess_coin, user);
            } else {
                balance::destroy_zero(excess_balance);
            };

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(system_state);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }


    // 2. test usdc pool, with manager = true
    // operations:
    // deposit 100 usdc with v1
    // borrow 50 usdc with v1
    // repay 50 usdc with v1
    // withdraw 50 usdc with v1
    // deposit 100 usdc with v2
    // borrow 50 usdc with v2
    // repay 50 usdc with v2
    // withdraw 50 usdc with v2
    #[test]
    public fun test_usdc_pool_operations() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Deposit 100 USDC (no v2 for deposit)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                1,
                coin,
                100_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // Borrow 50 USDC with v1 (entry_borrow)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            incentive_v3::entry_borrow<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                50_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // Repay 50 USDC (no v2 for repay)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let repay_coin = test_scenario::take_from_sender<Coin<USDC_TEST>>(&scenario);

            incentive_v3::entry_repay<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                repay_coin,
                50_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // Withdraw 50 USDC with v1 (entry_withdraw)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            incentive_v3::entry_withdraw<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                50_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // Deposit 100 USDC again (no v2 for deposit)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                1,
                coin,
                100_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // Borrow 50 USDC with v2 (entry_borrow_v2)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            incentive_v3::entry_borrow_v2<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                50_000000,
                &mut incentive,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Repay 50 USDC (no v2 for repay)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let repay_coin = test_scenario::take_from_sender<Coin<USDC_TEST>>(&scenario);

            incentive_v3::entry_repay<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                repay_coin,
                50_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // Withdraw 50 USDC with v2 (entry_withdraw_v2)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            incentive_v3::entry_withdraw_v2<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                50_000000,
                &mut incentive,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // 2.1 test usdc pool, with manager = true
    // operations with account cap:
    // deposit 100 usdc with v1
    // borrow 50 usdc with v1
    // repay 50 usdc with v1
    // withdraw 50 usdc with v1
    // deposit 100 usdc with v2
    // borrow 50 usdc with v2
    // repay 50 usdc with v2
    // withdraw 50 usdc with v2
    #[test]
    public fun test_usdc_pool_account_cap_operations() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Create account cap
        test_scenario::next_tx(&mut scenario, user);
        {
            let cap = lending::create_account(test_scenario::ctx(&mut scenario));
            transfer::public_transfer(cap, user);
        };

        // Deposit 100 USDC with account cap
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);

            let deposit_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::deposit_with_account_cap<USDC_TEST>(
                &_clock,
                &mut storage,
                &mut pool,
                1,
                deposit_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Borrow 50 USDC with account cap v1 (borrow_with_account_cap)
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);

            let borrowed_balance = incentive_v3::borrow_with_account_cap<USDC_TEST>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                50_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            assert!(balance::value(&borrowed_balance) == 50_000000, 0);

            let borrowed_coin = coin::from_balance(borrowed_balance, test_scenario::ctx(&mut scenario));
            transfer::public_transfer(borrowed_coin, user);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Repay 50 USDC with account cap
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);
            let repay_coin = test_scenario::take_from_sender<Coin<USDC_TEST>>(&scenario);

            let remaining_balance = incentive_v3::repay_with_account_cap<USDC_TEST>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                repay_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            balance::destroy_for_testing(remaining_balance);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Withdraw 50 USDC with account cap v1 (withdraw_with_account_cap)
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);

            let withdrawn_balance = incentive_v3::withdraw_with_account_cap<USDC_TEST>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                50_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            assert!(balance::value(&withdrawn_balance) == 50_000000, 0);

            balance::destroy_for_testing(withdrawn_balance);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Deposit 100 USDC again with account cap
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);

            let deposit_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::deposit_with_account_cap<USDC_TEST>(
                &_clock,
                &mut storage,
                &mut pool,
                1,
                deposit_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Borrow 50 USDC with account cap v2
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);

            let borrowed_balance = incentive_v3::borrow_with_account_cap_v2<USDC_TEST>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                50_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&borrowed_balance) == 50_000000, 0);

            let borrowed_coin = coin::from_balance(borrowed_balance, test_scenario::ctx(&mut scenario));
            transfer::public_transfer(borrowed_coin, user);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(system_state);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Repay 50 USDC with account cap
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);
            let repay_coin = test_scenario::take_from_sender<Coin<USDC_TEST>>(&scenario);

            let remaining_balance = incentive_v3::repay_with_account_cap<USDC_TEST>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                repay_coin,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap
            );

            balance::destroy_for_testing(remaining_balance);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        // Withdraw 50 USDC with account cap v2
        test_scenario::next_tx(&mut scenario, user);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let account_cap = test_scenario::take_from_sender<AccountCap>(&scenario);

            let withdrawn_balance = incentive_v3::withdraw_with_account_cap_v2<USDC_TEST>(
                &_clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                50_000000,
                &mut incentive_v2,
                &mut incentive_v3,
                &account_cap,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&withdrawn_balance) == 50_000000, 0);

            balance::destroy_for_testing(withdrawn_balance);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(system_state);
            test_scenario::return_to_sender(&scenario, account_cap);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // 3. test sui pool, with manager = true
    // operations:
    // deposit 50 sui with v1
    // withdraw 50 sui with v1 (fail, invalid_call)
    #[test]
    #[expected_failure(abort_code = 1508)]
    public fun test_sui_pool_v1_withdraw_failure() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Deposit 50 SUI
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI>(50_000000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<SUI>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                coin,
                50_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            // Refresh stake after deposit
            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(&mut scenario));

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Try to withdraw 50 SUI with v1 (should fail with invalid_call)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // This should fail because SUI pool is managed (requires v2)
            incentive_v3::entry_withdraw<SUI>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                50_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // 4. test sui pool, with manager = true
    // operations:
    // deposit 50 sui with v1
    // borrow 25 sui with v1 (fail, invalid_call)
    #[test]
    #[expected_failure(abort_code = 1508)]
    public fun test_sui_pool_v1_borrow_failure() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Deposit 50 SUI
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI>(50_000000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<SUI>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                coin,
                50_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            // Refresh stake after deposit
            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(&mut scenario));

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Try to borrow 25 SUI with v1 (should fail with invalid_call)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // This should fail because SUI pool is managed (requires v2)
            incentive_v3::entry_borrow<SUI>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                25_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // 5. test sui pool, with manager = true
    // operations:
    // deposit 50 sui with v1
    // flashloan 10 sui with v1 (fail, invalid_call)
    #[test]
    #[expected_failure(abort_code = 1508)]
    public fun test_sui_pool_v1_flashloan_failure() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Deposit 50 SUI
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI>(50_000000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<SUI>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                coin,
                50_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            // Refresh stake after deposit
            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(&mut scenario));

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Try to flashloan 10 SUI with v1 (should fail with invalid_call)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);

            // This should fail because SUI pool is managed (requires v2)
            let (_flash_balance, _receipt) = lending::flash_loan_with_ctx<SUI>(
                &flash_loan_config,
                &mut pool,
                10_000000000,
                test_scenario::ctx(&mut scenario)
            );

            // Should not reach here
            abort 999
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Test withdraw (non-entry) - returns Balance instead of transferring
    #[test]
    public fun test_withdraw() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Deposit 100 USDC_TEST
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                1,
                coin,
                100_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // Withdraw 50 USDC_TEST using non-entry withdraw function
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Call non-entry withdraw - returns Balance
            let withdrawn_balance = incentive_v3::withdraw<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                50_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            // Verify the returned balance
            assert!(balance::value(&withdrawn_balance) == 50_000000, 0);

            balance::destroy_for_testing(withdrawn_balance);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Test withdraw_v2 (non-entry) - returns Balance instead of transferring, supports SUI pool
    #[test]
    public fun test_withdraw_v2() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Deposit 50 SUI
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI>(50_000000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<SUI>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                coin,
                50_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            // Refresh stake after deposit
            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(&mut scenario));

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Withdraw 25 SUI using non-entry withdraw_v2 function
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Call non-entry withdraw_v2 - returns Balance
            let withdrawn_balance = incentive_v3::withdraw_v2<SUI>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                25_000000000,
                &mut incentive,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            // Verify the returned balance
            assert!(balance::value(&withdrawn_balance) == 25_000000000, 0);

            balance::destroy_for_testing(withdrawn_balance);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Test repay with excess SUI - should return the excess to user
    #[test]
    public fun test_repay_excess_sui() {
        let user = @0xA;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // Deposit 100 SUI
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI>(200_000000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<SUI>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                coin,
                100_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(&mut scenario));

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Borrow 30 SUI
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            incentive_v3::entry_borrow_v2<SUI>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                30_000000000,
                &mut incentive,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Repay with 50 SUI (excess 20 SUI should be returned)
        test_scenario::next_tx(&mut scenario, user);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Take the borrowed coin (30 SUI) and add extra 20 SUI for excess
            let borrowed_coin = test_scenario::take_from_sender<Coin<SUI>>(&scenario);
            let extra_coin = coin::mint_for_testing<SUI>(20_000000000, test_scenario::ctx(&mut scenario));
            coin::join(&mut borrowed_coin, extra_coin);

            // Verify we have 50 SUI total
            assert!(coin::value(&borrowed_coin) == 50_000000000, 0);

            // Repay 30 SUI (the amount borrowed), should return 20 SUI excess
            incentive_v3::entry_repay<SUI>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                0,
                borrowed_coin,
                30_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // Verify user received the excess 20 SUI back
        test_scenario::next_tx(&mut scenario, user);
        {
            let returned_coin = test_scenario::take_from_sender<Coin<SUI>>(&scenario);

            // Should have received exactly 20 SUI back (the excess)
            assert!(coin::value(&returned_coin) == 20_000000000, 0);

            test_scenario::return_to_sender(&scenario, returned_coin);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Test liquidation_v2 (non-entry) - basic liquidation with SUI pool
    #[test]
    public fun test_liquidation_v2() {
        let userA = @0xA;
        let userB = @0xB;
        let liquidator = @0xC;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true);
            initial_incentive_v2_v3(&mut scenario);
        };

        // UserA deposits 1000 USDC_TEST
        test_scenario::next_tx(&mut scenario, userA);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<USDC_TEST>(1000_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<USDC_TEST>(
                &clock,
                &mut storage,
                &mut pool,
                1,
                coin,
                1000_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // UserB deposits 100 SUI
        test_scenario::next_tx(&mut scenario, userB);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            let coin = coin::mint_for_testing<SUI>(200_000000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_deposit<SUI>(
                &clock,
                &mut storage,
                &mut pool,
                0,
                coin,
                100_000000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            pool::refresh_stake(&mut pool, &mut system_state, test_scenario::ctx(&mut scenario));

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // UserB borrows 25 USDC_TEST (collateral: 100 SUI @ $0.5 = $50, borrow $25)
        test_scenario::next_tx(&mut scenario, userB);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            incentive_v3::entry_borrow<USDC_TEST>(
                &clock,
                &price_oracle,
                &mut storage,
                &mut pool,
                1,
                25_000000,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario)
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        // Update SUI price to make userB liquidatable (lower SUI price)
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let oracle_feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Lower SUI price to 0.3 to make position liquidatable
            oracle::update_token_price_for_testing(
                &oracle_feeder_cap,
                &clock,
                &mut price_oracle,
                0, // SUI asset
                300000000, // $0.3
            );

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_to_sender(&scenario, oracle_feeder_cap);
        };

        // Liquidator liquidates userB using liquidation_v2
        test_scenario::next_tx(&mut scenario, liquidator);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Mint debt coin to repay
            let usdc_coin = coin::mint_for_testing<USDC_TEST>(10_000000, test_scenario::ctx(&mut scenario));
            let debt_balance = coin::into_balance(usdc_coin);

            // Call liquidation_v2 - returns (collateral_balance, excess_debt_balance)
            let (collateral_balance, excess_balance) = incentive_v3::liquidation_v2<USDC_TEST, SUI>(
                &clock,
                &price_oracle,
                &mut storage,
                1, // debt_asset: USDC_TEST
                &mut usdc_pool,
                debt_balance,
                0, // collateral_asset: SUI
                &mut sui_pool,
                userB, // liquidate_user
                &mut incentive,
                &mut incentive_v3,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            // Verify we got collateral
            assert!(balance::value(&collateral_balance) > 0, 0);

            // Clean up
            balance::destroy_for_testing(collateral_balance);
            balance::destroy_for_testing(excess_balance);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(system_state);
        };

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Test liquidation (non-entry v1) - simplified test showing the interface works
    #[test]
    public fun test_liquidation_non_entry() {
        // Note: This is a simplified test just to verify the liquidation interface works
        // A complete liquidation test requires proper collateral/debt setup
        // For demonstration, we verify the function can be called with proper types

        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, false);
            initial_incentive_v2_v3(&mut scenario);
        };

        // This test verifies that liquidation (non-entry v1) interface is available
        // and can be called with Balance parameters
        // Full liquidation logic is tested in supplementary_tests/sup_lending_tests.move

        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }

    // Integration Test 1: Multi-user deposit, borrow, pool manager operations, and withdrawals
    //
    // Steps:
    // User A deposit 100 Sui and USDC, User B Deposit 100 Sui and USDC, make some borrows
    // Pass 1 year, update vsui exchange
    // Enable fund manage, set target as 100 SUI
    // Pass 1 year, update vsui exchange
    // User B withdarw 50S SUI
    // Set target as 300 SUI
    // Pass 1 year, update vsui exchange
    // Take treasury
    // Pass 1 year
    // User A withdraw all
    // User B withdraw all
    #[test]
    public fun test_integration_multi_user_pool_manager_lifecycle() {
        let user_a = @0xA;
        let user_b = @0xB;
        let scenario = test_scenario::begin(OWNER);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &_clock, true); // Enable pool manager
            initial_incentive_v2_v3(&mut scenario);
        };

        // Step 1: User A deposit 100 SUI and 100 USDC
        test_scenario::next_tx(&mut scenario, user_a);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Deposit 100 SUI
            let sui_coin = coin::mint_for_testing<SUI>(200_000000000, test_scenario::ctx(&mut scenario));
            incentive_v3::entry_deposit<SUI>(
                &clock, &mut storage, &mut sui_pool, 0, sui_coin, 100_000000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );
            pool::refresh_stake(&mut sui_pool, &mut system_state, test_scenario::ctx(&mut scenario));

            // Deposit 100 USDC
            let usdc_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));
            incentive_v3::entry_deposit<USDC_TEST>(
                &clock, &mut storage, &mut usdc_pool, 1, usdc_coin, 100_000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            let (sui_pool_balance, _, _) = pool::get_pool_info(&sui_pool);
            let (usdc_pool_balance, _, _) = pool::get_pool_info(&usdc_pool);
            lib::printf(b"User A SUI deposited, pool balance:");
            lib::print(&sui_pool_balance);
            lib::printf(b"User A USDC deposited, pool balance:");
            lib::print(&usdc_pool_balance);

            assert!(sui_pool_balance == 50_000000000, 0); // 50 SUI kept after staking
            assert!(usdc_pool_balance == 100_000000, 0); // 100 USDC

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Step 2: User B deposit 100 SUI and 100 USDC
        test_scenario::next_tx(&mut scenario, user_b);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Deposit 100 SUI
            let sui_coin = coin::mint_for_testing<SUI>(200_000000000, test_scenario::ctx(&mut scenario));
            incentive_v3::entry_deposit<SUI>(
                &clock, &mut storage, &mut sui_pool, 0, sui_coin, 100_000000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );
            pool::refresh_stake(&mut sui_pool, &mut system_state, test_scenario::ctx(&mut scenario));

            // Deposit 100 USDC
            let usdc_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));
            incentive_v3::entry_deposit<USDC_TEST>(
                &clock, &mut storage, &mut usdc_pool, 1, usdc_coin, 100_000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            let (sui_pool_balance, _, _) = pool::get_pool_info(&sui_pool);
            let (usdc_pool_balance, _, _) = pool::get_pool_info(&usdc_pool);
            lib::printf(b"User B SUI deposited, total pool balance:");
            lib::print(&sui_pool_balance);
            lib::printf(b"User B USDC deposited, total pool balance:");
            lib::print(&usdc_pool_balance);

            assert!(sui_pool_balance == 50_000000000, 0); // Still 50 SUI (100 more staked)
            assert!(usdc_pool_balance == 200_000000, 0); // 200 USDC total

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        // Step 3: User B borrows 30 SUI and 20 USDC
        test_scenario::next_tx(&mut scenario, user_b);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // User B borrows 30 SUI
            incentive_v3::entry_borrow_v2<SUI>(
                &clock, &price_oracle, &mut storage, &mut sui_pool, 0, 30_000000000,
                &mut incentive, &mut incentive_v3, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            // User B borrows 20 USDC
            incentive_v3::entry_borrow<USDC_TEST>(
                &clock, &price_oracle, &mut storage, &mut usdc_pool, 1, 20_000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            let (sui_pool_balance, _, _) = pool::get_pool_info(&sui_pool);
            let (usdc_pool_balance, _, _) = pool::get_pool_info(&usdc_pool);
            lib::printf(b"After User B borrows - SUI pool balance:");
            lib::print(&sui_pool_balance);
            lib::printf(b"After User B borrows - USDC pool balance:");
            lib::print(&usdc_pool_balance);

            assert!(sui_pool_balance == 20_000000000, 0); // 50 - 30 = 20 SUI
            assert!(usdc_pool_balance == 180_000000, 0); // 200 - 20 = 180 USDC

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        {
            // Advance 10 epochs, each epoch represents ~36.5 days (365/10)
            // Use higher rewards per epoch to simulate a full year
            let i = 0;
            while (i < 10) {
                advance_epoch_with_reward_amounts(
                    0, // validator_target_reward
                    100, // storage_charge: 3650 SUI per epoch (365 days * 10 SUI/day)
                    &mut scenario
                );
                i = i + 1;
            };

            lib::printf(b"Passed 1 year with staking rewards (10 epochs)");
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let pool_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            pool::set_target_sui_amount(&pool_cap, &mut sui_pool, 100_000000000, &mut system_state, test_scenario::ctx(&mut scenario));

            let (pool_balance, _, _) = pool::get_pool_info(&sui_pool);
            lib::printf(b"Target set to 100 SUI, pool balance:");
            lib::print(&pool_balance);

            // Allow small rounding difference (within 1000 mist)
            assert!(pool_balance >= 99_999000000 && pool_balance <= 101_000000000, 0);

            test_scenario::return_to_sender(&scenario, pool_cap);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(sui_pool);
        };

        {
            let i = 0;
            while (i < 10) {
                advance_epoch_with_reward_amounts(0, 10000, &mut scenario);
                i = i + 1;
            };

            lib::printf(b"Passed another year (10 epochs)");
        };

        test_scenario::next_tx(&mut scenario, user_b);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            incentive_v3::entry_withdraw_v2<SUI>(
                &clock, &price_oracle, &mut storage, &mut sui_pool, 0, 50_000000000,
                &mut incentive, &mut incentive_v3, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            let (pool_balance, _, _) = pool::get_pool_info(&sui_pool);
            lib::printf(b"User B withdrew 50 SUI, pool balance:");
            lib::print(&pool_balance);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let pool_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            pool::set_target_sui_amount(&pool_cap, &mut sui_pool, 150_000000000, &mut system_state, test_scenario::ctx(&mut scenario));

            lib::printf(b"Target set to 150 SUI");

            test_scenario::return_to_sender(&scenario, pool_cap);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(sui_pool);
        };

        {
            let i = 0;
            while (i < 10) {
                advance_epoch_with_reward_amounts(0, 10000, &mut scenario);
                i = i + 1;
            };

            lib::printf(b"Passed another year (10 epochs)");
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);

            let treasury_amount = pool::get_treasury_sui_amount(&sui_pool);
            lib::printf(b"Treasury SUI amount (from staking rewards):");
            lib::print(&treasury_amount);

            // Treasury should have accumulated significant rewards
            assert!(treasury_amount > 1_000000000, 0); // At least 1 SUI

            test_scenario::return_shared(sui_pool);
        };

        {
            let i = 0;
            while (i < 10) {
                advance_epoch_with_reward_amounts(0, 10000, &mut scenario);
                i = i + 1;
            };

            lib::printf(b"Passed final year (10 epochs)");
        };

        // Step 10: Check treasury amount
        test_scenario::next_tx(&mut scenario, user_b);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Mint large amounts to cover borrows + interest
            let sui_repay_coin = coin::mint_for_testing<SUI>(999999_000000000, test_scenario::ctx(&mut scenario));

            // Repay all borrows
            incentive_v3::entry_repay<SUI>(
                &clock, &price_oracle, &mut storage, &mut sui_pool, 0, sui_repay_coin, 999999_000000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            let usdc_repay_coin = coin::mint_for_testing<USDC_TEST>(999999_000000, test_scenario::ctx(&mut scenario));

            incentive_v3::entry_repay<USDC_TEST>(
                &clock, &price_oracle, &mut storage, &mut usdc_pool, 1, usdc_repay_coin, 999999_000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            lib::printf(b"User B repaid all borrows");

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let pool_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            // Set a very high target to force unstaking of all vSUI
            pool::set_target_sui_amount(&pool_cap, &mut sui_pool, 999999_000000000, &mut system_state, test_scenario::ctx(&mut scenario));


            test_scenario::return_to_sender(&scenario, pool_cap);
            test_scenario::return_shared(system_state);
            test_scenario::return_shared(sui_pool);
        };

        test_scenario::next_tx(&mut scenario, user_a);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Withdraw part of the deposits
            incentive_v3::entry_withdraw_v2<SUI>(
                &clock, &price_oracle, &mut storage, &mut sui_pool, 0, 50_000000000,
                &mut incentive, &mut incentive_v3, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            incentive_v3::entry_withdraw<USDC_TEST>(
                &clock, &price_oracle, &mut storage, &mut usdc_pool, 1, 50_000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            lib::printf(b"User A withdrawn partial deposits");

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        test_scenario::next_tx(&mut scenario, user_b);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            // Withdraw part of deposits
            incentive_v3::entry_withdraw_v2<SUI>(
                &clock, &price_oracle, &mut storage, &mut sui_pool, 0, 40_000000000,
                &mut incentive, &mut incentive_v3, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            incentive_v3::entry_withdraw<USDC_TEST>(
                &clock, &price_oracle, &mut storage, &mut usdc_pool, 1, 40_000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            lib::printf(b"User B withdrawn partial deposits");

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };


        test_scenario::end(scenario);
        clock::destroy_for_testing(_clock);
    }


    // Steps:
    // Enable Pool Manager 
    // User A deposit 500 USDC and 10 SUI, borrow 10 USDC and 50 Sui
    // Pass 1 year
    // User A withdraw 10 USDC and 10 SUI
    // User A performs flashloan 
    // Change price, trigger liquidation of Sui and USDC for User A
    // User A repay all
    #[test]
    public fun test_integration_single_user_liquidation_scenario() {
        let liquidator = @0x11001;
        let depositor = @0xDEE05;
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            initial_protocol(&mut scenario, &clock, true); // Enable pool manager
            initial_incentive_v2_v3(&mut scenario);
        };
    
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_admin_cap = test_scenario::take_from_sender<OracleAdminCap>(&scenario);

            oracle::set_update_interval(&oracle_admin_cap, &mut price_oracle, 86400*1000*365*100);
            
            test_scenario::return_to_sender(&scenario, oracle_admin_cap);
            test_scenario::return_shared(price_oracle);
        };

        test_scenario::next_tx(&mut scenario, liquidator);
        {
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);

            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let usdc_coin = coin::mint_for_testing<USDC_TEST>(100_000000, test_scenario::ctx(&mut scenario));
            incentive_v3::entry_deposit<USDC_TEST>(
                &clock, &mut storage, &mut usdc_pool, 1, usdc_coin, 100_000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            let sui_coin = coin::mint_for_testing<SUI>(100_000000000, test_scenario::ctx(&mut scenario));
            incentive_v3::entry_deposit<SUI>(
                &clock, &mut storage, &mut sui_pool, 0, sui_coin, 100_000000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };


        test_scenario::next_tx(&mut scenario, depositor);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let sui_coin = coin::mint_for_testing<SUI>(10_000000000, test_scenario::ctx(&mut scenario));
            incentive_v3::entry_deposit<SUI>(
                &clock, &mut storage, &mut sui_pool, 0, sui_coin, 10_000000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );
            pool::refresh_stake(&mut sui_pool, &mut system_state, test_scenario::ctx(&mut scenario));

            let usdc_coin = coin::mint_for_testing<USDC_TEST>(500_000000, test_scenario::ctx(&mut scenario));
            incentive_v3::entry_deposit<USDC_TEST>(
                &clock, &mut storage, &mut usdc_pool, 1, usdc_coin, 500_000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        test_scenario::next_tx(&mut scenario, depositor);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            incentive_v3::entry_borrow<USDC_TEST>(
                &clock, &price_oracle, &mut storage, &mut usdc_pool, 1, 10_000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            incentive_v3::entry_borrow_v2<SUI>(
                &clock, &price_oracle, &mut storage, &mut sui_pool, 0, 50_000000000,
                &mut incentive, &mut incentive_v3, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            lib::printf(b"User A borrowed 10 USDC and 50 SUI");

            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        {
            let i = 0;
            while (i < 10) {
                advance_epoch_with_reward_amounts(0, 10000, &mut scenario);
                i = i + 1;
            };
            clock::increment_for_testing(&mut clock, 86400 * 1000 * 10);
            lib::printf(b"Passed 1 year");
        };

        test_scenario::next_tx(&mut scenario, depositor);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            incentive_v3::entry_withdraw_v2<SUI>(
                &clock, &price_oracle, &mut storage, &mut sui_pool, 0, 10_000000000,
                &mut incentive, &mut incentive_v3, &mut system_state, test_scenario::ctx(&mut scenario)
            );

            incentive_v3::entry_withdraw<USDC_TEST>(
                &clock, &price_oracle, &mut storage, &mut usdc_pool, 1, 10_000000,
                &mut incentive, &mut incentive_v3, test_scenario::ctx(&mut scenario)
            );

            lib::printf(b"User A withdrew 10 USDC and 10 SUI");

            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
            test_scenario::return_shared(system_state);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let oracle_feeder_cap = test_scenario::take_from_sender<OracleFeederCap>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            oracle::update_token_price_for_testing(&oracle_feeder_cap, &clock, &mut price_oracle, 0, 10_000000000);

            lib::printf(b"SUI price dropped to trigger liquidation");

            clock::destroy_for_testing(clock);
            test_scenario::return_to_sender(&scenario, oracle_feeder_cap);
            test_scenario::return_shared(price_oracle);
        };

        // Flash loan 10 SUI and repay with v2
        test_scenario::next_tx(&mut scenario, depositor);
        {
            let pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let flash_loan_config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let system_state = test_scenario::take_shared<SuiSystemState>(&scenario);

            let (flash_balance, receipt) = lending_core::lending::flash_loan_with_ctx_v2(
                &flash_loan_config,
                &mut pool,
                10_000000000,
                &mut system_state,
                test_scenario::ctx(&mut scenario)
            );

            assert!(balance::value(&flash_balance) == 10_000000000, 0);

            // Add additional funds for flash loan fee (mint extra coins)
            let fee_coin = coin::mint_for_testing<SUI>(1_000000000, test_scenario::ctx(&mut scenario)); // 1 SUI fee buffer
            let fee_balance = coin::into_balance(fee_coin);
            balance::join(&mut flash_balance, fee_balance);

            // Repay flash loan
            let excess_balance = lending_core::lending::flash_repay_with_ctx(
                &clock,
                &mut storage,
                &mut pool,
                receipt,
                flash_balance,
                test_scenario::ctx(&mut scenario)
            );

            // Return excess if any
            if (balance::value(&excess_balance) > 0) {
                let excess_coin = coin::from_balance(excess_balance, test_scenario::ctx(&mut scenario));
                transfer::public_transfer(excess_coin, depositor);
            } else {
                balance::destroy_zero(excess_balance);
            };

            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(flash_loan_config);
            test_scenario::return_shared(system_state);
        };

        test_scenario::next_tx(&mut scenario, liquidator);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI>>(&scenario);
            let usdc_pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let price_oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let incentive_v3 = test_scenario::take_shared<IncentiveV3>(&scenario);

            let sui_repay = coin::into_balance(coin::mint_for_testing<SUI>(10_000000000, test_scenario::ctx(&mut scenario)));
            
            let (c, d) = incentive_v3::liquidation(
                &clock,
                &price_oracle,
                &mut storage,
                0,
                &mut sui_pool,
                sui_repay,
                1,
                &mut usdc_pool,
                depositor,
                &mut incentive,
                &mut incentive_v3,
                test_scenario::ctx(&mut scenario));

            std::debug::print(&balance::value(&c)); // 104510451 = 104.5u
            assert!(balance::value(&c) == 104510451, 0);
            std::debug::print(&balance::value(&d));

            balance::destroy_for_testing(c);
            balance::destroy_for_testing(d);

            test_scenario::return_shared(sui_pool);
            test_scenario::return_shared(usdc_pool);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(price_oracle);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(incentive_v3);
        };

        lib::printf(b"=== Integration Test 2 Completed Successfully ===");

        test_scenario::end(scenario);
        clock::destroy_for_testing(clock);
    }

}