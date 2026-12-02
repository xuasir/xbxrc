use crate::error::WebApiError;
use crate::transport::HttpTransport;
use reqwest::header::HeaderMap;
use serde::{Deserialize, Serialize};
use serde_json::json;
use uuid::Uuid;

const XBOX_CLIENT_VERSION: &str = "39.39.22001.0";

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConsoleCommandResponse {
    pub accepted: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConsolePowerResponse {
    pub console_id: String,
    pub accepted: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ConsoleTextResponse {
    pub console_id: String,
    pub accepted: bool,
}

pub struct ConsoleApi {
    transport: HttpTransport,
    uhs: String,
    user_token: String,
}

impl ConsoleApi {
    pub fn new(uhs: String, user_token: String) -> Self {
        Self {
            transport: HttpTransport::for_commands(),
            uhs,
            user_token,
        }
    }

    pub fn with_transport(transport: HttpTransport, uhs: String, user_token: String) -> Self {
        Self {
            transport,
            uhs,
            user_token,
        }
    }

    fn create_headers(&self) -> Result<HeaderMap, WebApiError> {
        HttpTransport::create_header_map(&[
            (
                "Authorization",
                &format!("XBL3.0 x={};{}", self.uhs, self.user_token),
            ),
            ("Accept-Language", "en-US"),
            ("skillplatform", "RemoteManagement"),
            ("x-xbl-contract-version", "4"),
            ("x-xbl-client-name", "XboxApp"),
            ("x-xbl-client-type", "UWA"),
            ("x-xbl-client-version", XBOX_CLIENT_VERSION),
            ("Content-Type", "application/json"),
        ])
    }

    pub async fn send_command(
        &self,
        console_id: &str,
        command_type: &str,
        command: &str,
        parameters: Option<serde_json::Value>,
    ) -> Result<ConsoleCommandResponse, WebApiError> {
        let console_id = console_id.trim();
        if console_id.is_empty() {
            return Err(WebApiError::parse("missing console identity"));
        }
        let headers = self.create_headers()?;

        let body = json!({
            "destination": "Xbox",
            "type": command_type,
            "command": command,
            "sessionId": Uuid::new_v4().to_string(),
            "sourceId": "com.microsoft.smartglass",
            "parameters": parameters.unwrap_or_else(|| json!([])),
            "linkedXboxId": console_id
        });

        let response = self
            .transport
            .post_command("https://xccs.xboxlive.com/commands", body, Some(headers))
            .await?;

        parse_command_response(&response)
    }

    pub async fn power_on(&self, console_id: &str) -> Result<ConsolePowerResponse, WebApiError> {
        self.send_command(console_id, "Power", "WakeUp", None)
            .await
            .map(|response| ConsolePowerResponse {
                console_id: console_id.to_string(),
                accepted: response.accepted,
            })
    }

    pub async fn power_off(&self, console_id: &str) -> Result<ConsolePowerResponse, WebApiError> {
        self.send_command(console_id, "Power", "TurnOff", None)
            .await
            .map(|response| ConsolePowerResponse {
                console_id: console_id.to_string(),
                accepted: response.accepted,
            })
    }

    pub async fn send_text(
        &self,
        console_id: &str,
        text: &str,
    ) -> Result<ConsoleTextResponse, WebApiError> {
        let parameters = json!([{
            "replacementString": text
        }]);

        self.send_command(console_id, "Shell", "InjectString", Some(parameters))
            .await
            .map(|response| ConsoleTextResponse {
                console_id: console_id.to_string(),
                accepted: response.accepted,
            })
    }
}

fn parse_command_response(
    response: &serde_json::Value,
) -> Result<ConsoleCommandResponse, WebApiError> {
    crate::smartglass_api::validate_remote_management_response(response)?;
    if response.is_null() {
        return Ok(ConsoleCommandResponse { accepted: true });
    }
    let object = response
        .as_object()
        .ok_or_else(|| WebApiError::parse("invalid console command response"))?;
    let value = match object.get("accepted") {
        Some(value) => Some(value),
        None => match object.get("data") {
            Some(value) => value
                .as_object()
                .ok_or_else(|| WebApiError::parse("invalid console command response data"))?
                .get("accepted"),
            None => None,
        },
    };
    let accepted = value
        .map(|value| {
            value
                .as_bool()
                .ok_or_else(|| WebApiError::parse("invalid console command acceptance"))
        })
        .transpose()?
        .unwrap_or(true);
    Ok(ConsoleCommandResponse { accepted })
}

#[cfg(test)]
mod tests {
    use super::parse_command_response;
    use serde_json::json;

    #[test]
    fn preserves_command_acceptance_and_bodyless_success() {
        for response in [json!(null), json!({}), json!({"accepted": true})] {
            assert!(parse_command_response(&response).unwrap().accepted);
        }
        for response in [
            json!({"accepted": false}),
            json!({"data": {"accepted": false}}),
        ] {
            assert!(!parse_command_response(&response).unwrap().accepted);
        }
    }

    #[test]
    fn wake_command_preserves_registration_service_codes_without_response_text() {
        for code in ["WaitingForServerToRegister", "ErrorCallingWNS"] {
            let error = parse_command_response(&json!({
                "data": {
                    "status": {"errorCode": code, "errorMessage": "fixture-secret-body"}
                }
            }))
            .unwrap_err();

            assert_eq!(error.safe_service_code().as_deref(), Some(code));
            assert_eq!(error.to_status_code(), None);
            assert_eq!(error.safe_summary()["serviceCode"], code);
            assert_eq!(
                error.safe_summary()["protocolErrorCode"],
                "consoleServiceRejected"
            );
            assert!(error.to_string().contains(code));
            assert!(!error.to_string().contains("fixture-secret"));
        }
    }

    #[test]
    fn rejects_malformed_command_responses() {
        for response in [
            json!([]),
            json!(true),
            json!({"accepted": null}),
            json!({"accepted": "false"}),
            json!({"data": {"accepted": 1}}),
            json!({"data": []}),
            json!({"accepted": true, "status": {"errorCode": "Forbidden"}}),
        ] {
            assert!(parse_command_response(&response).is_err());
        }
    }
}
