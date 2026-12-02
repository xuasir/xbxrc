use super::*;

#[test]
fn explicit_empty_responses_keep_pending_contract() {
    for response in [json!(""), json!({"exchangeResponse": ""})] {
        assert!(parse_sdp_exchange_response(&response).unwrap().is_none());
        assert!(parse_ice_exchange_response(&response).unwrap().is_none());
    }
}

#[test]
fn valid_sdp_keeps_answer_and_optional_message_type() {
    for message_type in [None, Some("answer")] {
        let mut answer = json!({"sdp": "v=0\r\n"});
        if let Some(value) = message_type {
            answer["messageType"] = json!(value);
        }
        let response = json!({"exchangeResponse": answer.to_string()});
        let parsed = parse_sdp_exchange_response(&response).unwrap().unwrap();
        assert_eq!(parsed.sdp, "v=0\r\n");
        assert_eq!(parsed.message_type.as_deref(), message_type);
    }
}

#[test]
fn invalid_sdp_returns_safe_protocol_error() {
    for response in [
        json!({}),
        json!({"exchangeResponse": null}),
        json!({"exchangeResponse": 1}),
        json!([]),
        json!("private-response"),
        json!({"exchangeResponse": "{private-invalid-json"}),
        json!({"exchangeResponse": "null"}),
        json!({"exchangeResponse": json!({"sdp": 7}).to_string()}),
        json!({"exchangeResponse": json!({"sdp": " "}).to_string()}),
        json!({"exchangeResponse": json!({"sdp": "v=0", "messageType": 7}).to_string()}),
    ] {
        let error = parse_sdp_exchange_response(&response).unwrap_err();
        assert_eq!(
            error.safe_summary()["protocolErrorCode"],
            "invalidSdpExchangeResponse"
        );
        assert!(!error.to_string().contains("private"));
    }
}

#[test]
fn valid_ice_keeps_wrapped_raw_empty_and_end_candidates() {
    let candidates = json!([
        {"candidate": "candidate:1 1 UDP 1 192.0.2.1 9000 typ host", "sdpMid": "0", "sdpMLineIndex": 0},
        {"candidate": "end-of-candidates"},
    ]).to_string();
    for response in [json!(candidates), json!({"exchangeResponse": candidates})] {
        let parsed = parse_ice_exchange_response(&response).unwrap().unwrap();
        assert_eq!(parsed.len(), 2);
        assert_eq!(parsed[0].sdp_m_line_index, Some(0));
        assert_eq!(parsed[0].sdp_mid.as_deref(), Some("0"));
        assert_eq!(parsed[1].candidate, "end-of-candidates");
    }
    for response in [json!("[]"), json!({"exchangeResponse": "[]"})] {
        assert!(parse_ice_exchange_response(&response)
            .unwrap()
            .unwrap()
            .is_empty());
    }
}

#[test]
fn invalid_ice_returns_safe_protocol_error() {
    for response in [
        json!({}),
        json!([]),
        json!(null),
        json!({"exchangeResponse": null}),
        json!({"exchangeResponse": []}),
        json!("[private-invalid-json"),
        json!({"exchangeResponse": "[private-invalid-json"}),
        json!({"exchangeResponse": "null"}),
        json!({"exchangeResponse": "{}"}),
        json!({"exchangeResponse": "[{}]"}),
        json!({"exchangeResponse": "[{\"candidate\":7}]"}),
        json!({"exchangeResponse": "[{\"candidate\":\"fixture\",\"sdpMLineIndex\":\"0\"}]"}),
    ] {
        let error = parse_ice_exchange_response(&response).unwrap_err();
        assert_eq!(
            error.safe_summary()["protocolErrorCode"],
            "invalidIceExchangeResponse"
        );
        assert!(!error.to_string().contains("private"));
    }
}
