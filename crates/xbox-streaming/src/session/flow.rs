use async_trait::async_trait;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::HashMap;
use std::fmt::{Display, Formatter};
use std::sync::{Arc, Mutex};

use crate::policy::Plan;
use crate::session::access::StreamingToken;
use crate::session::api::session::WebApiSessionGateway;
use crate::session::api::signaling::{AnswerPayload, WebApiSignalingGateway};
use crate::session::lifecycle::{
    is_remote_session_not_found, parse_session_id_from_path, resolve_active_target_type,
};
use crate::session::monitor::SessionRuntimeBinding;
use crate::session::operation::{
    cancelled_error, now_ms, PreparationBudget, SessionStartupScope, StartupRegistry,
};
use crate::session::recovery::{
    decide_runtime_supervision, RuntimeSupervisionDecision, RuntimeSupervisionSample,
    RuntimeSupervisionState,
};
use crate::session::scheduler::SessionScheduler;
use crate::session::signaling::ice::IceCandidate;
use crate::session::signaling::logic::{decide_ice_poll, PollDecision};
use crate::session::signaling::state::SessionSignalingState;
use crate::session::store::{SessionCancelToken, SessionRuntimeRecord, SessionRuntimeStore};

#[path = "cleanup.rs"]
mod cleanup_flow;
#[path = "signaling/flow.rs"]
mod signaling_flow;
#[path = "startup.rs"]
mod startup_flow;

const STARTUP_CLOSED_RECOVERY_GRACE_MS_MIN: u64 = 1_200;
const STARTUP_CLOSED_RECOVERY_GRACE_MS_MAX: u64 = 5_000;
const HOME_SESSION_READY_RETRY_LIMIT: u8 = 1;
const HOME_SERVER_REGISTRATION_WAIT_TIMEOUT_MS: u64 = 30_000;
const HOME_RECREATE_CLEANUP_SETTLE_MS: u64 = 8_000;
const HOME_RECREATE_CLEANUP_POLL_MS: u64 = 500;

/// session flow 的统一错误，便于 adapter 只做一次映射。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SessionFlowError {
    pub message: String,
    pub status: Option<u16>,
    pub body: Option<String>,
    pub startup_hint: Option<SessionFlowStartupErrorHint>,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum SessionFlowStartupErrorKind {
    SessionCreate,
    SessionReady,
    Runtime,
    Network,
    Auth,
    Target,
    HostRemotePlayUnavailable,
    HostRegistrationRetryExhausted,
    Unknown,
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SessionFlowStartupErrorHint {
    pub kind: SessionFlowStartupErrorKind,
    pub retryable: bool,
    pub diagnostic_summary: String,
}

impl SessionFlowError {
    pub fn message(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
            status: None,
            body: None,
            startup_hint: None,
        }
    }

    pub fn http(status: u16, message: impl Into<String>, body: Option<String>) -> Self {
        Self {
            message: message.into(),
            status: Some(status),
            body,
            startup_hint: None,
        }
    }

    pub fn with_startup_hint(mut self, startup_hint: SessionFlowStartupErrorHint) -> Self {
        self.startup_hint = Some(startup_hint);
        self
    }
}

impl Display for SessionFlowError {
    fn fmt(&self, f: &mut Formatter<'_>) -> std::fmt::Result {
        write!(f, "{}", self.message)
    }
}

impl std::error::Error for SessionFlowError {}

/// session 快照最小契约：flow 只关心标识、路径与 runtime 绑定。
/// RFC: Snapshot 必须是可安全返回 UI 的状态对象，严禁持有敏感凭证。
pub trait SessionFlowSnapshot: SessionRuntimeBinding + Clone + Send + Sync + 'static {
    fn new_pending(
        session_id: String,
        session_path: String,
        target_id: String,
        target_type: String,
    ) -> Self;
    fn session_id(&self) -> &str;
    fn session_path(&self) -> &str;
    fn target_id(&self) -> &str;
    fn target_type(&self) -> &str;
}

/// list_active_sessions 的标准输出，包含默认 targetType 使用标记。
#[derive(Debug, Clone)]
pub struct ListActiveSessions<S: Clone> {
    pub target_type: String,
    pub used_default_target_type: bool,
    pub sessions: Vec<S>,
}

/// session 对外执行快照：远端会话状态 + 本地执行层投影。
#[derive(Debug, Clone)]
pub struct SessionExecutionSnapshot<S: Clone, R: Clone, E: Clone> {
    pub session: S,
    pub runtime: R,
    pub render: E,
}

/// session 进度阶段：用于给 UI/adapter 提供稳定、可序列化的调度观察面。
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum SessionPhase {
    Creating,
    WaitingSessionReady,
    RuntimeStarting,
    SessionReady,
    Recovering,
    Closing,
    Closed,
    Failed,
}

/// runtime 启动门槛：由后端显式下发，前端不再从 phase 文案侧推断。
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum RuntimeLaunchState {
    Blocked,
    Ready,
    Closed,
    Failed,
}

/// 会话进度快照：不泄漏 plan/token，仅表达当前阶段和展示所需信息。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SessionProgressSnapshot {
    pub session_id: String,
    pub phase: SessionPhase,
    pub runtime_launch_state: RuntimeLaunchState,
    pub status_text_key: String,
    pub queue_seconds: Option<u64>,
    pub queue: Option<crate::session::monitor::QueueDetails>,
    pub error_code: Option<String>,
    pub error_message: Option<String>,
    pub error_hint: Option<SessionFlowStartupErrorHint>,
}

/// 会话创建前阶段：供 adapter 订阅真实启动进度，而不是在 UI 侧猜测。
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum SessionStartupPhase {
    ResolvingContext,
    CreatingSession,
    WaitingSessionReady,
    StartingRuntime,
    Ready,
    Failed,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum SessionStartupPhaseStatus {
    Entered,
    Succeeded,
    Failed,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum SessionStartupBoundedRetryStatus {
    Retrying,
    Exhausted,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum SessionStartupBoundedRetryReason {
    WaitingForServerRegistration,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct SessionStartupBoundedRetrySnapshot {
    pub reason: SessionStartupBoundedRetryReason,
    pub status: SessionStartupBoundedRetryStatus,
    pub retry_count: u8,
    pub retry_limit: u8,
}

pub trait SessionStartupObserver: Send + Sync {
    fn on_phase_event(
        &self,
        phase: SessionStartupPhase,
        status: SessionStartupPhaseStatus,
        details: Option<&str>,
    );

    fn on_bounded_retry(
        &self,
        _phase: SessionStartupPhase,
        _bounded_retry: &SessionStartupBoundedRetrySnapshot,
    ) {
    }
}

/// 远端主机快照：仅保留 session 预检所需字段。
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq, Default)]
#[serde(rename_all = "camelCase")]
pub struct RemoteConsoleSnapshot {
    pub id: Option<String>,
    pub device_id: Option<String>,
    pub server_id: Option<String>,
    pub power_state: Option<String>,
    pub remote_management_enabled: Option<bool>,
    pub console_streaming_enabled: Option<bool>,
    pub console_addrs_count: u32,
    pub ready_source: Option<String>,
}

/// session flow 外部依赖：仅负责提供凭证。
/// RFC: 策略与执行细节已收口在 crate，Provider 仅提供运行事实。
#[async_trait]
pub trait SessionFlowProvider: Send + Sync + 'static {
    /// 宿主复用现有 trace recorder，核心层仅提供脱敏生命周期事实。
    fn on_session_lifecycle_event(&self, _event: &str, _session_id: Option<&str>, _payload: Value) {
    }
    async fn get_streaming_token(&self, target_type: &str) -> Result<Value, SessionFlowError>;
    async fn recover_streaming_token(
        &self,
        _target_type: &str,
        _rejected_token: &str,
        _credential_generation: Option<u64>,
    ) -> Result<Value, xbox_webapi::WebApiError> {
        Err(xbox_webapi::WebApiError::http(
            401,
            "streaming credentials require renewal",
        ))
    }
    async fn transfer_token(&self) -> Result<String, SessionFlowError>;
    async fn power_on_console(&self, _console_id: &str) -> Result<bool, SessionFlowError> {
        Ok(false)
    }
    async fn get_remote_consoles(&self) -> Result<Vec<RemoteConsoleSnapshot>, SessionFlowError> {
        Ok(Vec::new())
    }
    fn on_session_state_poll_started(&self, _session_id: &str) {}
    /// 诊断钩子：记录 session state 轮询结果，默认 no-op，避免 core 层绑定具体日志设施。
    fn on_session_state_polled(
        &self,
        _session_id: &str,
        _target_type: &str,
        _target_id: &str,
        _state: Option<&str>,
        _error_code: Option<&Value>,
        _error_message: Option<&str>,
    ) {
    }
    /// 诊断钩子：记录 session state 轮询失败。
    fn on_session_state_poll_failed(
        &self,
        _session_id: &str,
        _target_type: &str,
        _target_id: &str,
        _error: &SessionFlowError,
    ) {
    }
    /// 诊断钩子：记录 monitor tick 投影结果，便于定位 waitingSessionReady 卡点。
    fn on_session_monitor_tick(
        &self,
        _session_id: &str,
        _target_type: &str,
        _target_id: &str,
        _progress: &SessionProgressSnapshot,
        _stream_state: Option<&str>,
        _player_state: &str,
        _should_continue: bool,
        _should_send_connect_token: bool,
    ) {
    }
    /// 诊断钩子：记录 connect token 分发结果。
    fn on_session_connect_token_result(
        &self,
        _session_id: &str,
        _target_type: &str,
        _target_id: &str,
        _status: &str,
        _error: Option<&SessionFlowError>,
    ) {
    }
    /// 诊断钩子：记录 create_session 返回的 session 标识，便于确认 recreate 是否真的换了 session。
    fn on_session_created(
        &self,
        _session_id: &str,
        _session_path: &str,
        _target_type: &str,
        _target_id: &str,
        _recreate_from_session_id: Option<&str>,
    ) {
    }
    /// 诊断钩子：记录 recreate 前旧 session 清理是否真正收敛。
    fn on_session_recreate_cleanup_result(
        &self,
        _session_id: &str,
        _target_type: &str,
        _target_id: &str,
        _status: &str,
        _last_state: Option<&str>,
        _error: Option<&SessionFlowError>,
    ) {
    }
    /// 诊断钩子：记录主机远程串流可用性探测结果，便于区分显式注册与超时。
    fn on_console_ready_wait_result(
        &self,
        _target_type: &str,
        _target_id: &str,
        _status: &str,
        _reason: &str,
        _console: Option<&RemoteConsoleSnapshot>,
    ) {
    }
}

#[derive(Debug, Clone)]
struct SessionRecreateContext {
    previous_session_id: String,
    cleanup_settled: bool,
}

#[derive(Clone)]
pub struct SessionFlowService<S, P>
where
    S: SessionFlowSnapshot,
    P: SessionFlowProvider,
{
    pub(crate) inner: Arc<SessionFlowServiceInner<S, P>>,
}

pub(crate) struct SessionFlowServiceInner<S, P>
where
    S: SessionFlowSnapshot,
    P: SessionFlowProvider,
{
    pub(crate) transport: xbox_webapi::transport::HttpTransport,
    pub(crate) provider: Arc<P>,
    pub(crate) sessions: tokio::sync::RwLock<SessionRuntimeStore<S>>,
    pub(crate) signaling: tokio::sync::RwLock<HashMap<String, SessionSignalingState>>,
    pub(crate) mutations: tokio::sync::RwLock<HashMap<String, Arc<SessionMutationEntry>>>,
    startups: Arc<Mutex<StartupRegistry>>,
    cleanups: tokio::sync::Mutex<HashMap<String, Arc<SessionCleanupEntry>>>,
    runtime_supervision: tokio::sync::Mutex<HashMap<String, RuntimeSupervisionState>>,
}

impl<S: SessionFlowSnapshot, P: SessionFlowProvider> SessionFlowServiceInner<S, P> {
    /// 资源删除与信令删除共用当前身份锁，旧操作只能收口自己的代际。
    pub(crate) async fn clear_session(&self, session_id: &str, cancelled: &SessionCancelToken) {
        let mut sessions = self.sessions.write().await;
        if sessions.remove_if_same(session_id, cancelled).is_none() {
            return;
        }
        self.signaling.write().await.remove(session_id);
        self.runtime_supervision.lock().await.remove(session_id);
        let mut mutations = self.mutations.write().await;
        if mutations
            .get(session_id)
            .is_some_and(|entry| entry.cancelled.same_instance(cancelled))
        {
            mutations.remove(session_id);
        }
    }
}

struct SessionCleanupEntry {
    plan: Plan,
    cancelled: SessionCancelToken,
    result: tokio::sync::Mutex<Option<Result<bool, SessionFlowError>>>,
    completion: std::sync::atomic::AtomicU64,
    retry_scheduled: std::sync::atomic::AtomicBool,
    started_at: std::time::Instant,
}

#[derive(Debug, Default)]
pub(crate) struct SessionMutationState {
    pub connect_token_sent: bool,
    pub closed: bool,
}

#[derive(Debug)]
pub(crate) struct SessionMutationEntry {
    pub cancelled: SessionCancelToken,
    pub state: tokio::sync::Mutex<SessionMutationState>,
    pub negotiation: tokio::sync::Mutex<()>,
    pub ice: tokio::sync::Mutex<()>,
}

impl<S, P> SessionFlowService<S, P>
where
    S: SessionFlowSnapshot,
    P: SessionFlowProvider,
{
    pub fn new(provider: P) -> Self {
        Self::with_transport(provider, xbox_webapi::transport::HttpTransport::new())
    }

    /// HTTP 客户端由会话服务统一装配，回环测试可显式注入直连客户端。
    pub fn with_transport(provider: P, transport: xbox_webapi::transport::HttpTransport) -> Self {
        Self {
            inner: Arc::new(SessionFlowServiceInner {
                transport,
                provider: Arc::new(provider),
                sessions: tokio::sync::RwLock::new(SessionRuntimeStore::default()),
                signaling: tokio::sync::RwLock::new(HashMap::new()),
                mutations: tokio::sync::RwLock::new(HashMap::new()),
                startups: Arc::new(Mutex::new(StartupRegistry::default())),
                cleanups: tokio::sync::Mutex::new(HashMap::new()),
                runtime_supervision: tokio::sync::Mutex::new(HashMap::new()),
            }),
        }
    }

    pub async fn get_session(&self, session_id: &str) -> Option<S> {
        self.get_session_record(session_id)
            .await
            .map(|record| record.snapshot)
    }

    pub async fn get_session_execution<R, E, FR, FE>(
        &self,
        session_id: &str,
        project_runtime: FR,
        project_render: FE,
    ) -> Option<SessionExecutionSnapshot<S, R, E>>
    where
        R: Clone,
        E: Clone,
        FR: Fn(&Plan) -> R,
        FE: Fn(&Plan) -> E,
    {
        self.get_session_record(session_id)
            .await
            .map(|record| SessionExecutionSnapshot {
                runtime: project_runtime(&record.plan),
                render: project_render(&record.plan),
                session: record.snapshot,
            })
    }

    /// 对外暴露稳定进度快照，供 adapter/UI 做状态展示。
    pub async fn get_session_progress(&self, session_id: &str) -> Option<SessionProgressSnapshot> {
        self.get_session_record(session_id)
            .await
            .map(build_session_progress_snapshot)
    }

    pub async fn session_allows_recovery(&self, session_id: &str) -> bool {
        self.get_session_record(session_id)
            .await
            .is_some_and(|record| {
                !record.cancelled.is_cancelled()
                    && matches!(
                        build_session_progress_snapshot(record).phase,
                        SessionPhase::SessionReady | SessionPhase::Recovering
                    )
            })
    }

    pub async fn supervise_runtime(
        &self,
        session_id: &str,
        sample: RuntimeSupervisionSample,
    ) -> Result<RuntimeSupervisionDecision, SessionFlowError> {
        let sessions = self.inner.sessions.read().await;
        let record = sessions
            .get(session_id)
            .ok_or_else(|| cancelled_error("runtimeSupervision"))?;
        if record.cancelled.is_cancelled() {
            return Err(cancelled_error("runtimeSupervision"));
        }
        let mut states = self.inner.runtime_supervision.lock().await;
        Ok(decide_runtime_supervision(
            &sample,
            states.entry(session_id.to_owned()).or_default(),
        ))
    }

    pub async fn send_keepalive(&self, session_id: &str) -> Result<bool, SessionFlowError> {
        let scheduler = SessionScheduler::new(Arc::clone(&self.inner));
        scheduler.send_keepalive(session_id).await
    }

    /// 宿主恢复可立即复用原 monitor 的一次服务端状态观测。
    pub async fn refresh_session_observation(&self, session_id: &str) {
        SessionScheduler::new(Arc::clone(&self.inner))
            .monitor_session_tick(session_id)
            .await;
    }

    pub async fn list_active_sessions(&self, target_type: Option<String>) -> ListActiveSessions<S> {
        let resolved = resolve_active_target_type(target_type);
        let sessions = self
            .inner
            .sessions
            .read()
            .await
            .list_snapshots(|session| session.target_type() == resolved.value);

        ListActiveSessions {
            target_type: resolved.value,
            used_default_target_type: resolved.used_default,
            sessions,
        }
    }

    async fn get_session_record(&self, session_id: &str) -> Option<SessionRuntimeRecord<S>> {
        let sessions = self.inner.sessions.read().await;
        sessions.get(session_id)
    }

    pub(crate) async fn session_mutation(
        &self,
        session_id: &str,
        cancelled: &SessionCancelToken,
    ) -> Option<Arc<SessionMutationEntry>> {
        self.inner
            .mutations
            .read()
            .await
            .get(session_id)
            .cloned()
            .filter(|mutation| mutation.cancelled.same_instance(cancelled))
    }

    async fn create_session_api(
        &self,
        plan: &Plan,
    ) -> Result<WebApiSessionGateway, SessionFlowError> {
        let target_type = plan.session.target.as_str();
        let token_value = self.inner.provider.get_streaming_token(target_type).await?;
        let token = StreamingToken::parse(&token_value)
            .map_err(|e| SessionFlowError::message(e.to_string()))?;

        Ok(WebApiSessionGateway::with_transport(
            crate::session::api::token_recovery::with_token_recovery(
                self.inner.transport.clone(),
                self.inner.provider.clone(),
                target_type,
                token_value.get("_authGeneration").and_then(Value::as_u64),
            ),
            plan.clone(),
            token,
        ))
    }

    async fn create_signaling_api(
        &self,
        plan: &Plan,
    ) -> Result<WebApiSignalingGateway, SessionFlowError> {
        let target_type = plan.session.target.as_str();
        let token_value = self.inner.provider.get_streaming_token(target_type).await?;
        let token = StreamingToken::parse(&token_value)
            .map_err(|e| SessionFlowError::message(e.to_string()))?;

        Ok(WebApiSignalingGateway::with_transport(
            crate::session::api::token_recovery::with_token_recovery(
                self.inner.transport.clone(),
                self.inner.provider.clone(),
                target_type,
                token_value.get("_authGeneration").and_then(Value::as_u64),
            ),
            plan.clone(),
            token,
        ))
    }
}

#[derive(Debug, Clone, Copy)]
struct NoopSessionStartupObserver;

impl SessionStartupObserver for NoopSessionStartupObserver {
    fn on_phase_event(
        &self,
        _phase: SessionStartupPhase,
        _status: SessionStartupPhaseStatus,
        _details: Option<&str>,
    ) {
    }
}

fn filter_stale_offer_response(
    answer: Option<AnswerPayload>,
    previous_answer: Option<&AnswerPayload>,
    restart: bool,
) -> Option<AnswerPayload> {
    if !restart {
        return answer;
    }
    if answer.as_ref() == previous_answer {
        return None;
    }
    answer
}

pub(crate) fn missing_session_error(session_id: &str) -> SessionFlowError {
    SessionFlowError::message(format!("Session not found: {session_id}"))
}

pub(crate) fn map_webapi_error(error: xbox_webapi::WebApiError) -> SessionFlowError {
    error.into()
}

impl From<xbox_webapi::WebApiError> for SessionFlowError {
    fn from(error: xbox_webapi::WebApiError) -> Self {
        use xbox_webapi::WebApiError;
        let kind = match &error {
            WebApiError::Auth { .. } | WebApiError::Http { status: 401, .. } => {
                Some(SessionFlowStartupErrorKind::Auth)
            }
            WebApiError::Http { status: 403, .. } => Some(SessionFlowStartupErrorKind::Target),
            WebApiError::Network { .. } => Some(SessionFlowStartupErrorKind::Network),
            WebApiError::Http { .. } if error.is_retriable() => {
                Some(SessionFlowStartupErrorKind::Network)
            }
            WebApiError::Parse { .. } => Some(SessionFlowStartupErrorKind::Unknown),
            _ => None,
        };
        let summary = error.safe_summary().to_string();
        let service_code = error.safe_service_code();
        let mut flow_error = match error {
            WebApiError::Http {
                status, message, ..
            } => {
                let diagnostic_message = match service_code {
                    Some(code) => format!("HTTP {status} [{code}]: {message}"),
                    None => format!("HTTP {status}: {message}"),
                };
                Self::http(status, diagnostic_message, Some(message))
            }
            other => Self::message(other.to_string()),
        };
        if let Some(kind) = kind {
            let retryable = !matches!(
                kind,
                SessionFlowStartupErrorKind::Auth | SessionFlowStartupErrorKind::Target
            );
            flow_error = flow_error.with_startup_hint(SessionFlowStartupErrorHint {
                kind,
                retryable,
                diagnostic_summary: summary,
            });
        }
        flow_error
    }
}

pub(crate) fn build_session_progress_snapshot<S: SessionFlowSnapshot>(
    record: SessionRuntimeRecord<S>,
) -> SessionProgressSnapshot {
    let runtime = record.snapshot.runtime_snapshot();
    let phase = resolve_session_phase(&runtime);
    let runtime_launch_state = resolve_runtime_launch_state(phase);
    let queue_seconds = runtime
        .queue
        .as_ref()
        .and_then(|queue| queue.details.estimated_total_wait_time_in_seconds);
    let queue = runtime.queue.as_ref().map(|queue| queue.details.clone());

    let error_code = runtime
        .error_details
        .as_ref()
        .and_then(|details| stringify_error_code(details.code.as_ref()));
    let error_message = runtime.error_details.and_then(|details| details.message);
    let error_hint =
        build_session_progress_error_hint(phase, error_code.as_deref(), error_message.as_deref());

    SessionProgressSnapshot {
        session_id: record.snapshot.session_id().to_string(),
        phase,
        runtime_launch_state,
        status_text_key: default_status_text_key(phase).to_string(),
        queue_seconds,
        queue,
        error_code,
        error_message,
        error_hint,
    }
}

fn resolve_session_phase(
    runtime: &crate::session::monitor::SessionRuntimeSnapshot,
) -> SessionPhase {
    match runtime.player_state.as_str() {
        "started" => SessionPhase::SessionReady,
        "failed" => SessionPhase::Failed,
        "closed" => SessionPhase::Closed,
        "queued" => SessionPhase::WaitingSessionReady,
        "pending" => match runtime.stream_state.as_deref() {
            Some("ReadyToConnect") => SessionPhase::RuntimeStarting,
            Some("Closing") => SessionPhase::Closing,
            Some("Closed") => SessionPhase::Closed,
            Some("Recovering") => SessionPhase::Recovering,
            _ => SessionPhase::WaitingSessionReady,
        },
        _ => SessionPhase::Creating,
    }
}

fn default_status_text_key(phase: SessionPhase) -> &'static str {
    match phase {
        SessionPhase::Creating => "streamPage.status.creatingSession",
        SessionPhase::WaitingSessionReady => "streamPage.status.waitingSession",
        SessionPhase::RuntimeStarting => "streamPage.status.startingPlayer",
        SessionPhase::SessionReady => "streamPage.status.startingPlayer",
        SessionPhase::Recovering => "streamPage.status.reconnecting",
        SessionPhase::Closing => "streamPage.status.disconnecting",
        SessionPhase::Closed => "streamPage.status.disconnected",
        SessionPhase::Failed => "streamPage.errors.startFailed",
    }
}

fn resolve_runtime_launch_state(phase: SessionPhase) -> RuntimeLaunchState {
    match phase {
        SessionPhase::SessionReady => RuntimeLaunchState::Ready,
        SessionPhase::Closing | SessionPhase::Closed => RuntimeLaunchState::Closed,
        SessionPhase::Failed => RuntimeLaunchState::Failed,
        SessionPhase::Creating
        | SessionPhase::WaitingSessionReady
        | SessionPhase::RuntimeStarting
        | SessionPhase::Recovering => RuntimeLaunchState::Blocked,
    }
}

fn stringify_error_code(value: Option<&Value>) -> Option<String> {
    let value = value?;
    match value {
        Value::String(raw) => Some(raw.clone()),
        _ => Some(value.to_string()),
    }
}

fn build_session_progress_error_hint(
    phase: SessionPhase,
    error_code: Option<&str>,
    error_message: Option<&str>,
) -> Option<SessionFlowStartupErrorHint> {
    let primary_signal = error_message
        .filter(|value| !value.trim().is_empty())
        .or_else(|| error_code.filter(|value| !value.trim().is_empty()))?;
    let kind = if matches!(error_code, Some("401" | "AuthRenewalRequired")) {
        SessionFlowStartupErrorKind::Auth
    } else {
        classify_session_progress_error_kind(phase, primary_signal)
    };

    Some(SessionFlowStartupErrorHint {
        kind: kind.clone(),
        retryable: is_session_progress_error_retryable(&kind),
        diagnostic_summary: build_session_progress_diagnostic_summary(
            phase,
            kind,
            error_code,
            error_message,
        ),
    })
}

fn classify_session_progress_error_kind(
    phase: SessionPhase,
    primary_signal: &str,
) -> SessionFlowStartupErrorKind {
    let normalized = primary_signal.to_ascii_lowercase();
    if is_server_registration_retry_signal(primary_signal) {
        return SessionFlowStartupErrorKind::HostRegistrationRetryExhausted;
    }
    if normalized.contains("remoteconsolenotready") {
        return SessionFlowStartupErrorKind::HostRemotePlayUnavailable;
    }
    if normalized.contains("streamingstarttimeout") {
        return SessionFlowStartupErrorKind::SessionReady;
    }
    if normalized.contains("targetmissing") {
        return SessionFlowStartupErrorKind::Target;
    }
    if normalized.contains("unauthorized")
        || normalized.contains("forbidden")
        || normalized.contains("authentication")
        || normalized.contains("auth")
    {
        return SessionFlowStartupErrorKind::Auth;
    }
    if normalized.contains("network")
        || normalized.contains("reconnect")
        || normalized.contains("recover")
    {
        return SessionFlowStartupErrorKind::Network;
    }

    match phase {
        SessionPhase::Failed | SessionPhase::Closed | SessionPhase::Recovering => {
            SessionFlowStartupErrorKind::Runtime
        }
        _ => SessionFlowStartupErrorKind::Unknown,
    }
}

fn is_session_progress_error_retryable(kind: &SessionFlowStartupErrorKind) -> bool {
    matches!(
        kind,
        SessionFlowStartupErrorKind::SessionCreate
            | SessionFlowStartupErrorKind::SessionReady
            | SessionFlowStartupErrorKind::Runtime
            | SessionFlowStartupErrorKind::Network
    )
}

fn build_session_progress_diagnostic_summary(
    phase: SessionPhase,
    kind: SessionFlowStartupErrorKind,
    error_code: Option<&str>,
    error_message: Option<&str>,
) -> String {
    let error_code = error_code.unwrap_or("none");
    let error_message = error_message.unwrap_or("none");
    let hint = match kind {
        SessionFlowStartupErrorKind::SessionReady => "streamingStartTimeout",
        SessionFlowStartupErrorKind::HostRegistrationRetryExhausted => {
            "hostRegistrationRetryExhausted"
        }
        SessionFlowStartupErrorKind::HostRemotePlayUnavailable => "hostRemotePlayUnavailable",
        SessionFlowStartupErrorKind::SessionCreate => "sessionCreateFailed",
        SessionFlowStartupErrorKind::Runtime => "runtimeFailed",
        SessionFlowStartupErrorKind::Network => "networkFailed",
        SessionFlowStartupErrorKind::Auth => "authFailed",
        SessionFlowStartupErrorKind::Target => "targetMissing",
        SessionFlowStartupErrorKind::Unknown => "unknown",
    };
    format!("phase={phase:?}; errorCode={error_code}; errorMessage={error_message}; hint={hint}")
}

fn matches_remote_console_id(target_id: &str, console: &RemoteConsoleSnapshot) -> bool {
    console.server_id.as_deref() == Some(target_id)
        || console.id.as_deref() == Some(target_id)
        || console.device_id.as_deref() == Some(target_id)
}

#[cfg(test)]
fn is_remote_console_ready(console: &RemoteConsoleSnapshot) -> bool {
    remote_console_ready_reason(console).is_some()
}

fn remote_console_ready_reason(console: &RemoteConsoleSnapshot) -> Option<&'static str> {
    if !is_remote_console_power_ready(console) {
        return None;
    }

    if console.remote_management_enabled == Some(true) {
        return Some("explicitRegistration");
    }

    None
}

fn is_remote_console_power_ready(console: &RemoteConsoleSnapshot) -> bool {
    console.power_state.as_deref() == Some("On") && console.console_streaming_enabled != Some(false)
}

fn remote_console_wake_circuit_open_error(
    target_id: &str,
    power_state: Option<&str>,
    wake_failure_count: u8,
) -> SessionFlowError {
    let power_state = power_state.unwrap_or("unknown");
    let diagnostic_summary = format!(
        "targetId={target_id}; powerState={power_state}; wakeFailureCount={wake_failure_count}; hint=hostRemotePlayUnavailable"
    );
    SessionFlowError::message(format!(
        "remoteConsoleWakeCircuitOpen:targetId={target_id};powerState={power_state};wakeFailureCount={wake_failure_count}"
    ))
    .with_startup_hint(SessionFlowStartupErrorHint {
        kind: SessionFlowStartupErrorKind::HostRemotePlayUnavailable,
        retryable: false,
        diagnostic_summary,
    })
}

#[cfg(test)]
fn is_remote_console_wake_circuit_open_message(message: &str) -> bool {
    message
        .to_ascii_lowercase()
        .contains("remoteconsolewakecircuitopen")
}

fn should_retry_wake_during_ready_wait(
    power_state: Option<&str>,
    last_wake_attempt_at_ms: Option<u64>,
    now_ms: u64,
) -> bool {
    if !is_remote_console_wakeable_power_state(power_state) {
        return false;
    }

    let elapsed_since_last_wake_ms = last_wake_attempt_at_ms
        .map(|last_ms| now_ms.saturating_sub(last_ms))
        .unwrap_or(u64::MAX);
    elapsed_since_last_wake_ms >= 5_000
}

fn is_remote_console_wakeable_power_state(power_state: Option<&str>) -> bool {
    // XCCS 列表兼容 Connected，首页已将它归为可远程唤醒的待机状态。
    matches!(
        power_state,
        Some("ConnectedStandby") | Some("Connected") | Some("Off")
    )
}

fn is_session_cleanup_terminal_state(state: Option<&str>) -> bool {
    matches!(state, Some("Closed") | Some("Failed"))
}

fn should_fail_home_recreate_same_session(
    cleanup_settled: bool,
    previous_session_id: Option<&str>,
    next_session_id: &str,
) -> bool {
    !cleanup_settled && previous_session_id == Some(next_session_id)
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum StartupProgressAction {
    Ready,
    Continue { transient_closed: bool },
    Fail(String),
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
struct SessionReadyRetryProbe {
    phase: Option<SessionPhase>,
    stream_state: Option<String>,
    error_code: Option<String>,
    error_message: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SessionReadyRetryDecision {
    Retry(SessionReadyRecreateRetryReason),
    Exhausted(SessionReadyRecreateRetryReason),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum SessionReadyRecreateRetryReason {
    WaitingForServerRegistration,
}

fn startup_closed_recovery_grace_ms(interval_ms: u64) -> u64 {
    interval_ms.saturating_mul(3).clamp(
        STARTUP_CLOSED_RECOVERY_GRACE_MS_MIN,
        STARTUP_CLOSED_RECOVERY_GRACE_MS_MAX,
    )
}

fn has_startup_recovery_signal(progress: &SessionProgressSnapshot) -> bool {
    if matches!(
        progress.phase,
        SessionPhase::Creating
            | SessionPhase::WaitingSessionReady
            | SessionPhase::RuntimeStarting
            | SessionPhase::Recovering
    ) {
        return true;
    }
    progress
        .error_message
        .as_deref()
        .map(str::to_ascii_lowercase)
        .is_some_and(|message| {
            message.contains("reconnect")
                || message.contains("recover")
                || message.contains("networklost")
        })
}

fn decide_startup_progress_action(
    progress: &SessionProgressSnapshot,
    now_ms: u64,
    last_recovery_signal_at_ms: &mut u64,
    closed_recovery_grace_ms: u64,
) -> StartupProgressAction {
    if progress.phase == SessionPhase::SessionReady {
        return StartupProgressAction::Ready;
    }

    if progress.phase == SessionPhase::Failed {
        return StartupProgressAction::Fail(
            progress
                .error_message
                .clone()
                .unwrap_or_else(|| "streamingStartFailed".to_string()),
        );
    }

    if has_startup_recovery_signal(progress) {
        *last_recovery_signal_at_ms = now_ms;
    }

    if progress.phase == SessionPhase::Closed {
        let in_recovery_window =
            now_ms.saturating_sub(*last_recovery_signal_at_ms) <= closed_recovery_grace_ms;
        if in_recovery_window {
            return StartupProgressAction::Continue {
                transient_closed: true,
            };
        }
        return StartupProgressAction::Fail(
            progress
                .error_message
                .clone()
                .unwrap_or_else(|| "streamingStartFailed".to_string()),
        );
    }

    StartupProgressAction::Continue {
        transient_closed: false,
    }
}

fn notify_startup_phase<O>(
    observer: Option<&O>,
    phase: SessionStartupPhase,
    status: SessionStartupPhaseStatus,
    details: Option<&str>,
) where
    O: SessionStartupObserver,
{
    if let Some(observer) = observer {
        observer.on_phase_event(phase, status, details);
    }
}

fn notify_startup_bounded_retry<O>(
    observer: Option<&O>,
    phase: SessionStartupPhase,
    bounded_retry: SessionStartupBoundedRetrySnapshot,
) where
    O: SessionStartupObserver,
{
    if let Some(observer) = observer {
        observer.on_bounded_retry(phase, &bounded_retry);
    }
}

fn remote_console_not_ready_error(target_id: &str) -> SessionFlowError {
    let diagnostic_summary = format!("targetId={target_id}; hint=remoteConsoleNotReady");
    SessionFlowError::message(format!("remoteConsoleNotReady:targetId={target_id}"))
        .with_startup_hint(SessionFlowStartupErrorHint {
            kind: SessionFlowStartupErrorKind::HostRemotePlayUnavailable,
            retryable: true,
            diagnostic_summary,
        })
}

fn startup_timeout_error(session_id: &str) -> SessionFlowError {
    let diagnostic_summary = format!("sessionId={session_id}; hint=streamingStartTimeout");
    SessionFlowError::message(format!("streamingStartTimeout:sessionId={session_id}"))
        .with_startup_hint(SessionFlowStartupErrorHint {
            kind: SessionFlowStartupErrorKind::SessionReady,
            retryable: true,
            diagnostic_summary,
        })
}

fn home_server_registration_timeout_error(
    target_id: &str,
    session_id: &str,
    elapsed_ms: u64,
) -> SessionFlowError {
    let diagnostic_summary = format!(
        "targetId={target_id}; sessionId={session_id}; reason=waitingForServerRegistration; elapsedMs={elapsed_ms}; hint=hostRegistrationRetryExhausted"
    );
    SessionFlowError::message(format!(
        "homeServerRegistrationTimeout:targetId={target_id};sessionId={session_id};reason=waitingForServerRegistration;elapsedMs={elapsed_ms}"
    ))
    .with_startup_hint(SessionFlowStartupErrorHint {
        kind: SessionFlowStartupErrorKind::HostRegistrationRetryExhausted,
        retryable: false,
        diagnostic_summary,
    })
}

fn evaluate_home_server_registration_wait_timeout(
    is_home: bool,
    target_id: &str,
    session_id: &str,
    runtime: &crate::session::monitor::SessionRuntimeSnapshot,
    now_ms: u64,
    wait_started_at_ms: &mut Option<u64>,
) -> Option<SessionFlowError> {
    let is_provisioning_pending = runtime.player_state == "pending"
        && runtime.stream_state.as_deref() == Some("Provisioning");
    if !is_home || !is_provisioning_pending {
        *wait_started_at_ms = None;
        return None;
    }

    let started_at_ms = wait_started_at_ms.get_or_insert(now_ms);
    let elapsed_ms = now_ms.saturating_sub(*started_at_ms);
    if elapsed_ms < HOME_SERVER_REGISTRATION_WAIT_TIMEOUT_MS {
        return None;
    }

    Some(home_server_registration_timeout_error(
        target_id, session_id, elapsed_ms,
    ))
}

fn should_retry_home_server_registration(
    plan: &Plan,
    error: &xbox_webapi::WebApiError,
    elapsed_ms: u64,
    retry_timeout_ms: u64,
) -> bool {
    plan.session.target.is_home()
        && elapsed_ms < retry_timeout_ms
        && is_waiting_for_server_registration_error(error)
}

fn decide_home_session_ready_recreate_retry(
    is_home: bool,
    retry_count: u8,
    wait_error_message: &str,
    latest_phase: Option<SessionPhase>,
    latest_stream_state: Option<&str>,
    latest_error_code: Option<&str>,
    latest_error_message: Option<&str>,
) -> Option<SessionReadyRetryDecision> {
    if !is_home {
        return None;
    }

    if !matches!(latest_stream_state, Some("Provisioning") | Some("Failed")) {
        return None;
    }

    if !matches!(
        latest_phase,
        Some(SessionPhase::WaitingSessionReady) | Some(SessionPhase::Failed)
    ) {
        return None;
    }

    // 对齐当前 canonical session 策略：Provisioning 本身只继续轮询，
    // 不再因为本地超时或卡点推断而主动 recreate。
    // 这里仅保留“服务端尚未完成注册”的显式错误分支，避免把本来会继续推进的 session 提前打断。
    // 同时允许该错误落在最终 Failed 终态，覆盖 wake 后第一次 create 最终以 ServerNeverRegistered 收敛、
    // 但稍后手动重试即可成功的场景。
    if is_server_registration_retry_signal(wait_error_message)
        || latest_error_code.is_some_and(is_server_registration_retry_signal)
        || latest_error_message.is_some_and(is_server_registration_retry_signal)
    {
        let reason = SessionReadyRecreateRetryReason::WaitingForServerRegistration;
        if matches!(latest_phase, Some(SessionPhase::Failed))
            && latest_error_code.is_some_and(is_server_registration_retry_signal)
        {
            return Some(SessionReadyRetryDecision::Exhausted(reason));
        }
        if retry_count < HOME_SESSION_READY_RETRY_LIMIT {
            return Some(SessionReadyRetryDecision::Retry(reason));
        }
        return Some(SessionReadyRetryDecision::Exhausted(reason));
    }

    None
}

fn map_session_ready_retry_reason(
    reason: SessionReadyRecreateRetryReason,
) -> SessionStartupBoundedRetryReason {
    match reason {
        SessionReadyRecreateRetryReason::WaitingForServerRegistration => {
            SessionStartupBoundedRetryReason::WaitingForServerRegistration
        }
    }
}

fn session_ready_retry_reason_code(reason: SessionReadyRecreateRetryReason) -> &'static str {
    match reason {
        SessionReadyRecreateRetryReason::WaitingForServerRegistration => {
            "waitingForServerRegistration"
        }
    }
}

fn build_home_session_ready_retry_exhausted_error(
    target_id: &str,
    reason: SessionReadyRecreateRetryReason,
    retry_count: u8,
    retry_limit: u8,
    source: SessionFlowError,
) -> SessionFlowError {
    SessionFlowError {
        message: format!(
            "homeSessionBoundedRetryExhausted:targetId={target_id};reason={};retryCount={retry_count};retryLimit={retry_limit}",
            session_ready_retry_reason_code(reason)
        ),
        status: source.status,
        body: source.body.or(Some(source.message)),
        startup_hint: Some(SessionFlowStartupErrorHint {
            kind: SessionFlowStartupErrorKind::HostRegistrationRetryExhausted,
            retryable: false,
            diagnostic_summary: format!(
                "targetId={target_id}; reason={}; retryCount={retry_count}; retryLimit={retry_limit}; hint=hostRegistrationRetryExhausted",
                session_ready_retry_reason_code(reason)
            ),
        }),
    }
}

fn next_retry_backoff_ms(retry_backoff_ms: &[u64], attempt: usize) -> u64 {
    retry_backoff_ms
        .get(attempt)
        .copied()
        .or_else(|| retry_backoff_ms.last().copied())
        .unwrap_or(1_000)
}

fn resolve_polled_ice_result(
    session_id: &str,
    response: Option<Vec<IceCandidate>>,
    session_exists: bool,
) -> Result<Vec<IceCandidate>, SessionFlowError> {
    match decide_ice_poll(response.as_deref(), session_exists) {
        PollDecision::SessionMissing => Err(missing_session_error(session_id)),
        // ICE 轮询节奏由 runtime 控制，这里只做单次快照读取，避免把上层阶段机阻塞在服务层。
        PollDecision::Completed | PollDecision::Continue => Ok(response.unwrap_or_default()),
    }
}

fn is_waiting_for_server_registration_error(error: &xbox_webapi::WebApiError) -> bool {
    is_server_registration_retry_signal(&error.to_string())
}

fn is_server_registration_retry_signal(message: &str) -> bool {
    let normalized = message.to_ascii_lowercase();
    normalized.contains("serverneverregistered")
        || is_waiting_for_server_registration_message(message)
}

fn is_waiting_for_server_registration_message(message: &str) -> bool {
    let normalized = message.to_ascii_lowercase();
    normalized.contains("waitingforservertoregister")
        || normalized.contains("errorcallingwns")
        || (normalized.contains("xccs") && normalized.contains("send command failed"))
}

#[cfg(test)]
#[path = "flow.test.rs"]
mod tests;
