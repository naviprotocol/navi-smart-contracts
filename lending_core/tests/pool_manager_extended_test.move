#[test_only]
module lending_core::pool_manager_extended_test {
    use sui::test_scenario::{Self as ts, Scenario};
    use sui::clock::{Self, Clock};
    use sui::sui::{SUI};
    use lending_core::base;
    use lending_core::pool::{Self, Pool, PoolAdminCap};
    use lending_core::sui_test::{SUI_TEST};
    use lending_core::base_lending_tests::{Self};
    use lending_core::lib::{print, printf};
    use sui::coin::{Self, CoinMetadata, Coin};
    use lending_core::manage;

    use lending_core::pool_manager::{Self, SuiPoolManager};

    use sui_system::sui_system::{SuiSystemState};
    use liquid_staking::stake_pool::{Self, StakePool};
    use liquid_staking::cert::{Self, Metadata, CERT};
    use lending_core::incentive_v3_util::{Self};
    use lending_core::btc_test_v2::{Self, BTC_TEST_V2};
    use lending_core::eth_test_v2::{Self, ETH_TEST_V2};
    use lending_core::sui_test_v2::{Self, SUI_TEST_V2};
    use lending_core::usdc_test_v2::{Self, USDC_TEST_V2};
    use lending_core::coin_test_v2::{Self, COIN_TEST_V2};
    use lending_core::usdt_test_v2::{Self, USDT_TEST_V2};
    use sui::transfer;
    use lending_core::incentive_v2::{Self, OwnerCap as IncentiveOwnerCap, Incentive as Incentive_V2};
    use lending_core::incentive_v3::{Self, Incentive as Incentive_V3, RewardFund};

    use lending_core::storage::{Self, Storage, StorageAdminCap, OwnerCap as StorageOwnerCap};
    use oracle::oracle::{Self, OracleAdminCap, PriceOracle};
    use lending_core::incentive;
    use lending_core::lending::{Self};
    use lending_core::flash_loan::{Self, Config as FlashLoanConfig, Receipt as FlashLoanReceipt};
    use sui::balance::{Self, Balance};

    use sui_system::governance_test_utils::{
        create_validator_for_testing,
        create_sui_system_state_for_testing,
        advance_epoch,
        advance_epoch_with_reward_amounts
    };

    const OWNER: address = @0xA;
    const UserA: address = @0xB;
    const UserB: address = @0xC;
    const Liquidator: address = @0xD;
    const VALIDATOR_ADDR_1: address = @0x1;
    const VALIDATOR_ADDR_2: address = @0x2;

    const SUI_DECIMALS: u8 = 9;
    const SUI_ORACLE_ID: u8 = 0;
    const SUI_INITIAL_PRICE: u256 = 4_000000000;

    const USDC_DECIMALS: u8 = 6;
    const USDC_ORACLE_ID: u8 = 1;
    const USDC_INITIAL_PRICE: u256 = 1_000000;

    // Test USDC coin
    struct USDC has drop {}

    #[test_only]
    public fun init_pool_manager(s: &mut Scenario) {
        use liquid_staking::stake_pool::{AdminCap, OperatorCap};
        use sui::vec_map::{Self, VecMap};

        // Create SuiSystemState with validators
        ts::next_tx(s, @0x0);
        {
            let ctx = ts::ctx(s);
            let validators = vector[
                create_validator_for_testing(VALIDATOR_ADDR_1, 100, ctx),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };

        advance_epoch(s);

        // init vsui
        ts::next_tx(s, OWNER);
        {
            cert::test_init(ts::ctx(s));
            stake_pool::init_for_testing(ts::ctx(s));
        };

        // unpause the stake pool and set validator weights
        ts::next_tx(s, OWNER);
        {
            let stake_pool = ts::take_from_sender<StakePool>(s);
            let metadata = ts::take_from_sender<Metadata<CERT>>(s);
            let operator = ts::take_from_sender<OperatorCap>(s);
            let admin = ts::take_from_sender<AdminCap>(s);

            let system_state = ts::take_shared<SuiSystemState>(s);
            let validator_weights = vec_map::empty<address, u64>();
            vec_map::insert(&mut validator_weights, VALIDATOR_ADDR_1, 1);

            let sui = sui::coin::mint_for_testing<SUI>(2_000_000_000, ts::ctx(s)); 

            stake_pool::set_paused(&mut stake_pool, &admin, false);
            let vsui = stake_pool::stake(&mut stake_pool, &mut metadata, &mut system_state, sui, ts::ctx(s));
            stake_pool::set_validator_weights(&mut stake_pool, &mut metadata, &mut system_state, &operator, validator_weights, ts::ctx(s));

            sui::test_utils::destroy(vsui);
            ts::return_to_sender(s, stake_pool);
            ts::return_to_sender(s, metadata);
            ts::return_to_sender(s, operator);
            ts::return_to_sender(s, admin);

            ts::return_shared(system_state);
        };

        // create pool manager
        ts::next_tx(s, OWNER);
        {
            let stake_pool = ts::take_from_sender<StakePool>(s);
            let metadata = ts::take_from_sender<Metadata<CERT>>(s);
            let pool_manager = pool_manager::create_for_testing(stake_pool, metadata, 0, 1_000000 * 1_000000000, ts::ctx(s));
            transfer::public_transfer(pool_manager, OWNER);
        };
    }

    // Should create_pool_manager successfully initialize a SuiPoolManager with zero balances, disabled management, and default target balance of 1M SUI
    #[test]
    public fun test_create_pool_manager() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, vsui_balance_amount, enabled_manage, target_balance_amount) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 0, 0);
            assert!(vsui_balance_amount == 0, 0);
            assert!(enabled_manage == false, 0);
            assert!(target_balance_amount == 1_000000 * 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should update_deposit correctly track single deposit of 1 SUI and update pool_sui_amount
    #[test]
    public fun test_update_deposit() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 0, 0);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should update_deposit correctly track multiple deposits and accumulate pool_sui_amount
    #[test]
    public fun test_update_deposit_multiple() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 0, 0);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1_000000000, 0);
            pool_manager::update_deposit_for_testing(&mut pool_manager, 500000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1500000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1500000000, 0);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1000000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 2500000000, 0);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1500000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 4000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should update_withdraw correctly track single withdrawal and reduce pool_sui_amount
    #[test]
    public fun test_update_withdraw() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
                ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 0, 0);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1_000000000, 0);

            pool_manager::update_withdraw_for_testing(&mut pool_manager, 100000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 9_00000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should update_withdraw correctly track multiple withdrawals and maintain accurate balance
    #[test]
    public fun test_update_withdraw_multiple() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 0, 0);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1_000000000, 0);

            pool_manager::update_withdraw_for_testing(&mut pool_manager, 100000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 9_00000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 9_00000000, 0);

            pool_manager::update_withdraw_for_testing(&mut pool_manager, 100000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 8_00000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 8_00000000, 0);

            pool_manager::update_withdraw_for_testing(&mut pool_manager, 300000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 5_00000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 5_00000000, 0);

            pool_manager::update_withdraw_for_testing(&mut pool_manager, 500000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 0, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should enable_manage successfully change enabled_manage from false to true
    #[test]
    public fun test_enable_manage() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (_, _, enabled_manage, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled_manage == false, 0);

            pool_manager::enable_manage_for_testing(&mut pool_manager);
            let (_, _, enabled_manage, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled_manage == true, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should disable_manage successfully change enabled_manage from true to false when current_pool_sui_amount > pool_sui_amount
    #[test]
    public fun test_disable_manage() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 0, 0);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            let (pool_sui_amount, _, enabled_manage, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled_manage == true, 0);
            assert!(pool_sui_amount == 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, enabled_manage, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled_manage == true, 0);
            assert!(pool_sui_amount == 1_000000000, 0);

            pool_manager::disable_manage_for_testing(&mut pool_manager, 1_000000001);
            let (_, _, enabled_manage, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled_manage == false, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should fail disable_manage when current_pool_sui_amount < pool_sui_amount
    #[test]
    #[expected_failure(abort_code = 1506, location = lending_core::pool_manager)]
    public fun test_disable_manage_fail() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 0, 0);

            pool_manager::update_deposit_for_testing(&mut pool_manager, 1_000000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            let (pool_sui_amount, _, enabled_manage, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled_manage == true, 0);
            assert!(pool_sui_amount == 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (pool_sui_amount, _, enabled_manage, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled_manage == true, 0);
            assert!(pool_sui_amount == 1_000000000, 0);

            pool_manager::disable_manage_for_testing(&mut pool_manager, 1);
            let (_, _, enabled_manage, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(enabled_manage == false, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should set_target_balance_amount correctly update from default 1M SUI to 500K SUI
    #[test]
    public fun test_set_target_balance_amount() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (_, _, _, target_balance_amount) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target_balance_amount == 1_000000 * 1_000000000, 0);

            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 500_000 * 1_000000000);
            let (_, _, _, target_balance_amount) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target_balance_amount == 500_000 * 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should set_target_balance_amount correctly update to 2M SUI
    #[test]
    public fun test_set_target_balance_amount_2m() {
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let (_, _, _, target_balance_amount) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target_balance_amount == 1_000000 * 1_000000000, 0);

            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 2_000_000 * 1_000000000);
            let (_, _, _, target_balance_amount) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(target_balance_amount == 2_000_000 * 1_000000000, 0);

            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should refresh_after_deposit stake excess SUI to vSUI when pool balance (150 SUI) exceeds target (80 SUI)
    #[test]
    public fun test_refresh_after_deposit() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 0, 0);

            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            // deposit 150 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 150_000_000_000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 150_000_000_000, 0);

            // Create actual pool balance = 150 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(150_000_000_000);

            // Set target = 80 SUI, so excess (150-80=70 SUI) will be staked to vSUI
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 80_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Verify state
            assert!(original_sui_amount == 150_000_000_000, 0); // 100 SUI recorded
            // Init ratio of Sui: vSui is 1:1
            assert!(vsui_balance_amount == 70_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 80_000_000_000, 0); // Pool around target

            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::end(s);
    }

    // Should refresh_after_deposit unstake vSUI when pool balance (10 SUI) is below target (30 SUI) - (user withdraw)
    #[test]
    public fun test_refresh_after_deposit_unstake() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(pool_sui_amount == 0, 0);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 10_000_000_000);

            // Create actual pool balance = 50 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(50_000_000_000);
            // deposit 50 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 50_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // Verify state
            assert!(original_sui_amount == 50_000_000_000, 0); // 50 SUI recorded
            assert!(vsui_balance_amount == 40_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 10_000_000_000, 0); // Pool around target

            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 30_000_000_000);
            // Create actual pool balance = 10 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(10_000_000_000);
            // Refresh: this will unstake vSui to Sui
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            // assert!(original_sui_amount == 5_000_000_000, 0); // 5 SUI recorded
            assert!(vsui_balance_amount == 20_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 30_000_000_000, 0); // Pool around target

            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::end(s);
    }

    // Should prepare_before_withdraw return empty balance when current pool has sufficient SUI (50 SUI available, 30 SUI needed)
    #[test]
    public fun test_prepare_before_withdraw_sufficient_pool_sui() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 30_000_000_000);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                1,
                10,
                &mut system_state,
                ts::ctx(&mut s)
            );

            // Should receive 0 SUI 
            let result_amount = balance::value(&result_balance);
            assert!(result_amount == 0, 0);

            test_utils::destroy(result_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::end(s);
    }

    // Should prepare_before_withdraw unstake vSUI when pool lacks sufficient SUI (50 SUI available, 60 SUI needed)
    #[test]
    public fun test_prepare_before_withdraw_insufficient_pool_sui() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);

            // Create actual pool balance = 100 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            // deposit 100 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000_000, 0); // 100 SUI recorded
            assert!(vsui_balance_amount == 50_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); // Pool around target

            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                60_000_000_000,
                50_000_000_000,
                &mut system_state,
                ts::ctx(&mut s)
            );

            let result_amount = balance::value(&result_balance);
            std::debug::print(&result_amount);

            test_utils::destroy(result_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::end(s);
    }

    // Should test prepare_before_withdraw with zero withdraw_amount 
    #[test]
    public fun test_prepare_before_withdraw_zero_withdraw_amount() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 30_000_000_000);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                0,
                50_000_000_000,
                &mut system_state,
                ts::ctx(&mut s)
            );

            // Should receive 0 SUI 
            let result_amount = balance::value(&result_balance);
            assert!(result_amount == 0, 0);

            test_utils::destroy(result_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::end(s);
    }

    // Should prepare_before_withdraw unstake all vsui if request amount > total vsui amount (edge case when vsui excahnge ratio decrease)
    #[test]
    public fun test_prepare_before_withdraw_unstake_all_vsui() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 30_000_000_000);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            // Create actual pool balance = 100 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            // deposit 100 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000_000, 0); // 100 SUI recorded
            assert!(vsui_balance_amount == 50_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); // Pool around target

            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 30_000_000_000);
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                100_000_000_000,
                50_000_000_000,
                &mut system_state,
                ts::ctx(&mut s)
            );

            // Should receive 0 SUI 
            let result_amount = balance::value(&result_balance);
            assert!(result_amount == 50_000_000_000, 0);

            let (_, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(vsui_balance_amount == 0, 0); // Should have vSUI now

            test_utils::destroy(result_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::end(s);
    }

    // Should prepare_before_withdraw the round-up buffer amount when try to withdraw a very small amount
    #[test]
    public fun test_prepare_before_withdraw_round_up_buffer_amount() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 30_000_000_000);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            // Create actual pool balance = 100 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            // deposit 100 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000_000, 0); // 100 SUI recorded
            assert!(vsui_balance_amount == 50_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); // Pool around target

            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 30_000_000_000);
            let result_balance = pool_manager::prepare_before_withdraw_for_testing<sui::sui::SUI>(
                &mut pool_manager,
                100_000_000,
                0,
                &mut system_state,
                ts::ctx(&mut s)
            );

            let result_amount = balance::value(&result_balance);
            std::debug::print(&result_amount);

            let (_, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            std::debug::print(&vsui_balance_amount);

            test_utils::destroy(result_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::end(s);
    }

    // Should get_treasury_sui_amount return 0 when total_sui <= pool_sui_amount (no yield)
    #[test]
    public fun test_get_treasury_sui_amount_no_yield() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            // Create actual pool balance = 100 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            // deposit 100 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000_000, 0); // 100 SUI recorded
            assert!(vsui_balance_amount == 50_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); // Pool around target
            let treasury_sui_amount = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 50_000_000_000);
            assert!(treasury_sui_amount == 0, 0);
            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::end(s);
    }

    // Should get_treasury_sui_amount correctly calculate treasury as (total_sui - pool_sui_amount) with yield #1
    #[test]
    public fun test_get_treasury_sui_amount_with_yield_1() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            // Create actual pool balance = 100 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            // deposit 100 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000_000, 0); // 100 SUI recorded
            assert!(vsui_balance_amount == 50_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); // Pool around target
            let treasury_sui_amount = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 60_000_000_000);
            assert!(treasury_sui_amount == 10_000_000_000, 0);
            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::end(s);
    }

    // Should get_treasury_sui_amount correctly calculate treasury as (total_sui - pool_sui_amount) with yield #2
    #[test]
    public fun test_get_treasury_sui_amount_with_yield_2() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };

        // Step 1: Setup initial state - stake some SUI to create vSUI
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);

            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);

            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);

            // print(&original_sui_amount);
            // print(&vsui_balance_amount);
            // print(&balance::value(&pool_balance));

            // Verify state
            assert!(vsui_balance_amount == 50_000_000_000, 0); 
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); 

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        
        // Step 2: Advance epoch to complete pending stake
        advance_epoch(&mut s);
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            // Refresh stake pool to sync state after pending stake completes
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(50_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        
        // Step 3: Advance epoch to generate yield (increase vSUI exchange rate)
        // Now vSUI is actively participating in staking, so it will receive rewards
        advance_epoch_with_reward_amounts(0, 10, &mut s);

        // Step 4: Refresh stake to merge rewards into vSUI balance
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let pool_current_balance = 50_000_000_000;

            // Get treasury amount before refresh
            let treasury_amount_before_refresh = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, pool_current_balance);
            std::debug::print(&treasury_amount_before_refresh);
            assert!(treasury_amount_before_refresh == 0, 0); // pool is not refreshed

            // Refresh stake to merge rewards
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(50_000_000_000);
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            // Get treasury amount after refresh
            let treasury_sui_amount = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, pool_current_balance);
            std::debug::print(&treasury_sui_amount);

            test_utils::destroy(pool_balance);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        // Step 5: take treasury
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let treasury_vsui = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 50_000_000_000, &mut system_state, ts::ctx(&mut s));
            let treasury_vsui_amount = balance::value(&treasury_vsui);
            // treasury_vsui_amount should be less than treasury_sui_amount in the last step
            std::debug::print(&treasury_vsui_amount);

            test_utils::destroy(treasury_vsui);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);

    }

    // Should take_vsui_from_treasury return 0 when no yield is available
    #[test]
    public fun test_take_vsui_from_treasury_no_yield() {
        use sui::balance;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            // Create actual pool balance = 100 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            // deposit 100 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000_000, 0); // 100 SUI recorded
            assert!(vsui_balance_amount == 50_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); // Pool around target
            let treasury_sui_amount = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 50_000_000_000);
            assert!(treasury_sui_amount == 0, 0);
            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);

            let vsui_to_unstake = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 50_000_000_000, &mut system_state, ts::ctx(&mut s));

            assert!(balance::value(&vsui_to_unstake) == 0, 0);
            test_utils::destroy(vsui_to_unstake);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should unstake_vsui successfully convert vSUI coin back to SUI coin
    #[test]
    public fun test_unstake_vsui_successfully_convert_vsui_coin_back_to_sui_coin() {
        use sui::balance;
        use sui::coin;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            // Create actual pool balance = 100 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            // deposit 100 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000_000, 0); // 100 SUI recorded
            assert!(vsui_balance_amount == 50_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); // Pool around target
            let treasury_sui_amount = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 50_000_000_000);
            assert!(treasury_sui_amount == 0, 0);
            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            let vsui_to_unstake = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 80_000_000_000, &mut system_state, ts::ctx(&mut s));
            std::debug::print(&balance::value(&vsui_to_unstake));

            if (balance::value(&vsui_to_unstake) > 0) {
                let vsui_coin = coin::from_balance(vsui_to_unstake, ts::ctx(&mut s));
                let sui_coin = pool_manager::unstake_vsui_for_testing(&mut pool_manager, &mut system_state, vsui_coin, ts::ctx(&mut s));

                // Should receive SUI back
                std::debug::print(&coin::value(&sui_coin));
                assert!(coin::value(&sui_coin) > 0, 0);

                test_utils::destroy(sui_coin);
            } else {
                test_utils::destroy(vsui_to_unstake);
            };
            // test_utils::destroy(vsui_to_unstake);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should unstake a large amount
    #[test]
    public fun test_unstake_a_large_amount() {
        use sui::balance;
        use sui::coin;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            // Create actual pool balance = 100 Million SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000_000_000);
            // deposit 100 Million SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000_000_000_000, 0); // 100 Million SUI recorded
            assert!(vsui_balance_amount == 100_000_000_000_000_000 - 50_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); // Pool around target
            let treasury_sui_amount = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 50_000_000_000);
            assert!(treasury_sui_amount == 0, 0);
            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            // pool sui amount (8 Million SUI) -> vsui_to_unstake (8m + (10m - 50) - 10m = 7.99995m)
            let vsui_to_unstake = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 8_000_000_000_000_000, &mut system_state, ts::ctx(&mut s));
            std::debug::print(&balance::value(&vsui_to_unstake));

            if (balance::value(&vsui_to_unstake) > 0) {
                let vsui_coin = coin::from_balance(vsui_to_unstake, ts::ctx(&mut s));
                let sui_coin = pool_manager::unstake_vsui_for_testing(&mut pool_manager, &mut system_state, vsui_coin, ts::ctx(&mut s));

                // Should receive SUI back
                std::debug::print(&coin::value(&sui_coin));
                assert!(coin::value(&sui_coin) > 0, 0);

                test_utils::destroy(sui_coin);
            } else {
                test_utils::destroy(vsui_to_unstake);
            };
            // test_utils::destroy(vsui_to_unstake);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // Should unstake a small amount
    #[test]
    public fun test_unstake_a_small_amount() {
        use sui::balance;
        use sui::coin;
        use sui::test_utils;
        let s = ts::begin(OWNER);
        {
            init_pool_manager(&mut s);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            // enable manage
            pool_manager::enable_manage_for_testing(&mut pool_manager);
            pool_manager::set_target_sui_amount_for_testing(&mut pool_manager, 50_000_000_000);

            // Create actual pool balance = 100 SUI
            let pool_balance = balance::create_for_testing<sui::sui::SUI>(100_000_000_000);
            // deposit 100 SUI
            pool_manager::update_deposit_for_testing(&mut pool_manager, 100_000_000_000);

            // Refresh: this will stake excess SUI to vSUI
            pool_manager::refresh_stake_for_testing(&mut pool_manager, &mut pool_balance, &mut system_state, ts::ctx(&mut s));

            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(&pool_manager);
            assert!(original_sui_amount == 100_000_000_000, 0); // 100 SUI recorded
            assert!(vsui_balance_amount == 50_000_000_000, 0); // Should have vSUI now
            assert!(balance::value(&pool_balance) == 50_000_000_000, 0); // Pool around target
            let treasury_sui_amount = pool_manager::get_treasury_sui_amount_for_testing(&pool_manager, 50_000_000_000);
            assert!(treasury_sui_amount == 0, 0);
            test_utils::destroy(pool_balance);
            ts::return_to_sender(&s, pool_manager);
            ts::return_shared(system_state);
        };
        ts::next_tx(&mut s, OWNER);
        {
            let pool_manager = ts::take_from_sender<SuiPoolManager>(&s);
            let system_state = ts::take_shared<SuiSystemState>(&s);
            // pool sui amount (50.11) -> vsui_to_unstake (0.11 MIST)
            let vsui_to_unstake = pool_manager::take_vsui_from_treasury_for_testing(&mut pool_manager, 50_110_000_000, &mut system_state, ts::ctx(&mut s));
            std::debug::print(&balance::value(&vsui_to_unstake));

            if (balance::value(&vsui_to_unstake) > 0) {
                let vsui_coin = coin::from_balance(vsui_to_unstake, ts::ctx(&mut s));
                let sui_coin = pool_manager::unstake_vsui_for_testing(&mut pool_manager, &mut system_state, vsui_coin, ts::ctx(&mut s));

                // Should receive SUI back
                std::debug::print(&coin::value(&sui_coin));
                assert!(coin::value(&sui_coin) > 0, 0);

                test_utils::destroy(sui_coin);
            } else {
                test_utils::destroy(vsui_to_unstake);
            };
            // test_utils::destroy(vsui_to_unstake);
            ts::return_shared(system_state);
            ts::return_to_sender(&s, pool_manager);
        };
        ts::end(s);
    }

    // User A deposit 100 Sui and USDC, User B Deposit 100 Sui and USDC, make some borrows
    // Pass 1 year, update vsui exchange
    // Enable fund manage, set target as 100 SUI
    // Pass 1 year, update vsui exchange
    // User B withdarw 50S SUI
    // Set target as 100 SUI
    // Pass 1 year, update vsui exchange
    // Take treasury
    // Pass 1 year
    // User A withdraw all
    // User B withdraw all
    #[test]
    public fun test_integration_1() {
        use sui::balance;
        use sui::test_utils;
        let scenario = ts::begin(OWNER);
        let clock = clock::create_for_testing(ts::ctx(&mut scenario));

        setup_integration_test_base(&mut scenario, &clock);

        // User A deposit 100 Sui and USDC, User B Deposit 100 Sui and USDC, make some borrows
        incentive_v3_util::user_deposit<SUI>(&mut scenario, UserA, 0, 100_000000000, &clock);
        incentive_v3_util::user_deposit<USDC>(&mut scenario, UserA, 1, 100_000000000, &clock);

        incentive_v3_util::user_deposit<SUI>(&mut scenario, UserB, 0, 100_000000000, &clock);
        incentive_v3_util::user_deposit<USDC>(&mut scenario, UserB, 1, 100_000000000, &clock);
        // incentive_v3_util::user_borrow<USDC>(&mut scenario, UserB, 1, 10_000000000, &clock);
        // incentive_v3_util::user_repay<USDC>(&mut scenario, UserB, 1, 10_000000000, &clock);


        // Pass 1 year, update vsui exchange
        ts::next_tx(&mut scenario, OWNER);
        {
            clock::increment_for_testing(&mut clock, 365 * 86400 * 1000);
        };
        advance_epoch_with_reward_amounts(0, 0, &mut scenario);

        // User B withdarw 50 SUI
        incentive_v3_util::user_withdraw<SUI>(&mut scenario, UserB, 0, 50_000000000, &clock);

        // create pool manager
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let stake_pool = ts::take_from_sender<StakePool>(&scenario);
            let metadata = ts::take_from_sender<Metadata<CERT>>(&scenario);
            let pool_cap = ts::take_from_sender<PoolAdminCap>(&scenario);

            // Attach a pool manager with a target of 50 SUI
            pool::init_sui_pool_manager(&pool_cap, &mut sui_pool, stake_pool, metadata, 50_000_000_000, ts::ctx(&mut scenario));

            ts::return_to_sender(&scenario, pool_cap);
            ts::return_shared(sui_pool);
        };

        ts::next_tx(&mut scenario, OWNER);
        {
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(&scenario);
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            // enable manage
            pool::enable_manage(&pool_admin_cap, &mut sui_pool);
            // Refresh: this will unstake vSui to Sui
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            // Get pool_manager from pool's dynamic field after using sui_pool
            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&original_sui_amount);
            std::debug::print(&vsui_balance_amount);

            // test_utils::destroy(pool_balance);
            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
            ts::return_to_sender(&scenario, pool_admin_cap);
        };

        // Set target as 100 SUI
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(&scenario);
            pool::set_target_sui_amount(&pool_admin_cap, &mut sui_pool, 100_000000000, &mut system_state, ts::ctx(&mut scenario));
            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
            ts::return_to_sender(&scenario, pool_admin_cap);
        };
        // Pass 1 year, update vsui exchange
        ts::next_tx(&mut scenario, OWNER);
        {
            clock::increment_for_testing(&mut clock, 365 * 86400 * 1000);
        };
        advance_epoch_with_reward_amounts(0, 30, &mut scenario);

        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_manager = pool::get_pool_manager(&mut sui_pool);

            // Get treasury amount before refresh
            let treasury_amount_before_refresh = pool::get_treasury_sui_amount(&mut sui_pool);
            std::debug::print(&treasury_amount_before_refresh);
            // assert!(treasury_amount_before_refresh == 0, 0); // pool is not refreshed

            // Refresh stake to merge rewards
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            // Get treasury amount after refresh
            let treasury_sui_amount = pool::get_treasury_sui_amount(&mut sui_pool);
            std::debug::print(&treasury_sui_amount);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
        };

        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let pool_manager = pool::get_pool_manager(&mut sui_pool);

            // pool_manager::update_deposit_for_testing(&mut pool_manager, 2_000000000);
            let (pool_sui_amount, _, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&pool_sui_amount);
            // assert!(pool_sui_amount == 300_000000000, 0);
            ts::return_shared(sui_pool);
        };

        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(&scenario);

            pool::withdraw_vsui_from_treasury(&pool_admin_cap, &mut sui_pool, OWNER, &mut system_state, ts::ctx(&mut scenario));
            
            // Get pool_manager after using sui_pool
            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&pool_sui_amount);
            std::debug::print(&vsui_balance_amount);

            // assert!(pool_sui_amount == 300_000000000, 0);
            ts::return_shared(sui_pool);
            ts::return_to_sender(&scenario, pool_admin_cap);
            ts::return_shared(system_state);
        };
        advance_epoch_with_reward_amounts(0, 30, &mut scenario);
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_manager = pool::get_pool_manager(&mut sui_pool);

            // Get treasury amount before refresh
            let treasury_amount_before_refresh = pool::get_treasury_sui_amount(&mut sui_pool);
            std::debug::print(&treasury_amount_before_refresh);
            // assert!(treasury_amount_before_refresh == 0, 0); // pool is not refreshed

            // Refresh stake to merge rewards
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            // Get treasury amount after refresh
            let treasury_sui_amount = pool::get_treasury_sui_amount(&mut sui_pool);
            std::debug::print(&treasury_sui_amount);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
        };

        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(&scenario);

            pool::withdraw_vsui_from_treasury(&pool_admin_cap, &mut sui_pool, OWNER, &mut system_state, ts::ctx(&mut scenario));
            
            // Get pool_manager after using sui_pool
            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&pool_sui_amount);
            std::debug::print(&vsui_balance_amount);

            // assert!(pool_sui_amount == 300_000000000, 0);
            ts::return_shared(sui_pool);
            ts::return_to_sender(&scenario, pool_admin_cap);
            ts::return_shared(system_state);
        };

        incentive_v3_util::user_withdraw_v2<SUI>(&mut scenario, UserB, 0, 50_000000000, &clock);
        incentive_v3_util::user_withdraw_v2<SUI>(&mut scenario, UserA, 0, 100_000000000, &clock);

        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(&scenario);

            pool::withdraw_vsui_from_treasury(&pool_admin_cap, &mut sui_pool, UserB, &mut system_state, ts::ctx(&mut scenario));
            
            // Get pool_manager after using sui_pool
            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&pool_sui_amount);
            std::debug::print(&vsui_balance_amount);

            // assert!(pool_sui_amount == 300_000000000, 0);
            ts::return_shared(sui_pool);
            ts::return_to_sender(&scenario, pool_admin_cap);
            ts::return_shared(system_state);
        };


        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    #[test]
    public fun test_integration_2() {
        use sui::coin;
        use oracle::oracle::{OracleFeederCap};
        let scenario = ts::begin(OWNER);
        let clock = clock::create_for_testing(ts::ctx(&mut scenario));

        setup_integration_test_base(&mut scenario, &clock);

        // User A deposit 100 SUI and 300 USDC (more USDC for borrowing liquidity)
        incentive_v3_util::user_deposit<SUI>(&mut scenario, UserA, 0, 100_000000000, &clock);
        incentive_v3_util::user_deposit<USDC>(&mut scenario, UserA, 1, 300_000000, &clock);

        // User B deposit 150 SUI only
        incentive_v3_util::user_deposit<SUI>(&mut scenario, UserB, 0, 150_000000000, &clock);
        
        // User B borrow USDC (using only SUI as collateral)
        // Calculation: 150 SUI * 4 * 80% LTV = 480 USDC max borrow capacity
        // Borrow 160 USDC to make position risky but still healthy initially
        // Total supply: UserA 300 USDC, so 160 is safe
        incentive_v3_util::user_borrow<USDC>(&mut scenario, UserB, 1, 160_000000, &clock);

        // Pass 1 year, update vsui exchange
        ts::next_tx(&mut scenario, OWNER);
        {
            clock::increment_for_testing(&mut clock, 365 * 86400 * 1000);
        };
        advance_epoch_with_reward_amounts(0, 0, &mut scenario);

        // create pool manager
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let stake_pool = ts::take_from_sender<StakePool>(&scenario);
            let metadata = ts::take_from_sender<Metadata<CERT>>(&scenario);
            let pool_cap = ts::take_from_sender<PoolAdminCap>(&scenario);

            pool::init_sui_pool_manager(&pool_cap, &mut sui_pool, stake_pool, metadata, 100_000_000_000, ts::ctx(&mut scenario));

            ts::return_to_sender(&scenario, pool_cap);
            ts::return_shared(sui_pool);
        };

        ts::next_tx(&mut scenario, OWNER);
        {
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(&scenario);
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            // enable manage
            pool::enable_manage(&pool_admin_cap, &mut sui_pool);
            // Refresh: this will stake excess SUI to vSUI
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&original_sui_amount);
            std::debug::print(&vsui_balance_amount);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
            ts::return_to_sender(&scenario, pool_admin_cap);
        };

        // Pass 1 year, update vsui exchange to generate yield
        ts::next_tx(&mut scenario, OWNER);
        {
            clock::increment_for_testing(&mut clock, 365 * 86400 * 1000);
        };
        advance_epoch_with_reward_amounts(0, 30, &mut scenario);

        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_manager = pool::get_pool_manager(&mut sui_pool);

            // Get treasury amount before refresh
            let treasury_amount_before_refresh = pool::get_treasury_sui_amount(&mut sui_pool);
            std::debug::print(&treasury_amount_before_refresh);

            // Refresh stake to merge rewards
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            // Get treasury amount after refresh
            let treasury_sui_amount = pool::get_treasury_sui_amount(&mut sui_pool);
            std::debug::print(&treasury_sui_amount);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
        };

        // Lower SUI price to trigger liquidation (make UserB's position unhealthy)
        ts::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = ts::take_shared<PriceOracle>(&mut scenario);
            let oracle_feeder_cap = ts::take_from_sender<OracleFeederCap>(&mut scenario);

            // Lower SUI price to make position unhealthy
            // UserB only has SUI (150) as collateral (no USDC deposit)
            // SUI collateral: 150 * price * 85% (liquidation_threshold)
            // Borrowed: ~160 USDC (with interest after 2 years)
            // We need: 150 * price * 0.85 < 160
            // => price < 160 / (150 * 0.85) = 160 / 127.5 = 1.255
            // So let's drop to 1.2 to ensure liquidation
            oracle::update_token_price_for_testing(
                &oracle_feeder_cap,
                &clock,
                &mut price_oracle,
                SUI_ORACLE_ID,
                1_200000000,  // 1.2 USDC per SUI (30% of original)
            );

            ts::return_shared(price_oracle);
            ts::return_to_sender(&mut scenario, oracle_feeder_cap);
        };

        // Perform liquidation using entry_liquidation_v2
        ts::next_tx(&mut scenario, Liquidator);
        {
            let storage = ts::take_shared<Storage>(&mut scenario);
            let price_oracle = ts::take_shared<PriceOracle>(&mut scenario);
            let incentive_v2 = ts::take_shared<Incentive_V2>(&mut scenario);
            let incentive_v3 = ts::take_shared<Incentive_V3>(&mut scenario);
            let usdc_pool = ts::take_shared<Pool<USDC>>(&mut scenario);
            let sui_pool = ts::take_shared<Pool<SUI>>(&mut scenario);
            let system_state = ts::take_shared<SuiSystemState>(&mut scenario);
            
            // Liquidator provides USDC to repay UserB's debt
            // USDC has 6 decimals, so 50_000000 = 50 USDC
            let usdc_coin = coin::mint_for_testing<USDC>(50_000000, ts::ctx(&mut scenario));

            incentive_v3::entry_liquidation_v2<USDC, SUI>(
                &clock,
                &price_oracle,
                &mut storage,
                1,              // debt_asset: USDC
                &mut usdc_pool,
                usdc_coin,
                0,              // collateral_asset: SUI
                &mut sui_pool,
                UserB,          // liquidate_user
                50_000000,      // liquidate_amount (50 USDC with 6 decimals)
                &mut incentive_v2,
                &mut incentive_v3,
                &mut system_state,
                ts::ctx(&mut scenario)
            );

            // Check pool manager state after liquidation
            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&pool_sui_amount);
            std::debug::print(&vsui_balance_amount);

            ts::return_shared(storage);
            ts::return_shared(price_oracle);
            ts::return_shared(incentive_v2);
            ts::return_shared(incentive_v3);
            ts::return_shared(usdc_pool);
            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
        };

        // Pass another year to generate more yield
        ts::next_tx(&mut scenario, OWNER);
        {
            clock::increment_for_testing(&mut clock, 365 * 86400 * 1000);
        };
        advance_epoch_with_reward_amounts(0, 30, &mut scenario);

        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);

            // Refresh stake to merge rewards
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            // Get treasury amount after refresh
            let treasury_sui_amount = pool::get_treasury_sui_amount(&mut sui_pool);
            std::debug::print(&treasury_sui_amount);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
        };

        // Test withdraw_vsui_from_treasury after liquidation
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(&scenario);

            pool::withdraw_vsui_from_treasury(&pool_admin_cap, &mut sui_pool, OWNER, &mut system_state, ts::ctx(&mut scenario));
            
            // Get pool_manager after using sui_pool
            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&pool_sui_amount);
            std::debug::print(&vsui_balance_amount);

            ts::return_shared(sui_pool);
            ts::return_to_sender(&scenario, pool_admin_cap);
            ts::return_shared(system_state);
        };

        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    #[test]
    public fun test_integration_4() {
        use sui::coin;
        use sui::balance;
        use oracle::oracle::{OracleFeederCap};
        let scenario = ts::begin(OWNER);
        let clock = clock::create_for_testing(ts::ctx(&mut scenario));

        setup_integration_test_base(&mut scenario, &clock);

        // User B deposit to provide liquidity (needed for User A to borrow USDC)
        incentive_v3_util::user_deposit<USDC>(&mut scenario, UserB, 1, 300_000000, &clock);

        // Create pool manager
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let stake_pool = ts::take_from_sender<StakePool>(&scenario);
            let metadata = ts::take_from_sender<Metadata<CERT>>(&scenario);
            let pool_cap = ts::take_from_sender<PoolAdminCap>(&scenario);

            pool::init_sui_pool_manager(&pool_cap, &mut sui_pool, stake_pool, metadata, 50_000_000_000, ts::ctx(&mut scenario));

            ts::return_to_sender(&scenario, pool_cap);
            ts::return_shared(sui_pool);
        };

        // Enable pool manager
        ts::next_tx(&mut scenario, OWNER);
        {
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(&scenario);
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            // enable manage
            pool::enable_manage(&pool_admin_cap, &mut sui_pool);
            // Refresh: this will stake excess SUI to vSUI
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&1);
            std::debug::print(&original_sui_amount);
            std::debug::print(&vsui_balance_amount);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
            ts::return_to_sender(&scenario, pool_admin_cap);
        };

        // User A deposit 100 SUI
        incentive_v3_util::user_deposit<SUI>(&mut scenario, UserA, 0, 100_000000000, &clock);

        // User A borrow 200 USDC (using SUI as collateral)
        incentive_v3_util::user_borrow_v2<USDC>(&mut scenario, UserA, 1, 200_000000, &clock);

        // Pass 1 year, update vsui exchange
        ts::next_tx(&mut scenario, OWNER);
        {
            clock::increment_for_testing(&mut clock, 365 * 86400 * 1000);
        };
        advance_epoch_with_reward_amounts(0, 0, &mut scenario);

        // User A withdraw 10 SUI
        incentive_v3_util::user_withdraw_v2<SUI>(&mut scenario, UserA, 0, 10_000000000, &clock);

        // Create FlashLoanConfig
        ts::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = ts::take_from_sender<StorageAdminCap>(&mut scenario);
            let storage = ts::take_shared<Storage>(&mut scenario);
            manage::create_flash_loan_config_with_storage(&storage_admin_cap, &storage, ts::ctx(&mut scenario));
            ts::return_shared(storage);
            ts::return_to_sender(&mut scenario, storage_admin_cap);
        };

        // Create flash loan asset for SUI
        ts::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = ts::take_from_sender<StorageAdminCap>(&mut scenario);
            let flash_loan_config = ts::take_shared<FlashLoanConfig>(&mut scenario);
            let storage = ts::take_shared<Storage>(&mut scenario);
            let sui_pool = ts::take_shared<Pool<SUI>>(&mut scenario);

            manage::create_flash_loan_asset<SUI>(
                &storage_admin_cap,
                &mut flash_loan_config,
                &storage,
                &sui_pool,
                0,              // asset_id: SUI
                16,             // rate_to_supplier: 0.0016 (0.2% * 80%)
                4,              // rate_to_treasury: 0.0004 (0.2% * 20%)
                100000_000000000, // max: 100k SUI
                10_000000000,     // min: 10 SUI
                ts::ctx(&mut scenario)
            );

            ts::return_shared(sui_pool);
            ts::return_shared(storage);
            ts::return_shared(flash_loan_config);
            ts::return_to_sender(&mut scenario, storage_admin_cap);
        };

        // User A performs flashloan (SUI)
        ts::next_tx(&mut scenario, UserA);
        {
            let storage = ts::take_shared<Storage>(&mut scenario);
            let flash_loan_config = ts::take_shared<FlashLoanConfig>(&mut scenario);
            let sui_pool = ts::take_shared<Pool<SUI>>(&mut scenario);
            let system_state = ts::take_shared<SuiSystemState>(&mut scenario);

            let loan_amount = 50_000000000; // 50 SUI (reasonable amount based on pool liquidity)
            let (loan_balance, receipt) = lending::flash_loan_with_ctx_v2<SUI>(
                &flash_loan_config,
                &mut sui_pool,
                loan_amount,
                &mut system_state,
                ts::ctx(&mut scenario)
            );
            assert!(balance::value(&loan_balance) == loan_amount, 0);

            let (user, _, amount, pool, fee_to_supplier, fee_to_treasury) = flash_loan::parsed_receipt<SUI>(&receipt);
            assert!(user == UserA, 0);
            assert!(amount == loan_amount, 0);

            // Add fees to loan balance for repayment
            let fee_coin = coin::mint_for_testing<SUI>(fee_to_supplier + fee_to_treasury, ts::ctx(&mut scenario));
            let total_fee = coin::into_balance(fee_coin);
            balance::join(&mut loan_balance, total_fee);

            // Repay flashloan
            let excess_balance = lending::flash_repay_with_ctx<SUI>(
                &clock,
                &mut storage,
                &mut sui_pool,
                receipt,
                loan_balance,
                ts::ctx(&mut scenario)
            );

            if (balance::value(&excess_balance) == 0) {
                balance::destroy_zero(excess_balance);
            } else {
                let excess_coin = coin::from_balance(excess_balance, ts::ctx(&mut scenario));
                transfer::public_transfer(excess_coin, UserA);
            };

            // Check pool_manager state after flashloan
            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount, vsui_balance_after, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&2);
            std::debug::print(&pool_sui_amount);
            std::debug::print(&vsui_balance_after);

            ts::return_shared(storage);
            ts::return_shared(flash_loan_config);
            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
        };

        // Change price to trigger liquidation (make UserA's position unhealthy)
        // UserA has: 90 SUI (100 - 10 withdrawn) as collateral, borrowed 200 USDC (with interest after 1 year)
        // When SUI price drops or USDC price rises, the position becomes unhealthy
        ts::next_tx(&mut scenario, OWNER);
        {
            let price_oracle = ts::take_shared<PriceOracle>(&mut scenario);
            let oracle_feeder_cap = ts::take_from_sender<OracleFeederCap>(&mut scenario);

            // Lower SUI price significantly to trigger liquidation
            // With 90 SUI collateral at 85% liquidation threshold and 200 USDC debt
            // Need to make: 90 SUI * price * 0.85 < 200 USDC * 1.0
            // => price < 200 / (90 * 0.85) = 200 / 76.5 = 2.61
            // Set SUI price to 2.0 to ensure liquidation
            oracle::update_token_price_for_testing(
                &oracle_feeder_cap,
                &clock,
                &mut price_oracle,
                SUI_ORACLE_ID,
                2_000000000,  // 2.0 USDC per SUI (50% of original 4.0)
            );

            ts::return_shared(price_oracle);
            ts::return_to_sender(&mut scenario, oracle_feeder_cap);
        };

        // Perform liquidation of USDC debt for UserA (using SUI as collateral)
        ts::next_tx(&mut scenario, Liquidator);
        {
            let storage = ts::take_shared<Storage>(&mut scenario);
            let price_oracle = ts::take_shared<PriceOracle>(&mut scenario);
            let incentive_v2 = ts::take_shared<Incentive_V2>(&mut scenario);
            let incentive_v3 = ts::take_shared<Incentive_V3>(&mut scenario);
            let sui_pool = ts::take_shared<Pool<SUI>>(&mut scenario);
            let usdc_pool = ts::take_shared<Pool<USDC>>(&mut scenario);
            let system_state = ts::take_shared<SuiSystemState>(&mut scenario);
            
            // Liquidator provides USDC to repay UserA's USDC debt
            let usdc_coin = coin::mint_for_testing<USDC>(100_000000, ts::ctx(&mut scenario));

            incentive_v3::entry_liquidation_v2<USDC, SUI>(
                &clock,
                &price_oracle,
                &mut storage,
                1,              // debt_asset: USDC
                &mut usdc_pool,
                usdc_coin,
                0,              // collateral_asset: SUI
                &mut sui_pool,
                UserA,          // liquidate_user
                100_000000,     // liquidate_amount (100 USDC with interest)
                &mut incentive_v2,
                &mut incentive_v3,
                &mut system_state,
                ts::ctx(&mut scenario)
            );

            // Check pool manager state after liquidation
            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&3);
            std::debug::print(&pool_sui_amount);
            std::debug::print(&vsui_balance_amount);

            ts::return_shared(storage);
            ts::return_shared(price_oracle);
            ts::return_shared(incentive_v2);
            ts::return_shared(incentive_v3);
            ts::return_shared(sui_pool);
            ts::return_shared(usdc_pool);
            ts::return_shared(system_state);
        };

        // User A repay all remaining USDC debt
        incentive_v3_util::user_repay<USDC>(&mut scenario, UserA, 1, 150_000000, &clock);

        // Check final pool manager state
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            
            // Refresh stake to merge rewards
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount, vsui_balance_amount, enabled_manage, target_balance) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&4);
            std::debug::print(&pool_sui_amount);
            std::debug::print(&vsui_balance_amount);
            std::debug::print(&enabled_manage);
            std::debug::print(&target_balance);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
        };

        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    // Test case: User borrows 100 SUI and repays 150 SUI (overpayment scenario)
    // This tests how pool_manager handles overpayment during repayment
    // Should repay excess sui amount and return the excess amount to the user
    #[test]
    public fun Should_repay_excess_sui_amount() {
        use sui::balance;
        let scenario = ts::begin(OWNER);
        let clock = clock::create_for_testing(ts::ctx(&mut scenario));

        setup_integration_test_base(&mut scenario, &clock);

        // User B deposits USDC and SUI to provide liquidity (needed for User A to borrow SUI)
        incentive_v3_util::user_deposit<USDC>(&mut scenario, UserB, 1, 300_000000, &clock);
        incentive_v3_util::user_deposit<SUI>(&mut scenario, UserB, 0, 200_000000000, &clock);

        // Create pool manager
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let stake_pool = ts::take_from_sender<StakePool>(&scenario);
            let metadata = ts::take_from_sender<Metadata<CERT>>(&scenario);
            let pool_cap = ts::take_from_sender<PoolAdminCap>(&scenario);

            pool::init_sui_pool_manager(&pool_cap, &mut sui_pool, stake_pool, metadata, 50_000_000_000, ts::ctx(&mut scenario));

            ts::return_to_sender(&scenario, pool_cap);
            ts::return_shared(sui_pool);
        };

        // Enable pool manager
        ts::next_tx(&mut scenario, OWNER);
        {
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(&scenario);
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            // enable manage
            pool::enable_manage(&pool_admin_cap, &mut sui_pool);
            // Refresh: this will stake excess SUI to vSUI
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (original_sui_amount, vsui_balance_amount, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&1);
            std::debug::print(&original_sui_amount);
            std::debug::print(&vsui_balance_amount);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
            ts::return_to_sender(&scenario, pool_admin_cap);
        };

        // User A deposits USDC as collateral (needed to borrow SUI)
        incentive_v3_util::user_deposit<USDC>(&mut scenario, UserA, 1, 5000_000000, &clock);

        // Check pool_manager state after deposit
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            
            // Refresh stake after deposit
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount_before_borrow, vsui_balance_before_borrow, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&2);
            std::debug::print(&pool_sui_amount_before_borrow);
            std::debug::print(&vsui_balance_before_borrow);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
        };

        // User A borrows 100 SUI (using USDC as collateral)
        incentive_v3_util::user_borrow_v2<SUI>(&mut scenario, UserA, 0, 100_000000000, &clock);

        // Check pool_manager state after borrow
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            
            // Refresh stake after borrow
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount_after_borrow, vsui_balance_after_borrow, _, _) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&3);
            std::debug::print(&pool_sui_amount_after_borrow);
            std::debug::print(&vsui_balance_after_borrow);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
        };

        // User A repays 150 SUI (overpayment - more than borrowed amount)
        incentive_v3_util::user_repay<SUI>(&mut scenario, UserA, 0, 150_000000000, &clock);

        // Check pool_manager state after overpayment
        ts::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = ts::take_shared<Pool<SUI>>(&scenario);
            let system_state = ts::take_shared<SuiSystemState>(&scenario);
            
            // Refresh stake after repayment
            pool::refresh_stake(&mut sui_pool, &mut system_state, ts::ctx(&mut scenario));

            let pool_manager = pool::get_pool_manager(&mut sui_pool);
            let (pool_sui_amount_after_repay, vsui_balance_after_repay, enabled_manage, target_balance) = pool_manager::get_pool_manager_info(pool_manager);
            std::debug::print(&4);
            std::debug::print(&pool_sui_amount_after_repay);
            std::debug::print(&vsui_balance_after_repay);
            std::debug::print(&enabled_manage);
            std::debug::print(&target_balance);

            // Get pool info to see total SUI in pool
            let (pool_total_sui, _, _) = pool::get_pool_info(&sui_pool);
            std::debug::print(&pool_total_sui);

            ts::return_shared(sui_pool);
            ts::return_shared(system_state);
        };

        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    // Test case: User borrows 100 USDC and repays 150 USDC (overpayment scenario)
    // This tests how the system handles overpayment during USDC repayment
    // Should repay excess USDC amount and return the excess amount to the user
    #[test]
    public fun Should_repay_excess_usdc_amount() {
        let scenario = ts::begin(OWNER);
        let clock = clock::create_for_testing(ts::ctx(&mut scenario));

        setup_integration_test_base(&mut scenario, &clock);

        // User B deposits USDC and SUI to provide liquidity (needed for User A to borrow USDC)
        incentive_v3_util::user_deposit<USDC>(&mut scenario, UserB, 1, 300_000000, &clock);
        incentive_v3_util::user_deposit<SUI>(&mut scenario, UserB, 0, 200_000000000, &clock);

        // User A deposits SUI as collateral (needed to borrow USDC)
        incentive_v3_util::user_deposit<SUI>(&mut scenario, UserA, 0, 5000_000000000, &clock);

        // Check USDC pool state before borrow
        ts::next_tx(&mut scenario, OWNER);
        {
            let usdc_pool = ts::take_shared<Pool<USDC>>(&scenario);
            let (pool_total_usdc_before_borrow, _, _) = pool::get_pool_info(&usdc_pool);
            std::debug::print(&1);
            std::debug::print(&pool_total_usdc_before_borrow);

            ts::return_shared(usdc_pool);
        };

        // User A borrows 100 USDC (using SUI as collateral)
        incentive_v3_util::user_borrow_v2<USDC>(&mut scenario, UserA, 1, 100_000000, &clock);

        // Check USDC pool state after borrow
        ts::next_tx(&mut scenario, OWNER);
        {
            let usdc_pool = ts::take_shared<Pool<USDC>>(&scenario);
            let (pool_total_usdc_after_borrow, _, _) = pool::get_pool_info(&usdc_pool);
            std::debug::print(&2);
            std::debug::print(&pool_total_usdc_after_borrow);

            ts::return_shared(usdc_pool);
        };

        // User A repays 150 USDC (overpayment - more than borrowed amount)
        incentive_v3_util::user_repay<USDC>(&mut scenario, UserA, 1, 150_000000, &clock);

        // Check USDC pool state after overpayment
        ts::next_tx(&mut scenario, OWNER);
        {
            let usdc_pool = ts::take_shared<Pool<USDC>>(&scenario);
            let (pool_total_usdc_after_repay, _, _) = pool::get_pool_info(&usdc_pool);
            std::debug::print(&3);
            std::debug::print(&pool_total_usdc_after_repay);

            ts::return_shared(usdc_pool);
        };

        clock::destroy_for_testing(clock);
        ts::end(scenario);
    }

    #[test_only]
    public fun user_deposit<CoinType>(scenario: &mut Scenario, user: address, asset: u8, amount: u64, clock: &Clock) {
        ts::next_tx(scenario, user);
        {
            let pool = ts::take_shared<Pool<CoinType>>(scenario);
            let storage = ts::take_shared<Storage>(scenario);
            let incentive_v2 = ts::take_shared<Incentive_V2>(scenario);
            let incentive_v3 = ts::take_shared<Incentive_V3>(scenario);
            let coin = coin::mint_for_testing<CoinType>(amount, ts::ctx(scenario));
            incentive_v3::entry_deposit<CoinType>(clock, &mut storage, &mut pool, asset, coin, amount, &mut incentive_v2, &mut incentive_v3, ts::ctx(scenario));
            ts::return_shared(pool);
            ts::return_shared(storage);
            ts::return_shared(incentive_v2);
            ts::return_shared(incentive_v3);
        }; 
    }

    #[test_only]
    public fun initial_incentive_v2(scenario: &mut Scenario) {
        // create incentive owner cap
        ts::next_tx(scenario, OWNER);
        {
            let storage_owner_cap = ts::take_from_sender<StorageOwnerCap>(scenario);
            incentive_v2::create_and_transfer_owner(&storage_owner_cap, ts::ctx(scenario));
            ts::return_to_sender(scenario, storage_owner_cap);
        };
        
        // create incentive
        ts::next_tx(scenario, OWNER);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(scenario);
            incentive_v2::create_incentive(&owner_cap, ts::ctx(scenario));
            ts::return_to_sender(scenario, owner_cap);
        };
    }

    #[test_only]
    public fun initial_incentive_v3(scenario: &mut Scenario) {
        
        // create incentive
        ts::next_tx(scenario, OWNER);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(scenario);
            let storage = ts::take_shared<Storage>(scenario);
            manage::create_incentive_v3_with_storage(&owner_cap, &storage, ts::ctx(scenario));
            ts::return_shared(storage);
            ts::return_to_sender(scenario, owner_cap);
        };

        // create pool
        ts::next_tx(scenario, OWNER);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(scenario);
            let incentive = ts::take_shared<Incentive_V3>(scenario);
            let storage = ts::take_shared<Storage>(scenario);

            manage::create_incentive_v3_pool<SUI>(&owner_cap, &mut incentive, &storage, 0, ts::ctx(scenario));
            manage::create_incentive_v3_pool<USDC>(&owner_cap, &mut incentive, &storage, 1, ts::ctx(scenario));

            ts::return_shared(incentive);
            ts::return_shared(storage);
            ts::return_to_sender(scenario, owner_cap);
        };

        // create rule
        ts::next_tx(scenario, OWNER);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(scenario);
            let incentive = ts::take_shared<Incentive_V3>(scenario);
            let clock = clock::create_for_testing(ts::ctx(scenario));

            // SUI_TEST_V2 -> SUI, USDC, ETH, TEST -> supply, borrow
            manage::create_incentive_v3_rule<SUI, SUI>(&owner_cap, &clock, &mut incentive, 1, ts::ctx(scenario));
            manage::create_incentive_v3_rule<SUI, USDC>(&owner_cap, &clock, &mut incentive, 1, ts::ctx(scenario));

            manage::create_incentive_v3_rule<SUI, SUI>(&owner_cap, &clock, &mut incentive, 3, ts::ctx(scenario));
            manage::create_incentive_v3_rule<SUI, USDC>(&owner_cap, &clock, &mut incentive, 3, ts::ctx(scenario));
            
            // USDC_TEST_V2 -> SUI, USDC, ETH, TEST -> supply, borrow
            manage::create_incentive_v3_rule<USDC, SUI>(&owner_cap, &clock, &mut incentive, 1, ts::ctx(scenario));
            manage::create_incentive_v3_rule<USDC, USDC>(&owner_cap, &clock, &mut incentive, 1, ts::ctx(scenario));

            manage::create_incentive_v3_rule<USDC, SUI>(&owner_cap, &clock, &mut incentive, 3, ts::ctx(scenario));
            manage::create_incentive_v3_rule<USDC, USDC>(&owner_cap, &clock, &mut incentive, 3, ts::ctx(scenario));

            ts::return_shared(incentive);
            clock::destroy_for_testing(clock);
            ts::return_to_sender(scenario, owner_cap);
        };

        // deposit reward fund 
        ts::next_tx(scenario, OWNER);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(scenario);
            let storage = ts::take_shared<Storage>(scenario);

            manage::create_incentive_v3_reward_fund_with_storage<SUI>(&owner_cap, &storage, ts::ctx(scenario));
            manage::create_incentive_v3_reward_fund_with_storage<USDC>(&owner_cap, &storage, ts::ctx(scenario));
            ts::return_shared(storage);
            ts::return_to_sender(scenario, owner_cap);
        };

        // deposit fund 
        ts::next_tx(scenario, OWNER);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(scenario);
            let sui_funds = ts::take_shared<RewardFund<SUI>>(scenario);
            let usdc_funds = ts::take_shared<RewardFund<USDC>>(scenario);

            let amount = 1000000_000000000;
            let coin = coin::mint_for_testing<SUI>(amount, ts::ctx(scenario));
            manage::deposit_incentive_v3_reward_fund(&owner_cap, &mut sui_funds, coin, amount, ts::ctx(scenario));

            let amount = 1000000_000000;
            let coin = coin::mint_for_testing<USDC>(amount, ts::ctx(scenario));
            manage::deposit_incentive_v3_reward_fund(&owner_cap, &mut usdc_funds, coin, amount, ts::ctx(scenario));

            ts::return_shared(sui_funds);
            ts::return_shared(usdc_funds);
            ts::return_to_sender(scenario, owner_cap);
        };

        // set SUI reward rate 
        // 100 SUI per day for supply
        // 50 SUI per day for borrow
        ts::next_tx(scenario, OWNER);
        {
            let owner_cap = ts::take_from_sender<IncentiveOwnerCap>(scenario);
            let incentive = ts::take_shared<Incentive_V3>(scenario);
            let storage = ts::take_shared<Storage>(scenario);

            let clock = clock::create_for_testing(ts::ctx(scenario));

            let sui_funds = ts::take_shared<RewardFund<SUI>>(scenario);
            let (addr, _, _, _, _) = incentive_v3::get_rule_params_for_testing<SUI, SUI>(&incentive, 1);

            // set supply rate
            let e27: u256 = 1_000000000000000000000000000;
            let rate_per_day = 100_000000000;
            let rate_time = 86400000;
            manage::set_incentive_v3_reward_rate_by_rule_id<SUI>(&owner_cap, &clock, &mut incentive, &mut storage, addr, rate_per_day, rate_time, ts::ctx(scenario));

            // set borrow rate
            let (addr, _, _, _, _) = incentive_v3::get_rule_params_for_testing<SUI, SUI>(&incentive, 3);
            let rate_per_day = 50_000000000;
            let rate_time = 86400000;

            manage::set_incentive_v3_reward_rate_by_rule_id<SUI>(&owner_cap, &clock, &mut incentive, &mut storage, addr, rate_per_day, rate_time, ts::ctx(scenario));

            ts::return_shared(sui_funds);
            ts::return_shared(incentive);
            ts::return_shared(storage);
            clock::destroy_for_testing(clock);
            ts::return_to_sender(scenario, owner_cap);
        };
    }

    #[test_only]
    public fun setup_integration_test_base(scenario: &mut Scenario, clock: &Clock) {
        use liquid_staking::stake_pool::{AdminCap, OperatorCap};
        use sui::vec_map::{Self, VecMap};
        use sui::test_utils;

        // Create SuiSystemState with validators
        ts::next_tx(scenario, @0x0);
        {
            let ctx = ts::ctx(scenario);
            let validators = vector[
                create_validator_for_testing(VALIDATOR_ADDR_1, 100, ctx),
            ];
            create_sui_system_state_for_testing(validators, 0, 0, ctx);
        };

        advance_epoch(scenario);

        // init vsui
        ts::next_tx(scenario, OWNER);
        {
            cert::test_init(ts::ctx(scenario));
            stake_pool::init_for_testing(ts::ctx(scenario));
        };

        // unpause the stake pool and set validator weights
        ts::next_tx(scenario, OWNER);
        {
            let stake_pool = ts::take_from_sender<StakePool>(scenario);
            let metadata = ts::take_from_sender<Metadata<CERT>>(scenario);
            let operator = ts::take_from_sender<OperatorCap>(scenario);
            let admin = ts::take_from_sender<AdminCap>(scenario);

            let system_state = ts::take_shared<SuiSystemState>(scenario);
            let validator_weights = vec_map::empty<address, u64>();
            vec_map::insert(&mut validator_weights, VALIDATOR_ADDR_1, 1);

            let sui = sui::coin::mint_for_testing<SUI>(2_000_000_000, ts::ctx(scenario)); 

            stake_pool::set_paused(&mut stake_pool, &admin, false);
            let vsui = stake_pool::stake(&mut stake_pool, &mut metadata, &mut system_state, sui, ts::ctx(scenario));
            stake_pool::set_validator_weights(&mut stake_pool, &mut metadata, &mut system_state, &operator, validator_weights, ts::ctx(scenario));

            sui::test_utils::destroy(vsui);
            ts::return_to_sender(scenario, stake_pool);
            ts::return_to_sender(scenario, metadata);
            ts::return_to_sender(scenario, operator);
            ts::return_to_sender(scenario, admin);

            ts::return_shared(system_state);
        };

        ts::next_tx(scenario, OWNER);
        {
            pool::init_for_testing(ts::ctx(scenario));      // Initialization of pool
            storage::init_for_testing(ts::ctx(scenario));   // Initialization of storage
            oracle::init_for_testing(ts::ctx(scenario));    // Initialization of oracel
            incentive::init_for_testing(ts::ctx(scenario)); // Initialization of incentive
            sui_test_v2::init_for_testing(ts::ctx(scenario)); // Initialization of SUI coin
        };

        // Oracle: Init
        ts::next_tx(scenario, OWNER);
        {
            let price_oracle = ts::take_shared<PriceOracle>(scenario);
            let oracle_admin_cap = ts::take_from_sender<OracleAdminCap>(scenario);
            
            // set update interval to 1000 days
            oracle::set_update_interval(&oracle_admin_cap, &mut price_oracle, 1000 * 86400 * 1000);

            oracle::register_token_price(
                &oracle_admin_cap,
                clock,
                &mut price_oracle,
                SUI_ORACLE_ID,
                SUI_INITIAL_PRICE,
                SUI_DECIMALS,
            );

            oracle::register_token_price(
                &oracle_admin_cap,
                clock,
                &mut price_oracle,
                USDC_ORACLE_ID,
                USDC_INITIAL_PRICE,
                USDC_DECIMALS,
            );

            ts::return_shared(price_oracle);
            ts::return_to_sender(scenario, oracle_admin_cap);
        };

        ts::next_tx(scenario, OWNER);
        {
            let storage = ts::take_shared<Storage>(scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(scenario);
            let storage_admin_cap = ts::take_from_sender<StorageAdminCap>(scenario);

            storage::init_reserve_without_metadata_for_testing<SUI>(
                &storage_admin_cap,
                &pool_admin_cap,
                clock,
                &mut storage,
                SUI_ORACLE_ID,                                   // oracle id
                false,                                           // is_isolated
                2000000000000_000000000_000000000000000000000000000,  // supply_cap_ceiling: 20000000
                900000000000000000000000000,                     // borrow_cap_ceiling: 90%
                10000000000000000000000000,                      // base_rate: 1%
                800000000000000000000000000,                     // optimal_utilization: 80%
                50000000000000000000000000,                      // multiplier: 5%
                1090000000000000000000000000,                     // jump_rate_multiplier: 109%
                0,                     // reserve_factor: 0%
                800000000000000000000000000,                     // ltv: 80%
                0,                     // treasury_factor: 0%
                350000000000000000000000000,                     // liquidation_ratio: 35%
                50000000000000000000000000,                      // liquidation_bonus: 5%
                850000000000000000000000000,                     // liquidation_threshold: 85%
                SUI_DECIMALS,                                     // decimals: 9
                ts::ctx(scenario)
            );

            ts::return_shared(storage);
            ts::return_to_sender(scenario, pool_admin_cap);
            ts::return_to_sender(scenario, storage_admin_cap);
        };

        // Protocol: Adding USDC pools
        ts::next_tx(scenario, OWNER);
        {
            let storage = ts::take_shared<Storage>(scenario);
            let pool_admin_cap = ts::take_from_sender<PoolAdminCap>(scenario);
            let storage_admin_cap = ts::take_from_sender<StorageAdminCap>(scenario);

            storage::init_reserve_without_metadata_for_testing<USDC>(
                &storage_admin_cap,
                &pool_admin_cap,
                clock,
                &mut storage,
                USDC_ORACLE_ID,                                   // oracle id
                false,                                           // is_isolated
                20000000_000000000_000000000000000000000000000,  // supply_cap_ceiling: 20000000
                900000000000000000000000000,                     // borrow_cap_ceiling: 90%
                10000000000000000000000000,                      // base_rate: 1%
                800000000000000000000000000,                     // optimal_utilization: 80%
                40000000000000000000000000,                      // multiplier: 4%
                800000000000000000000000000,                    // jump_rate_multiplier: 80%
                0,                     // reserve_factor: 0%
                700000000000000000000000000,                     // ltv: 70%
                0,                     // treasury_factor: 0%
                350000000000000000000000000,                     // liquidation_ratio: 35%
                50000000000000000000000000,                      // liquidation_bonus: 5%
                750000000000000000000000000,                     // liquidation_threshold: 75%
                USDC_DECIMALS,                                     // decimals: 6
                ts::ctx(scenario)
            );

            ts::return_shared(storage);
            ts::return_to_sender(scenario, pool_admin_cap);
            ts::return_to_sender(scenario, storage_admin_cap);
        };

        initial_incentive_v2(scenario);
        initial_incentive_v3(scenario);
    }

}