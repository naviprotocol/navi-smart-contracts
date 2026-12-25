#[allow(unused)]
#[test_only]
module lending_core_public_api_tests::account_cap_tests {
    use sui::test_scenario::{Self};
    use std::ascii::{Self};

    use lending_core::account::{Self};

    const USER: address = @0xB;

    // Test 1: Set and get account name
    #[test]
    public fun test_set_and_get_account_name() {
        let scenario = test_scenario::begin(USER);

        // Create account cap through lending deposit
        test_scenario::next_tx(&mut scenario, USER);
        let cap = {
            account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario))
        };

        // Set account name
        let name = ascii::string(b"Alice's Account");
        account::set_account_name(&mut cap, name);

        // Get account info and verify
        let (account_name, _, _, _) = account::get_account_info(&cap);
        assert!(account_name == name, 0);

        // Clean up
        account::delete_account_cap_for_testing(cap);
        test_scenario::end(scenario);
    }

    // Test 2: Set and get account description
    #[test]
    public fun test_set_and_get_account_description() {
        let scenario = test_scenario::begin(USER);

        test_scenario::next_tx(&mut scenario, USER);
        let cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        let description = ascii::string(b"Main trading account");
        account::set_account_description(&mut cap, description);

        let (_, account_description, _, _) = account::get_account_info(&cap);
        assert!(account_description == description, 0);

        account::delete_account_cap_for_testing(cap);
        test_scenario::end(scenario);
    }

    // Test 3: Set and get last update time
    #[test]
    public fun test_set_and_get_last_update_time() {
        let scenario = test_scenario::begin(USER);

        test_scenario::next_tx(&mut scenario, USER);
        let cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        let update_time = ascii::string(b"2024-01-15 10:30:00");
        account::set_last_update_time(&mut cap, update_time);

        let (_, _, last_update_time, _) = account::get_account_info(&cap);
        assert!(last_update_time == update_time, 0);

        account::delete_account_cap_for_testing(cap);
        test_scenario::end(scenario);
    }

    // Test 4: Set and get market balance
    #[test]
    public fun test_set_and_get_market_balance() {
        let scenario = test_scenario::begin(USER);

        test_scenario::next_tx(&mut scenario, USER);
        let cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        let balance = ascii::string(b"1000.50 USDC");
        account::set_market_balance(&mut cap, balance);

        let (_, _, _, market_balance) = account::get_account_info(&cap);
        assert!(market_balance == balance, 0);

        account::delete_account_cap_for_testing(cap);
        test_scenario::end(scenario);
    }

    // Test 5: Get all account info
    #[test]
    public fun test_get_all_account_info() {
        let scenario = test_scenario::begin(USER);

        test_scenario::next_tx(&mut scenario, USER);
        let cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        let name = ascii::string(b"Test Account");
        let description = ascii::string(b"Test Description");
        let time = ascii::string(b"2024-01-15");
        let balance = ascii::string(b"500 USDC");

        account::set_account_name(&mut cap, name);
        account::set_account_description(&mut cap, description);
        account::set_last_update_time(&mut cap, time);
        account::set_market_balance(&mut cap, balance);

        let (n, d, t, b) = account::get_account_info(&cap);
        assert!(n == name, 0);
        assert!(d == description, 1);
        assert!(t == time, 2);
        assert!(b == balance, 3);

        account::delete_account_cap_for_testing(cap);
        test_scenario::end(scenario);
    }

    // Test 6: Update existing fields
    #[test]
    public fun test_update_existing_fields() {
        let scenario = test_scenario::begin(USER);

        test_scenario::next_tx(&mut scenario, USER);
        let cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        // Set initial value
        let initial_name = ascii::string(b"Initial Name");
        account::set_account_name(&mut cap, initial_name);

        let (name1, _, _, _) = account::get_account_info(&cap);
        assert!(name1 == initial_name, 0);

        // Update to new value
        let updated_name = ascii::string(b"Updated Name");
        account::set_account_name(&mut cap, updated_name);

        let (name2, _, _, _) = account::get_account_info(&cap);
        assert!(name2 == updated_name, 1);

        account::delete_account_cap_for_testing(cap);
        test_scenario::end(scenario);
    }

    // Test 7: Empty strings
    #[test]
    public fun test_empty_strings() {
        let scenario = test_scenario::begin(USER);

        test_scenario::next_tx(&mut scenario, USER);
        let cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        // Set empty strings
        let empty = ascii::string(b"");
        account::set_account_name(&mut cap, empty);
        account::set_account_description(&mut cap, empty);

        let (name, description, _, _) = account::get_account_info(&cap);
        assert!(name == empty, 0);
        assert!(description == empty, 1);

        account::delete_account_cap_for_testing(cap);
        test_scenario::end(scenario);
    }

    // Test 8: Set all fields in different order
    #[test]
    public fun test_set_all_fields() {
        let scenario = test_scenario::begin(USER);

        test_scenario::next_tx(&mut scenario, USER);
        let cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        // Set fields in reverse order
        let balance = ascii::string(b"2000 USDC");
        let time = ascii::string(b"2024-12-31");
        let description = ascii::string(b"Premium Account");
        let name = ascii::string(b"Bob");

        account::set_market_balance(&mut cap, balance);
        account::set_last_update_time(&mut cap, time);
        account::set_account_description(&mut cap, description);
        account::set_account_name(&mut cap, name);

        let (n, d, t, b) = account::get_account_info(&cap);
        assert!(n == name, 0);
        assert!(d == description, 1);
        assert!(t == time, 2);
        assert!(b == balance, 3);

        account::delete_account_cap_for_testing(cap);
        test_scenario::end(scenario);
    }

    // Test 9: Multiple updates to same field
    #[test]
    public fun test_multiple_updates() {
        let scenario = test_scenario::begin(USER);

        test_scenario::next_tx(&mut scenario, USER);
        let cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        // Update balance multiple times
        let balance1 = ascii::string(b"100 USDC");
        account::set_market_balance(&mut cap, balance1);

        let balance2 = ascii::string(b"200 USDC");
        account::set_market_balance(&mut cap, balance2);

        let balance3 = ascii::string(b"300 USDC");
        account::set_market_balance(&mut cap, balance3);

        let (_, _, _, final_balance) = account::get_account_info(&cap);
        assert!(final_balance == balance3, 0);

        account::delete_account_cap_for_testing(cap);
        test_scenario::end(scenario);
    }

    // Test 10: Account owner verification
    #[test]
    public fun test_account_owner() {
        let scenario = test_scenario::begin(USER);

        test_scenario::next_tx(&mut scenario, USER);
        let cap = account::create_account_cap_for_testing(test_scenario::ctx(&mut scenario));

        let owner = account::account_owner(&cap);
        std::debug::print(&b"Account owner:");
        std::debug::print(&owner);

        account::delete_account_cap_for_testing(cap);
        test_scenario::end(scenario);
    }
}
