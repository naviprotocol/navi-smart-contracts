#[test_only]
module oracle::switchboard_deprecated_test {
    use std::vector;
    use sui::test_scenario;

    use oracle::config::{Self, OracleConfig};
    use oracle::oracle::{OracleAdminCap};
    use oracle::oracle_manage;
    use oracle::oracle_global as global;

    const OWNER: address = @0xA;

    fun first_feed(scenario: &mut test_scenario::Scenario): (OracleConfig, OracleAdminCap, address) {
        let oracle_config = test_scenario::take_shared<OracleConfig>(scenario);
        let admin_cap = test_scenario::take_from_sender<OracleAdminCap>(scenario);
        let feed_id = *vector::borrow(&config::get_vec_feeds(&oracle_config), 0);
        (oracle_config, admin_cap, feed_id)
    }

    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle_manage)]
    public fun test_create_switchboard_provider_config_is_disabled() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        let (oracle_config, admin_cap, feed_id) = first_feed(&mut scenario);
        oracle_manage::create_switchboard_oracle_provider_config(&admin_cap, &mut oracle_config, feed_id, b"00", true);
        test_scenario::return_shared(oracle_config);
        test_scenario::return_to_sender(&scenario, admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle_manage)]
    public fun test_set_switchboard_pair_id_is_disabled() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        let (oracle_config, admin_cap, feed_id) = first_feed(&mut scenario);
        oracle_manage::set_switchboard_price_source_pair_id(&admin_cap, &mut oracle_config, feed_id, b"00");
        test_scenario::return_shared(oracle_config);
        test_scenario::return_to_sender(&scenario, admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle_manage)]
    public fun test_enable_switchboard_provider_is_disabled() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        let (oracle_config, admin_cap, feed_id) = first_feed(&mut scenario);
        oracle_manage::enable_switchboard_oracle_provider(&admin_cap, &mut oracle_config, feed_id);
        test_scenario::return_shared(oracle_config);
        test_scenario::return_to_sender(&scenario, admin_cap);
        test_scenario::end(scenario);
    }

    #[test]
    #[expected_failure(abort_code = 0, location = oracle::oracle_manage)]
    public fun test_disable_switchboard_provider_is_disabled() {
        let scenario = test_scenario::begin(OWNER);
        global::init_protocol(&mut scenario);
        test_scenario::next_tx(&mut scenario, OWNER);
        let (oracle_config, admin_cap, feed_id) = first_feed(&mut scenario);
        oracle_manage::disable_switchboard_oracle_provider(&admin_cap, &mut oracle_config, feed_id);
        test_scenario::return_shared(oracle_config);
        test_scenario::return_to_sender(&scenario, admin_cap);
        test_scenario::end(scenario);
    }
}
