pub mod config_policy;
pub mod defaults;
pub mod grouping;
pub mod rpc;
pub mod runtime_features;
pub mod service;
pub mod storage_repository;

pub use runtime_features::{EngineMode, RuntimeFeatureCapabilities};
pub use service::{ConfigService, ConfigSnapshot};

use crate::mods::streaming::types::StreamingConfigSnapshot;
use std::sync::Arc;
use tokio::sync::watch;

pub trait ConfigProvider: Send + Sync {
    fn get_force_region_ip(&self) -> String;
    fn get_streaming_config(&self) -> StreamingConfigSnapshot;
    fn get_by_keys(&self, keys: &[String]) -> Result<serde_json::Value, String>;
    fn set_by_patch(
        &self,
        patch: &serde_json::Map<String, serde_json::Value>,
    ) -> Result<serde_json::Value, String>;
    fn get_groups(&self) -> Result<serde_json::Value, String>;
    fn resolve_cloud_region_preference(
        &self,
        _regions: &[xbox_streaming::policy::types::Region],
    ) -> String {
        self.get_streaming_config().xcloud_region_name
    }
    /// 订阅配置变更总线（返回 `None` 表示轻量 mock 提供者不支持热订阅）。
    fn subscribe_changes(&self) -> Option<watch::Receiver<ConfigSnapshot>> {
        None
    }
    /// native 开发线固定使用原生串流引擎。
    fn get_requested_engine_mode(&self) -> EngineMode {
        EngineMode::Native
    }
}

pub type ConfigProviderRef = Arc<dyn ConfigProvider>;
