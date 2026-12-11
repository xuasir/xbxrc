use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum UpdateChannel {
    Stable,
    Beta,
    #[cfg(feature = "mac-hybrid")]
    #[serde(rename = "native-wip")]
    NativeWip,
}

impl UpdateChannel {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Stable => "stable",
            Self::Beta => "beta",
            #[cfg(feature = "mac-hybrid")]
            Self::NativeWip => "native-wip",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        #[cfg(feature = "mac-hybrid")]
        {
            (value == "native-wip").then_some(Self::NativeWip)
        }
        #[cfg(not(feature = "mac-hybrid"))]
        match value {
            "stable" => Some(Self::Stable),
            "beta" => Some(Self::Beta),
            _ => None,
        }
    }

    pub fn default_channel() -> Self {
        #[cfg(feature = "mac-hybrid")]
        {
            Self::NativeWip
        }
        #[cfg(not(feature = "mac-hybrid"))]
        {
            Self::Stable
        }
    }
}
