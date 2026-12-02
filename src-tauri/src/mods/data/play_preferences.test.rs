use super::*;
use crate::mods::data::types::{DataPlayPage, DataRecentPlay};

fn recent(kind: DataPlayTargetType) -> DataRecentPlay {
    DataRecentPlay {
        target_type: kind,
        target_id: "stream-1".into(),
        name: " Game ".into(),
        product_id: Some("9n1234567890".into()),
        console_id: Some("console-1".into()),
        played_at: 1,
    }
}
fn patch(
    recent: Option<DataRecentPlay>,
    last_page: Option<DataPlayPage>,
) -> DataPlayPreferencesPatch {
    DataPlayPreferencesPatch { recent, last_page }
}

#[test]
fn account_scopes_are_isolated_and_legacy_cloud_key_is_preserved() {
    let a = preferences_scope_key("play", "account-a");
    assert_ne!(a, preferences_scope_key("play", "account-b"));
    assert!(!a.contains("account-a"));
    assert_eq!(
        preferences_scope_key("cloud", "anonymous"),
        format!(
            "data.cloudPreferences.v1.{:x}",
            Sha256::digest(b"anonymous")
        )
    );
}

#[test]
fn field_patches_preserve_both_targets_and_use_server_time() {
    let home = merge_preferences(
        Default::default(),
        patch(Some(recent(DataPlayTargetType::Home)), None),
        "a",
        "a",
        10,
    )
    .unwrap();
    let both = merge_preferences(
        home,
        patch(
            Some(recent(DataPlayTargetType::Cloud)),
            Some(DataPlayPage::Xcloud),
        ),
        "a",
        "a",
        20,
    )
    .unwrap();
    assert_eq!(both.recent_home.as_ref().unwrap().played_at, 10);
    let cloud = both.recent_cloud.as_ref().unwrap();
    assert_eq!(cloud.played_at, 20);
    assert_eq!(cloud.product_id.as_deref(), Some("9N1234567890"));
    assert_eq!(cloud.console_id, None);
    let page = merge_preferences(both, patch(None, Some(DataPlayPage::My)), "a", "a", 30).unwrap();
    assert_eq!(page.last_page, DataPlayPage::My);
    assert!(page.recent_home.is_some() && page.recent_cloud.is_some());
}

#[test]
fn stale_account_and_invalid_targets_are_rejected() {
    assert!(merge_preferences(
        Default::default(),
        patch(None, Some(DataPlayPage::My)),
        "a",
        "b",
        0
    )
    .is_err());
    let mut invalid = recent(DataPlayTargetType::Cloud);
    invalid.product_id = Some("invalid".into());
    assert!(
        merge_preferences(Default::default(), patch(Some(invalid), None), "a", "a", 0).is_err()
    );
    let mut invalid = recent(DataPlayTargetType::Home);
    invalid.target_id = "\n".into();
    assert!(
        merge_preferences(Default::default(), patch(Some(invalid), None), "a", "a", 0).is_err()
    );
    assert!(serde_json::from_value::<DataPlayPreferencesPatch>(
        serde_json::json!({"lastPage":"/xhome/stream/id"})
    )
    .is_err());
}

#[test]
fn play_preferences_startup_config_has_safe_default_and_enum() {
    use crate::mods::config::config_policy::{normalize_config, split_groups};
    for (stored, expected) in [
        (serde_json::json!(null), "xhome"),
        (serde_json::json!("xcloud"), "xcloud"),
        (serde_json::json!("last"), "last"),
        (serde_json::json!("/login"), "xhome"),
    ] {
        let raw = serde_json::json!({"startup_page": stored});
        let config = normalize_config(raw.as_object().unwrap().clone());
        assert_eq!(config["startup_page"], expected);
        assert_eq!(split_groups(&config)["app"]["startup_page"], expected);
    }
}
