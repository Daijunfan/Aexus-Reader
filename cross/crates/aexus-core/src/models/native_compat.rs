//! Raw package field normalization for native reader interoperability.

/// Add the required Swift spellings to v4 documents and saved study-layer overrides in older raw packages.
pub fn native_reader_fields(value:&mut serde_json::Value) {
    use serde_json::Value;
    fn native_key(obj:&mut serde_json::Map<String,Value>,web:&str,native:&str) {
        if let Some(value)=obj.remove(web) { obj.insert(native.to_owned(),value); }
    }
    fn ink(state:&mut Value) {
        if let Some(layers) = state.get_mut("customLayers").and_then(Value::as_array_mut) {
            for layer in layers {
                if let Some(fields)=layer.as_object_mut() { native_key(fields,"name","title"); }
            }
        }
    }
    match value {
        Value::Object(obj) => {
            if let Some(state) = obj.get_mut("inkLayers") { ink(state); }
            if let Some(states) = obj.get_mut("inkLayersByDocument").and_then(Value::as_object_mut) {
                for state in states.values_mut() { ink(state); }
            }
            if obj.contains_key("documentIDs") && obj.contains_key("layoutStyle") { native_key(obj,"autoOcr","autoOCR"); }
            if let Some(media) = obj.get_mut("mediaInfo").and_then(Value::as_object_mut) {
                native_key(media,"durationMs","durationMilliseconds");
            }
            if let Some(range) = obj.get_mut("mediaRange").and_then(Value::as_object_mut) {
                native_key(range,"startMs","startMilliseconds");
                native_key(range,"endMs","endMilliseconds");
            }
            for child in obj.values_mut() { native_reader_fields(child); }
        }
        Value::Array(items) => { for child in items { native_reader_fields(child); } }
        _ => {}
    }
}
