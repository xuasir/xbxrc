use serde_json::{Map, Value};
use tauri::AppHandle;
use tokio::sync::watch;

use super::config_policy::{cloud_region_migration, filter_patch, normalize_config, split_groups};
use super::defaults::default_config_map;
use super::storage_repository::ConfigStorageRepository;
use super::ConfigProvider;
use crate::mods::streaming::types::{StreamingConfigSnapshot, StreamingDisplayOptionsValue};

/// 归一化配置快照（带单调递增版本号，供原生模块响应式热订阅）。
#[derive(Clone, Debug, PartialEq)]
pub struct ConfigSnapshot {
    pub revision: u64,
    pub values: Map<String, Value>,
}

impl Default for ConfigSnapshot {
    fn default() -> Self {
        Self {
            revision: 0,
            values: default_config_map(),
        }
    }
}

pub struct ConfigService {
    storage_repository: ConfigStorageRepository,
    mutation: std::sync::Mutex<()>,
    bus: watch::Sender<ConfigSnapshot>,
}

impl ConfigService {
    pub fn new(app_handle: AppHandle) -> Self {
        let storage_repository = ConfigStorageRepository::new(app_handle);
        let initial_values = storage_repository
            .get_all_settings()
            .map(normalize_config)
            .unwrap_or_else(|_| default_config_map());
        let (bus, _) = watch::channel(ConfigSnapshot {
            revision: 1,
            values: initial_values,
        });
        Self {
            storage_repository,
            mutation: std::sync::Mutex::new(()),
            bus,
        }
    }

    pub fn subscribe(&self) -> watch::Receiver<ConfigSnapshot> {
        self.bus.subscribe()
    }

    pub fn current_revision(&self) -> u64 {
        self.bus.borrow().revision
    }

    fn publish_snapshot(&self, values: &Map<String, Value>) {
        let next_revision = self.bus.borrow().revision.saturating_add(1);
        let _ = self.bus.send(ConfigSnapshot {
            revision: next_revision,
            values: values.clone(),
        });
    }

    pub fn get_by_keys(&self, keys: &[String]) -> Result<Value, String> {
        let normalized = self.get_normalized_config()?;
        let mut result = Map::new();

        for key in keys {
            if let Some(value) = normalized.get(key) {
                result.insert(key.to_string(), value.clone());
            }
        }

        Ok(Value::Object(result))
    }

    pub fn set_by_patch(&self, patch: &Map<String, Value>) -> Result<Value, String> {
        let _mutation = self.mutation.lock().map_err(|_| "配置写入暂不可用")?;
        let mut filtered_patch = filter_patch(patch);
        if filtered_patch.contains_key("xcloud_region_name") {
            filtered_patch.insert("xcloud_region_migrated".into(), Value::Bool(true));
        }

        if !filtered_patch.is_empty() {
            self.storage_repository.set_by_patch(&filtered_patch)?;
        }

        let normalized = self.get_normalized_config()?;
        if !filtered_patch.is_empty() {
            self.publish_snapshot(&normalized);
        }

        Ok(Value::Object(normalized))
    }

    pub fn get_groups(&self) -> Result<Value, String> {
        Ok(split_groups(&self.get_normalized_config()?))
    }

    fn get_normalized_config(&self) -> Result<Map<String, Value>, String> {
        let raw = self.storage_repository.get_all_settings()?;
        Ok(normalize_config(raw))
    }
}

impl ConfigProvider for ConfigService {
    fn resolve_cloud_region_preference(
        &self,
        regions: &[xbox_streaming::policy::types::Region],
    ) -> String {
        let Ok(_mutation) = self.mutation.lock() else {
            return self.get_streaming_config().xcloud_region_name;
        };
        let Ok(raw) = self.storage_repository.get_all_settings() else {
            return String::new();
        };
        let Some(name) = cloud_region_migration(&raw, regions) else {
            return raw
                .get("xcloud_region_name")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_owned();
        };
        // 与显式配置写入共享锁，首次迁移只负责保存旧服务器意图。
        let patch = serde_json::json!({"xcloud_region_name": name, "xcloud_region_migrated": true});
        if let Err(error) = self
            .storage_repository
            .set_by_patch(patch.as_object().unwrap())
        {
            log::warn!("cloud region migration deferred: {error}");
        }
        name
    }

    fn get_force_region_ip(&self) -> String {
        self.get_normalized_config()
            .ok()
            .and_then(|normalized| {
                normalized
                    .get("force_region_ip")
                    .and_then(|value| value.as_str())
                    .map(|value| value.trim().to_string())
            })
            .unwrap_or_default()
    }

    fn get_streaming_config(&self) -> StreamingConfigSnapshot {
        let normalized = self.get_normalized_config().unwrap_or_default();

        StreamingConfigSnapshot {
            resolution: normalized
                .get("resolution")
                .and_then(Value::as_i64)
                .unwrap_or(1080),
            xhome_resolution: normalized
                .get("xhome_resolution")
                .and_then(Value::as_i64)
                .unwrap_or(1080),
            preferred_game_language: normalized
                .get("preferred_game_language")
                .and_then(Value::as_str)
                .unwrap_or("en-US")
                .to_string(),
            ipv6: normalized
                .get("ipv6")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            force_region_ip: normalized
                .get("force_region_ip")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string(),
            xcloud_region_name: normalized
                .get("xcloud_region_name")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_owned(),
            prevent_resolution_drops: normalized
                .get("prevent_resolution_drops")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            xhome_bitrate_mode: normalized
                .get("xhome_bitrate_mode")
                .and_then(Value::as_str)
                .unwrap_or("Auto")
                .to_string(),
            xhome_bitrate: normalized
                .get("xhome_bitrate")
                .and_then(Value::as_i64)
                .unwrap_or(20),
            xcloud_bitrate_mode: normalized
                .get("xcloud_bitrate_mode")
                .and_then(Value::as_str)
                .unwrap_or("Auto")
                .to_string(),
            xcloud_bitrate: normalized
                .get("xcloud_bitrate")
                .and_then(Value::as_i64)
                .unwrap_or(20),
            audio_bitrate_mode: normalized
                .get("audio_bitrate_mode")
                .and_then(Value::as_str)
                .unwrap_or("Auto")
                .to_string(),
            audio_bitrate: normalized
                .get("audio_bitrate")
                .and_then(Value::as_i64)
                .unwrap_or(20),
            codec: normalized
                .get("codec")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string(),
            // 原生媒体内部输入参数；浏览器采样由 rAF 驱动。
            polling_rate: 250,
            vibration: normalized
                .get("vibration")
                .and_then(Value::as_bool)
                .unwrap_or(true),
            vibration_strength: normalized
                .get("vibration_strength")
                .and_then(Value::as_str)
                .unwrap_or("realistic")
                .to_string(),
            stream_runtime_mode: "webrtc-direct".to_string(),
            power_on: normalized
                .get("power_on")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            server_url: normalized
                .get("server_url")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string(),
            server_username: normalized
                .get("server_username")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string(),
            server_credential: normalized
                .get("server_credential")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string(),
            xhome_turn_fallback: normalized
                .get("xhome_turn_fallback")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            enable_audio_control: normalized
                .get("enable_audio_control")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            video_format: normalized
                .get("video_format")
                .and_then(Value::as_str)
                .unwrap_or_default()
                .to_string(),
            display_options: normalized
                .get("display_options")
                .and_then(Value::as_object)
                .map(|display| StreamingDisplayOptionsValue {
                    sharpness: display
                        .get("sharpness")
                        .and_then(Value::as_i64)
                        .unwrap_or(0) as i16,
                    saturation: display
                        .get("saturation")
                        .and_then(Value::as_i64)
                        .unwrap_or(100) as i16,
                    contrast: display
                        .get("contrast")
                        .and_then(Value::as_i64)
                        .unwrap_or(100) as i16,
                    brightness: display
                        .get("brightness")
                        .and_then(Value::as_i64)
                        .unwrap_or(100) as i16,
                    debanding: display
                        .get("debanding")
                        .and_then(Value::as_bool)
                        .unwrap_or(false),
                })
                .unwrap_or(StreamingDisplayOptionsValue {
                    sharpness: 0,
                    saturation: 100,
                    contrast: 100,
                    brightness: 100,
                    debanding: false,
                }),
            render_compatibility_mode: normalized
                .get("render_compatibility_mode")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            super_resolution_experimental: normalized
                .get("super_resolution_experimental")
                .and_then(Value::as_bool)
                .unwrap_or(false),
        }
    }

    fn get_by_keys(&self, keys: &[String]) -> Result<serde_json::Value, String> {
        self.get_by_keys(keys)
    }

    fn set_by_patch(
        &self,
        patch: &serde_json::Map<String, serde_json::Value>,
    ) -> Result<serde_json::Value, String> {
        self.set_by_patch(patch)
    }

    fn get_groups(&self) -> Result<serde_json::Value, String> {
        self.get_groups()
    }

    fn subscribe_changes(&self) -> Option<watch::Receiver<ConfigSnapshot>> {
        Some(self.subscribe())
    }
}
