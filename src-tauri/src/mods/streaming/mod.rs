pub mod clock;
pub mod events;
pub mod rpc;
mod runtime_state;
pub mod service;
pub mod types;

pub use service::StreamingService;
pub use types::*;

use async_trait::async_trait;
use std::sync::Arc;

use crate::error::AppResult;

#[async_trait]
pub trait StreamingProvider: Send + Sync {
    fn session_supports_mkb(&self, _session_id: &str) -> bool {
        false
    }
    async fn start_session(
        &self,
        params: StreamingStartSessionParams,
    ) -> AppResult<StreamingStartSessionResult>;
    async fn cancel_startup(
        &self,
        params: StreamingCancelStartupParams,
    ) -> AppResult<StreamingCancelStartupResult>;
    async fn get_session_progress(
        &self,
        params: StreamingGetSessionProgressParams,
    ) -> AppResult<Option<StreamingSessionProgressSnapshot>>;
    async fn close_session(
        &self,
        params: StreamingCloseSessionParams,
    ) -> AppResult<StreamingCloseSessionResult>;
    async fn send_keepalive(&self, session_id: String) -> AppResult<bool>;
    async fn exchange_offer(
        &self,
        params: StreamingExchangeOfferParams,
    ) -> AppResult<StreamingExchangeOfferResult>;
    async fn submit_ice(
        &self,
        params: StreamingSubmitIceParams,
    ) -> AppResult<StreamingSubmitIceResult>;
    async fn poll_ice(&self, params: StreamingPollIceParams) -> AppResult<StreamingPollIceResult>;
    async fn list_active_sessions(
        &self,
        params: StreamingListActiveSessionsParams,
    ) -> AppResult<StreamingListActiveSessionsResult>;
    async fn decide_recovery(
        &self,
        params: StreamingDecideRecoveryParams,
    ) -> AppResult<StreamingDecideRecoveryResult>;
    /// 解析指定目标类型（`home`/`cloud`）的动态 fallback TURN 凭据；轻量 mock 默认返回 `None`。
    async fn resolve_turn_server(&self, _target_type: &str) -> Option<StreamingTurnServerConfig> {
        None
    }
    async fn shutdown(&self);
}

pub type StreamingServiceRef = Arc<dyn StreamingProvider>;
