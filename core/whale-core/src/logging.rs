use crate::models::{PluginLogEntry, WhaleEvent};
use chrono::Utc;
use regex::Regex;
use std::collections::VecDeque;
use std::sync::{Arc, RwLock};
use tokio::sync::broadcast;

const MAX_LOG_CAPACITY: usize = 500;

/// Fixed-capacity ring log buffer that scrubs sensitive credentials (`Cookie`,
/// `Authorization`, pairing tokens, and plugin `userVariables` secrets) before
/// storing or emitting events to client debug consoles.
#[derive(Clone)]
pub struct RedactingLogBuffer {
    entries: Arc<RwLock<VecDeque<PluginLogEntry>>>,
    secrets: Arc<RwLock<Vec<String>>>,
    event_tx: broadcast::Sender<WhaleEvent>,
    auth_regex: Regex,
    cookie_regex: Regex,
    pin_regex: Regex,
}

impl RedactingLogBuffer {
    pub fn new(event_tx: broadcast::Sender<WhaleEvent>) -> Self {
        Self {
            entries: Arc::new(RwLock::new(VecDeque::with_capacity(MAX_LOG_CAPACITY))),
            secrets: Arc::new(RwLock::new(Vec::new())),
            event_tx,
            auth_regex: Regex::new(
                r"(?i)(authorization\s*[:=]\s*|bearer\s+)([^\s,;'\x22]+)",
            )
            .expect("valid auth regex"),
            cookie_regex: Regex::new(r"(?i)(cookie\s*[:=]\s*)([^;\r\n]+)")
                .expect("valid cookie regex"),
            pin_regex: Regex::new(
                r"(?i)((?:session_token|pairing_pin|token)\s*[:=]\s*)([^\s,;'\x22&]+)",
            )
            .expect("valid pin regex"),
        }
    }

    /// Registers sensitive strings (e.g. plugin `userVariables`, active LAN pairing tokens)
    /// so any accidental `console.log` leak is masked out.
    pub fn register_secrets<I>(&self, values: I)
    where
        I: IntoIterator<Item = String>,
    {
        if let Ok(mut guard) = self.secrets.write() {
            for val in values {
                let trimmed = val.trim().to_string();
                if trimmed.len() >= 4 && !guard.contains(&trimmed) {
                    guard.push(trimmed);
                }
            }
        }
    }

    pub fn redact(&self, raw: &str) -> String {
        let mut out = self.auth_regex.replace_all(raw, "${1}[REDACTED]").into_owned();
        out = self.cookie_regex.replace_all(&out, "${1}[REDACTED]").into_owned();
        out = self.pin_regex.replace_all(&out, "${1}[REDACTED]").into_owned();
        if let Ok(guard) = self.secrets.read() {
            for secret in guard.iter() {
                if !secret.is_empty() && out.contains(secret.as_str()) {
                    out = out.replace(secret.as_str(), "[REDACTED]");
                }
            }
        }
        out
    }

    pub fn push(&self, plugin_id: &str, level: &str, message: &str) -> PluginLogEntry {
        let entry = PluginLogEntry {
            plugin_id: plugin_id.to_string(),
            level: level.to_ascii_lowercase(),
            message: self.redact(message),
            timestamp_ms: Utc::now().timestamp_millis(),
        };
        if let Ok(mut guard) = self.entries.write() {
            if guard.len() >= MAX_LOG_CAPACITY {
                guard.pop_front();
            }
            guard.push_back(entry.clone());
        }
        let _ = self.event_tx.send(WhaleEvent::PluginLog {
            plugin_id: entry.plugin_id.clone(),
            level: entry.level.clone(),
            message: entry.message.clone(),
            timestamp_ms: entry.timestamp_ms,
        });
        entry
    }

    pub fn list(&self, plugin_id: Option<&str>, limit: usize) -> Vec<PluginLogEntry> {
        let Ok(guard) = self.entries.read() else {
            return Vec::new();
        };
        let filtered: Vec<PluginLogEntry> = guard
            .iter()
            .filter(|e| plugin_id.map(|id| e.plugin_id == id).unwrap_or(true))
            .cloned()
            .collect();
        let take_n = limit.min(filtered.len());
        filtered[filtered.len() - take_n..].to_vec()
    }
}
