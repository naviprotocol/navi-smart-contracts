#[test_only]
module lending_core_public_api_tests::incentive_v2_gap_tests {
    use sui::test_scenario::{Self, Scenario};

    use lending_core::storage::{Self, Storage, OwnerCap as StorageOwnerCap};
    use lending_core::incentive_v2::{Self, OwnerCap, Incentive};

    const OWNER: address = @0xA;

    #[test_only]
    fun setup(scenario: &mut Scenario) {
        storage::init_for_testing(test_scenario::ctx(scenario));
        test_scenario::next_tx(scenario, OWNER);
        {
            let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(scenario);
            incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, storage_owner_cap);
        };
        test_scenario::next_tx(scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(scenario);
            incentive_v2::create_incentive(&owner_cap, test_scenario::ctx(scenario));
            test_scenario::return_to_sender(scenario, owner_cap);
        };
    }

    #[test]
    public fun test_option_constants() {
        assert!(incentive_v2::option_supply() == 1, 0);
        assert!(incentive_v2::option_withdraw() == 2, 1);
        assert!(incentive_v2::option_borrow() == 3, 2);
        assert!(incentive_v2::option_repay() == 4, 3);
    }

    #[test]
    public fun test_version_migrate_from_older_version() {
        let scenario = test_scenario::begin(OWNER);
        {
            storage::init_for_testing(test_scenario::ctx(&mut scenario));
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let storage_owner_cap = test_scenario::take_from_sender<StorageOwnerCap>(&scenario);
            incentive_v2::create_and_transfer_owner(&storage_owner_cap, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, storage_owner_cap);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(&scenario);
            incentive_v2::create_next_version_incentive_for_testing(&owner_cap, test_scenario::ctx(&mut scenario));
            test_scenario::return_to_sender(&scenario, owner_cap);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);

            // The freshly created object is at version 0; migration brings it to
            // the current version so the verification passes afterwards
            incentive_v2::version_migrate(&owner_cap, &mut incentive);
            incentive_v2::version_verification(&incentive);

            test_scenario::return_to_sender(&scenario, owner_cap);
            test_scenario::return_shared(incentive);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 1400, location = lending_core::incentive_v2)]
    public fun test_version_migrate_current_version_rejected() {
        let scenario = test_scenario::begin(OWNER);
        setup(&mut scenario);

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let owner_cap = test_scenario::take_from_sender<OwnerCap>(&scenario);
            let incentive = test_scenario::take_shared<Incentive>(&scenario);

            incentive_v2::version_migrate(&owner_cap, &mut incentive);

            test_scenario::return_to_sender(&scenario, owner_cap);
            test_scenario::return_shared(incentive);
        };

        test_scenario::end(scenario);
    }
}
