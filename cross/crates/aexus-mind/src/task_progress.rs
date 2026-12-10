//! Exact modeled task integers across JavaScript JSON and native file boundaries.

use crate::model::TaskInfo;
use serde::{de, Deserializer, Serializer};
use serde_json::{Map, Value};
use std::fmt;

const JS_SAFE_INTEGER_LIMIT: i64 = 9_007_199_254_740_991;

/// A malformed modeled task progress value at the native file boundary.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TaskProgressError {
    ExpectedTaskObject,
    MissingProgress,
    ExpectedInteger,
    NonCanonicalDecimal,
    OutOfRange,
}

impl fmt::Display for TaskProgressError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::ExpectedTaskObject => "task must be an object or null",
            Self::MissingProgress => "task.progress is required",
            Self::ExpectedInteger => "task.progress must be an i64 integer or canonical decimal string",
            Self::NonCanonicalDecimal => "task.progress must use canonical decimal notation",
            Self::OutOfRange => "task.progress is outside the i64 range",
        })
    }
}

impl std::error::Error for TaskProgressError {}

fn parse_decimal(value: &str) -> Result<i64, TaskProgressError> {
    let digits = value.strip_prefix('-').unwrap_or(value);
    if digits.is_empty()
        || value == "-0"
        || (digits.len() > 1 && digits.starts_with('0'))
        || !digits.bytes().all(|byte| byte.is_ascii_digit())
    {
        return Err(TaskProgressError::NonCanonicalDecimal);
    }
    value.parse().map_err(|_| TaskProgressError::OutOfRange)
}

pub(crate) fn serialize<S>(value: &i64, serializer: S) -> Result<S::Ok, S::Error>
where
    S: Serializer,
{
    if (-JS_SAFE_INTEGER_LIMIT..=JS_SAFE_INTEGER_LIMIT).contains(value) {
        serializer.serialize_i64(*value)
    } else {
        serializer.collect_str(value)
    }
}

pub(crate) fn deserialize<'de, D>(deserializer: D) -> Result<i64, D::Error>
where
    D: Deserializer<'de>,
{
    struct ProgressVisitor;

    impl de::Visitor<'_> for ProgressVisitor {
        type Value = i64;

        fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
            f.write_str("an i64 integer or a canonical decimal i64 string")
        }

        fn visit_i64<E: de::Error>(self, value: i64) -> Result<i64, E> {
            Ok(value)
        }

        fn visit_u64<E: de::Error>(self, value: u64) -> Result<i64, E> {
            i64::try_from(value).map_err(|_| E::custom(TaskProgressError::OutOfRange))
        }

        fn visit_i128<E: de::Error>(self, value: i128) -> Result<i64, E> {
            i64::try_from(value).map_err(|_| E::custom(TaskProgressError::OutOfRange))
        }

        fn visit_u128<E: de::Error>(self, value: u128) -> Result<i64, E> {
            i64::try_from(value).map_err(|_| E::custom(TaskProgressError::OutOfRange))
        }

        fn visit_str<E: de::Error>(self, value: &str) -> Result<i64, E> {
            parse_decimal(value).map_err(E::custom)
        }
    }

    deserializer.deserialize_any(ProgressVisitor)
}

/// Restore only the direct progress field of a known native task object.
///
/// Callers must supply a modeled task, never an arbitrary vendor object. Null
/// remains null. Invalid inputs return an error without modifying the object;
/// no nested fields are visited.
pub fn restore_native_task_progress(task: &mut Value) -> Result<(), TaskProgressError> {
    if task.is_null() {
        return Ok(());
    }
    let object = task.as_object_mut().ok_or(TaskProgressError::ExpectedTaskObject)?;
    let progress = object.get_mut("progress").ok_or(TaskProgressError::MissingProgress)?;
    let integer = match progress {
        Value::String(value) => parse_decimal(value)?,
        Value::Number(value) => value.as_i64().ok_or_else(|| {
            if value.is_u64() {
                TaskProgressError::OutOfRange
            } else {
                TaskProgressError::ExpectedInteger
            }
        })?,
        _ => return Err(TaskProgressError::ExpectedInteger),
    };
    *progress = Value::from(integer);
    Ok(())
}

/// Project a typed task to native JSON, where progress is always an integer.
///
/// The exhaustive pattern keeps this sole native projection aligned with every
/// modeled field. Unknown task fields are flattened unchanged; typed fields own
/// their names.
pub fn native_task_value(task: &TaskInfo) -> Value {
    let TaskInfo { native_fields, start, due, progress, assignee } = task;
    let mut object: Map<String, Value> = native_fields
        .iter()
        .map(|(key, value)| (key.clone(), value.clone()))
        .collect();
    object.insert("start".into(), start.as_ref().map_or(Value::Null, |value| Value::String(value.clone())));
    object.insert("due".into(), due.as_ref().map_or(Value::Null, |value| Value::String(value.clone())));
    object.insert("progress".into(), Value::from(*progress));
    object.insert("assignee".into(), Value::String(assignee.clone()));
    Value::Object(object)
}

#[cfg(test)]
mod tests;
