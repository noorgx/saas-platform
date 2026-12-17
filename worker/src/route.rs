//! Pure routing of an outbox event to a read-model change. Unit-tested so the projector's behaviour is
//! pinned without a database.
#[derive(Debug, PartialEq)]
pub enum Projection {
    /// A metered ingest: increment the tenant's usage for the period.
    Usage { period: String },
    /// An audit-worthy change: append to the audit log.
    Audit,
    /// Nothing to project.
    Ignore,
}

pub fn route(event_type: &str, payload: &serde_json::Value) -> Projection {
    match event_type {
        "event.ingested" => Projection::Usage {
            period: payload["period"].as_str().unwrap_or("").to_string(),
        },
        t if t.starts_with("tenant.")
            || t.starts_with("apikey.")
            || t.starts_with("plan.")
            || t.starts_with("user.") =>
        {
            Projection::Audit
        }
        _ => Projection::Ignore,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn routes_by_type() {
        assert_eq!(
            route("event.ingested", &json!({"period": "2026-12"})),
            Projection::Usage {
                period: "2026-12".into()
            }
        );
        assert_eq!(route("apikey.created", &json!({})), Projection::Audit);
        assert_eq!(route("tenant.created", &json!({})), Projection::Audit);
        assert_eq!(route("something.else", &json!({})), Projection::Ignore);
    }
}
