#[test_only]
module lending_core::pause_granular_tests {
    use sui::clock;
    use sui::coin;
    use sui::balance;
    use sui::test_scenario::{Self, Scenario};

    use lending_core::base;
    use lending_core::base_lending_tests;
    use lending_core::constants;
    use lending_core::lending;
    use lending_core::flash_loan::{Config as FlashLoanConfig};
    use lending_core::pool::{Pool};
    use lending_core::storage::{Self, Storage, OwnerCap, PauseCap};
    use lending_core::sui_test::{SUI_TEST};
    use lending_core::sui_test_v2::{SUI_TEST_V2};
    use lending_core::incentive_v3_util;

    const OWNER: address = @0xA;
    const GUARDIAN: address = @0x6a6a;
    const ALICE: address = @0xaaaaaaaa;

    fun mint_pause_cap(scenario: &mut Scenario) {
        test_scenario::next_tx(scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(scenario);
            storage::mint_pause_cap(&owner_cap, GUARDIAN, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, owner_cap);
        };
    }

    fun pause_ops(scenario: &mut Scenario, flags: u64) {
        test_scenario::next_tx(scenario, GUARDIAN);
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let cap = test_scenario::take_from_sender<PauseCap>(scenario);
            storage::pause_operations(&cap, &mut storage, flags);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(scenario, cap);
        };
    }

    fun unpause_ops(scenario: &mut Scenario, flags: u64) {
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(scenario);
            storage::unpause_operations(&owner_cap, &mut storage, flags);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(scenario, owner_cap);
        };
    }

    fun one(op: u8): u64 { 1 << op }

    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_pause_deposit_blocks_deposit() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        incentive_v3_util::init_protocol(&mut scenario);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_supply()));
        incentive_v3_util::user_deposit<SUI_TEST_V2>(&mut scenario, ALICE, 0, 1000_000000000, &clock);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_pause_withdraw_blocks_withdraw() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        incentive_v3_util::init_protocol(&mut scenario);
        incentive_v3_util::user_deposit<SUI_TEST_V2>(&mut scenario, ALICE, 0, 1000_000000000, &clock);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_withdraw()));
        incentive_v3_util::user_withdraw<SUI_TEST_V2>(&mut scenario, ALICE, 0, 1_000000000, &clock);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_pause_repay_blocks_repay() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        incentive_v3_util::init_protocol(&mut scenario);
        incentive_v3_util::user_deposit<SUI_TEST_V2>(&mut scenario, ALICE, 0, 1000_000000000, &clock);
        incentive_v3_util::user_borrow<SUI_TEST_V2>(&mut scenario, ALICE, 0, 10_000000000, &clock);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_repay()) | one(constants::option_type_liquidation()));
        incentive_v3_util::user_repay<SUI_TEST_V2>(&mut scenario, ALICE, 0, 5_000000000, &clock);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_pause_deposit_leaves_borrow_open() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        incentive_v3_util::init_protocol(&mut scenario);
        incentive_v3_util::user_deposit<SUI_TEST_V2>(&mut scenario, ALICE, 0, 1000_000000000, &clock);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_supply()));

        incentive_v3_util::user_borrow<SUI_TEST_V2>(&mut scenario, ALICE, 0, 10_000000000, &clock);
        assert!(incentive_v3_util::get_coin_amount<SUI_TEST_V2>(&mut scenario, ALICE) == 10_000000000, 0);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(storage::pause_flags(&storage) == 2, 1);
            assert!(!storage::pause(&storage), 2);
            assert!(storage::is_operation_paused(&storage, constants::option_type_supply()), 3);
            assert!(!storage::is_operation_paused(&storage, constants::option_type_borrow()), 4);
            test_scenario::return_shared(storage);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_owner_unpause_reopens_deposit() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        incentive_v3_util::init_protocol(&mut scenario);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_supply()));
        unpause_ops(&mut scenario, one(constants::option_type_supply()));
        incentive_v3_util::user_deposit<SUI_TEST_V2>(&mut scenario, ALICE, 0, 1000_000000000, &clock);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let (total_supply, _) = storage::get_total_supply(&mut storage, 0);
            assert!(total_supply == 1000_000000000, 0);
            assert!(storage::pause_flags(&storage) == 0, 1);
            test_scenario::return_shared(storage);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_pause_flags_bookkeeping() {
        let scenario = test_scenario::begin(OWNER);
        incentive_v3_util::init_protocol(&mut scenario);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_supply()) | one(constants::option_type_borrow()));
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(storage::pause_flags(&storage) == 10, 0); // (1 << 1) | (1 << 3)
            test_scenario::return_shared(storage);
        };
        unpause_ops(&mut scenario, one(constants::option_type_supply()));
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(storage::pause_flags(&storage) == 8, 1);
            test_scenario::return_shared(storage);
        };
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_pause_all_with_pause_cap_blocks_borrow() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        incentive_v3_util::init_protocol(&mut scenario);
        incentive_v3_util::user_deposit<SUI_TEST_V2>(&mut scenario, ALICE, 0, 1000_000000000, &clock);
        mint_pause_cap(&mut scenario);
        test_scenario::next_tx(&mut scenario, GUARDIAN);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let cap = test_scenario::take_from_sender<PauseCap>(&scenario);
            storage::pause_all(&cap, &mut storage);
            assert!(storage::pause(&storage), 0);
            assert!(storage::pause_flags(&storage) == 0, 1);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(&scenario, cap);
        };
        incentive_v3_util::user_borrow<SUI_TEST_V2>(&mut scenario, ALICE, 0, 10_000000000, &clock);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_pause_claim_reward_blocks_claim() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        incentive_v3_util::init_protocol(&mut scenario);
        incentive_v3_util::user_deposit<SUI_TEST_V2>(&mut scenario, ALICE, 0, 1000_000000000, &clock);
        clock::increment_for_testing(&mut clock, 86400 * 1000);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_claim_reward()));
        incentive_v3_util::user_claim_reward<SUI_TEST_V2, SUI_TEST_V2>(&mut scenario, ALICE, 1, &clock);
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_pause_flash_loan_blocks_repay() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &clock);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let sui_pool = test_scenario::take_shared<Pool<SUI_TEST>>(&scenario);
            let sui_coin = coin::mint_for_testing<SUI_TEST>(1000000_000000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_deposit_for_testing(&mut scenario, &clock, &mut sui_pool, sui_coin, 0, 1000000_000000000);
            test_scenario::return_shared(sui_pool);
        };
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_flash_loan()));

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let config = test_scenario::take_shared<FlashLoanConfig>(&scenario);
            let sui_pool = test_scenario::take_shared<Pool<SUI_TEST>>(&scenario);
            let (loan_balance, receipt) = lending::flash_loan_with_ctx<SUI_TEST>(&config, &mut sui_pool, 100_000000000, test_scenario::ctx(&mut scenario));
            let fee = coin::mint_for_testing<SUI_TEST>(1_000000000, test_scenario::ctx(&mut scenario));
            balance::join(&mut loan_balance, coin::into_balance(fee));
            let excess = lending::flash_repay_with_ctx<SUI_TEST>(&clock, &mut storage, &mut sui_pool, receipt, loan_balance, test_scenario::ctx(&mut scenario));
            balance::destroy_for_testing(excess);
            test_scenario::return_shared(storage);
            test_scenario::return_shared(config);
            test_scenario::return_shared(sui_pool);
        };
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_destroy_pause_cap() {
        let scenario = test_scenario::begin(OWNER);
        incentive_v3_util::init_protocol(&mut scenario);
        mint_pause_cap(&mut scenario);
        test_scenario::next_tx(&mut scenario, GUARDIAN);
        {
            let cap = test_scenario::take_from_sender<PauseCap>(&scenario);
            storage::destroy_pause_cap(cap);
        };
        test_scenario::next_tx(&mut scenario, GUARDIAN);
        {
            assert!(!test_scenario::has_most_recent_for_sender<PauseCap>(&scenario), 0);
        };
        test_scenario::end(scenario);
    }

    // ------------------------------------------------------------------ repay => liquidation

    fun flags(scenario: &mut Scenario): u64 {
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let f = storage::pause_flags(&storage);
        test_scenario::return_shared(storage);
        f
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_pause_repay_without_liquidation_rejected() {
        let scenario = test_scenario::begin(OWNER);
        incentive_v3_util::init_protocol(&mut scenario);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_repay()));
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_pause_repay_with_liquidation_accepted() {
        let scenario = test_scenario::begin(OWNER);
        incentive_v3_util::init_protocol(&mut scenario);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_repay()) | one(constants::option_type_liquidation()));
        assert!(flags(&mut scenario) == 48, 0); // (1 << 4) | (1 << 5)
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_pause_liquidation_alone_accepted() {
        let scenario = test_scenario::begin(OWNER);
        incentive_v3_util::init_protocol(&mut scenario);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_liquidation()));
        assert!(flags(&mut scenario) == 32, 0); // 1 << 5
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1507, location = lending_core::storage)]
    public fun test_unpause_liquidation_while_repay_paused_rejected() {
        let scenario = test_scenario::begin(OWNER);
        incentive_v3_util::init_protocol(&mut scenario);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_repay()) | one(constants::option_type_liquidation()));
        unpause_ops(&mut scenario, one(constants::option_type_liquidation()));
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_unpause_repay_then_liquidation_accepted() {
        let scenario = test_scenario::begin(OWNER);
        incentive_v3_util::init_protocol(&mut scenario);
        mint_pause_cap(&mut scenario);
        pause_ops(&mut scenario, one(constants::option_type_repay()) | one(constants::option_type_liquidation()));
        unpause_ops(&mut scenario, one(constants::option_type_repay()));
        assert!(flags(&mut scenario) == 32, 0);
        unpause_ops(&mut scenario, one(constants::option_type_liquidation()));
        assert!(flags(&mut scenario) == 0, 1);
        test_scenario::end(scenario);
    }
}
