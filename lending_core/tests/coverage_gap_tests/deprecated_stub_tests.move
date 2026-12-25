// Every deprecated entrypoint must keep aborting unconditionally. These tests
// pin that behavior so none of them can be silently re-activated.
#[test_only]
module lending_core::deprecated_stub_tests {
    use sui::clock;
    use sui::coin;
    use sui::balance;
    use sui::transfer;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{PriceOracle};
    use lending_core::global;
    use lending_core::lending;
    use lending_core::manage;
    use lending_core::account::{AccountCap};
    use lending_core::storage::{Self, Storage, StorageAdminCap, OwnerCap as StorageOwnerCap};
    use lending_core::incentive::{Incentive as IncentiveV1};
    use lending_core::incentive_v2::{Self, OwnerCap as IncentiveOwnerCap, Incentive};
    use lending_core::pool::{Pool, PoolAdminCap};
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::eth_test::{ETH_TEST};

    const OWNER: address = @0xA;

    #[test_only]
    fun setup_with_incentive_v2(scenario: &mut Scenario) {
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
            incentive_v2::create_incentive(&owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, owner_cap);
        };
    }

    // ---------- lending ----------

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::lending)]
    public fun test_lending_liquidation_call_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive = test_scenario::take_shared<IncentiveV1>(&scenario);
            let debt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let collateral_pool = test_scenario::take_shared<Pool<ETH_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);
            let debt_coin = coin::mint_for_testing<USDT_TEST>(1, ctx);

            lending::liquidation_call<USDT_TEST, ETH_TEST>(
                &clock, &oracle, &mut storage, 0, &mut debt_pool, 1, &mut collateral_pool,
                debt_coin, @0xB, 1, &mut incentive, ctx);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(debt_pool);
            test_scenario::return_shared(collateral_pool);
            test_scenario::return_shared(incentive);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::lending)]
    public fun test_lending_delete_account_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        {
            let ctx = test_scenario::ctx(&mut scenario);
            let cap = lending::create_account(ctx);
            lending::delete_account(cap);
        };
        test_scenario::end(scenario);
    }

    // ---------- storage ----------

    #[test]
    #[expected_failure(abort_code = 1508, location = lending_core::storage)]
    public fun test_storage_withdraw_treasury_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let pool_admin_cap = test_scenario::take_from_sender<PoolAdminCap>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);

            storage::withdraw_treasury<USDT_TEST>(&storage_admin_cap, &pool_admin_cap, &mut storage, 0, &mut pool, 1, OWNER, ctx);

            test_scenario::return_to_sender(&scenario, pool_admin_cap);
            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::storage)]
    public fun test_storage_destory_user_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);

            storage::destory_user(&storage_admin_cap, &mut storage);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    // ---------- manage ----------

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::manage)]
    public fun test_manage_create_flash_loan_config_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_admin_cap = test_scenario::take_from_sender<StorageAdminCap>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);

            manage::create_flash_loan_config(&storage_admin_cap, ctx);

            test_scenario::return_to_sender(&scenario, storage_admin_cap);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::manage)]
    public fun test_manage_create_incentive_v3_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);

            manage::create_incentive_v3(&owner_cap, ctx);

            test_scenario::return_to_sender(&scenario, owner_cap);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::manage)]
    public fun test_manage_create_incentive_v3_reward_fund_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<IncentiveOwnerCap>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);

            manage::create_incentive_v3_reward_fund<USDT_TEST>(&owner_cap, ctx);

            test_scenario::return_to_sender(&scenario, owner_cap);
        };

        test_scenario::end(scenario);
    }

    // ---------- incentive_v2 ----------

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_entry_deposit_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive_v1 = test_scenario::take_shared<IncentiveV1>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);
            let deposit_coin = coin::mint_for_testing<USDT_TEST>(1, ctx);

            incentive_v2::entry_deposit<USDT_TEST>(&clock, &mut storage, &mut pool, 0, deposit_coin, 1, &mut incentive_v1, &mut incentive_v2, ctx);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v1);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_deposit_with_account_cap_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive_v1 = test_scenario::take_shared<IncentiveV1>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let cap = lending::create_account(ctx);
            let clock = clock::create_for_testing(ctx);
            let deposit_coin = coin::mint_for_testing<USDT_TEST>(1, ctx);

            incentive_v2::deposit_with_account_cap<USDT_TEST>(&clock, &mut storage, &mut pool, 0, deposit_coin, &mut incentive_v1, &mut incentive_v2, &cap);

            clock::destroy_for_testing(clock);
            transfer::public_transfer(cap, OWNER);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v1);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_entry_deposit_on_behalf_of_user_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let incentive_v1 = test_scenario::take_shared<IncentiveV1>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);
            let deposit_coin = coin::mint_for_testing<USDT_TEST>(1, ctx);

            incentive_v2::entry_deposit_on_behalf_of_user<USDT_TEST>(&clock, &mut storage, &mut pool, 0, deposit_coin, 1, @0xB, &mut incentive_v1, &mut incentive_v2, ctx);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v1);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_entry_withdraw_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v1 = test_scenario::take_shared<IncentiveV1>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);

            incentive_v2::entry_withdraw<USDT_TEST>(&clock, &oracle, &mut storage, &mut pool, 0, 1, &mut incentive_v1, &mut incentive_v2, ctx);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v1);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_withdraw_with_account_cap_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v1 = test_scenario::take_shared<IncentiveV1>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let cap = lending::create_account(ctx);
            let clock = clock::create_for_testing(ctx);

            let _balance = incentive_v2::withdraw_with_account_cap<USDT_TEST>(&clock, &oracle, &mut storage, &mut pool, 0, 1, &mut incentive_v1, &mut incentive_v2, &cap);

            balance::destroy_zero(_balance);
            clock::destroy_for_testing(clock);
            transfer::public_transfer(cap, OWNER);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v1);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_withdraw_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v1 = test_scenario::take_shared<IncentiveV1>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);

            let _balance = incentive_v2::withdraw<USDT_TEST>(&clock, &oracle, &mut storage, &mut pool, 0, 1, &mut incentive_v1, &mut incentive_v2, ctx);

            balance::destroy_zero(_balance);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v1);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_entry_borrow_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);

            incentive_v2::entry_borrow<USDT_TEST>(&clock, &oracle, &mut storage, &mut pool, 0, 1, &mut incentive_v2, ctx);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_borrow_with_account_cap_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let cap = lending::create_account(ctx);
            let clock = clock::create_for_testing(ctx);

            let _balance = incentive_v2::borrow_with_account_cap<USDT_TEST>(&clock, &oracle, &mut storage, &mut pool, 0, 1, &mut incentive_v2, &cap);

            balance::destroy_zero(_balance);
            clock::destroy_for_testing(clock);
            transfer::public_transfer(cap, OWNER);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_borrow_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);

            let _balance = incentive_v2::borrow<USDT_TEST>(&clock, &oracle, &mut storage, &mut pool, 0, 1, &mut incentive_v2, ctx);

            balance::destroy_zero(_balance);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_entry_repay_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);
            let repay_coin = coin::mint_for_testing<USDT_TEST>(1, ctx);

            incentive_v2::entry_repay<USDT_TEST>(&clock, &oracle, &mut storage, &mut pool, 0, repay_coin, 1, &mut incentive_v2, ctx);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_repay_with_account_cap_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let cap = lending::create_account(ctx);
            let clock = clock::create_for_testing(ctx);
            let repay_coin = coin::mint_for_testing<USDT_TEST>(1, ctx);

            let _balance = incentive_v2::repay_with_account_cap<USDT_TEST>(&clock, &oracle, &mut storage, &mut pool, 0, repay_coin, &mut incentive_v2, &cap);

            balance::destroy_zero(_balance);
            clock::destroy_for_testing(clock);
            transfer::public_transfer(cap, OWNER);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_entry_repay_on_behalf_of_user_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);
            let repay_coin = coin::mint_for_testing<USDT_TEST>(1, ctx);

            incentive_v2::entry_repay_on_behalf_of_user<USDT_TEST>(&clock, &oracle, &mut storage, &mut pool, 0, repay_coin, 1, @0xB, &mut incentive_v2, ctx);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_repay_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);
            let repay_coin = coin::mint_for_testing<USDT_TEST>(1, ctx);

            let _balance = incentive_v2::repay<USDT_TEST>(&clock, &oracle, &mut storage, &mut pool, 0, repay_coin, 1, &mut incentive_v2, ctx);

            balance::destroy_zero(_balance);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_entry_liquidation_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v1 = test_scenario::take_shared<IncentiveV1>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let debt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let collateral_pool = test_scenario::take_shared<Pool<ETH_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);
            let debt_coin = coin::mint_for_testing<USDT_TEST>(1, ctx);

            incentive_v2::entry_liquidation<USDT_TEST, ETH_TEST>(
                &clock, &oracle, &mut storage, 0, &mut debt_pool, debt_coin,
                1, &mut collateral_pool, @0xB, 1, &mut incentive_v1, &mut incentive_v2, ctx);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(debt_pool);
            test_scenario::return_shared(collateral_pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v1);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive_v2)]
    public fun test_v2_liquidation_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_incentive_v2(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let incentive_v1 = test_scenario::take_shared<IncentiveV1>(&scenario);
            let incentive_v2 = test_scenario::take_shared<Incentive>(&scenario);
            let debt_pool = test_scenario::take_shared<Pool<USDT_TEST>>(&scenario);
            let collateral_pool = test_scenario::take_shared<Pool<ETH_TEST>>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);
            let clock = clock::create_for_testing(ctx);
            let debt_balance = balance::create_for_testing<USDT_TEST>(1);

            let (_collateral_balance, _debt_balance) = incentive_v2::liquidation<USDT_TEST, ETH_TEST>(
                &clock, &oracle, &mut storage, 0, &mut debt_pool, debt_balance,
                1, &mut collateral_pool, @0xB, &mut incentive_v1, &mut incentive_v2, ctx);

            balance::destroy_zero(_collateral_balance);
            balance::destroy_zero(_debt_balance);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(debt_pool);
            test_scenario::return_shared(collateral_pool);
            test_scenario::return_shared(incentive_v2);
            test_scenario::return_shared(incentive_v1);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }
}
