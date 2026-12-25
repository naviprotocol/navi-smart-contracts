// The restricted address list of a market: a listed address cannot withdraw or borrow; it can deposit and repay.
#[test_only]
module lending_core::restricted_address_tests {
    use sui::clock::{Self, Clock};
    use sui::coin;
    use sui::test_scenario::{Self, Scenario};

    use lending_core::base;
    use lending_core::base_lending_tests;
    use lending_core::pool::{Pool};
    use lending_core::storage::{Self, Storage, OwnerCap as StorageOwnerCap};
    use lending_core::usdc_test::{USDC_TEST};
    use lending_core::eth_test::{ETH_TEST};

    const OWNER: address = @0xA;
    const USER: address = @0xB;
    const OTHER_USER: address = @0xC;

    // base::initial_protocol: reserves SUI_TEST(0), USDC_TEST(1, $1), USDT_TEST(2), ETH_TEST(3, $2048, ltv 75%)
    const USDC_ASSET: u8 = 1;
    const ETH_ASSET: u8 = 3;

    // USER holds 1 ETH of collateral and 200 USDC of debt
    fun setup(): (Scenario, Clock) {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        base::initial_protocol(&mut scenario, &clock);
        deposit<USDC_TEST>(&mut scenario, &clock, OWNER, USDC_ASSET, 10000_000000);
        deposit<ETH_TEST>(&mut scenario, &clock, USER, ETH_ASSET, 1_000000000);
        borrow_usdc(&mut scenario, &clock, 200_000000);
        (scenario, clock)
    }

    fun finish(scenario: Scenario, clock: Clock) {
        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    fun deposit<T>(scenario: &mut Scenario, clock: &Clock, user: address, asset: u8, amount: u64) {
        test_scenario::next_tx(scenario, user);
        let pool = test_scenario::take_shared<Pool<T>>(scenario);
        let deposit_coin = coin::mint_for_testing<T>(amount, test_scenario::ctx(scenario));
        base_lending_tests::base_deposit_for_testing<T>(scenario, clock, &mut pool, deposit_coin, asset, amount);
        test_scenario::return_shared(pool);
    }

    fun borrow_usdc(scenario: &mut Scenario, clock: &Clock, amount: u64) {
        test_scenario::next_tx(scenario, USER);
        let pool = test_scenario::take_shared<Pool<USDC_TEST>>(scenario);
        base_lending_tests::base_borrow_for_testing<USDC_TEST>(scenario, clock, &mut pool, USDC_ASSET, amount);
        test_scenario::return_shared(pool);
    }

    fun set_restricted(scenario: &mut Scenario, user: address, restricted: bool) {
        test_scenario::next_tx(scenario, OWNER);
        let owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(scenario);
        let storage = test_scenario::take_shared<Storage>(scenario);
        storage::set_restricted(&owner_cap, &mut storage, user, restricted);
        assert!(storage::is_restricted(&storage, user) == restricted, 100);
        test_scenario::return_shared(storage);
        test_scenario::return_to_sender(scenario, owner_cap);
    }

    fun balances(scenario: &mut Scenario, asset: u8): (u256, u256) {
        test_scenario::next_tx(scenario, USER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        let (supply, debt) = storage::get_user_balance(&mut storage, asset, USER);
        test_scenario::return_shared(storage);
        (supply, debt)
    }

    // Listing and unlisting are idempotent and affect only the given address
    #[test]
    public fun test_list_and_unlist_address() {
        let (scenario, clock) = setup();
        set_restricted(&mut scenario, USER, true);
        set_restricted(&mut scenario, USER, true);
        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(&scenario);
            assert!(!storage::is_restricted(&storage, OTHER_USER), 0);
            test_scenario::return_shared(storage);
        };
        set_restricted(&mut scenario, USER, false);
        set_restricted(&mut scenario, USER, false);
        borrow_usdc(&mut scenario, &clock, 1_000000);
        let (_, debt) = balances(&mut scenario, USDC_ASSET);
        assert!(debt == 201_000000000, 1);
        finish(scenario, clock);
    }

    #[test]
    public fun test_restricted_address_can_deposit_and_repay() {
        let (scenario, clock) = setup();
        set_restricted(&mut scenario, USER, true);

        deposit<ETH_TEST>(&mut scenario, &clock, USER, ETH_ASSET, 1_000000000);
        let (supply, _) = balances(&mut scenario, ETH_ASSET);
        assert!(supply == 2_000000000, 0);

        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<USDC_TEST>>(&scenario);
            let repay_coin = coin::mint_for_testing<USDC_TEST>(50_000000, test_scenario::ctx(&mut scenario));
            base_lending_tests::base_repay_for_testing<USDC_TEST>(&mut scenario, &clock, &mut pool, repay_coin, USDC_ASSET, 50_000000);
            test_scenario::return_shared(pool);
        };
        let (_, debt) = balances(&mut scenario, USDC_ASSET);
        assert!(debt == 150_000000000, 1);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1608, location = lending_core::logic)]
    public fun test_restricted_address_cannot_borrow() {
        let (scenario, clock) = setup();
        set_restricted(&mut scenario, USER, true);
        borrow_usdc(&mut scenario, &clock, 1_000000);
        finish(scenario, clock);
    }

    #[test]
    #[expected_failure(abort_code = 1608, location = lending_core::logic)]
    public fun test_restricted_address_cannot_withdraw() {
        let (scenario, clock) = setup();
        set_restricted(&mut scenario, USER, true);
        test_scenario::next_tx(&mut scenario, USER);
        {
            let pool = test_scenario::take_shared<Pool<ETH_TEST>>(&scenario);
            base_lending_tests::base_withdraw_for_testing<ETH_TEST>(&mut scenario, &clock, &mut pool, ETH_ASSET, 100000000);
            test_scenario::return_shared(pool);
        };
        finish(scenario, clock);
    }
}
