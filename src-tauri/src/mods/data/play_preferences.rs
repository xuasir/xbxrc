use super::DataService;
use crate::mods::data::cache_repository::DataCacheRepository;
use crate::mods::data::types::{DataPlayPreferences, DataPlayPreferencesPatch, DataPlayTargetType};
use crate::mods::data::DataError;
use sha2::{Digest, Sha256};

pub(super) fn preferences_scope_key(kind: &str, account: &str) -> String {
    format!(
        "data.{kind}Preferences.v1.{:x}",
        Sha256::digest(account.as_bytes())
    )
}

fn merge_preferences(
    mut value: DataPlayPreferences,
    patch: DataPlayPreferencesPatch,
    expected_scope: &str,
    current_scope: &str,
    now: u64,
) -> Result<DataPlayPreferences, DataError> {
    if expected_scope != current_scope {
        return Err("账户已更新，请重试".into());
    }
    if let Some(page) = patch.last_page {
        value.last_page = page;
    }
    if let Some(mut recent) = patch.recent {
        let valid_identity = |id: &str| {
            !id.trim().is_empty() && id.len() <= 256 && !id.chars().any(char::is_control)
        };
        if !valid_identity(&recent.target_id)
            || recent.name.trim().is_empty()
            || recent.name.chars().count() > 128
            || recent.name.chars().any(char::is_control)
            || recent
                .console_id
                .as_deref()
                .is_some_and(|id| !valid_identity(id))
        {
            return Err("游玩目标无效".into());
        }
        match recent.target_type {
            DataPlayTargetType::Cloud => {
                let product = recent.product_id.as_deref().unwrap_or_default();
                if product.len() != 12 || !product.bytes().all(|c| c.is_ascii_alphanumeric()) {
                    return Err("云游戏商品身份无效".into());
                }
                recent.product_id = Some(product.to_ascii_uppercase());
                recent.console_id = None;
            }
            DataPlayTargetType::Home => recent.product_id = None,
        }
        recent.name = recent.name.trim().into();
        recent.played_at = now;
        match recent.target_type {
            DataPlayTargetType::Home => value.recent_home = Some(recent),
            DataPlayTargetType::Cloud => value.recent_cloud = Some(recent),
        }
    }
    Ok(value)
}

impl DataService {
    fn play_scope_key(&self) -> Result<String, DataError> {
        self.account_preferences_scope_key("play")
    }

    pub(super) fn play_preferences(&self) -> Result<(String, DataPlayPreferences), DataError> {
        let key = self.play_scope_key()?;
        let value = self
            .cache_repository
            .read_cloud_value(&key)?
            .unwrap_or_default();
        if key != self.play_scope_key()? {
            return Err("账户已更新，请重试".into());
        }
        Ok((key, value))
    }

    pub(super) fn save_play_preferences(
        &self,
        key: &str,
        patch: DataPlayPreferencesPatch,
    ) -> Result<DataPlayPreferences, DataError> {
        let _mutation = self
            .play_preferences_mutation
            .lock()
            .map_err(|_| "游玩记录保存繁忙")?;
        let current_scope = self.play_scope_key()?;
        if key != current_scope {
            return Err("账户已更新，请重试".into());
        }
        if patch.recent.is_some() && current_scope == preferences_scope_key("play", "anonymous") {
            return Err("登录后可保存游玩记录".into());
        }
        let value = self
            .cache_repository
            .read_cloud_value(key)?
            .unwrap_or_default();
        let value = merge_preferences(
            value,
            patch,
            key,
            &current_scope,
            DataCacheRepository::now_ms(),
        )?;
        if current_scope != self.play_scope_key()? {
            return Err("账户已更新，请重试".into());
        }
        self.cache_repository.write_cloud_value(key, &value)?;
        Ok(value)
    }
}

#[cfg(test)]
#[path = "play_preferences.test.rs"]
mod tests;
