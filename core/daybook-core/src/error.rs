/// 结构化错误码：界面层按错误码决定提示和是否可重试，不解析文案。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ErrorCode {
    NotFound,
    Storage,
}

impl ErrorCode {
    /// 稳定错误码字符串，界面层据此选择本地化文案。
    pub fn as_str(&self) -> &'static str {
        match self {
            ErrorCode::NotFound => "not_found",
            ErrorCode::Storage => "storage",
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum CoreError {
    #[error("item not found: {id}")]
    NotFound { id: String },
    #[error("storage error: {0}")]
    Storage(#[from] rusqlite::Error),
}

impl CoreError {
    pub fn code(&self) -> ErrorCode {
        match self {
            CoreError::NotFound { .. } => ErrorCode::NotFound,
            CoreError::Storage(_) => ErrorCode::Storage,
        }
    }

    /// 同一命令原样重试是否可能成功。磁盘满、数据库忙这类存储错误可以重试。
    pub fn retryable(&self) -> bool {
        matches!(self, CoreError::Storage(_))
    }
}
