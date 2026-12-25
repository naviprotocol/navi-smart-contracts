#[test_only]
module lending_core::state_update_gap_tests {
    use std::vector;
    use sui::clock;
    use sui::coin;
    use sui::test_scenario::{Self, Scenario};

    use oracle::oracle::{PriceOracle};
    use lending_core::global;
    use lending_core::logic;
    use lending_core::lending;
    use lending_core::pool::{Pool};
    use lending_core::storage::{Self, Storage, OwnerCap as StorageOwnerCap};
    use lending_core::dynamic_calculator;
    use lending_core::usdt_test::{USDT_TEST};
    use lending_core::base_lending_tests::{Self};

    const OWNER: address = @0xA;

    const RAY: u256 = 1_000000000_000000000_000000000;

    const USDT_ASSET: u8 = 0;
    const ETH_ASSET: u8 = 1;

    // USDT_TEST has 6 decimals
    const DEPOSIT_AMOUNT: u64 = 10000_000000;
    const BORROW_AMOUNT: u64 = 4000_000000;

    const ONE_YEAR_MS: u64 = 31536000000;

    // OWNER deposits 10000 USDT and borrows 4000 USDT, all at timestamp 0
    #[test_only]
    fun setup_with_position(scenario: &mut Scenario) {
        global::init_protocol(scenario);

        test_scenario::next_tx(scenario, OWNER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(scenario));

            let deposit_coin = coin::mint_for_testing<USDT_TEST>(DEPOSIT_AMOUNT, test_scenario::ctx(scenario));
            base_lending_tests::base_deposit_for_testing(scenario, &clock, &mut pool, deposit_coin, USDT_ASSET, DEPOSIT_AMOUNT);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };

        test_scenario::next_tx(scenario, OWNER);
        {
            let pool = test_scenario::take_shared<Pool<USDT_TEST>>(scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(scenario));

            base_lending_tests::base_borrow_for_testing(scenario, &clock, &mut pool, USDT_ASSET, BORROW_AMOUNT);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(pool);
        };
    }

    #[test]
    public fun test_update_state_of_user() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            clock::increment_for_testing(&mut clock, ONE_YEAR_MS);

            // The projected indexes and the ones written by update_state must agree exactly
            let (expected_supply_index, expected_borrow_index) = dynamic_calculator::calculate_current_index(&clock, &mut storage, USDT_ASSET);

            lending::update_state_of_user(&clock, &mut storage, OWNER);

            let (supply_index, borrow_index) = storage::get_index(&mut storage, USDT_ASSET);
            assert!(supply_index == expected_supply_index, 0);
            assert!(borrow_index == expected_borrow_index, 1);
            // With a 40% utilization the position accrues real interest
            assert!(borrow_index > RAY, 2);
            assert!(supply_index > RAY, 3);
            assert!(storage::get_last_update_timestamp(&storage, USDT_ASSET) == ONE_YEAR_MS, 4);

            // OWNER never touched the ETH reserve: it must remain untouched
            assert!(storage::get_last_update_timestamp(&storage, ETH_ASSET) == 0, 5);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_update_state_of_all() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
            clock::increment_for_testing(&mut clock, ONE_YEAR_MS);

            let (expected_supply_index, expected_borrow_index) = dynamic_calculator::calculate_current_index(&clock, &mut storage, USDT_ASSET);

            lending::update_state_of_all(&clock, &mut storage);

            let (supply_index, borrow_index) = storage::get_index(&mut storage, USDT_ASSET);
            assert!(supply_index == expected_supply_index, 0);
            assert!(borrow_index == expected_borrow_index, 1);

            // Every reserve gets its timestamp bumped, even idle ones
            let (_, reserves_count) = storage::get_storage_info_for_testing(&storage);
            let i = 0;
            while (i < reserves_count) {
                assert!(storage::get_last_update_timestamp(&storage, i) == ONE_YEAR_MS, 2);
                i = i + 1;
            };

            // Idle ETH reserve has zero rates: indexes stay exactly at RAY
            let (eth_supply_index, eth_borrow_index) = storage::get_index(&mut storage, ETH_ASSET);
            assert!(eth_supply_index == RAY, 3);
            assert!(eth_borrow_index == RAY, 4);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_update_state_of_user_rejected_when_paused() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(&scenario);
            storage::set_pause(&owner_cap, &mut storage, true);
            test_scenario::return_to_sender(&scenario, owner_cap);
            test_scenario::return_shared(storage);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            lending::update_state_of_user(&clock, &mut storage, OWNER);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_update_state_of_all_rejected_when_paused() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(&scenario);
            storage::set_pause(&owner_cap, &mut storage, true);
            test_scenario::return_to_sender(&scenario, owner_cap);
            test_scenario::return_shared(storage);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            lending::update_state_of_all(&clock, &mut storage);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_user_health_factor_batch() {
        let user_no_position = @0xC;
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let users = vector::empty<address>();
            vector::push_back(&mut users, OWNER);
            vector::push_back(&mut users, user_no_position);

            let health_factors = logic::user_health_factor_batch(&clock, &oracle, &mut storage, users);

            assert!(vector::length(&health_factors) == 2, 0);
            // 10000 collateral / 4000 debt at 85% threshold: HF = 2.125
            assert!(*vector::borrow(&health_factors, 0) == 2125000000000000000000000000, 1);
            // A user without a loan has an infinite health factor
            assert!(*vector::borrow(&health_factors, 1) == sui::address::max(), 2);

            // The batch result must agree with the single-user calculation
            let single = logic::user_health_factor(&clock, &mut storage, &oracle, OWNER);
            assert!(*vector::borrow(&health_factors, 0) == single, 3);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }

    #[test]
    public fun test_user_health_factor_batch_empty() {
        let scenario = test_scenario::begin(OWNER);
        setup_with_position(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            let oracle = test_scenario::take_shared<PriceOracle>(&scenario);
            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            let health_factors = logic::user_health_factor_batch(&clock, &oracle, &mut storage, vector::empty<address>());
            assert!(vector::length(&health_factors) == 0, 0);

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(oracle);
            test_scenario::return_shared(storage);
        };

        test_scenario::end(scenario);
    }
}
