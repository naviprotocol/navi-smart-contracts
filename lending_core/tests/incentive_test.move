#[test_only]
module lending_core::incentive_tests {
    use sui::clock;
    use sui::coin;
    use sui::test_scenario;

    use lending_core::global;
    use lending_core::incentive::{Self, Incentive};
    use lending_core::btc_test::BTC_TEST;

    const OWNER: address = @0xA;

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive)]
    public fun test_add_pool_disabled_for_non_creator() {
        let other = @0xB;

        let scenario = test_scenario::begin(OWNER);
        {
            global::init_protocol(&mut scenario);
        };

        test_scenario::next_tx(&mut scenario, other);
        {
            let i = test_scenario::take_shared<Incentive>(&scenario);

            let ctx = test_scenario::ctx(&mut scenario);
            let coin = coin::mint_for_testing<BTC_TEST>(100, ctx);
            let clock = clock::create_for_testing(ctx);

            incentive::add_pool<BTC_TEST>(&mut i, &clock, 0, 1, 1, coin, 100, 0, ctx);

            clock::destroy_for_testing(clock);

            test_scenario::return_shared(i);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive)]
    public fun test_add_pool_disabled_with_invalid_duration() {
        let scenario = test_scenario::begin(OWNER);
        {
            global::init_protocol(&mut scenario);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let i = test_scenario::take_shared<Incentive>(&scenario);
            let coin = coin::mint_for_testing<BTC_TEST>(100, test_scenario::ctx(&mut scenario));

            let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

            incentive::add_pool<BTC_TEST>(&mut i, &clock, 0, 1, 0, coin, 100, 0, test_scenario::ctx(&mut scenario));

            clock::destroy_for_testing(clock);
            test_scenario::return_shared(i);
        };

        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = lending_core::incentive)]
    public fun test_add_pool_disabled_for_creator() {
        let scenario = test_scenario::begin(OWNER);
        {
            global::init_protocol(&mut scenario);
        };

        test_scenario::next_tx(&mut scenario, OWNER);
        {
            let i = test_scenario::take_shared<Incentive>(&scenario);

            let ctx = test_scenario::ctx(&mut scenario);
            let coin = coin::mint_for_testing<BTC_TEST>(100, ctx);
            let clock = clock::create_for_testing(ctx);

            incentive::add_pool<BTC_TEST>(&mut i, &clock, 0, 1, 2, coin, 100, 0, ctx);
            clock::destroy_for_testing(clock);
            test_scenario::return_shared(i);
        };

        test_scenario::end(scenario);
    }
}
