#[test_only]
module lending_core::incentive_v1_gap_tests {
    use std::type_name;
    use sui::balance;
    use sui::clock::{Self, Clock};
    use sui::coin::{Self, Coin};
    use sui::test_scenario::{Self, Scenario};
    use sui::transfer;

    use lending_core::global;
    use lending_core::base_lending_tests;
    use lending_core::incentive::{Self, Incentive, IncentiveBal};
    use lending_core::lending;
    use lending_core::pool::{Pool};
    use lending_core::storage::{Storage, OwnerCap as StorageOwnerCap};
    use lending_core::usdt_test::{USDT_TEST};

    const OWNER: address = @0xA;
    const USER_A: address = @0xA1;
    const USER_B: address = @0xB1;
    const RECIPIENT: address = @0xC1;

    // A legacy reward pool on the USDT reserve: 100_000_000_000 units of USDT_TEST over 10 days
    const USDT_ASSET: u8 = 0;
    const REWARD: u64 = 100_000_000_000;
    const START_MS: u64 = 1_000;
    const END_MS: u64 = 864_001_000;
    const HALFWAY_MS: u64 = 432_001_000;

    fun deposit(scenario: &mut Scenario, clock: &Clock, user: address, amount: u64) {
        test_scenario::next_tx(scenario, user);
        let pool = test_scenario::take_shared<Pool<USDT_TEST>>(scenario);
        let deposit_coin = coin::mint_for_testing<USDT_TEST>(amount, test_scenario::ctx(scenario));
        base_lending_tests::base_deposit_for_testing(scenario, clock, &mut pool, deposit_coin, USDT_ASSET, amount);
        test_scenario::return_shared(pool);
    }

    // Two users with equal deposits and a funded reward pool; the clock stands halfway through the period
    fun setup_reward_pool(scenario: &mut Scenario): Clock {
        global::init_protocol(scenario);
        let clock = clock::create_for_testing(test_scenario::ctx(scenario));
        deposit(scenario, &clock, USER_A, 1000_000000);
        deposit(scenario, &clock, USER_B, 1000_000000);

        test_scenario::next_tx(scenario, OWNER);
        {
            let incentive = test_scenario::take_shared<Incentive>(scenario);
            let funding = balance::create_for_testing<USDT_TEST>(REWARD);
            incentive::create_incentive_bal_for_testing<USDT_TEST>(
                &mut incentive, USDT_ASSET, START_MS, END_MS, funding, USDT_ASSET, test_scenario::ctx(scenario)
            );
            test_scenario::return_shared(incentive);
        };
        clock::set_for_testing(&mut clock, HALFWAY_MS);
        clock
    }

    #[test]
    public fun test_set_owner_and_set_admin() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);

            // add a new entry, then flip the existing entry
            incentive::set_owner(&mut incentive, 0xB, true, ctx);
            incentive::set_owner(&mut incentive, 0xB, false, ctx);

            incentive::set_admin(&mut incentive, 0xC, true, ctx);
            incentive::set_admin(&mut incentive, 0xC, false, ctx);

            test_scenario::return_shared(incentive);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1501, location = lending_core::incentive)]
    public fun test_set_owner_by_non_creator_rejected() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, @0xB);
        {
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);

            incentive::set_owner(&mut incentive, 0xB, true, ctx);

            test_scenario::return_shared(incentive);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1501, location = lending_core::incentive)]
    public fun test_set_admin_by_non_creator_rejected() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);

        test_scenario::next_tx(&mut scenario, @0xB);
        {
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let ctx = test_scenario::ctx(&mut scenario);

            incentive::set_admin(&mut incentive, 0xB, true, ctx);

            test_scenario::return_shared(incentive);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive)]
    public fun test_create_and_transfer_ownership_deprecated() {
        let scenario = test_scenario::begin(OWNER);
        {
            let ctx = test_scenario::ctx(&mut scenario);
            incentive::create_and_transfer_ownership(OWNER, ctx);
        };
        test_scenario::end(scenario);
    }

    // Halfway through the period half of the reward has accrued, shared equally by the two users;
    // the admin withdrawal returns the whole balance
    #[test]
    public fun test_legacy_reward_pool_views_and_admin_withdrawal() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup_reward_pool(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);

            assert!(incentive::get_pool_count(&incentive, USDT_ASSET) == 1, 0);
            assert!(incentive::get_pool_count(&incentive, 1) == 0, 1);
            let (start_time, end_time, rate, oracle_id) = incentive::get_pool_info(&incentive, USDT_ASSET, 0);
            assert!(start_time == START_MS, 2);
            assert!(end_time == END_MS, 3);
            // 100_000_000_000 / 864_000_000 ms, in ray
            assert!(rate == 115740740740740740740740740741, 4);
            assert!(oracle_id == USDT_ASSET, 5);

            let (coin_types, earned, oracle_ids) = incentive::earned(&incentive, &mut storage, &clock, USDT_ASSET, USER_A);
            assert!(coin_types == vector[type_name::into_string(type_name::get<USDT_TEST>())], 6);
            // 25_000_000_000 units, in ray
            assert!(earned == vector[25000000000000000000000000000000000000], 7);
            assert!(oracle_ids == vector[USDT_ASSET], 8);

            test_scenario::return_shared(storage);
            test_scenario::return_shared(incentive);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(&scenario);
            let bal = test_scenario::take_shared<IncentiveBal<USDT_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            incentive::admin_withdraw_incentive_bal<USDT_TEST>(&owner_cap, &storage, &mut bal, RECIPIENT, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_shared(bal);
            test_scenario::return_to_sender(&scenario, owner_cap);
        };

        test_scenario::next_tx(&mut scenario, RECIPIENT);
        {
            let withdrawn = test_scenario::take_from_sender<Coin<USDT_TEST>>(&scenario);
            assert!(coin::value(&withdrawn) == REWARD, 9);
            test_scenario::return_to_sender(&scenario, withdrawn);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // claim_reward is retired
    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive)]
    public fun test_claim_reward_is_retired() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup_reward_pool(&mut scenario);

        test_scenario::next_tx(&mut scenario, USER_A);
        {
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let bal = test_scenario::take_shared<IncentiveBal<USDT_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            incentive::claim_reward<USDT_TEST>(&mut incentive, &mut bal, &clock, &mut storage, USER_A, test_scenario::ctx(&mut scenario));
            test_scenario::return_shared(storage);
            test_scenario::return_shared(bal);
            test_scenario::return_shared(incentive);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // claim_reward_non_entry is retired
    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive)]
    public fun test_claim_reward_non_entry_is_retired() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup_reward_pool(&mut scenario);

        test_scenario::next_tx(&mut scenario, USER_A);
        {
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let bal = test_scenario::take_shared<IncentiveBal<USDT_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let reward = incentive::claim_reward_non_entry<USDT_TEST>(&mut incentive, &mut bal, &clock, &mut storage, test_scenario::ctx(&mut scenario));
            balance::destroy_zero(reward);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(bal);
            test_scenario::return_shared(incentive);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    // claim_reward_with_account_cap is retired
    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive)]
    public fun test_claim_reward_with_account_cap_is_retired() {
        let scenario = test_scenario::begin(OWNER);
        let clock = setup_reward_pool(&mut scenario);

        test_scenario::next_tx(&mut scenario, USER_A);
        {
            let incentive = test_scenario::take_shared<Incentive>(&scenario);
            let bal = test_scenario::take_shared<IncentiveBal<USDT_TEST>>(&scenario);
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let account_cap = lending::create_account(test_scenario::ctx(&mut scenario));
            let reward = incentive::claim_reward_with_account_cap<USDT_TEST>(&mut incentive, &mut bal, &clock, &mut storage, &account_cap);
            balance::destroy_zero(reward);
            transfer::public_transfer(account_cap, USER_A);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(bal);
            test_scenario::return_shared(incentive);
        };

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
