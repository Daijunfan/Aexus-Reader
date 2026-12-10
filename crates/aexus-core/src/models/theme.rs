//! Theme identifiers shared by persisted settings and native readers.

use serde::{Deserialize, Serialize};

// Canonical wire keys and accepted normalized aliases share one declaration.
macro_rules! theme_presets {
    (default $default:ident; $( $variant:ident => ($key:literal, [$($alias:literal),+]) ),+ $(,)?) => {
        #[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
        pub enum ThemePreset {
            $( #[serde(rename = $key)] $variant, )+
        }

        impl ThemePreset {
            pub const ALL: &'static [Self] = &[$(Self::$variant),+];
            pub const KEYS: &'static [&'static str] = &[$($key),+];
            pub const DEFAULT: Self = Self::$default;

            pub const fn as_str(self) -> &'static str {
                match self { $(Self::$variant => $key),+ }
            }

            pub const fn aliases(self) -> &'static [&'static str] {
                match self { $(Self::$variant => &[$($alias),+]),+ }
            }
        }

        impl Default for ThemePreset {
            fn default() -> Self { Self::DEFAULT }
        }
    };
}

theme_presets! {
    default LightWhite;
    LightWhite => ("lightWhite", ["lightwhite", "light", "white", "白色"]),
    DarkBlack => ("darkBlack", ["darkblack", "dark", "black", "暗黑"]),
    SoftGray => ("softGray", ["softgray", "gray", "grey", "灰色", "柔灰"]),
    WarmParchment => ("warmParchment", ["warmparchment", "parchment", "sepia", "棕褐色", "暖纸"]),
    EyeCareGreen => ("eyeCareGreen", ["eyecaregreen", "green", "eyecare", "绿色", "护眼绿"]),
}

impl ThemePreset {
    pub fn from_str_loose(s: &str) -> Option<Self> {
        let normalized = s.trim().to_ascii_lowercase().replace(['-', '_', ' '], "");
        Self::ALL.iter().copied()
            .find(|preset| preset.aliases().contains(&normalized.as_str()))
    }
}
