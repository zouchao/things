/// 结构化错误码：界面层按错误码决定提示和是否可重试，不解析文案。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ErrorCode {
    NotFound,
    Storage,
    /// 库的 schema 版本比这个程序新：提示升级应用，不能打开。
    SchemaTooNew,
    /// 撤销栈为空。
    NothingToUndo,
    /// 重做栈为空。
    NothingToRedo,
    /// 对象已被别处（另一个窗口、将来的同步）改过，不覆盖新值。
    Conflict,
    /// 快照不可读、校验失败或不完整，拒绝恢复。
    SnapshotInvalid,
}

impl ErrorCode {
    /// 稳定错误码字符串，界面层据此选择本地化文案。
    pub fn as_str(&self) -> &'static str {
        match self {
            ErrorCode::NotFound => "not_found",
            ErrorCode::Storage => "storage",
            ErrorCode::SchemaTooNew => "schema_too_new",
            ErrorCode::NothingToUndo => "nothing_to_undo",
            ErrorCode::NothingToRedo => "nothing_to_redo",
            ErrorCode::Conflict => "conflict",
            ErrorCode::SnapshotInvalid => "snapshot_invalid",
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum CoreError {
    #[error("item not found: {id}")]
    NotFound { id: String },
    #[error("storage error: {0}")]
    Storage(#[from] rusqlite::Error),
    /// 快照目录、恢复时的文件改名等文件系统错误（含磁盘满），按存储错误对外。
    #[error("file error: {0}")]
    Io(#[from] std::io::Error),
    #[error("library schema version {found} is newer than this app supports ({supported})")]
    SchemaTooNew { found: i64, supported: i64 },
    #[error("nothing to undo")]
    NothingToUndo,
    #[error("nothing to redo")]
    NothingToRedo,
    #[error("{id} was changed elsewhere since this step")]
    Conflict { id: String },
    #[error("snapshot rejected: {reason}")]
    SnapshotInvalid { reason: String },
}

impl CoreError {
    pub fn code(&self) -> ErrorCode {
        match self {
            CoreError::NotFound { .. } => ErrorCode::NotFound,
            CoreError::Storage(_) | CoreError::Io(_) => ErrorCode::Storage,
            CoreError::SchemaTooNew { .. } => ErrorCode::SchemaTooNew,
            CoreError::NothingToUndo => ErrorCode::NothingToUndo,
            CoreError::NothingToRedo => ErrorCode::NothingToRedo,
            CoreError::Conflict { .. } => ErrorCode::Conflict,
            CoreError::SnapshotInvalid { .. } => ErrorCode::SnapshotInvalid,
        }
    }

    /// 同一命令原样重试是否可能成功。磁盘满、数据库忙这类存储错误可以重试。
    pub fn retryable(&self) -> bool {
        matches!(self, CoreError::Storage(_) | CoreError::Io(_))
    }
}
