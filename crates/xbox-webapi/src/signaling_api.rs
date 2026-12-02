use crate::error::WebApiError;
use crate::transport::HttpTransport;
use crate::types::IceCandidate;
use reqwest::header::{HeaderMap, HeaderValue, AUTHORIZATION, CONTENT_TYPE};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SdpAnswer {
    pub sdp: String,
    pub message_type: Option<String>,
}

#[derive(Debug, Clone)]
pub struct SignalingApi {
    transport: HttpTransport,
    session_base_path: String,
    bearer_token: String,
}

impl SignalingApi {
    pub fn new(session_base_path: String, bearer_token: String) -> Self {
        Self {
            transport: HttpTransport::new(),
            session_base_path: session_base_path.trim_end_matches('/').to_string(),
            bearer_token,
        }
    }

    pub fn with_transport(
        transport: HttpTransport,
        session_base_path: String,
        bearer_token: String,
    ) -> Self {
        Self {
            transport,
            session_base_path: session_base_path.trim_end_matches('/').to_string(),
            bearer_token,
        }
    }

    pub async fn send_sdp(&self, session_id: &str, sdp: &str) -> Result<(), WebApiError> {
        let payload = json!({
            "messageType": "offer",
            "sdp": sdp,
            "configuration": {
                "chatConfiguration": {
                    "bytesPerSample": 2,
                    "expectedClipDurationMs": 20,
                    "format": {
                        "codec": "opus",
                        "container": "webm"
                    },
                    "numChannels": 1,
                    "sampleFrequencyHz": 24000
                },
                "chat": { "minVersion": 1, "maxVersion": 1 },
                "control": { "minVersion": 1, "maxVersion": 3 },
                "input": { "minVersion": 1, "maxVersion": 8 },
                "message": { "minVersion": 1, "maxVersion": 1 }
            }
        });
        let headers = self.create_common_headers()?;

        self.transport
            .post(
                &format!("{}/{}/sdp", self.session_base_path, session_id),
                payload,
                Some(headers),
            )
            .await
            .map(|_| ())
    }

    pub async fn send_chat_sdp(&self, session_id: &str, sdp: &str) -> Result<(), WebApiError> {
        let payload = json!({
            "messageType": "offer",
            "sdp": sdp,
            "configuration": {
                "isMediaStreamsChatRenegotiation": true
            }
        });
        let headers = self.create_common_headers()?;

        self.transport
            .post(
                &format!("{}/{}/sdp", self.session_base_path, session_id),
                payload,
                Some(headers),
            )
            .await
            .map(|_| ())
    }

    pub async fn get_sdp_exchange_response(
        &self,
        session_id: &str,
    ) -> Result<Option<SdpAnswer>, WebApiError> {
        let headers = self.create_common_headers()?;
        let response = self
            .transport
            .get(
                &format!("{}/{}/sdp", self.session_base_path, session_id),
                Some(headers),
            )
            .await?;

        parse_sdp_exchange_response(&response)
    }

    pub async fn get_ice_exchange_response(
        &self,
        session_id: &str,
    ) -> Result<Option<Vec<IceCandidate>>, WebApiError> {
        let headers = self.create_common_headers()?;
        let response = self
            .transport
            .get(
                &format!("{}/{}/ice", self.session_base_path, session_id),
                Some(headers),
            )
            .await?;

        parse_ice_exchange_response(&response)
    }

    pub async fn send_ice(
        &self,
        session_id: &str,
        candidates: &[IceCandidate],
    ) -> Result<(), WebApiError> {
        let payload = json!({
            "messageType": "iceCandidate",
            "candidate": candidates,
        });
        let headers = self.create_common_headers()?;

        self.transport
            .post(
                &format!("{}/{}/ice", self.session_base_path, session_id),
                payload,
                Some(headers),
            )
            .await
            .map(|_| ())
    }

    fn authorization_header(&self) -> String {
        format!("Bearer {}", self.bearer_token)
    }

    fn create_common_headers(&self) -> Result<HeaderMap, WebApiError> {
        let mut headers = HeaderMap::new();
        headers.insert(
            AUTHORIZATION,
            HeaderValue::from_str(&self.authorization_header())?,
        );
        headers.insert(CONTENT_TYPE, HeaderValue::from_static("application/json"));
        Ok(headers)
    }
}

fn parse_sdp_exchange_response(response: &Value) -> Result<Option<SdpAnswer>, WebApiError> {
    let invalid = || WebApiError::parse("invalid SDP exchange response");
    // HTTP 空正文与显式空 exchangeResponse 沿用服务端的待就绪约定。
    if response.as_str() == Some("") {
        return Ok(None);
    }
    let text = response
        .get("exchangeResponse")
        .and_then(Value::as_str)
        .ok_or_else(invalid)?;
    if text.is_empty() {
        return Ok(None);
    }
    let payload: Value = serde_json::from_str(text).map_err(|_| invalid())?;
    let sdp = payload
        .get("sdp")
        .and_then(Value::as_str)
        .filter(|sdp| !sdp.trim().is_empty())
        .ok_or_else(invalid)?;
    let message_type = match payload.get("messageType") {
        None | Some(Value::Null) => None,
        Some(Value::String(value)) => Some(value.clone()),
        _ => return Err(invalid()),
    };
    Ok(Some(SdpAnswer {
        sdp: sdp.to_owned(),
        message_type,
    }))
}

fn parse_ice_exchange_response(response: &Value) -> Result<Option<Vec<IceCandidate>>, WebApiError> {
    let invalid = || WebApiError::parse("invalid ICE exchange response");
    let text = match response {
        Value::String(text) => text.as_str(),
        Value::Object(object) => object
            .get("exchangeResponse")
            .and_then(Value::as_str)
            .ok_or_else(invalid)?,
        _ => return Err(invalid()),
    };
    if text.is_empty() {
        return Ok(None);
    }
    serde_json::from_str::<Vec<IceCandidate>>(text)
        .map(Some)
        .map_err(|_| invalid())
}

#[cfg(test)]
#[path = "signaling_api.test.rs"]
mod tests;
