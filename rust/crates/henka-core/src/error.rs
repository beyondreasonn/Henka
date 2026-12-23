use serde::{Deserialize, Serialize};

/// A stable, user-presentable error. `code` is safe to branch on in the UI.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct CoreError {
    pub code: String,
    pub message: String,
}

impl CoreError {
    pub fn new(code: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
        }
    }

    pub fn io(context: &str, error: impl std::fmt::Display) -> Self {
        Self::new("IO_ERROR", format!("{context}: {error}"))
    }

    pub fn invalid_input(message: impl Into<String>) -> Self {
        Self::new("INVALID_INPUT", message)
    }

    pub fn unsupported(message: impl Into<String>) -> Self {
        Self::new("UNSUPPORTED_CONVERSION", message)
    }

    pub fn cancelled() -> Self {
        Self::new("CANCELLED", "Conversion was cancelled.")
    }

    pub fn output_exists(path: &std::path::Path) -> Self {
        Self::new(
            "OUTPUT_EXISTS",
            format!("Refusing to overwrite an existing output: {}", path.display()),
        )
    }

    pub fn no_space(context: &str) -> Self {
        Self::new("NO_SPACE", format!("Not enough free storage: {context}"))
    }
}

impl std::fmt::Display for CoreError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "[{}] {}", self.code, self.message)
    }
}

impl std::error::Error for CoreError {}

impl From<std::io::Error> for CoreError {
    fn from(value: std::io::Error) -> Self {
        CoreError::new("IO_ERROR", value.to_string())
    }
}

pub type CoreResult<T> = Result<T, CoreError>;
