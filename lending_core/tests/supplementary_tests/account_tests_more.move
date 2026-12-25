#[test_only]
module lending_core::account_test_more {
    use sui::clock;
    use sui::test_scenario::{Self, Scenario};
    use sui::transfer;

    use lending_core::base;
    use lending_core::lending::{Self};
    
    const OWNER: address = @0xA;
    const OWNER2: address = @0xA;
    
    #[test_only]
    public fun create_account_cap_for_testing(scenario: &mut Scenario) {
        let cap = lending::create_account(test_scenario::ctx(scenario));
        transfer::public_transfer(cap, test_scenario::sender(scenario))
    }

    //Should create_account_cap successfully create an AccountCap with a valid UID and owner.
    #[test]
    public fun test_create_account_cap() {
        let scenario = test_scenario::begin(OWNER);
        let scenario2 = test_scenario::begin(OWNER2);
        let _clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));
        {
            base::initial_protocol(&mut scenario, &_clock);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            create_account_cap_for_testing(&mut scenario);
        };

        clock::destroy_for_testing(_clock);
        test_scenario::end(scenario);
        test_scenario::end(scenario2);
    }

}
