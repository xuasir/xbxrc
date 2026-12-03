use crate::error::WebApiError;
use crate::transport::HttpTransport;
use reqwest::header::HeaderMap;
use serde_json::Value;

const TITLEHUB_BASE_URL: &str = "https://titlehub.xboxlive.com";

const DEFAULT_ACCEPT_LANGUAGE: &str = "en-US";

pub struct TitleHubApi {
    transport: HttpTransport,
    uhs: String,
    token: String,
    accept_language: String,
}

impl TitleHubApi {
    pub fn new(uhs: String, token: String) -> Self {
        Self {
            transport: HttpTransport::for_queries(),
            uhs,
            token,
            accept_language: DEFAULT_ACCEPT_LANGUAGE.to_string(),
        }
    }

    pub fn with_transport(transport: HttpTransport, uhs: String, token: String) -> Self {
        Self {
            transport,
            uhs,
            token,
            accept_language: DEFAULT_ACCEPT_LANGUAGE.to_string(),
        }
    }

    pub fn with_accept_language(mut self, language: impl Into<String>) -> Self {
        let language = language.into();
        let trimmed = language.trim();
        self.accept_language = if trimmed.is_empty() {
            DEFAULT_ACCEPT_LANGUAGE.to_string()
        } else {
            trimmed.to_string()
        };
        self
    }

    pub async fn get_title_history(&self, xuid: &str) -> Result<Value, WebApiError> {
        self.get_title_history_page(xuid, None).await
    }

    pub async fn get_title_history_page(
        &self,
        xuid: &str,
        continuation: Option<&str>,
    ) -> Result<Value, WebApiError> {
        let mut url = reqwest::Url::parse(&title_history_url(xuid)?)
            .map_err(|e| WebApiError::parse(e.to_string()))?;
        if let Some(token) = continuation {
            url.query_pairs_mut()
                .append_pair("continuationToken", token);
        }
        let url = url.to_string();
        self.transport
            .get_paginated(&url, Some(self.headers()?))
            .await
    }

    pub async fn get_title_detail(&self, xuid: &str, title_id: &str) -> Result<Value, WebApiError> {
        let xuid = numeric_id(xuid, "xuid")?;
        let title_id = numeric_id(title_id, "title id")?;
        self.transport.get(&format!("{TITLEHUB_BASE_URL}/users/xuid({xuid})/titles/titleid({title_id})/decoration/achievement,image,detail,scid,alternateTitleId"), Some(self.headers()?)).await
    }
    fn headers(&self) -> Result<HeaderMap, WebApiError> {
        HttpTransport::create_header_map(&[
            ("Authorization", &self.authorization_header()),
            ("Accept-Language", &self.accept_language),
            ("Accept", "application/json"),
            ("Content-Type", "application/json"),
            ("x-xbl-contract-version", "2"),
        ])
    }

    fn authorization_header(&self) -> String {
        format!("XBL3.0 x={};{}", self.uhs, self.token)
    }
}

fn title_history_url(xuid: &str) -> Result<String, WebApiError> {
    let xuid = numeric_id(xuid, "xuid")?;
    Ok(format!(
        "{TITLEHUB_BASE_URL}/users/xuid({xuid})/titles/titlehistory/decoration/achievement,image,scid"
    ))
}

fn numeric_id<'a>(value: &'a str, label: &str) -> Result<&'a str, WebApiError> {
    let value = value.trim();
    if value.is_empty() || !value.bytes().all(|byte| byte.is_ascii_digit()) {
        return Err(WebApiError::parse(format!("invalid {label}")));
    }
    Ok(value)
}

#[cfg(test)]
mod tests {
    use super::title_history_url;

    #[test]
    fn builds_title_history_url() {
        assert_eq!(
            title_history_url("2533274981234567").expect("url"),
            "https://titlehub.xboxlive.com/users/xuid(2533274981234567)/titles/titlehistory/decoration/achievement,image,scid"
        );
    }

    #[test]
    fn applies_custom_accept_language_and_falls_back_when_blank() {
        let custom = super::TitleHubApi::new("uhs".into(), "tok".into())
            .with_accept_language("zh-CN")
            .headers()
            .expect("headers");
        assert_eq!(custom["accept-language"], "zh-CN");

        let fallback = super::TitleHubApi::new("uhs".into(), "tok".into())
            .with_accept_language("  ")
            .headers()
            .expect("headers");
        assert_eq!(fallback["accept-language"], "en-US");
    }

    #[test]
    fn rejects_non_numeric_xuid() {
        assert!(title_history_url("123/path").is_err());
    }
}
