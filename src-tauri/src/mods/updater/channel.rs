use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum UpdateChannel {
    Stable,
    Beta,
    #[cfg(feature = "native-hybrid")]
    #[serde(rename = "native-wip")]
    NativeWip,
}

impl UpdateChannel {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Stable => "stable",
            Self::Beta => "beta",
            #[cfg(feature = "native-hybrid")]
            Self::NativeWip => "native-wip",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        #[cfg(feature = "native-hybrid")]
        {
            (value == "native-wip").then_some(Self::NativeWip)
        }
        #[cfg(not(feature = "native-hybrid"))]
        match value {
            "stable" => Some(Self::Stable),
            "beta" => Some(Self::Beta),
            _ => None,
        }
    }

    pub fn default_channel() -> Self {
        #[cfg(feature = "native-hybrid")]
        {
            Self::NativeWip
        }
        #[cfg(not(feature = "native-hybrid"))]
        {
            Self::Stable
        }
    }
}
