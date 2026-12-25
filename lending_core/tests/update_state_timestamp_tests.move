#[test_only]
#[allow(unused_mut_ref)]
module lending_core::update_state_timestamp_tests {
    use sui::clock;
    use sui::test_scenario::{Self, Scenario};

    use lending_core::ray_math;
    use lending_core::global;
    use lending_core::logic::{Self};
    use lending_core::storage::{Self, Storage};

    const OWNER: address = @0xA;
    const ASSET: u8 = 0;

    // 5% supply rate, 10% borrow rate, both in ray.
    const SUPPLY_RATE: u256 = 50000000000000000000000000;
    const BORROW_RATE: u256 = 100000000000000000000000000;

    // Expected indices, computed offline with the exact integer math of
    // calculator::calculate_linear_interest / calculate_compounded_interest and ray_math::ray_mul.
    const SUPPLY_INDEX_AFTER_1S: u256 = 1000000001585489599188229325;
    const BORROW_INDEX_AFTER_1S: u256 = 1000000003170979198376458650;
    const SUPPLY_INDEX_AFTER_5S: u256 = 1000000007927447995941146626;
    const BORROW_INDEX_AFTER_5S: u256 = 1000000015854896092433384340;
    const SUPPLY_INDEX_AFTER_10S: u256 = 1000000015854895991882293252;
    const BORROW_INDEX_AFTER_10S: u256 = 1000000031709792436244498805;
    const SUPPLY_INDEX_AFTER_10S_1S: u256 = 1000000017440385616208295268;
    const BORROW_INDEX_AFTER_10S_1S: u256 = 1000000034880771735172049655;
    const SUPPLY_INDEX_AFTER_10S_1S_1S: u256 = 1000000019025875243048074593;
    const BORROW_INDEX_AFTER_10S_1S_1S: u256 = 1000000038051751044154709901;

    fun setup(scenario: &mut Scenario): Storage {
        global::init_protocol(scenario);
        test_scenario::next_tx(scenario, OWNER);
        let storage = test_scenario::take_shared<Storage>(scenario);
        // Reserves are initialised with a fresh test clock, i.e. at 0 ms.
        assert!(storage::get_last_update_timestamp(&storage, ASSET) == 0, 0);
        storage::update_interest_rate_for_testing(&mut storage, ASSET, BORROW_RATE, SUPPLY_RATE);
        storage
    }

    fun assert_state(storage: &mut Storage, last_update_timestamp: u64, supply_index: u256, borrow_index: u256) {
        assert!(storage::get_last_update_timestamp(storage, ASSET) == last_update_timestamp, 1);
        let (current_supply_index, current_borrow_index) = storage::get_index(storage, ASSET);
        assert!(current_supply_index == supply_index, 2);
        assert!(current_borrow_index == borrow_index, 3);
    }

    #[test]
    public fun test_sub_second_update_does_not_move_timestamp_or_index() {
        let scenario = test_scenario::begin(OWNER);
        let storage = setup(&mut scenario);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        clock::set_for_testing(&mut clock, 400);
        logic::update_state_for_testing(&clock, &mut storage, ASSET);
        // Nothing settled: the timestamp stays at 0 and the indices stay at 1.0
        assert_state(&mut storage, 0, ray_math::ray(), ray_math::ray());

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(storage);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_two_sub_second_updates_settle_one_full_second() {
        let scenario = test_scenario::begin(OWNER);
        let storage = setup(&mut scenario);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        clock::set_for_testing(&mut clock, 600);
        logic::update_state_for_testing(&clock, &mut storage, ASSET);
        assert_state(&mut storage, 0, ray_math::ray(), ray_math::ray());

        // 600 ms + 600 ms = 1.2 s elapsed in total: exactly one second must be settled.
        clock::set_for_testing(&mut clock, 1200);
        logic::update_state_for_testing(&clock, &mut storage, ASSET);
        assert_state(&mut storage, 1000, SUPPLY_INDEX_AFTER_1S, BORROW_INDEX_AFTER_1S);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(storage);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_exact_second_boundary_settles_fully() {
        let scenario = test_scenario::begin(OWNER);
        let storage = setup(&mut scenario);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        clock::set_for_testing(&mut clock, 5000);
        logic::update_state_for_testing(&clock, &mut storage, ASSET);
        assert_state(&mut storage, 5000, SUPPLY_INDEX_AFTER_5S, BORROW_INDEX_AFTER_5S);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(storage);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_remainder_is_carried_across_updates() {
        let scenario = test_scenario::begin(OWNER);
        let storage = setup(&mut scenario);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        // t = 10.000 s: 10 whole seconds settled, no remainder.
        clock::set_for_testing(&mut clock, 10_000);
        logic::update_state_for_testing(&clock, &mut storage, ASSET);
        assert_state(&mut storage, 10_000, SUPPLY_INDEX_AFTER_10S, BORROW_INDEX_AFTER_10S);

        // t = 11.400 s: 1.4 s elapsed -> 1 s settled, timestamp lands on 11.000, 400 ms pending.
        clock::set_for_testing(&mut clock, 11_400);
        logic::update_state_for_testing(&clock, &mut storage, ASSET);
        assert_state(&mut storage, 11_000, SUPPLY_INDEX_AFTER_10S_1S, BORROW_INDEX_AFTER_10S_1S);

        // t = 12.300 s: 400 ms pending + 900 ms new = 1.3 s -> 1 s settled, 300 ms pending.
        clock::set_for_testing(&mut clock, 12_300);
        logic::update_state_for_testing(&clock, &mut storage, ASSET);
        assert_state(&mut storage, 12_000, SUPPLY_INDEX_AFTER_10S_1S_1S, BORROW_INDEX_AFTER_10S_1S_1S);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(storage);
        test_scenario::end(scenario);
    }

    #[test]
    public fun test_pending_remainder_never_reaches_one_second() {
        let scenario = test_scenario::begin(OWNER);
        let storage = setup(&mut scenario);
        let clock = clock::create_for_testing(test_scenario::ctx(&mut scenario));

        // Many updates at odd millisecond offsets: the stored timestamp must always be the
        // largest whole-second boundary <= clock, i.e. clock - timestamp is in [0, 999].
        let times = vector[1, 999, 1000, 1001, 2999, 3000, 4500, 4999, 5001, 9999];
        let i = 0;
        let expected_supply_index = ray_math::ray();
        let expected_borrow_index = ray_math::ray();
        while (i < std::vector::length(&times)) {
            let now = *std::vector::borrow(&times, i);
            let before = storage::get_last_update_timestamp(&storage, ASSET);
            let seconds = (now - before) / 1000;

            clock::set_for_testing(&mut clock, now);
            logic::update_state_for_testing(&clock, &mut storage, ASSET);

            expected_supply_index = ray_math::ray_mul(
                lending_core::calculator::calculate_linear_interest((seconds as u256), SUPPLY_RATE),
                expected_supply_index
            );
            expected_borrow_index = ray_math::ray_mul(
                lending_core::calculator::calculate_compounded_interest((seconds as u256), BORROW_RATE),
                expected_borrow_index
            );
            assert_state(&mut storage, (now / 1000) * 1000, expected_supply_index, expected_borrow_index);
            i = i + 1;
        };
        // 9 whole seconds settled in total out of 9.999 s
        assert_state(&mut storage, 9000, expected_supply_index, expected_borrow_index);

        clock::destroy_for_testing(clock);
        test_scenario::return_shared(storage);
        test_scenario::end(scenario);
    }
}
