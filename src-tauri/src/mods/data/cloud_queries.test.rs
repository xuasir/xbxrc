use super::{resolve_cloud_title_product_id, DataXcloudTitleSummary};

fn title(product: &str, stream: &str) -> DataXcloudTitleSummary {
    serde_json::from_value(serde_json::json!({
        "id": product, "name": stream, "productId": product, "titleId": stream,
        "xboxTitleId": 2030524086_u64, "publisherName": "", "description": "",
        "tileImageUrl": "", "posterImageUrl": "", "categories": [],
        "supportedInputTypes": [], "hasEntitlement": true,
        "isRecentlyPlayed": false, "isNew": false
    }))
    .unwrap()
}

#[test]
fn streaming_identity_resolves_the_catalog_product_for_targeted_queries() {
    let titles = vec![
        title("OTHERPRODUCT", "OTHERSTREAM"),
        title("9NR7XDNVP5SW", "ASDUSKFALLS"),
    ];
    assert_eq!(
        resolve_cloud_title_product_id("ASDUSKFALLS", "titleId", &titles).unwrap(),
        "9NR7XDNVP5SW"
    );
}

#[test]
fn product_queries_normalize_identity_without_a_catalog_dependency() {
    assert_eq!(
        resolve_cloud_title_product_id(" 9nr7xdnvp5sw ", "productId", &[]).unwrap(),
        "9NR7XDNVP5SW"
    );
}

#[test]
fn missing_stream_mapping_requires_catalog_refresh() {
    let error = resolve_cloud_title_product_id(
        "ASDUSKFALLS",
        "titleId",
        &[title("OTHERPRODUCT", "OTHERSTREAM")],
    )
    .unwrap_err();
    assert!(error.to_string().contains("请刷新目录后重试"));
}

#[test]
fn unsupported_query_identity_is_rejected_before_requesting() {
    assert!(resolve_cloud_title_product_id("2030524086", "xboxTitleId", &[]).is_err());
}
