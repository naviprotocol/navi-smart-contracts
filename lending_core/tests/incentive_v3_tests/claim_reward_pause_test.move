#[test_only]
module lending_core::claim_reward_pause_test {
    use sui::clock;
    use sui::test_scenario;

    use lending_core::storage::{Self, Storage, OwnerCap};
    use lending_core::sui_test_v2::{SUI_TEST_V2};
    use lending_core::incentive_v3_util;

    const OWNER: address = @0xA;
    const ALICE: address = @0xaaaaaaaa;

    fun set_pause(scenario: &mut test_scenario::Scenario, paused: bool) {
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage = test_scenario::take_shared<Storage>(scenario);
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(scenario);
            storage::set_pause(&owner_cap, &mut storage, paused);
            test_scenario::return_shared(storage);
            test_scenario::return_to_sender(scenario, owner_cap);
        };
    }

    #[test]
    #[expected_failure(abort_code = 1500, location = lending_core::storage)]
    public fun test_claim_reward_blocked_when_paused() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        incentive_v3_util::init_protocol(&mut scenario);
        incentive_v3_util::user_deposit<SUI_TEST_V2>(&mut scenario, ALICE, 0, 1000_000000000, &clock);
        clock::increment_for_testing(&mut clock, 86400 * 1000);

        set_pause(&mut scenario, true);
        incentive_v3_util::user_claim_reward<SUI_TEST_V2, SUI_TEST_V2>(&mut scenario, ALICE, 1, &clock);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_claim_reward_allowed_after_unpause() {
        let scenario = test_scenario::begin(OWNER);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        incentive_v3_util::init_protocol(&mut scenario);
        incentive_v3_util::user_deposit<SUI_TEST_V2>(&mut scenario, ALICE, 0, 1000_000000000, &clock);
        clock::increment_for_testing(&mut clock, 86400 * 1000);

        set_pause(&mut scenario, true);
        set_pause(&mut scenario, false);
        incentive_v3_util::user_claim_reward<SUI_TEST_V2, SUI_TEST_V2>(&mut scenario, ALICE, 1, &clock);
        // same rule and deposit as test_claim_reward_supply: 100 SUI per day for 1000 SUI supplied
        assert!(incentive_v3_util::get_coin_amount<SUI_TEST_V2>(&mut scenario, ALICE) == 100_000000000, 0);

        clock::destroy_for_testing(clock);
        test_scenario::end(scenario);
    }
}
