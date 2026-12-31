//! Plugins of the server: some features only exist with one of them.

use super::*;

#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum PluginState {
    Active,
    /// Installed since the server was started.
    NeedsRestart,
    /// Turned off, broken, or made for another version.
    Off,
}

#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ServerPlugin {
    pub name: String,
    pub state: PluginState,
}

#[uniffi::export(async_runtime = "tokio")]
impl JellyfinClient {
    /// The server only tells them to its administrators (`Forbidden` for the others).
    pub async fn plugins(&self) -> Result<Vec<ServerPlugin>, JellyfinError> {
        #[derive(Deserialize)]
        #[serde(rename_all = "PascalCase")]
        struct Plugin {
            name: String,
            status: Option<serde_json::Value>,
        }
        let plugins: Vec<Plugin> = self.get_json("/Plugins", &[]).await?;
        let state = |status: Option<serde_json::Value>| match status {
            None => PluginState::Active,
            Some(s) if s == "Active" || s == 0 => PluginState::Active,
            Some(s) if s == "Restart" || s == 1 => PluginState::NeedsRestart,
            Some(_) => PluginState::Off,
        };
        Ok(plugins
            .into_iter()
            .map(|p| ServerPlugin {
                name: p.name,
                state: state(p.status),
            })
            .collect())
    }
}
